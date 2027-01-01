import SwiftUI
import UIKit
import CloudKit
import EngramCore
import EngramSync
import EngramEditor

@MainActor
final class EngramIOSPushBridge {
    static let shared = EngramIOSPushBridge()
    var onCloudKitPush: (() async -> Void)?
}

final class EngramIOSAppDelegate: NSObject, UIApplicationDelegate {
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        if CloudKitSyncAdapter.hasCloudKitEntitlement(for: EngramCoreVersion.cloudKitContainerIdentifier) {
            application.registerForRemoteNotifications()
        }
        return true
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard CKNotification(fromRemoteNotificationDictionary: userInfo) != nil else {
            completionHandler(.noData)
            return
        }
        Task { @MainActor in
            await EngramIOSPushBridge.shared.onCloudKitPush?()
            completionHandler(.newData)
        }
    }
}

@main
struct EngramIOSApp: App {
    @UIApplicationDelegateAdaptor(EngramIOSAppDelegate.self) private var appDelegate
    @State private var preferences: AppPreferences
    @State private var store: LibraryStore
    @State private var attachmentIndexer: AttachmentIndexer
    @State private var cloudKitAdapter: CloudKitSyncAdapter

    @State private var showSettings = false
    @State private var showGraph = false
    @State private var pendingIncomingRequest: EngramURLRequest? = nil
    @State private var pendingIncomingURLText: String = ""

    init() {
        EngramFonts.registerBundledFonts()
        EngramBlockAttachment.registerViewProvider()
        EditorSession.purgeAllStaleTempPreviewDirs()

        let primaryDir = EngramEngine.defaultDataDirectory()
        let fallbackDir = EngramEngine.applicationSupportDataDirectory()

        let resolvedDir: URL
        let engine: EngramEngine
        if let primary = try? EngramEngine(dataDirectory: primaryDir, origin: "ios") {
            resolvedDir = primaryDir
            engine = primary
        } else {
            resolvedDir = fallbackDir
            engine = try! EngramEngine(dataDirectory: fallbackDir, origin: "ios")
        }

        let customThemesDir = resolvedDir.appendingPathComponent("Themes", isDirectory: true)
        let prefs = AppPreferences(customThemesDirectory: customThemesDir)
        let libraryStore = LibraryStore(engine: engine, preferences: prefs)
        let indexer = AttachmentIndexer(engine: engine, blobStore: engine.blobStore)
        let ck = CloudKitSyncAdapter(engine: engine)

        _preferences = State(initialValue: prefs)
        _store = State(initialValue: libraryStore)
        _attachmentIndexer = State(initialValue: indexer)
        _cloudKitAdapter = State(initialValue: ck)
    }

    var body: some Scene {
        WindowGroup {
            IOSAppearanceHost(
                store: store,
                preferences: preferences,
                cloudKitAdapter: cloudKitAdapter,
                showSettings: $showSettings,
                showGraph: $showGraph
            )
            .task {
                wireSyncCallbacks()
                await store.bootstrap()
                await attachmentIndexer.startBackgroundIndexing()
                if preferences.syncMode == .icloud {
                    await cloudKitAdapter.startIfEntitled()
                } else {
                    await store.configureSyncTransport(mode: preferences.syncMode)
                }
            }
            .onOpenURL { url in
                Task { await handleIncomingURL(url) }
            }
            .alert(
                "Allow external link to modify your notes?",
                isPresented: Binding(
                    get: { pendingIncomingRequest != nil },
                    set: { if !$0 { pendingIncomingRequest = nil } }
                )
            ) {
                Button("Allow") {
                    if let req = pendingIncomingRequest {
                        pendingIncomingRequest = nil
                        Task { await executeMutatingIncomingAction(req.action) }
                    }
                }
                Button("Cancel", role: .cancel) {
                    pendingIncomingRequest = nil
                }
            } message: {
                Text(pendingIncomingURLText)
            }
            .onContinueUserActivity(EngramHandoff.viewNoteActivityType) { activity in
                Task { @MainActor in
                    if await EngramHandoff.handleUserActivity(activity, store: store) {
                        store.requestPresentEditor()
                    }
                }
            }
            .onContinueUserActivity(EngramHandoff.viewTagActivityType) { activity in
                Task { @MainActor in
                    if await EngramHandoff.handleUserActivity(activity, store: store) {
                        store.requestDismissEditor()
                    }
                }
            }
            .onContinueUserActivity(EngramHandoff.newNoteActivityType) { activity in
                Task { @MainActor in
                    if await EngramHandoff.handleUserActivity(activity, store: store) {
                        store.requestPresentEditor()
                    }
                }
            }
            .onContinueUserActivity(EngramHandoff.searchActivityType) { activity in
                Task { @MainActor in
                    if await EngramHandoff.handleUserActivity(activity, store: store) {
                        store.requestDismissEditor()
                    }
                }
            }
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Note") {
                    Task { @MainActor in
                        await store.createNewNote()
                        store.requestPresentEditor()
                    }
                }
                .keyboardShortcut("n", modifiers: .command)

                Button("Daily Note") {
                    Task { @MainActor in
                        await store.openDailyNote()
                        store.requestPresentEditor()
                    }
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])

                Button("Quick Open") {
                    store.showQuickOpen.toggle()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Graph") {
                    showGraph = true
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])

                Divider()

                Button("Settings") {
                    showSettings = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }

    @MainActor
    private func wireSyncCallbacks() {
        store.onNoteSavedForSync = { [cloudKitAdapter, preferences] noteID in
            guard preferences.syncMode == .icloud else { return }
            cloudKitAdapter.enqueueNoteSave(noteID: noteID)
        }
        store.onNoteDeletedForSync = { [cloudKitAdapter, preferences] noteID in
            guard preferences.syncMode == .icloud else { return }
            cloudKitAdapter.enqueueNoteDelete(noteID: noteID)
        }
        store.onTagChangedForSync = { [cloudKitAdapter, preferences] path in
            guard preferences.syncMode == .icloud else { return }
            cloudKitAdapter.enqueueTagSave(path: path)
        }
        store.onVaultKeyChangedForSync = { [cloudKitAdapter, preferences] keyID in
            guard preferences.syncMode == .icloud else { return }
            cloudKitAdapter.enqueueVaultKeySave(keyID: keyID)
        }
        store.onBlobSavedForSync = { [cloudKitAdapter, preferences] hash in
            guard preferences.syncMode == .icloud else { return }
            cloudKitAdapter.enqueueBlobSave(blobHash: hash)
        }
        cloudKitAdapter.onStatusChange = { [store] status in
            Task { @MainActor in
                store.cloudKitStatus = status
            }
        }
        store.onSyncCloudKitNow = { [cloudKitAdapter] in
            await cloudKitAdapter.syncNow()
        }
        EngramIOSPushBridge.shared.onCloudKitPush = { [cloudKitAdapter] in
            await cloudKitAdapter.fetchChangesIfStarted(userInitiated: true)
        }
        store.onSyncTransportChanged = { [cloudKitAdapter] mode in
            if mode == .icloud {
                Task { await cloudKitAdapter.startIfEntitled() }
            }
        }
    }

    @MainActor
    private func handleIncomingURL(_ url: URL) async {
        guard let request = EngramURLAction.parseRequest(url) else { return }
        if request.action.isMutating {
            pendingIncomingURLText = url.absoluteString
            pendingIncomingRequest = request
            return
        }
        switch request.action {
        case let .openNote(id, title, heading):
            var opened = false
            if let id {
                await store.selectNote(id: id)
                opened = store.activeNote?.id == id
            } else if let title, let found = try? await store.engine.reader.fetchNoteByTitleOrAlias(title) {
                await store.selectNote(id: found.id)
                opened = store.activeNote?.id == found.id
            }
            if let heading { store.jumpToHeading(named: heading) }
            if opened {
                store.requestPresentEditor()
            }
        case let .openTag(name):
            await store.selectSection(.tag(name))
            store.requestDismissEditor()
        case let .showSection(sec):
            await store.selectSection(sec)
            store.requestDismissEditor()
        case let .search(term, tag):
            let q = [tag.map { "#\($0)" }, term].compactMap { $0 }.joined(separator: " ")
            store.updateSearch(q)
            store.requestDismissEditor()
        case let .openWorkspace(name):
            await store.enterWorkspace(name)
            store.requestDismissEditor()
        case .closeWorkspace:
            await store.exitWorkspace()
            store.requestDismissEditor()
        default:
            break
        }
    }

    @MainActor
    private func executeMutatingIncomingAction(_ action: EngramURLAction) async {
        switch action {
        case let .create(title, text, tags, pin):
            var body = text ?? ""
            if let title, !title.isEmpty, !body.hasPrefix("# ") { body = "# \(title)\n\n" + body }
            if !tags.isEmpty {
                body += "\n\n" + tags.map { $0.contains(" ") ? "#\($0)#" : "#\($0)" }.joined(separator: " ")
            }
            if let created = try? await store.engine.createNote(body: body, pinned: pin) {
                await store.refreshAll()
                await store.selectNote(id: created.id)
                store.requestPresentEditor()
            }
        default:
            break
        }
    }
}

/// Captures the true system `ColorScheme` and `scenePhase` inside the window hierarchy
/// so appearance matching never feeds back into itself and active-screen live sync runs reliably.
private struct IOSAppearanceHost: View {
    @Bindable var store: LibraryStore
    @Bindable var preferences: AppPreferences
    let cloudKitAdapter: CloudKitSyncAdapter
    @Binding var showSettings: Bool
    @Binding var showGraph: Bool
    @Environment(\.colorScheme) private var systemColorScheme
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        IOSRootView(
            store: store,
            preferences: preferences,
            systemColorScheme: systemColorScheme,
            showSettings: $showSettings,
            showGraph: $showGraph
        )
        .task(id: "\(preferences.syncMode.rawValue)-\(scenePhase)") {
            guard preferences.syncMode == .icloud || preferences.syncMode == .webdav else { return }
            if scenePhase != .active {
                if preferences.syncMode == .icloud {
                    await cloudKitAdapter.flushPendingChangesNow()
                }
                return
            }
            if preferences.syncMode == .icloud {
                await cloudKitAdapter.fetchChangesIfStarted(userInitiated: true)
            } else {
                await store.syncWebDAVNow()
            }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled else { break }
                if preferences.syncMode == .icloud {
                    await cloudKitAdapter.fetchChangesIfStarted(userInitiated: false)
                } else {
                    await store.syncWebDAVNow()
                }
            }
        }
    }
}
