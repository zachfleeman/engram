import Foundation
import Testing
@testable import EngramSync
@testable import EngramCore

@Suite("SyncMerge & Two-Device Folder Sync")
struct SyncEngineTests {
    @Test func deterministicThreeWayMergeConflictCopiesAndMetadataMerge() {
        let base = SyncNoteSnapshot(
            id: "note-1", title: "Spec", body: "# Spec\nInitial text",
            modifiedAt: 1000, pinned: false, fieldVersions: ["body": 1, "pinned": 1], lastEditorDeviceID: "mac-a"
        )
        // Device A edits body, Device B pins only -> merges with ZERO conflict copy!
        var localA = base
        localA.body = "# Spec\nUpdated body on A"
        localA.modifiedAt = 2000
        localA.fieldVersions["body"] = 2

        var remoteB = base
        remoteB.pinned = true
        remoteB.modifiedAt = 1500
        remoteB.fieldVersions["pinned"] = 2
        remoteB.lastEditorDeviceID = "mac-b"

        let cleanMerge = SyncMerge.merge(base: base, local: localA, remote: remoteB)!
        #expect(cleanMerge.conflictCopy == nil)
        #expect(cleanMerge.winner.body == "# Spec\nUpdated body on A")
        #expect(cleanMerge.winner.pinned == true)

        // Simultaneous diverging body edits -> deterministic winner + deterministic conflict copy ID!
        var divergeB = base
        divergeB.body = "# Spec\nDifferent edit on B"
        divergeB.modifiedAt = 2500
        divergeB.fieldVersions["body"] = 2
        divergeB.lastEditorDeviceID = "mac-b"

        let res1 = SyncMerge.merge(base: base, local: localA, remote: divergeB, nowMs: 3000)!
        let res2 = SyncMerge.merge(base: base, local: divergeB, remote: localA, nowMs: 3000)!
        #expect(res1.conflictCopy != nil)
        #expect(res2.conflictCopy != nil)
        #expect(res1.winner.body == res2.winner.body)
        #expect(res1.conflictCopy!.id == res2.conflictCopy!.id) // Same deterministic conflict ID on both devices!
        #expect(res1.conflictCopy!.conflictOf == "note-1")

        // Edit beats delete!
        var deletedB = base
        deletedB.deleted = true
        deletedB.modifiedAt = 2200
        let resurrected = SyncMerge.merge(base: base, local: localA, remote: deletedB)!
        #expect(resurrected.winner.deleted == false)
        #expect(resurrected.winner.body == localA.body)
    }

    @Test func twoDevicesConvergeThroughFolderSyncAndRootMarkerProtectsData() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("engram-sync-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("device-a")
        let dirB = root.appendingPathComponent("device-b")
        let sharedFolder = root.appendingPathComponent("icloud-drive-sim")

        let engineA = try EngramEngine(dataDirectory: dirA)
        let engineB = try EngramEngine(dataDirectory: dirB)

        let syncA = try FolderSyncAdapter(rootURL: sharedFolder, deviceID: "mac-a")
        let syncB = try FolderSyncAdapter(rootURL: sharedFolder, deviceID: "mac-b")

        var baseA: [String: SyncNoteSnapshot] = [:]
        var baseB: [String: SyncNoteSnapshot] = [:]

        // Device A creates a note + attachment, syncs up
        let note = try await engineA.createNote(body: "# Shared Plan\nStep 1 #work")
        let (blobHash, blobSize) = try engineA.blobStore.store(Data("diagram-bytes".utf8))
        _ = try await engineA.writer.registerAttachment(
            noteID: note.id, blobHash: blobHash, filename: "arch.png", mimeType: "image/png", size: blobSize
        )

        let r1 = try await syncA.sync(engine: engineA, baseSnapshots: &baseA)
        #expect(r1.pushed == 1)
        #expect(r1.blobsSynced == 1)

        // Device B pulls note + blob cleanly
        let r2 = try await syncB.sync(engine: engineB, baseSnapshots: &baseB)
        #expect(r2.pulled == 1)
        #expect(r2.blobsSynced == 1)

        let noteOnB = try await engineB.reader.fetchNote(id: note.id)
        #expect(noteOnB?.title == "Shared Plan")
        #expect(engineB.blobStore.exists(hash: blobHash))

        // Removing root marker MUST abort sync safely instead of wiping notes!
        try FileManager.default.removeItem(at: sharedFolder.appendingPathComponent(".engram-sync-root"))
        do {
            _ = try await syncB.sync(engine: engineB, baseSnapshots: &baseB)
            Issue.record("Expected sync to abort when root marker is missing")
        } catch {
            // Expected protective error
        }
        #expect((try await engineB.reader.fetchNote(id: note.id)) != nil)
    }

    @Test func persistedFolderSyncRetainsBaseSnapshotAcrossRestarts() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("engram-persisted-sync-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("devA", isDirectory: true)
        let dirB = root.appendingPathComponent("devB", isDirectory: true)
        let shared = root.appendingPathComponent("folder", isDirectory: true)

        let engineA = try EngramEngine(dataDirectory: dirA)
        let engineB = try EngramEngine(dataDirectory: dirB)

        let note = try await engineA.createNote(body: "# Roadmap\nInitial")
        let adapterA1 = try FolderSyncAdapter(rootURL: shared, deviceID: "MacA")
        let adapterB1 = try FolderSyncAdapter(rootURL: shared, deviceID: "MacB")

        _ = try await adapterA1.syncPersisted(engine: engineA)
        _ = try await adapterB1.syncPersisted(engine: engineB)

        // Fresh adapter instances (simulating app restart) with persisted sync_base:
        // Only Device B edits -> Device A pulls cleanly with ZERO conflict copies!
        _ = try await engineB.updateNoteBody(id: note.id, body: "# Roadmap\nUpdated on B")
        let adapterB2 = try FolderSyncAdapter(rootURL: shared, deviceID: "MacB")
        let adapterA2 = try FolderSyncAdapter(rootURL: shared, deviceID: "MacA")

        let pushReport = try await adapterB2.syncPersisted(engine: engineB)
        #expect(pushReport.pushed == 1)
        #expect(pushReport.conflictsCreated == 0)

        let pullReport = try await adapterA2.syncPersisted(engine: engineA)
        #expect(pullReport.pulled == 1)
        #expect(pullReport.conflictsCreated == 0)
        let syncedOnA = try await engineA.reader.fetchNote(id: note.id)
        #expect(syncedOnA?.body == "# Roadmap\nUpdated on B")
    }

    @Test func sameDeviceSelfEchoNeverSpawnsConflictCopyWhileTwoDistinctDevicesStillDo() throws {
        let dir1 = FileManager.default.temporaryDirectory.appendingPathComponent("engram-devid-1-\(UUID().uuidString)", isDirectory: true)
        let dir2 = FileManager.default.temporaryDirectory.appendingPathComponent("engram-devid-2-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: dir1)
            try? FileManager.default.removeItem(at: dir2)
        }

        let idA1 = SyncDeviceIdentity.deviceID(in: dir1)
        let idA2 = SyncDeviceIdentity.deviceID(in: dir1)
        let idB = SyncDeviceIdentity.deviceID(in: dir2)
        #expect(SyncDeviceIdentity.isUniqueDeviceID(idA1))
        #expect(idA1 == idA2)
        #expect(idA1 != idB)
        #expect(!SyncDeviceIdentity.isUniqueDeviceID("local"))
        #expect(!SyncDeviceIdentity.isUniqueDeviceID("icloud"))

        // Single device rapid typing with base == nil and delayed out-of-order self-echoes
        let echo1 = SyncNoteSnapshot(
            id: "note-typing", title: "Si", body: "Si",
            createdAt: 1000, modifiedAt: 1000,
            fieldVersions: ["body": 1], lastEditorDeviceID: idA1
        )
        let echo2 = SyncNoteSnapshot(
            id: "note-typing", title: "#Sophia's Birthday", body: "#Sophia's Birthday",
            createdAt: 1000, modifiedAt: 4000,
            fieldVersions: ["body": 5], lastEditorDeviceID: idA1
        )
        let latestLocal = SyncNoteSnapshot(
            id: "note-typing", title: "Sophia's Birthday List", body: "# Sophia's Birthday List",
            createdAt: 1000, modifiedAt: 13600,
            fieldVersions: ["body": 11], lastEditorDeviceID: idA1
        )

        let m1 = SyncMerge.merge(base: nil, local: latestLocal, remote: echo1)!
        #expect(m1.conflictCopy == nil)
        #expect(m1.winner.body == latestLocal.body)
        #expect(m1.changedLocally == false)
        #expect(m1.needsUpload == true)

        let m2 = SyncMerge.merge(base: echo1, local: latestLocal, remote: echo2)!
        #expect(m2.conflictCopy == nil)
        #expect(m2.winner.body == latestLocal.body)
        #expect(m2.changedLocally == false)
        #expect(m2.needsUpload == true)

        // Two genuinely distinct devices diverging without base STILL produce a deterministic conflict copy
        let otherDevice = SyncNoteSnapshot(
            id: "note-typing", title: "Other Device Edit", body: "# Other Device Edit",
            createdAt: 1000, modifiedAt: 9000,
            fieldVersions: ["body": 4], lastEditorDeviceID: idB
        )
        let trueConflict = SyncMerge.merge(base: nil, local: latestLocal, remote: otherDevice)!
        #expect(trueConflict.conflictCopy != nil)
        #expect(trueConflict.conflictCopy?.conflictOf == "note-typing")
        #expect(trueConflict.winner.body == latestLocal.body)
    }
}
