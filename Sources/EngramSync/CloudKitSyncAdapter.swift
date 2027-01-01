#if canImport(CloudKit)
import Foundation
import CloudKit
import Network
import Security
import EngramCore

public enum CloudKitSyncStatus: Sendable, Equatable {
    case idle
    case syncing
    case synced(Date)
    case entitlementNotProvisioned
    case accountUnavailable(String)
    case error(String)
}

/// Canonical CloudKit representation of an `ENTag` record.
public struct SyncTagRecord: Codable, Sendable, Equatable {
    public var path: String
    public var displayPath: String
    public var icon: String?
    public var pinned: Bool
    public var modifiedAt: Int64

    public init(
        path: String,
        displayPath: String? = nil,
        icon: String? = nil,
        pinned: Bool = false,
        modifiedAt: Int64 = Note.nowMs()
    ) {
        let trimmed = path.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        self.path = trimmed.lowercased()
        self.displayPath = (displayPath ?? trimmed).trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        self.icon = icon
        self.pinned = pinned
        self.modifiedAt = modifiedAt
    }

    public init(tagInfo: TagInfo) {
        let trimmed = tagInfo.path.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        self.path = trimmed.lowercased()
        self.displayPath = trimmed
        self.icon = tagInfo.icon
        self.pinned = tagInfo.pinned
        self.modifiedAt = tagInfo.modifiedAt
    }
}

/// Canonical CloudKit representation of an `ENAttachment` content-addressed blob record.
public struct SyncAttachmentRecord: Sendable, Equatable {
    public var blobHash: String
    public var mimeType: String
    public var size: Int64
    public var encrypted: Bool
    public var assetURL: URL

    public init(
        blobHash: String,
        mimeType: String = "application/octet-stream",
        size: Int64 = 0,
        encrypted: Bool = false,
        assetURL: URL
    ) {
        self.blobHash = blobHash.lowercased()
        self.mimeType = mimeType
        self.size = size
        self.encrypted = encrypted
        self.assetURL = assetURL
    }
}

/// Native Apple CloudKit (`CKSyncEngine`) adapter targeting the user's private database
/// (`iCloud.com.zfleeman.engram`, custom zone `EngramZone`) with encrypted fields for
/// Apple Advanced Data Protection compatibility, archived CKRecord system fields for conflict-free updates,
/// `CKAsset` overflow for large notes & attachments, and complete multi-record sync for
/// `ENNote`, `ENVaultKey`, `ENTag`, and `ENAttachment`.
public final class CloudKitSyncAdapter: NSObject, @unchecked Sendable {
    public static let zoneID = CKRecordZone.ID(zoneName: "EngramZone", ownerName: CKCurrentUserDefaultName)
    private static let remoteName = "cloudkit"

    private static let vaultKeyPrefix = "vk:"
    private static let tagPrefix = "tag:"
    private static let blobPrefix = "blob:"
    public static let vaultKeyAttachmentMimeType = "application/vnd.engram.vaultkey+json"

    public enum RecordType {
        public static let note = "ENNote"
        public static let attachment = "ENAttachment"
        public static let tag = "ENTag"
        public static let vaultKey = "ENVaultKey"
    }

    public let containerIdentifier: String
    public let deviceID: String
    private let engine: EngramEngine
    private let stateURL: URL
    private let envMarkerURL: URL
    internal let tempAssetsDir: URL
    private var ckSyncEngine: CKSyncEngine?
    private let lock = NSLock()
    private var baseSnapshots: [String: SyncNoteSnapshot] = [:]
    private var recentSentContentHashes: [String: [String]] = [:]
    private var tempAssetFiles: [URL] = []
    private var uploadedBlobHashes: Set<String> = []
    private var blobMimeHints: [String: String] = [:]
    private var blobEncryptedHints: [String: Bool] = [:]
    private var fastSendDebounceTask: Task<Void, Never>?
    private var isFastSendInFlight: Bool = false
    private var needsFollowUpSend: Bool = false
    private var pathMonitor: NWPathMonitor?
    private var wasNetworkOffline: Bool = false
    public var onStatusChange: (@Sendable (CloudKitSyncStatus) -> Void)?

    public init(
        engine: EngramEngine,
        containerIdentifier: String = EngramCoreVersion.cloudKitContainerIdentifier,
        deviceID: String? = nil
    ) {
        self.engine = engine
        self.containerIdentifier = containerIdentifier
        self.deviceID = deviceID ?? SyncDeviceIdentity.deviceID(in: engine.dataDirectory)
        self.stateURL = engine.dataDirectory.appendingPathComponent("cloudkit_state.bin")
        self.envMarkerURL = engine.dataDirectory.appendingPathComponent("cloudkit_env.txt")
        let dirHash = String(BlobStore.sha256Hex(Data(engine.dataDirectory.standardizedFileURL.path.utf8)).prefix(12))
        self.tempAssetsDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("engram-ck-assets-\(dirHash)", isDirectory: true)
        super.init()

        // Bug #14: Clear any leftover temp asset files left behind by a previous crashed run
        let fm = FileManager.default
        if fm.fileExists(atPath: tempAssetsDir.path),
           let leftovers = try? fm.contentsOfDirectory(at: tempAssetsDir, includingPropertiesForKeys: nil) {
            for file in leftovers {
                try? fm.removeItem(at: file)
            }
        }
    }

    deinit {
        lock.withLock {
            fastSendDebounceTask?.cancel()
            fastSendDebounceTask = nil
            pathMonitor?.cancel()
            pathMonitor = nil
        }
    }

    private func recordSentContentHash(_ hash: String, for noteID: String) {
        lock.withLock {
            var list = recentSentContentHashes[noteID] ?? []
            if list.last != hash {
                list.append(hash)
                if list.count > 64 {
                    list.removeFirst(list.count - 64)
                }
                recentSentContentHashes[noteID] = list
            }
        }
    }

    private func isRecentSelfEcho(noteID: String, contentHash: String) -> Bool {
        lock.withLock {
            recentSentContentHashes[noteID]?.contains(contentHash) ?? false
        }
    }

    private func startNetworkRecoveryMonitor() {
        lock.withLock {
            guard pathMonitor == nil else { return }
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                guard let self else { return }
                let satisfied = (path.status == .satisfied)
                let shouldSync = self.lock.withLock { () -> Bool in
                    let recovered = satisfied && self.wasNetworkOffline
                    self.wasNetworkOffline = !satisfied
                    return recovered
                }
                if shouldSync {
                    Task { [weak self] in
                        await self?.syncNow()
                    }
                }
            }
            monitor.start(queue: DispatchQueue(label: "com.zfleeman.engram.cloudkit.network", qos: .utility))
            pathMonitor = monitor
        }
    }

    private static func makeUserInitiatedGroup(name: String) -> CKOperationGroup {
        let group = CKOperationGroup()
        group.name = name
        let config = CKOperation.Configuration()
        config.qualityOfService = .userInitiated
        group.defaultConfiguration = config
        return group
    }

    // MARK: - Record IDs

    public static func noteRecordID(noteID: String) -> CKRecord.ID {
        CKRecord.ID(recordName: noteID, zoneID: zoneID)
    }

    public static func vaultKeyRecordID(keyID: String) -> CKRecord.ID {
        CKRecord.ID(recordName: "\(vaultKeyPrefix)\(keyID)", zoneID: zoneID)
    }

    public static func tagRecordID(path: String) -> CKRecord.ID {
        let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "# /")).lowercased()
        return CKRecord.ID(recordName: "\(tagPrefix)\(clean)", zoneID: zoneID)
    }

    public static func attachmentRecordID(blobHash: String) -> CKRecord.ID {
        CKRecord.ID(recordName: "\(blobPrefix)\(blobHash.lowercased())", zoneID: zoneID)
    }

    // MARK: - Entitlement & Lifecycle

    public static func hasCloudKitEntitlement(for containerID: String) -> Bool {
        #if os(macOS)
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        guard let containers = SecTaskCopyValueForEntitlement(
            task,
            "com.apple.developer.icloud-container-identifiers" as CFString,
            nil
        ) as? [String] else {
            return false
        }
        return containers.contains(containerID)
        #else
        // On iOS/iPadOS, `CKContainer(identifier:)` traps with SIGTRAP if the app lacks the
        // CloudKit entitlement (and `ubiquityIdentityToken` is non-nil whenever the user is signed
        // into iCloud even on unentitled wildcard Debug builds). Verify both build configuration
        // and the embedded provisioning profile before ever touching `CKContainer`.
        let infoValue = Bundle.main.object(forInfoDictionaryKey: "EngramCloudKitEntitled")
        let isDeclaredEntitled: Bool = {
            if let b = infoValue as? Bool { return b }
            if let s = infoValue as? String {
                let lower = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                return lower == "yes" || lower == "true" || lower == "1"
            }
            return false
        }()
        guard isDeclaredEntitled else { return false }

        if let provisionURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let raw = try? Data(contentsOf: provisionURL),
           let plist = extractPlistFromProvisioningProfile(raw),
           let entitlements = plist["Entitlements"] as? [String: Any] {
            let hasService: Bool = {
                if let s = entitlements["com.apple.developer.icloud-services"] as? String {
                    return s == "*" || s == "CloudKit" || s == "CloudKit-Anonymous"
                }
                if let arr = entitlements["com.apple.developer.icloud-services"] as? [String] {
                    return arr.contains("*") || arr.contains("CloudKit") || arr.contains("CloudKit-Anonymous")
                }
                return false
            }()
            let hasContainer: Bool = {
                for key in [
                    "com.apple.developer.icloud-container-identifiers",
                    "com.apple.developer.icloud-container-development-container-identifiers"
                ] {
                    if let s = entitlements[key] as? String, s == "*" || s == containerID {
                        return true
                    }
                    if let arr = entitlements[key] as? [String], arr.contains("*") || arr.contains(containerID) {
                        return true
                    }
                }
                return false
            }()
            return hasService && hasContainer
        }

        // App Store / TestFlight builds strip `embedded.mobileprovision`; trust the signed release flag.
        #if targetEnvironment(simulator)
        return false
        #else
        return true
        #endif
        #endif
    }

    #if !os(macOS)
    private static func extractPlistFromProvisioningProfile(_ data: Data) -> [String: Any]? {
        let startTag = Data("<plist".utf8)
        let endTag = Data("</plist>".utf8)
        guard let startRange = data.range(of: startTag),
              let endRange = data.range(of: endTag, in: startRange.lowerBound..<data.endIndex) else {
            return nil
        }
        let plistSlice = data.subdata(in: startRange.lowerBound..<endRange.upperBound)
        return (try? PropertyListSerialization.propertyList(from: plistSlice, options: [], format: nil)) as? [String: Any]
    }
    #endif

    public static func activeCloudKitEnvironment() -> String {
        #if os(macOS)
        if let task = SecTaskCreateFromSelf(nil),
           let env = SecTaskCopyValueForEntitlement(
               task,
               "com.apple.developer.icloud-container-environment" as CFString,
               nil
           ) as? String,
           !env.isEmpty {
            return env
        }
        return "Development"
        #else
        if let env = Bundle.main.object(forInfoDictionaryKey: "EngramCloudKitEnvironment") as? String,
           !env.isEmpty, !env.hasPrefix("$(") {
            return env
        }
        if let provisionURL = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
           let raw = try? Data(contentsOf: provisionURL),
           let plist = extractPlistFromProvisioningProfile(raw),
           let entitlements = plist["Entitlements"] as? [String: Any],
           let env = entitlements["com.apple.developer.icloud-container-environment"] as? String,
           !env.isEmpty {
            return env
        }
        return "Production"
        #endif
    }

    public func startIfEntitled() async {
        guard Self.hasCloudKitEntitlement(for: containerIdentifier) else {
            onStatusChange?(.entitlementNotProvisioned)
            return
        }

        if ckSyncEngine != nil {
            await syncNow()
            return
        }

        let container = CKContainer(identifier: containerIdentifier)
        do {
            let accountStatus = try await container.accountStatus()
            guard accountStatus == .available else {
                onStatusChange?(.accountUnavailable("Sign in to iCloud in System Settings to enable CloudKit sync."))
                return
            }

            // Automatically reset stale CloudKit tokens and archived CKRecord system fields whenever
            // the app switches between Development and Production CloudKit environments.
            let currentEnv = Self.activeCloudKitEnvironment()
            let recordedEnv = (try? String(contentsOf: envMarkerURL, encoding: .utf8))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if recordedEnv != currentEnv {
                if FileManager.default.fileExists(atPath: stateURL.path) || recordedEnv != nil {
                    await resetForAccountSwitch(syncEngine: nil)
                }
                try? Data(currentEnv.utf8).write(to: envMarkerURL, options: [.atomic])
            }

            let savedState: CKSyncEngine.State.Serialization? = {
                guard let data = try? Data(contentsOf: stateURL) else { return nil }
                return try? JSONDecoder().decode(CKSyncEngine.State.Serialization.self, from: data)
            }()

            let config = CKSyncEngine.Configuration(
                database: container.privateCloudDatabase,
                stateSerialization: savedState,
                delegate: self
            )
            let syncEngine = CKSyncEngine(config)
            self.ckSyncEngine = syncEngine

            syncEngine.state.add(pendingDatabaseChanges: [
                .saveZone(CKRecordZone(zoneID: Self.zoneID))
            ])

            if savedState == nil {
                await enqueueAllLocalRecords(into: syncEngine)
            }

            startNetworkRecoveryMonitor()
            onStatusChange?(.idle)
            await syncNow()
        } catch {
            onStatusChange?(.error(error.localizedDescription))
        }
    }

    private func enqueueAllLocalRecords(into syncEngine: CKSyncEngine) async {
        var pendingChanges: [CKSyncEngine.PendingRecordZoneChange] = []
        var seenNoteIDs = Set<String>()
        var seenBlobHashes = Set<String>()

        let encryptedSet = Set(((try? await engine.reader.listEncryptedBlobHashes()) ?? []).map { $0.lowercased() })

        for section in [LibrarySection.notes, .archive, .trash] {
            let summaries = (try? await engine.reader.listNotes(section: section)) ?? []
            for summary in summaries where seenNoteIDs.insert(summary.id).inserted {
                pendingChanges.append(.saveRecord(Self.noteRecordID(noteID: summary.id)))
                if let atts = try? await engine.reader.listAttachments(noteID: summary.id) {
                    for att in atts {
                        let clean = att.blobHash.lowercased()
                        if seenBlobHashes.insert(clean).inserted {
                            lock.withLock {
                                blobMimeHints[clean] = att.mimeType
                                blobEncryptedHints[clean] = encryptedSet.contains(clean)
                            }
                            pendingChanges.append(.saveRecord(Self.attachmentRecordID(blobHash: clean)))
                        }
                    }
                }
            }
        }
        for encHash in encryptedSet where seenBlobHashes.insert(encHash).inserted {
            lock.withLock {
                blobEncryptedHints[encHash] = true
            }
            pendingChanges.append(.saveRecord(Self.attachmentRecordID(blobHash: encHash)))
        }

        if let keys = try? await engine.reader.listVaultKeys() {
            for key in keys {
                pendingChanges.append(.saveRecord(Self.vaultKeyRecordID(keyID: key.keyID)))
            }
        }

        if let tags = try? await engine.reader.listTags() {
            for tag in tags where tag.icon != nil || tag.pinned {
                pendingChanges.append(.saveRecord(Self.tagRecordID(path: tag.path)))
            }
        }

        if !pendingChanges.isEmpty {
            syncEngine.state.add(pendingRecordZoneChanges: pendingChanges)
        }
    }

    // MARK: - Enqueue APIs

    /// Coalesces rapid typing edits (~1.2s) and sends pending changes serially WITHOUT ever cancelling
    /// an already in-flight `sendChanges` call (which otherwise races with `systemFields` updates and
    /// triggers spurious `.serverRecordChanged` bounces).
    private func scheduleFastSend(delayMs: Int = 1200) {
        lock.withLock {
            if isFastSendInFlight {
                needsFollowUpSend = true
                return
            }
            fastSendDebounceTask?.cancel()
            fastSendDebounceTask = Task { [weak self] in
                if delayMs > 0 {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                }
                guard !Task.isCancelled, let self else { return }
                await self.runFastSendLoop()
            }
        }
    }

    private func runFastSendLoop() async {
        while true {
            let syncEngine: CKSyncEngine? = lock.withLock {
                if isFastSendInFlight {
                    needsFollowUpSend = true
                    return nil
                }
                isFastSendInFlight = true
                needsFollowUpSend = false
                fastSendDebounceTask = nil
                return ckSyncEngine
            }
            guard let syncEngine else { return }

            let options = CKSyncEngine.SendChangesOptions(
                scope: .all,
                operationGroup: Self.makeUserInitiatedGroup(name: "EngramFastSend")
            )
            do {
                try await syncEngine.sendChanges(options)
            } catch {
                // CKSyncEngine retains pending changes and retries automatically when network recovers.
            }

            let shouldRunAgain = lock.withLock { () -> Bool in
                isFastSendInFlight = false
                if needsFollowUpSend {
                    needsFollowUpSend = false
                    return true
                }
                return false
            }
            if !shouldRunAgain { return }
            try? await Task.sleep(for: .milliseconds(500))
            if Task.isCancelled { return }
        }
    }

    /// Immediately flushes any debounced pending CloudKit uploads (e.g., when entering background).
    public func flushPendingChangesNow() async {
        guard let ckSyncEngine else { return }
        let hasPending = !ckSyncEngine.state.pendingRecordZoneChanges.isEmpty
            || lock.withLock { fastSendDebounceTask != nil || needsFollowUpSend }
        guard hasPending else { return }
        lock.withLock {
            fastSendDebounceTask?.cancel()
            fastSendDebounceTask = nil
        }
        await runFastSendLoop()
    }

    public func enqueueNoteSave(noteID: String) {
        guard let ckSyncEngine else { return }
        let recordID = Self.noteRecordID(noteID: noteID)
        ckSyncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
        scheduleFastSend()
    }

    public func enqueueNoteDelete(noteID: String) {
        guard let ckSyncEngine else { return }
        let recordID = Self.noteRecordID(noteID: noteID)
        ckSyncEngine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
        scheduleFastSend()
    }

    public func enqueueVaultKeySave(keyID: String) {
        guard let ckSyncEngine, !keyID.isEmpty else { return }
        let recordID = Self.vaultKeyRecordID(keyID: keyID)
        ckSyncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
        scheduleFastSend()
    }

    public func enqueueVaultKeyDelete(keyID: String) {
        guard let ckSyncEngine, !keyID.isEmpty else { return }
        let recordID = Self.vaultKeyRecordID(keyID: keyID)
        ckSyncEngine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
        scheduleFastSend()
    }

    public func enqueueTagSave(path: String) {
        let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        guard let ckSyncEngine, !clean.isEmpty else { return }
        let recordID = Self.tagRecordID(path: clean)
        ckSyncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
        scheduleFastSend()
    }

    public func enqueueTagDelete(path: String) {
        let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        guard let ckSyncEngine, !clean.isEmpty else { return }
        let recordID = Self.tagRecordID(path: clean)
        ckSyncEngine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
        scheduleFastSend()
    }

    public func enqueueBlobSave(blobHash: String) {
        enqueueBlobSave(blobHash: blobHash, mimeType: nil, encrypted: nil)
    }

    public func enqueueBlobSave(blobHash: String, mimeType: String?, encrypted: Bool?) {
        let clean = blobHash.lowercased()
        guard !clean.isEmpty else { return }
        let alreadyUploaded = lock.withLock { () -> Bool in
            if let mimeType { blobMimeHints[clean] = mimeType }
            if let encrypted { blobEncryptedHints[clean] = encrypted }
            return uploadedBlobHashes.contains(clean)
        }
        guard !alreadyUploaded, let ckSyncEngine else { return }
        let recordID = Self.attachmentRecordID(blobHash: clean)
        ckSyncEngine.state.add(pendingRecordZoneChanges: [.saveRecord(recordID)])
        scheduleFastSend()
    }

    public func enqueueBlobDelete(blobHash: String) {
        let clean = blobHash.lowercased()
        guard !clean.isEmpty else { return }
        lock.withLock { _ = uploadedBlobHashes.remove(clean) }
        guard let ckSyncEngine else { return }
        let recordID = Self.attachmentRecordID(blobHash: clean)
        ckSyncEngine.state.add(pendingRecordZoneChanges: [.deleteRecord(recordID)])
        scheduleFastSend()
    }

    /// Lightweight token-based fetch triggered on APNs silent pushes, foreground resume,
    /// and gentle periodic safety-net intervals.
    public func fetchChangesIfStarted(userInitiated: Bool = false) async {
        guard let ckSyncEngine else { return }
        if userInitiated {
            let options = CKSyncEngine.FetchChangesOptions(
                scope: .all,
                operationGroup: Self.makeUserInitiatedGroup(name: "EngramFetch")
            )
            try? await ckSyncEngine.fetchChanges(options)
        } else {
            try? await ckSyncEngine.fetchChanges()
        }
    }

    public func syncNow() async {
        guard let ckSyncEngine else {
            onStatusChange?(.entitlementNotProvisioned)
            return
        }
        onStatusChange?(.syncing)
        do {
            let fetchOptions = CKSyncEngine.FetchChangesOptions(
                scope: .all,
                operationGroup: Self.makeUserInitiatedGroup(name: "EngramSyncNowFetch")
            )
            let sendOptions = CKSyncEngine.SendChangesOptions(
                scope: .all,
                operationGroup: Self.makeUserInitiatedGroup(name: "EngramSyncNowSend")
            )
            try await ckSyncEngine.fetchChanges(fetchOptions)
            await enqueueDirtyLocalNotes(into: ckSyncEngine)
            try await ckSyncEngine.sendChanges(sendOptions)
            onStatusChange?(.synced(Date()))
        } catch {
            onStatusChange?(.error(error.localizedDescription))
        }
    }

    /// Detects any local notes whose current content or metadata differs from persisted `sync_base`
    /// (e.g., edits flushed on app exit or written by CLI) and ensures they are queued for upload.
    internal func enqueueDirtyLocalNotes(into syncEngine: CKSyncEngine? = nil) async {
        let target = syncEngine ?? ckSyncEngine
        guard let target else { return }
        let baseMetaMap = (try? await engine.reader.fetchAllSyncBaseMetadata(remote: Self.remoteName, entityKind: "note")) ?? [:]
        var persistedBases: [String: SyncNoteSnapshot] = [:]
        let decoder = JSONDecoder()
        for (id, json) in baseMetaMap where !json.isEmpty {
            if let data = json.data(using: .utf8),
               let snap = try? decoder.decode(SyncNoteSnapshot.self, from: data) {
                persistedBases[id] = snap
            }
        }
        var seen = Set<String>()
        var dirtyChanges: [CKSyncEngine.PendingRecordZoneChange] = []
        for section in [LibrarySection.notes, .archive, .trash] {
            let summaries = (try? await engine.reader.listNotes(section: section)) ?? []
            for summary in summaries where seen.insert(summary.id).inserted {
                guard let note = try? await engine.reader.fetchNote(id: summary.id) else { continue }
                let meta = try? await engine.reader.fetchSyncMetadata(noteID: note.id)
                let current = SyncNoteSnapshot(
                    id: note.id, title: note.title, body: note.body,
                    createdAt: note.createdAt, modifiedAt: note.modifiedAt,
                    pinned: note.pinned, pinnedInTags: note.pinnedInTags,
                    archived: note.archived, trashed: note.trashed,
                    deleted: note.deleted, readOnly: note.readOnly,
                    locked: note.locked, cipher: note.cipher, keyID: meta?.keyID,
                    conflictOf: note.conflictOf, fieldVersions: meta?.fieldVersions ?? [:],
                    lastEditorDeviceID: deviceID
                )
                let base = lock.withLock { baseSnapshots[note.id] } ?? persistedBases[note.id]
                if let base, Self.snapshotsEquivalentForSync(base, current) {
                    continue
                }
                dirtyChanges.append(.saveRecord(Self.noteRecordID(noteID: note.id)))
            }
        }
        if !dirtyChanges.isEmpty {
            target.state.add(pendingRecordZoneChanges: dirtyChanges)
        }
    }

    private static func snapshotsEquivalentForSync(_ a: SyncNoteSnapshot, _ b: SyncNoteSnapshot) -> Bool {
        a.contentHash() == b.contentHash()
            && a.title == b.title
            && a.pinned == b.pinned
            && a.archived == b.archived
            && a.trashed == b.trashed
            && a.deleted == b.deleted
            && a.readOnly == b.readOnly
            && a.locked == b.locked
            && a.keyID == b.keyID
            && a.conflictOf == b.conflictOf
    }

    // MARK: - System Fields Archiving

    public static func archiveSystemFields(of record: CKRecord) -> Data {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        record.encodeSystemFields(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    public static func unarchiveRecord(from systemFields: Data, fallbackType: String, recordID: CKRecord.ID) -> CKRecord {
        if let unarchiver = try? NSKeyedUnarchiver(forReadingFrom: systemFields) {
            unarchiver.requiresSecureCoding = true
            if let restored = CKRecord(coder: unarchiver) {
                return restored
            }
        }
        return CKRecord(recordType: fallbackType, recordID: recordID)
    }

    // MARK: - Pure Static Record Codecs (ENNote, ENVaultKey, ENTag, ENAttachment)

    public func encodeNote(_ snap: SyncNoteSnapshot, into record: CKRecord) throws {
        record.encryptedValues["title"] = snap.title as NSString
        if snap.locked {
            guard let cipher = snap.cipher else {
                throw EngramError.syncError("Cannot upload locked note \(snap.id) without cipher.")
            }
            record["locked"] = 1 as NSNumber
            record["keyID"] = snap.keyID as NSString?
            record["body"] = nil
            record.encryptedValues["body"] = nil
            record["bodyAsset"] = nil
            record["cipher"] = nil
            if cipher.count > 450_000 {
                try FileManager.default.createDirectory(at: tempAssetsDir, withIntermediateDirectories: true)
                let tmp = tempAssetsDir.appendingPathComponent("\(UUID().uuidString).cipher.bin")
                try cipher.write(to: tmp, options: [.atomic])
                lock.withLock { tempAssetFiles.append(tmp) }
                record["cipherAsset"] = CKAsset(fileURL: tmp)
                record.encryptedValues["cipher"] = nil
            } else {
                record["cipherAsset"] = nil
                record.encryptedValues["cipher"] = cipher as NSData
            }
        } else {
            record["locked"] = 0 as NSNumber
            record["cipher"] = nil
            record.encryptedValues["cipher"] = nil
            record["cipherAsset"] = nil
            record["keyID"] = nil
            let bodyData = Data(snap.body.utf8)
            if bodyData.count > 450_000 {
                try FileManager.default.createDirectory(at: tempAssetsDir, withIntermediateDirectories: true)
                let tmp = tempAssetsDir.appendingPathComponent("\(UUID().uuidString).bin")
                try bodyData.write(to: tmp, options: [.atomic])
                lock.withLock { tempAssetFiles.append(tmp) }
                record["bodyAsset"] = CKAsset(fileURL: tmp)
                record.encryptedValues["body"] = nil
            } else {
                record["bodyAsset"] = nil
                record.encryptedValues["body"] = snap.body as NSString
            }
        }
        record["createdAt"] = NSNumber(value: snap.createdAt)
        record["modifiedAt"] = NSNumber(value: snap.modifiedAt)
        record["pinned"] = NSNumber(value: snap.pinned ? 1 : 0)
        record["archived"] = NSNumber(value: snap.archived ? 1 : 0)
        record["trashed"] = NSNumber(value: snap.trashed ? 1 : 0)
        record["deleted"] = NSNumber(value: snap.deleted ? 1 : 0)
        record["readOnly"] = NSNumber(value: snap.readOnly ? 1 : 0)
        record["conflictOf"] = snap.conflictOf as NSString?
        record["deviceID"] = snap.lastEditorDeviceID as NSString
        if let fvData = try? JSONEncoder().encode(snap.fieldVersions),
           let fvStr = String(data: fvData, encoding: .utf8) {
            record["fieldVersions"] = fvStr as NSString
        }
    }

    /// Returns `nil` if the CloudKit record is incomplete/corrupt (prevents overwriting local notes with blank data).
    public static func decodeNote(from record: CKRecord) -> SyncNoteSnapshot? {
        let locked = (record["locked"] as? NSNumber)?.boolValue ?? false
        var body = ""
        var cipher: Data? = nil
        if locked {
            if let asset = record["cipherAsset"] as? CKAsset {
                guard let url = asset.fileURL, let data = try? Data(contentsOf: url), !data.isEmpty else {
                    return nil
                }
                cipher = data
            } else if let inlineEncrypted = record.encryptedValues["cipher"] as? Data, !inlineEncrypted.isEmpty {
                cipher = inlineEncrypted
            } else if let legacyInline = record["cipher"] as? Data, !legacyInline.isEmpty {
                cipher = legacyInline
            } else {
                return nil
            }
        } else {
            if let asset = record["bodyAsset"] as? CKAsset {
                guard let url = asset.fileURL,
                      let data = try? Data(contentsOf: url),
                      let decodedBody = String(validating: data, as: UTF8.self) else {
                    return nil
                }
                body = decodedBody
            } else if let inline = record.encryptedValues["body"] as? String {
                body = inline
            } else if let plainInline = record["body"] as? String {
                body = plainInline
            } else {
                return nil
            }
        }
        let fv: [String: Int64] = {
            guard let s = record["fieldVersions"] as? String,
                  let d = s.data(using: .utf8),
                  let decoded = try? JSONDecoder().decode([String: Int64].self, from: d) else {
                return [:]
            }
            return decoded
        }()

        let encryptedTitle = (record.encryptedValues["title"] as? String) ?? ""
        let resolvedTitle = !encryptedTitle.isEmpty
            ? encryptedTitle
            : (locked ? "" : MarkdownParser().parse(body).title)

        return SyncNoteSnapshot(
            id: record.recordID.recordName,
            title: resolvedTitle,
            body: body,
            createdAt: (record["createdAt"] as? NSNumber)?.int64Value ?? Note.nowMs(),
            modifiedAt: (record["modifiedAt"] as? NSNumber)?.int64Value ?? Note.nowMs(),
            pinned: (record["pinned"] as? NSNumber)?.boolValue ?? false,
            archived: (record["archived"] as? NSNumber)?.boolValue ?? false,
            trashed: (record["trashed"] as? NSNumber)?.boolValue ?? false,
            deleted: (record["deleted"] as? NSNumber)?.boolValue ?? false,
            readOnly: (record["readOnly"] as? NSNumber)?.boolValue ?? false,
            locked: locked,
            cipher: cipher,
            keyID: record["keyID"] as? String,
            conflictOf: record["conflictOf"] as? String,
            fieldVersions: fv,
            lastEditorDeviceID: (record["deviceID"] as? String) ?? "icloud"
        )
    }

    /// Encodes a `VaultKeyRecord` into an `ENVaultKey` CloudKit record using `encryptedValues`.
    public static func encodeVaultKey(_ key: VaultKeyRecord, into record: CKRecord) {
        record.encryptedValues["keyID"] = key.keyID as NSString
        record.encryptedValues["isActive"] = NSNumber(value: key.isActive ? 1 : 0)
        record.encryptedValues["salt"] = key.salt as NSData
        record.encryptedValues["kdfParams"] = key.kdfParams as NSString
        record.encryptedValues["wrappedKey"] = key.wrappedKey as NSData
        record.encryptedValues["verifier"] = key.verifier as NSData
        record.encryptedValues["hint"] = key.hint as NSString?
        record.encryptedValues["createdAt"] = NSNumber(value: key.createdAt)
        record.encryptedValues["modifiedAt"] = NSNumber(value: key.modifiedAt)
    }

    /// Decodes an `ENVaultKey` CloudKit record back into a `VaultKeyRecord`, returning `nil` if incomplete.
    public static func decodeVaultKey(from record: CKRecord) -> VaultKeyRecord? {
        let fallbackID: String? = record.recordID.recordName.hasPrefix(vaultKeyPrefix)
            ? String(record.recordID.recordName.dropFirst(vaultKeyPrefix.count))
            : nil
        guard let keyID = (record.encryptedValues["keyID"] as? String) ?? fallbackID,
              !keyID.isEmpty,
              let salt = record.encryptedValues["salt"] as? Data,
              !salt.isEmpty,
              let kdfParams = record.encryptedValues["kdfParams"] as? String,
              !kdfParams.isEmpty,
              let wrappedKey = record.encryptedValues["wrappedKey"] as? Data,
              !wrappedKey.isEmpty,
              let verifier = record.encryptedValues["verifier"] as? Data,
              !verifier.isEmpty else {
            return nil
        }
        let isActive = (record.encryptedValues["isActive"] as? NSNumber)?.boolValue ?? false
        let hint = record.encryptedValues["hint"] as? String
        let createdAt = (record.encryptedValues["createdAt"] as? NSNumber)?.int64Value ?? Note.nowMs()
        let modifiedAt = (record.encryptedValues["modifiedAt"] as? NSNumber)?.int64Value ?? createdAt

        return VaultKeyRecord(
            keyID: keyID,
            isActive: isActive,
            salt: salt,
            kdfParams: kdfParams,
            wrappedKey: wrappedKey,
            verifier: verifier,
            hint: hint,
            createdAt: createdAt,
            modifiedAt: modifiedAt
        )
    }

    /// Encodes a `SyncTagRecord` into an `ENTag` CloudKit record.
    public static func encodeTag(_ tag: SyncTagRecord, into record: CKRecord) {
        record["path"] = tag.path.lowercased() as NSString
        record["displayPath"] = tag.displayPath as NSString
        record["icon"] = tag.icon as NSString?
        record["pinned"] = NSNumber(value: tag.pinned ? 1 : 0)
        record["modifiedAt"] = NSNumber(value: tag.modifiedAt)
    }

    /// Convenience overload for encoding an `EngramCore.TagInfo` directly into an `ENTag` record.
    public static func encodeTag(_ tag: TagInfo, into record: CKRecord) {
        encodeTag(SyncTagRecord(tagInfo: tag), into: record)
    }

    /// Decodes an `ENTag` CloudKit record back into a `SyncTagRecord`, returning `nil` if incomplete.
    public static func decodeTag(from record: CKRecord) -> SyncTagRecord? {
        let fallbackPath: String? = record.recordID.recordName.hasPrefix(tagPrefix)
            ? String(record.recordID.recordName.dropFirst(tagPrefix.count))
            : nil
        guard let rawPath = (record["path"] as? String) ?? fallbackPath else {
            return nil
        }
        let cleanPath = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        guard !cleanPath.isEmpty else { return nil }

        let displayPath = (record["displayPath"] as? String)?.trimmingCharacters(in: CharacterSet(charactersIn: "# /"))
        let icon = record["icon"] as? String
        let pinned = (record["pinned"] as? NSNumber)?.boolValue ?? false
        let modifiedAt = (record["modifiedAt"] as? NSNumber)?.int64Value ?? Note.nowMs()

        return SyncTagRecord(
            path: cleanPath,
            displayPath: (displayPath?.isEmpty == false) ? displayPath : cleanPath,
            icon: icon,
            pinned: pinned,
            modifiedAt: modifiedAt
        )
    }

    /// Encodes a content-addressed binary blob into an `ENAttachment` CloudKit record with `CKAsset`.
    public static func encodeAttachmentRecord(
        blobHash: String,
        fileURL: URL,
        mimeType: String = "application/octet-stream",
        size: Int64,
        encrypted: Bool = false,
        into record: CKRecord
    ) {
        let cleanHash = blobHash.lowercased()
        record["blobHash"] = cleanHash as NSString
        record["mimeType"] = mimeType as NSString
        record["size"] = NSNumber(value: size)
        record["encrypted"] = NSNumber(value: encrypted ? 1 : 0)
        record["asset"] = CKAsset(fileURL: fileURL)
    }

    /// Convenience overload taking a `SyncAttachmentRecord`.
    public static func encodeAttachmentRecord(_ attachment: SyncAttachmentRecord, into record: CKRecord) {
        encodeAttachmentRecord(
            blobHash: attachment.blobHash,
            fileURL: attachment.assetURL,
            mimeType: attachment.mimeType,
            size: attachment.size,
            encrypted: attachment.encrypted,
            into: record
        )
    }

    /// Decodes an `ENAttachment` CloudKit record, returning `nil` if `blobHash` or `CKAsset` is missing.
    public static func decodeAttachmentRecord(from record: CKRecord) -> SyncAttachmentRecord? {
        let fallbackHash: String? = record.recordID.recordName.hasPrefix(blobPrefix)
            ? String(record.recordID.recordName.dropFirst(blobPrefix.count)).lowercased()
            : nil
        guard let blobHash = ((record["blobHash"] as? String)?.lowercased()) ?? fallbackHash,
              !blobHash.isEmpty,
              let asset = record["asset"] as? CKAsset,
              let assetURL = asset.fileURL else {
            return nil
        }
        let mimeType = (record["mimeType"] as? String) ?? "application/octet-stream"
        let size = (record["size"] as? NSNumber)?.int64Value ?? 0
        let encrypted = (record["encrypted"] as? NSNumber)?.boolValue ?? false
        return SyncAttachmentRecord(
            blobHash: blobHash,
            mimeType: mimeType,
            size: size,
            encrypted: encrypted,
            assetURL: assetURL
        )
    }

    private func cleanupTempAssets() {
        let files = lock.withLock {
            let copy = tempAssetFiles
            tempAssetFiles.removeAll()
            return copy
        }
        for url in files {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

// MARK: - CKSyncEngineDelegate

extension CloudKitSyncAdapter: CKSyncEngineDelegate {
    public func handleEvent(_ event: CKSyncEngine.Event, syncEngine: CKSyncEngine) async {
        switch event {
        case let .stateUpdate(update):
            if let data = try? JSONEncoder().encode(update.stateSerialization) {
                try? data.write(to: stateURL, options: [.atomic])
            }

        case let .accountChange(change):
            switch change.changeType {
            case .signOut:
                onStatusChange?(.accountUnavailable("Signed out of iCloud"))
            case .switchAccounts:
                await resetForAccountSwitch(syncEngine: syncEngine)
                onStatusChange?(.idle)
            case .signIn:
                onStatusChange?(.idle)
            @unknown default:
                break
            }

        case let .fetchedRecordZoneChanges(changes):
            for modification in changes.modifications {
                let record = modification.record
                switch record.recordType {
                case RecordType.note:
                    if let remoteSnap = Self.decodeNote(from: record) {
                        // Depends #2: Merge BEFORE overwriting sync_base so merge reads the previous base!
                        let needsUpload = await mergeIncomingRemoteNote(remoteSnap)
                        let sysFields = Self.archiveSystemFields(of: record)
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "note", entityID: remoteSnap.id,
                            systemFields: sysFields, baseBody: remoteSnap.locked ? nil : remoteSnap.body
                        )
                        if needsUpload {
                            enqueueNoteSave(noteID: remoteSnap.id)
                        }
                    }

                case RecordType.vaultKey:
                    if let remoteKey = Self.decodeVaultKey(from: record) {
                        let sysFields = Self.archiveSystemFields(of: record)
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "vault_key", entityID: remoteKey.keyID,
                            systemFields: sysFields, baseBody: nil
                        )
                        await mergeIncomingVaultKey(remoteKey)
                    }

                case RecordType.tag:
                    if let remoteTag = Self.decodeTag(from: record) {
                        let sysFields = Self.archiveSystemFields(of: record)
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "tag", entityID: remoteTag.path,
                            systemFields: sysFields, baseBody: nil
                        )
                        await mergeIncomingTag(remoteTag)
                    }

                case RecordType.attachment:
                    if let remoteAtt = Self.decodeAttachmentRecord(from: record) {
                        let sysFields = Self.archiveSystemFields(of: record)
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "blob", entityID: remoteAtt.blobHash,
                            systemFields: sysFields, baseBody: nil
                        )
                        lock.withLock { _ = uploadedBlobHashes.insert(remoteAtt.blobHash) }
                        await mergeIncomingAttachment(remoteAtt)
                    }

                default:
                    break
                }
            }

            let pendingSaves = Set(syncEngine.state.pendingRecordZoneChanges.compactMap { change -> String? in
                if case let .saveRecord(rid) = change { return rid.recordName }
                return nil
            })

            for deletion in changes.deletions {
                let recordName = deletion.recordID.recordName
                switch deletion.recordType {
                case RecordType.note:
                    // Edit beats delete: if we have unsynced local edits, discard stale system fields and re-upload!
                    if pendingSaves.contains(recordName) {
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "note", entityID: recordName,
                            systemFields: nil, baseBody: nil
                        )
                        enqueueNoteSave(noteID: recordName)
                    } else {
                        try? await engine.writer.permanentlyDeleteNote(id: recordName)
                        engine.emit(.noteDeleted(recordName))
                    }

                case RecordType.vaultKey:
                    let keyID = recordName.hasPrefix(Self.vaultKeyPrefix)
                        ? String(recordName.dropFirst(Self.vaultKeyPrefix.count))
                        : recordName
                    // Never drop local vault keys automatically so locked notes cannot be stranded
                    try? await engine.writer.saveSyncSystemFields(
                        remote: Self.remoteName, entityKind: "vault_key", entityID: keyID,
                        systemFields: nil, baseBody: nil
                    )
                    if pendingSaves.contains(recordName) {
                        enqueueVaultKeySave(keyID: keyID)
                    }

                case RecordType.tag:
                    let tagPath = recordName.hasPrefix(Self.tagPrefix)
                        ? String(recordName.dropFirst(Self.tagPrefix.count))
                        : recordName
                    if pendingSaves.contains(recordName) {
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "tag", entityID: tagPath,
                            systemFields: nil, baseBody: nil
                        )
                        enqueueTagSave(path: tagPath)
                    } else {
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "tag", entityID: tagPath,
                            systemFields: nil, baseBody: nil
                        )
                        try? await engine.writer.setTagIcon(path: tagPath, icon: nil)
                        try? await engine.writer.setTagPinned(path: tagPath, pinned: false)
                        engine.emit(.tagsChanged)
                    }

                case RecordType.attachment:
                    let blobHash = recordName.hasPrefix(Self.blobPrefix)
                        ? String(recordName.dropFirst(Self.blobPrefix.count)).lowercased()
                        : recordName.lowercased()
                    lock.withLock { _ = uploadedBlobHashes.remove(blobHash) }
                    try? await engine.writer.saveSyncSystemFields(
                        remote: Self.remoteName, entityKind: "blob", entityID: blobHash,
                        systemFields: nil, baseBody: nil
                    )
                    if pendingSaves.contains(recordName) {
                        enqueueBlobSave(blobHash: blobHash)
                    }

                default:
                    break
                }
            }

        case let .sentRecordZoneChanges(sent):
            for saved in sent.savedRecords {
                let sysFields = Self.archiveSystemFields(of: saved)
                switch saved.recordType {
                case RecordType.note:
                    if let decoded = Self.decodeNote(from: saved) {
                        recordSentContentHash(decoded.contentHash(), for: decoded.id)
                        lock.withLock { baseSnapshots[decoded.id] = decoded }
                        var baseToPersist = decoded
                        if baseToPersist.locked { baseToPersist.body = "" }
                        if let baseData = try? JSONEncoder().encode(baseToPersist),
                           let baseJSON = String(data: baseData, encoding: .utf8) {
                            try? await engine.writer.saveSyncBaseMetadata(
                                remote: Self.remoteName, entityKind: "note", entityID: decoded.id,
                                baseMeta: baseJSON
                            )
                        }
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "note", entityID: decoded.id,
                            systemFields: sysFields, baseBody: decoded.locked ? nil : decoded.body
                        )
                    }

                case RecordType.vaultKey:
                    if let decoded = Self.decodeVaultKey(from: saved) {
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "vault_key", entityID: decoded.keyID,
                            systemFields: sysFields, baseBody: nil
                        )
                    }

                case RecordType.tag:
                    if let decoded = Self.decodeTag(from: saved) {
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "tag", entityID: decoded.path,
                            systemFields: sysFields, baseBody: nil
                        )
                    }

                case RecordType.attachment:
                    let blobHash = (saved["blobHash"] as? String)?.lowercased()
                        ?? (saved.recordID.recordName.hasPrefix(Self.blobPrefix)
                            ? String(saved.recordID.recordName.dropFirst(Self.blobPrefix.count)).lowercased()
                            : saved.recordID.recordName.lowercased())
                    lock.withLock { _ = uploadedBlobHashes.insert(blobHash) }
                    try? await engine.writer.saveSyncSystemFields(
                        remote: Self.remoteName, entityKind: "blob", entityID: blobHash,
                        systemFields: sysFields, baseBody: nil
                    )

                default:
                    break
                }
            }

            for failed in sent.failedRecordSaves {
                if failed.error.code == .serverRecordChanged,
                   let serverRecord = failed.error.serverRecord {
                    let sysFields = Self.archiveSystemFields(of: serverRecord)
                    switch serverRecord.recordType {
                    case RecordType.note:
                        if let remoteSnap = Self.decodeNote(from: serverRecord) {
                            // Depends #2: Merge BEFORE saving incoming server base/system fields
                            let needsUpload = await mergeIncomingRemoteNote(remoteSnap)
                            try? await engine.writer.saveSyncSystemFields(
                                remote: Self.remoteName, entityKind: "note", entityID: remoteSnap.id,
                                systemFields: sysFields, baseBody: remoteSnap.locked ? nil : remoteSnap.body
                            )
                            if needsUpload {
                                enqueueNoteSave(noteID: serverRecord.recordID.recordName)
                            }
                        }

                    case RecordType.vaultKey:
                        if let remoteKey = Self.decodeVaultKey(from: serverRecord) {
                            try? await engine.writer.saveSyncSystemFields(
                                remote: Self.remoteName, entityKind: "vault_key", entityID: remoteKey.keyID,
                                systemFields: sysFields, baseBody: nil
                            )
                            await mergeIncomingVaultKey(remoteKey)
                        }

                    case RecordType.tag:
                        if let remoteTag = Self.decodeTag(from: serverRecord) {
                            try? await engine.writer.saveSyncSystemFields(
                                remote: Self.remoteName, entityKind: "tag", entityID: remoteTag.path,
                                systemFields: sysFields, baseBody: nil
                            )
                            await mergeIncomingTag(remoteTag)
                        }

                    case RecordType.attachment:
                        // Content-addressed blobs are immutable: server already holds this exact hash
                        let blobHash = (serverRecord["blobHash"] as? String)?.lowercased()
                            ?? String(serverRecord.recordID.recordName.dropFirst(Self.blobPrefix.count)).lowercased()
                        lock.withLock { _ = uploadedBlobHashes.insert(blobHash) }
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "blob", entityID: blobHash,
                            systemFields: sysFields, baseBody: nil
                        )

                    default:
                        break
                    }
                } else if failed.error.code == .unknownItem || failed.error.code == .zoneNotFound {
                    let recordName = failed.record.recordID.recordName
                    if failed.error.code == .zoneNotFound {
                        syncEngine.state.add(pendingDatabaseChanges: [
                            .saveZone(CKRecordZone(zoneID: Self.zoneID))
                        ])
                    }
                    switch failed.record.recordType {
                    case RecordType.note:
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "note", entityID: recordName,
                            systemFields: nil, baseBody: nil
                        )
                        enqueueNoteSave(noteID: recordName)
                    case RecordType.vaultKey:
                        let keyID = recordName.hasPrefix(Self.vaultKeyPrefix)
                            ? String(recordName.dropFirst(Self.vaultKeyPrefix.count))
                            : recordName
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "vault_key", entityID: keyID,
                            systemFields: nil, baseBody: nil
                        )
                        enqueueVaultKeySave(keyID: keyID)
                    case RecordType.tag:
                        let tagPath = recordName.hasPrefix(Self.tagPrefix)
                            ? String(recordName.dropFirst(Self.tagPrefix.count))
                            : recordName
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "tag", entityID: tagPath,
                            systemFields: nil, baseBody: nil
                        )
                        enqueueTagSave(path: tagPath)
                    case RecordType.attachment:
                        let blobHash = recordName.hasPrefix(Self.blobPrefix)
                            ? String(recordName.dropFirst(Self.blobPrefix.count)).lowercased()
                            : recordName.lowercased()
                        lock.withLock { _ = uploadedBlobHashes.remove(blobHash) }
                        try? await engine.writer.saveSyncSystemFields(
                            remote: Self.remoteName, entityKind: "blob", entityID: blobHash,
                            systemFields: nil, baseBody: nil
                        )
                        enqueueBlobSave(blobHash: blobHash)
                    default:
                        break
                    }
                } else {
                    onStatusChange?(.error(failed.error.localizedDescription))
                }
            }

            if let firstDeleteFailure = sent.failedRecordDeletes.first {
                onStatusChange?(.error(firstDeleteFailure.value.localizedDescription))
            }

        case let .sentDatabaseChanges(sentDB):
            if let firstZoneError = sentDB.failedZoneSaves.first {
                onStatusChange?(.error(firstZoneError.error.localizedDescription))
            } else if let firstZoneDeleteError = sentDB.failedZoneDeletes.first {
                onStatusChange?(.error(firstZoneDeleteError.value.localizedDescription))
            }

        case .didFetchChanges:
            onStatusChange?(.synced(Date()))

        case .didSendChanges:
            cleanupTempAssets()
            onStatusChange?(.synced(Date()))

        default:
            break
        }
    }

    public func nextRecordZoneChangeBatch(_ context: CKSyncEngine.SendChangesContext, syncEngine: CKSyncEngine) async -> CKSyncEngine.RecordZoneChangeBatch? {
        let pending = syncEngine.state.pendingRecordZoneChanges
        return await CKSyncEngine.RecordZoneChangeBatch(pendingChanges: pending) { recordID in
            let recordName = recordID.recordName

            if recordName.hasPrefix(Self.vaultKeyPrefix) {
                let keyID = String(recordName.dropFirst(Self.vaultKeyPrefix.count))
                return await self.buildVaultKeyRecord(keyID: keyID, recordID: recordID)
            }

            if recordName.hasPrefix(Self.tagPrefix) {
                let tagPath = String(recordName.dropFirst(Self.tagPrefix.count))
                return await self.buildTagRecord(path: tagPath, recordID: recordID)
            }

            if recordName.hasPrefix(Self.blobPrefix) {
                let blobHash = String(recordName.dropFirst(Self.blobPrefix.count)).lowercased()
                return await self.buildAttachmentRecord(blobHash: blobHash, recordID: recordID)
            }

            return await self.buildNoteRecord(noteID: recordName, recordID: recordID)
        }
    }

    // MARK: - Outbound Record Builders

    private func buildNoteRecord(noteID: String, recordID: CKRecord.ID) async -> CKRecord? {
        guard let note = try? await engine.reader.fetchNote(id: noteID) else {
            return nil
        }
        let syncMeta = try? await engine.reader.fetchSyncMetadata(noteID: note.id)
        let archivedFields = try? await engine.reader.fetchSyncSystemFields(
            remote: Self.remoteName, entityKind: "note", entityID: note.id
        )
        let record: CKRecord
        if let archivedFields {
            record = Self.unarchiveRecord(from: archivedFields, fallbackType: RecordType.note, recordID: recordID)
        } else {
            record = CKRecord(recordType: RecordType.note, recordID: recordID)
        }

        // Proactively enqueue un-uploaded attachment blobs referenced by this note
        if note.locked {
            if let keyID = syncMeta?.keyID {
                enqueueVaultKeySave(keyID: keyID)
            }
            if let encHashes = try? await engine.reader.listEncryptedBlobHashes() {
                for hash in encHashes {
                    enqueueBlobSave(blobHash: hash, mimeType: "application/octet-stream", encrypted: true)
                }
            }
        } else if let atts = try? await engine.reader.listAttachments(noteID: note.id) {
            for att in atts {
                enqueueBlobSave(blobHash: att.blobHash, mimeType: att.mimeType, encrypted: false)
            }
        }

        let snap = SyncNoteSnapshot(
            id: note.id,
            title: note.title,
            body: note.body,
            createdAt: note.createdAt,
            modifiedAt: note.modifiedAt,
            pinned: note.pinned,
            pinnedInTags: note.pinnedInTags,
            archived: note.archived,
            trashed: note.trashed,
            deleted: note.deleted,
            readOnly: note.readOnly,
            locked: note.locked,
            cipher: note.cipher,
            keyID: syncMeta?.keyID,
            conflictOf: note.conflictOf,
            fieldVersions: syncMeta?.fieldVersions ?? [:],
            lastEditorDeviceID: deviceID
        )
        do {
            try encodeNote(snap, into: record)
            recordSentContentHash(snap.contentHash(), for: snap.id)
            return record
        } catch {
            return nil
        }
    }

    private func buildVaultKeyRecord(keyID: String, recordID: CKRecord.ID) async -> CKRecord? {
        guard let keys = try? await engine.reader.listVaultKeys(),
              let key = keys.first(where: { $0.keyID == keyID }) else {
            return nil
        }
        let archivedFields = try? await engine.reader.fetchSyncSystemFields(
            remote: Self.remoteName, entityKind: "vault_key", entityID: keyID
        )
        let record: CKRecord
        if let archivedFields {
            record = Self.unarchiveRecord(from: archivedFields, fallbackType: RecordType.vaultKey, recordID: recordID)
        } else {
            record = CKRecord(recordType: RecordType.vaultKey, recordID: recordID)
        }
        Self.encodeVaultKey(key, into: record)
        return record
    }

    private func buildTagRecord(path: String, recordID: CKRecord.ID) async -> CKRecord? {
        let lowerPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "# /")).lowercased()
        guard let tags = try? await engine.reader.listTags(),
              let tag = tags.first(where: { $0.path.lowercased() == lowerPath }) else {
            return nil
        }
        let archivedFields = try? await engine.reader.fetchSyncSystemFields(
            remote: Self.remoteName, entityKind: "tag", entityID: lowerPath
        )
        let record: CKRecord
        if let archivedFields {
            record = Self.unarchiveRecord(from: archivedFields, fallbackType: RecordType.tag, recordID: recordID)
        } else {
            record = CKRecord(recordType: RecordType.tag, recordID: recordID)
        }
        Self.encodeTag(tag, into: record)
        return record
    }

    private func buildAttachmentRecord(blobHash: String, recordID: CKRecord.ID) async -> CKRecord? {
        let cleanHash = blobHash.lowercased()
        // Cross-platform VaultKey companion attachment (`blob:vaultkey-<keyID>`)
        if cleanHash.hasPrefix("vaultkey-") {
            let keyID = String(cleanHash.dropFirst("vaultkey-".count))
            guard let keys = try? await engine.reader.listVaultKeys(),
                  let key = keys.first(where: { $0.keyID.lowercased() == keyID }),
                  let payload = try? JSONEncoder().encode(key) else {
                return nil
            }
            try? FileManager.default.createDirectory(at: tempAssetsDir, withIntermediateDirectories: true)
            let tmp = tempAssetsDir.appendingPathComponent("\(UUID().uuidString).vk.json")
            guard (try? payload.write(to: tmp, options: [.atomic])) != nil else { return nil }
            lock.withLock { tempAssetFiles.append(tmp) }
            let record = CKRecord(recordType: RecordType.attachment, recordID: recordID)
            Self.encodeAttachmentRecord(
                blobHash: cleanHash,
                fileURL: tmp,
                mimeType: Self.vaultKeyAttachmentMimeType,
                size: Int64(payload.count),
                encrypted: false,
                into: record
            )
            return record
        }

        // Avoid redundant uploads for immutable content-addressed blobs already synced to CloudKit
        if lock.withLock({ uploadedBlobHashes.contains(cleanHash) }) {
            return nil
        }
        if let _ = try? await engine.reader.fetchSyncSystemFields(
            remote: Self.remoteName, entityKind: "blob", entityID: cleanHash
        ) {
            lock.withLock { _ = uploadedBlobHashes.insert(cleanHash) }
            return nil
        }

        guard engine.blobStore.exists(hash: cleanHash) else {
            return nil
        }

        let blobURL = engine.blobStore.url(forHash: cleanHash)
        let size: Int64 = (try? FileManager.default.attributesOfItem(atPath: blobURL.path)[.size] as? Int64)
            ?? Int64((try? Data(contentsOf: blobURL).count) ?? 0)

        let encryptedHint = lock.withLock { blobEncryptedHints[cleanHash] }
        let encrypted: Bool
        if let encryptedHint {
            encrypted = encryptedHint
        } else {
            let encryptedHashes = (try? await engine.reader.listEncryptedBlobHashes()) ?? []
            encrypted = encryptedHashes.contains { $0.caseInsensitiveCompare(cleanHash) == .orderedSame }
        }

        let mimeType: String
        if encrypted {
            mimeType = "application/octet-stream"
        } else {
            mimeType = lock.withLock { blobMimeHints[cleanHash] } ?? "application/octet-stream"
        }

        let record = CKRecord(recordType: RecordType.attachment, recordID: recordID)
        Self.encodeAttachmentRecord(
            blobHash: cleanHash,
            fileURL: blobURL,
            mimeType: mimeType,
            size: size,
            encrypted: encrypted,
            into: record
        )
        return record
    }

    // MARK: - Account Switch Reset

    /// Depends #6: Clears stale state, cached base snapshots, and persisted system fields from the previous
    /// iCloud account, then re-enqueues the zone and all local notes/keys/tags so the new account syncs cleanly.
    internal func resetForAccountSwitch(syncEngine: CKSyncEngine? = nil) async {
        try? FileManager.default.removeItem(at: stateURL)
        lock.withLock {
            baseSnapshots.removeAll()
            recentSentContentHashes.removeAll()
            uploadedBlobHashes.removeAll()
        }

        let targetEngine = syncEngine ?? ckSyncEngine
        var pendingChanges: [CKSyncEngine.PendingRecordZoneChange] = []

        var seenNoteIDs = Set<String>()
        var seenBlobHashes = Set<String>()

        for section in [LibrarySection.notes, .archive, .trash] {
            let summaries = (try? await engine.reader.listNotes(section: section)) ?? []
            for summary in summaries where seenNoteIDs.insert(summary.id).inserted {
                try? await engine.writer.saveSyncSystemFields(
                    remote: Self.remoteName, entityKind: "note", entityID: summary.id,
                    systemFields: nil, baseBody: ""
                )
                try? await engine.writer.saveSyncBaseMetadata(
                    remote: Self.remoteName, entityKind: "note", entityID: summary.id,
                    baseMeta: ""
                )
                pendingChanges.append(.saveRecord(Self.noteRecordID(noteID: summary.id)))

                if let atts = try? await engine.reader.listAttachments(noteID: summary.id) {
                    for att in atts {
                        seenBlobHashes.insert(att.blobHash.lowercased())
                    }
                }
            }
        }

        if let keys = try? await engine.reader.listVaultKeys() {
            for key in keys {
                try? await engine.writer.saveSyncSystemFields(
                    remote: Self.remoteName, entityKind: "vault_key", entityID: key.keyID,
                    systemFields: nil, baseBody: nil
                )
                pendingChanges.append(.saveRecord(Self.vaultKeyRecordID(keyID: key.keyID)))
            }
        }

        if let tags = try? await engine.reader.listTags() {
            for tag in tags {
                let lower = tag.path.trimmingCharacters(in: CharacterSet(charactersIn: "# /")).lowercased()
                guard !lower.isEmpty else { continue }
                try? await engine.writer.saveSyncSystemFields(
                    remote: Self.remoteName, entityKind: "tag", entityID: lower,
                    systemFields: nil, baseBody: nil
                )
                if tag.icon != nil || tag.pinned {
                    pendingChanges.append(.saveRecord(Self.tagRecordID(path: lower)))
                }
            }
        }

        if let encHashes = try? await engine.reader.listEncryptedBlobHashes() {
            for h in encHashes {
                seenBlobHashes.insert(h.lowercased())
            }
        }
        for hash in seenBlobHashes where !hash.isEmpty {
            try? await engine.writer.saveSyncSystemFields(
                remote: Self.remoteName, entityKind: "blob", entityID: hash,
                systemFields: nil, baseBody: nil
            )
        }

        if let targetEngine {
            targetEngine.state.add(pendingDatabaseChanges: [
                .saveZone(CKRecordZone(zoneID: Self.zoneID))
            ])
            if !pendingChanges.isEmpty {
                targetEngine.state.add(pendingRecordZoneChanges: pendingChanges)
            }
        }
    }

    // MARK: - Inbound Record Mergers

    @discardableResult
    internal func mergeIncomingRemoteNote(_ remote: SyncNoteSnapshot) async -> Bool {
        var base = lock.withLock { baseSnapshots[remote.id] }
        if base == nil,
           let persistedMap = try? await engine.reader.fetchAllSyncBaseMetadata(remote: Self.remoteName, entityKind: "note"),
           let json = persistedMap[remote.id],
           !json.isEmpty,
           let data = json.data(using: .utf8),
           let decodedBase = try? JSONDecoder().decode(SyncNoteSnapshot.self, from: data) {
            base = decodedBase
        }

        let localNote = try? await engine.reader.fetchNote(id: remote.id)
        let localMeta = try? await engine.reader.fetchSyncMetadata(noteID: remote.id)
        let localSnap: SyncNoteSnapshot? = localNote.map { note in
            var snap = SyncNoteSnapshot(
                id: note.id, title: note.title, body: note.body,
                createdAt: note.createdAt, modifiedAt: note.modifiedAt,
                pinned: note.pinned, pinnedInTags: note.pinnedInTags,
                archived: note.archived, trashed: note.trashed,
                deleted: note.deleted, readOnly: note.readOnly,
                locked: note.locked, cipher: note.cipher,
                keyID: localMeta?.keyID,
                conflictOf: note.conflictOf,
                fieldVersions: localMeta?.fieldVersions ?? [:],
                lastEditorDeviceID: deviceID
            )
            // Preserve the base editor ID when local content hasn't diverged from base.
            if let base, base.contentHash() == snap.contentHash() {
                snap.lastEditorDeviceID = base.lastEditorDeviceID
            }
            return snap
        }

        // If `remote` matches a content hash this adapter recently encoded/sent, it is provably an
        // echo of our own earlier upload (e.g., APNs self-echo or `.serverRecordChanged` during rapid
        // typing). Treat `remote` as the common ancestor so newer local edits win cleanly with ZERO
        // spurious conflict copies.
        let effectiveBase: SyncNoteSnapshot?
        if isRecentSelfEcho(noteID: remote.id, contentHash: remote.contentHash()) {
            effectiveBase = remote
        } else {
            effectiveBase = base
        }

        guard let result = SyncMerge.merge(base: effectiveBase, local: localSnap, remote: remote) else {
            return false
        }
        if result.changedLocally {
            let w = result.winner
            try? await engine.writer.applyRemoteNoteState(
                id: w.id, title: w.title, body: w.body,
                createdAt: w.createdAt, modifiedAt: w.modifiedAt,
                pinned: w.pinned, pinnedInTags: w.pinnedInTags,
                archived: w.archived, trashed: w.trashed,
                deleted: w.deleted, readOnly: w.readOnly,
                locked: w.locked, cipher: w.cipher, keyID: w.keyID,
                conflictOf: w.conflictOf, fieldVersions: w.fieldVersions
            )
            engine.emit(.notesChanged([w.id]))
        }
        if let conflict = result.conflictCopy {
            try? await engine.writer.applyRemoteNoteState(
                id: conflict.id, title: conflict.title, body: conflict.body,
                createdAt: conflict.createdAt, modifiedAt: conflict.modifiedAt,
                pinned: conflict.pinned, pinnedInTags: conflict.pinnedInTags,
                archived: conflict.archived, trashed: conflict.trashed,
                deleted: conflict.deleted, readOnly: conflict.readOnly,
                locked: conflict.locked, cipher: conflict.cipher, keyID: conflict.keyID,
                conflictOf: conflict.conflictOf, fieldVersions: conflict.fieldVersions
            )
            enqueueNoteSave(noteID: conflict.id)
            engine.emit(.notesChanged([conflict.id]))
        }
        // Record last known SERVER state as base (never the un-uploaded merged winner!)
        var remoteBase = remote
        if remoteBase.locked { remoteBase.body = "" }
        lock.withLock { baseSnapshots[remote.id] = remoteBase }
        if let remoteData = try? JSONEncoder().encode(remoteBase),
           let remoteJSON = String(data: remoteData, encoding: .utf8) {
            try? await engine.writer.saveSyncBaseMetadata(
                remote: Self.remoteName, entityKind: "note", entityID: remote.id,
                baseMeta: remoteJSON
            )
        }
        return result.needsUpload
    }

    internal func mergeIncomingVaultKey(_ remoteKey: VaultKeyRecord) async {
        let localKeys = (try? await engine.reader.listVaultKeys()) ?? []
        if let existing = localKeys.first(where: { $0.keyID == remoteKey.keyID }) {
            // Never overwrite an existing local VaultKeyRecord from an unverified remote record;
            // push our authoritative local key if strictly newer.
            if existing.modifiedAt > remoteKey.modifiedAt {
                enqueueVaultKeySave(keyID: existing.keyID)
            }
        } else {
            try? await engine.writer.saveRemoteVaultKey(remoteKey)
        }
    }

    internal func mergeIncomingTag(_ remoteTag: SyncTagRecord) async {
        let localTags = (try? await engine.reader.listTags()) ?? []
        if let existing = localTags.first(where: { $0.path.lowercased() == remoteTag.path }) {
            if remoteTag.modifiedAt < existing.modifiedAt {
                enqueueTagSave(path: existing.path)
                return
            }
        }
        try? await engine.writer.setTagIcon(path: remoteTag.displayPath, icon: remoteTag.icon, nowMs: remoteTag.modifiedAt)
        try? await engine.writer.setTagPinned(path: remoteTag.displayPath, pinned: remoteTag.pinned, nowMs: remoteTag.modifiedAt)
        engine.emit(.tagsChanged)
    }

    internal func mergeIncomingAttachment(_ remoteAtt: SyncAttachmentRecord) async {
        // Cross-platform VaultKey companion asset written by Linux/Android/macOS/iOS
        if remoteAtt.mimeType == Self.vaultKeyAttachmentMimeType {
            if let data = try? Data(contentsOf: remoteAtt.assetURL),
               let keyRec = try? JSONDecoder().decode(VaultKeyRecord.self, from: data) {
                await mergeIncomingVaultKey(keyRec)
            }
            return
        }
        if engine.blobStore.exists(hash: remoteAtt.blobHash) {
            if remoteAtt.encrypted {
                try? await engine.writer.registerEncryptedBlob(hash: remoteAtt.blobHash, size: remoteAtt.size)
            }
            return
        }
        guard let data = try? Data(contentsOf: remoteAtt.assetURL) else { return }
        let actualHash = BlobStore.sha256Hex(data)
        guard actualHash.lowercased() == remoteAtt.blobHash.lowercased() else { return }
        guard let (storedHash, storedSize) = try? engine.blobStore.store(data) else { return }
        if remoteAtt.encrypted {
            try? await engine.writer.registerEncryptedBlob(hash: storedHash, size: storedSize)
        }
    }

    internal func buildAttachmentRecordForTesting(blobHash: String) async -> CKRecord? {
        await buildAttachmentRecord(blobHash: blobHash, recordID: Self.attachmentRecordID(blobHash: blobHash))
    }

    internal func buildNoteRecordForTesting(noteID: String) async -> CKRecord? {
        await buildNoteRecord(noteID: noteID, recordID: Self.noteRecordID(noteID: noteID))
    }
}
#endif
