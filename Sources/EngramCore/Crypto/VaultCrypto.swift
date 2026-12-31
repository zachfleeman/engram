import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif
#if canImport(CommonCrypto)
import CommonCrypto
#endif
#if canImport(Security)
import Security
#endif
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

public struct VaultKeyRecord: Codable, Sendable, Equatable, Hashable {
    public var keyID: String
    public var isActive: Bool
    public var salt: Data
    public var kdfParams: String
    public var wrappedKey: Data
    public var verifier: Data
    public var hint: String?
    public var createdAt: Int64
    public var modifiedAt: Int64

    public init(
        keyID: String = UUID().uuidString.lowercased(),
        isActive: Bool = true,
        salt: Data,
        kdfParams: String,
        wrappedKey: Data,
        verifier: Data,
        hint: String? = nil,
        createdAt: Int64 = Note.nowMs(),
        modifiedAt: Int64 = Note.nowMs()
    ) {
        self.keyID = keyID
        self.isActive = isActive
        self.salt = salt
        self.kdfParams = kdfParams
        self.wrappedKey = wrappedKey
        self.verifier = verifier
        self.hint = hint
        self.createdAt = createdAt
        self.modifiedAt = modifiedAt
    }
}

public struct SealedNotePayload: Codable, Sendable, Equatable {
    public struct SealedFile: Codable, Sendable, Equatable {
        public var filename: String
        public var sealedBlobHash: String
        public var mimeType: String
        public var size: Int64
        public var width: Int?
        public var height: Int?

        public init(
            filename: String,
            sealedBlobHash: String,
            mimeType: String,
            size: Int64,
            width: Int? = nil,
            height: Int? = nil
        ) {
            self.filename = filename
            self.sealedBlobHash = sealedBlobHash
            self.mimeType = mimeType
            self.size = size
            self.width = width
            self.height = height
        }
    }

    public var body: String
    public var files: [SealedFile]

    public init(body: String, files: [SealedFile] = []) {
        self.body = body
        self.files = files
    }
}

public struct PasswordStrength: Sendable, Equatable {
    public var score: Int // 0...4
    public var label: String
    public var feedback: String
}

/// Authenticated encryption & key-wrapping vault using PBKDF2-HMAC-SHA512 (600,000 rounds)
/// + CryptoKit ChaCha20-Poly1305 with a multi-key keyring so offline password changes never orphan notes.
public enum VaultCrypto {
    public static let defaultIterations: UInt32 = 600_000
    public static let fastTestIterations: UInt32 = 10_000
    public static let minAllowedIterations: UInt32 = 10_000
    public static let maxAllowedIterations: UInt32 = 5_000_000
    private static let verifierPlaintext = Data("engram-vault-verifier-v1".utf8)

    /// Validates that a sync/record identifier is safe for filenames and URLs (no `/`, `\`, `..`, or control chars).
    public static func isValidSyncIdentifier(_ id: String) -> Bool {
        guard !id.isEmpty, id.count <= 128, id != ".", id != ".." else { return false }
        for scalar in id.unicodeScalars {
            let v = scalar.value
            let ok = (v >= 0x30 && v <= 0x39) // 0-9
                || (v >= 0x41 && v <= 0x5A)   // A-Z
                || (v >= 0x61 && v <= 0x7A)   // a-z
                || v == 0x2D || v == 0x5F || v == 0x2E // - _ .
            if !ok { return false }
        }
        return !id.contains("..")
    }

    public static func randomBytes(_ count: Int) -> Data {
        #if canImport(Security)
        var buf = [UInt8](repeating: 0, count: count)
        if count > 0 {
            let rc = SecRandomCopyBytes(kSecRandomDefault, count, &buf)
            precondition(rc == errSecSuccess, "SecRandomCopyBytes CSPRNG failure: \(rc)")
        }
        return Data(buf)
        #else
        return LinuxCryptoHelpers.randomBytes(count)
        #endif
    }

    public static func deriveKEK(password: String, salt: Data, iterations: UInt32 = defaultIterations) throws -> SymmetricKey {
        guard iterations >= minAllowedIterations, iterations <= maxAllowedIterations else {
            throw EngramError.invalidPassword
        }
        #if canImport(CommonCrypto)
        let passData = Data(password.utf8)
        var derived = Data(count: 32)
        let status = derived.withUnsafeMutableBytes { derivedPtr in
            salt.withUnsafeBytes { saltPtr in
                passData.withUnsafeBytes { passPtr in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passPtr.bindMemory(to: Int8.self).baseAddress,
                        passData.count,
                        saltPtr.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA512),
                        iterations,
                        derivedPtr.bindMemory(to: UInt8.self).baseAddress,
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else {
            throw EngramError.invalidPassword
        }
        return SymmetricKey(data: derived)
        #else
        let derived = try LinuxCryptoHelpers.pbkdf2HMACSHA512(password: password, salt: salt, iterations: iterations, keyLength: 32)
        return SymmetricKey(data: derived)
        #endif
    }

    public static func parseIterations(from kdfParams: String) -> UInt32 {
        let parts = kdfParams.split(separator: ":")
        if parts.count == 2, let n = UInt32(parts[1]), n >= minAllowedIterations, n <= maxAllowedIterations {
            return n
        }
        return defaultIterations
    }

    /// Domain-separated 256-bit subkey derivation via HMAC-SHA256 (`HMAC(key, "engram-subkey:" + info + "\x01")`).
    public static func deriveSubkey(from masterKey: SymmetricKey, info: String) -> SymmetricKey {
        var msg = Data("engram-subkey:".utf8)
        msg.append(Data(info.utf8))
        msg.append(0x01)
        return SymmetricKey(data: hmacSHA256(key: masterKey, data: msg))
    }

    public static func hmacSHA256(key: SymmetricKey, data: Data) -> Data {
        #if canImport(CryptoKit)
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: key)
        return Data(mac)
        #else
        let rawKey = key.withUnsafeBytes { Data($0) }
        return LinuxCryptoHelpers.hmacSHA256(key: rawKey, data: data)
        #endif
    }

    public static func hmacSHA256Hex(key: SymmetricKey, data: Data) -> String {
        hmacSHA256(key: key, data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Creates a brand-new VaultKeyRecord wrapping a freshly generated 256-bit Data Key.
    public static func createVaultKey(
        password: String,
        hint: String? = nil,
        iterations: UInt32 = defaultIterations
    ) throws -> (record: VaultKeyRecord, dataKey: SymmetricKey) {
        if let hint, !hint.isEmpty, !password.isEmpty,
           hint.localizedCaseInsensitiveContains(password) {
            throw EngramError.ioError("Password hint must not contain your Note Password.")
        }
        let salt = randomBytes(32)
        let dataKey = SymmetricKey(size: .bits256)
        let kek = try deriveKEK(password: password, salt: salt, iterations: iterations)
        let rawDataKey = dataKey.withUnsafeBytes { Data($0) }
        let wrapped = try sealBytes(rawDataKey, using: kek)
        let verifier = try sealBytes(verifierPlaintext, using: dataKey)
        let record = VaultKeyRecord(
            isActive: true,
            salt: salt,
            kdfParams: "pbkdf2-sha512:\(iterations)",
            wrappedKey: wrapped,
            verifier: verifier,
            hint: hint?.trimmingCharacters(in: .whitespacesAndNewlines)
        )
        return (record, dataKey)
    }

    /// Unwraps a Data Key from a `VaultKeyRecord` using `password`.
    public static func unwrapDataKey(record: VaultKeyRecord, password: String) throws -> SymmetricKey {
        let iterations = parseIterations(from: record.kdfParams)
        let kek = try deriveKEK(password: password, salt: record.salt, iterations: iterations)
        let rawKey: Data
        do {
            rawKey = try openBytes(record.wrappedKey, using: kek)
        } catch {
            throw EngramError.invalidPassword
        }
        let dataKey = SymmetricKey(data: rawKey)
        guard let verified = try? openBytes(record.verifier, using: dataKey),
              verified == verifierPlaintext else {
            throw EngramError.invalidPassword
        }
        return dataKey
    }

    /// Re-wraps an existing Data Key under a new password without re-encrypting any notes.
    public static func rewrapVaultKey(
        existingRecord: VaultKeyRecord,
        oldPassword: String,
        newPassword: String,
        newHint: String? = nil,
        iterations: UInt32 = defaultIterations
    ) throws -> (record: VaultKeyRecord, dataKey: SymmetricKey) {
        let dataKey = try unwrapDataKey(record: existingRecord, password: oldPassword)
        if let newHint, !newHint.isEmpty, newHint.localizedCaseInsensitiveContains(newPassword) {
            throw EngramError.ioError("Password hint must not contain your Note Password.")
        }
        let newSalt = randomBytes(32)
        let newKEK = try deriveKEK(password: newPassword, salt: newSalt, iterations: iterations)
        let rawDataKey = dataKey.withUnsafeBytes { Data($0) }
        let newWrapped = try sealBytes(rawDataKey, using: newKEK)
        var updated = existingRecord
        updated.salt = newSalt
        updated.kdfParams = "pbkdf2-sha512:\(iterations)"
        updated.wrappedKey = newWrapped
        updated.hint = newHint ?? existingRecord.hint
        updated.modifiedAt = Note.nowMs()
        return (updated, dataKey)
    }

    public static func sealBytes(_ plaintext: Data, using key: SymmetricKey) throws -> Data {
        let sealed = try ChaChaPoly.seal(plaintext, using: key)
        return sealed.combined
    }

    public static func sealBytes(_ plaintext: Data, using key: SymmetricKey, authenticating aad: Data) throws -> Data {
        let sealed = try ChaChaPoly.seal(plaintext, using: key, authenticating: aad)
        return sealed.combined
    }

    public static func openBytes(_ combined: Data, using key: SymmetricKey) throws -> Data {
        let box = try ChaChaPoly.SealedBox(combined: combined)
        return try ChaChaPoly.open(box, using: key)
    }

    public static func openBytes(_ combined: Data, using key: SymmetricKey, authenticating aad: Data) throws -> Data {
        let box = try ChaChaPoly.SealedBox(combined: combined)
        return try ChaChaPoly.open(box, using: key, authenticating: aad)
    }

    public static func sealNotePayload(_ payload: SealedNotePayload, using key: SymmetricKey) throws -> Data {
        let encoded = try JSONEncoder().encode(payload)
        return try sealBytes(encoded, using: key)
    }

    public static func openNotePayload(_ cipher: Data, using key: SymmetricKey) throws -> SealedNotePayload {
        let decrypted = try openBytes(cipher, using: key)
        return try JSONDecoder().decode(SealedNotePayload.self, from: decrypted)
    }

    public static func estimateStrength(_ password: String) -> PasswordStrength {
        let len = password.count
        var classes = 0
        if password.contains(where: \.isLowercase) { classes += 1 }
        if password.contains(where: \.isUppercase) { classes += 1 }
        if password.contains(where: \.isNumber) { classes += 1 }
        if password.contains(where: { !$0.isLetter && !$0.isNumber }) { classes += 1 }

        if len < 6 { return PasswordStrength(score: 0, label: "Too Short", feedback: "Use at least 8 characters.") }
        if len < 9 || classes <= 1 { return PasswordStrength(score: 1, label: "Weak", feedback: "Add more length or mix letters, digits, and symbols.") }
        if len < 12 || classes <= 2 { return PasswordStrength(score: 2, label: "Fair", feedback: "Longer passphrases are much stronger.") }
        if len < 16 { return PasswordStrength(score: 3, label: "Strong", feedback: "Good strength.") }
        return PasswordStrength(score: 4, label: "Very Strong", feedback: "Excellent passphrase.")
    }
}

// MARK: - Keychain + Touch ID Session Cache

public enum BiometricVaultCache {
    #if canImport(LocalAuthentication) && canImport(Security)
    private static let service = "com.zfleeman.engram.vault.datakey"

    public static func canUseTouchID() -> Bool {
        let ctx = LAContext()
        var err: NSError?
        return ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
    }

    public static func biometryDisplayName() -> String {
        let ctx = LAContext()
        var err: NSError?
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
        switch ctx.biometryType {
        case .faceID: return "Face ID"
        case .opticID: return "Optic ID"
        default: return "Touch ID"
        }
    }

    public static func biometrySystemImage() -> String {
        let ctx = LAContext()
        var err: NSError?
        _ = ctx.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &err)
        switch ctx.biometryType {
        case .faceID: return "faceid"
        case .opticID: return "opticid"
        default: return "touchid"
        }
    }

    public static func authenticateWithTouchID(reason: String = "Unlock your locked Engram notes") async -> Bool {
        let ctx = LAContext()
        do {
            return try await ctx.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: reason)
        } catch {
            return false
        }
    }

    public static func storeCachedKey(_ dataKey: SymmetricKey, keyID: String) throws {
        let raw = dataKey.withUnsafeBytes { Data($0) }
        var acError: Unmanaged<CFError>?
        let accessControl = SecAccessControlCreateWithFlags(
            nil,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            .biometryCurrentSet,
            &acError
        )

        let deleteQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: keyID,
            kSecUseDataProtectionKeychain as String: true
        ]
        SecItemDelete(deleteQuery as CFDictionary)

        var attrs = deleteQuery
        attrs[kSecValueData as String] = raw
        guard let accessControl else {
            throw EngramError.ioError("Biometric Keychain access control unavailable.")
        }
        attrs[kSecAttrAccessControl as String] = accessControl
        let status = SecItemAdd(attrs as CFDictionary, nil)
        // Unsigned dev builds lack keychain-access-groups entitlement (-34018); skip caching cleanly
        if status == errSecMissingEntitlement {
            return
        }
        guard status == errSecSuccess else {
            throw EngramError.ioError("Keychain save failed (OSStatus \(status))")
        }
    }

    public static func loadCachedKey(keyID: String, context: LAContext? = nil) -> SymmetricKey? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: keyID,
            kSecUseDataProtectionKeychain as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        if let context {
            query[kSecUseAuthenticationContext as String] = context
        }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, data.count == 32 else {
            return nil
        }
        return SymmetricKey(data: data)
    }

    public static func clearCachedKey(keyID: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: keyID,
            kSecUseDataProtectionKeychain as String: true
        ]
        SecItemDelete(query as CFDictionary)
    }
    #else
    public static func canUseTouchID() -> Bool { false }
    public static func biometryDisplayName() -> String { "Biometrics" }
    public static func biometrySystemImage() -> String { "lock" }
    public static func authenticateWithTouchID(reason: String = "Unlock your locked Engram notes") async -> Bool { false }
    public static func storeCachedKey(_ dataKey: SymmetricKey, keyID: String) throws {}
    public static func loadCachedKey(keyID: String) -> SymmetricKey? { nil }
    public static func clearCachedKey(keyID: String) {}
    #endif
}

// MARK: - DatabaseWriter & DatabaseReader Vault Extensions

public extension DatabaseWriter {
    /// Persists a locally created or verified rewrapped `VaultKeyRecord`.
    func saveVaultKey(_ record: VaultKeyRecord) throws {
        guard VaultCrypto.isValidSyncIdentifier(record.keyID) else {
            throw EngramError.ioError("Invalid vault key identifier.")
        }
        try executeAttachmentTransaction { conn in
            if record.isActive {
                try conn.run("UPDATE vault_keys SET is_active = 0;")
            }
            try conn.run(
                """
                INSERT INTO vault_keys(key_id, is_active, salt, kdf_params, wrapped_key, verifier, hint, created_at, modified_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(key_id) DO UPDATE SET
                    is_active = excluded.is_active,
                    salt = excluded.salt,
                    kdf_params = excluded.kdf_params,
                    wrapped_key = excluded.wrapped_key,
                    verifier = excluded.verifier,
                    hint = excluded.hint,
                    modified_at = excluded.modified_at;
                """,
                bindings: [
                    .text(record.keyID), .bool(record.isActive), .blob(record.salt),
                    .text(record.kdfParams), .blob(record.wrappedKey), .blob(record.verifier),
                    .optionalText(record.hint), .int(record.createdAt), .int(record.modifiedAt)
                ]
            )
        }
    }

    /// Safely imports a `VaultKeyRecord` from sync or backup without ever overwriting an existing local key
    /// for the same `keyID` (prevents malicious servers/peers/old backups from corrupting wrapped keys).
    func saveRemoteVaultKey(_ record: VaultKeyRecord) throws {
        guard VaultCrypto.isValidSyncIdentifier(record.keyID) else { return }
        let iters = VaultCrypto.parseIterations(from: record.kdfParams)
        guard iters >= VaultCrypto.minAllowedIterations,
              iters <= VaultCrypto.maxAllowedIterations,
              record.salt.count >= 16,
              record.wrappedKey.count >= 28,
              record.verifier.count >= 28 else {
            return
        }
        try executeAttachmentTransaction { conn in
            let exists: Int = try conn.queryOne(
                "SELECT COUNT(*) FROM vault_keys WHERE key_id = ?;",
                bindings: [.text(record.keyID)],
                map: { $0.int(0) }
            ) ?? 0
            guard exists == 0 else { return }

            let hasActive: Int = try conn.queryOne(
                "SELECT COUNT(*) FROM vault_keys WHERE is_active = 1;",
                map: { $0.int(0) }
            ) ?? 0
            let markActive = record.isActive && hasActive == 0

            try conn.run(
                """
                INSERT INTO vault_keys(key_id, is_active, salt, kdf_params, wrapped_key, verifier, hint, created_at, modified_at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
                """,
                bindings: [
                    .text(record.keyID), .bool(markActive), .blob(record.salt),
                    .text(record.kdfParams), .blob(record.wrappedKey), .blob(record.verifier),
                    .optionalText(record.hint), .int(record.createdAt), .int(record.modifiedAt)
                ]
            )
        }
    }

    /// Seals a note's body and attachments under `dataKey`, removes plaintext from FTS5, links, and OCR,
    /// and runs a `TRUNCATE` WAL checkpoint. Keeps `title` and `note_tags` readable for list navigation.
    func lockNote(
        id: String,
        keyID: String,
        dataKey: SymmetricKey,
        blobStore: BlobStore,
        nowMs: Int64 = Note.nowMs()
    ) throws {
        var unreferencedPlaintextBlobsToDelete: [String] = []

        try executeAttachmentTransaction { conn in
            try conn.execute("PRAGMA secure_delete = ON;")
            guard let row: (pk: Int64, title: String, body: String, locked: Bool, indexedRev: Int64) = try conn.queryOne(
                "SELECT pk, title, body, locked, indexed_revision FROM notes WHERE id = ? AND deleted = 0;",
                bindings: [.text(id)],
                map: { ($0.int64(0), $0.string(1), $0.string(2), $0.bool(3), $0.int64(4)) }
            ) else {
                throw EngramError.noteNotFound(id)
            }
            if row.locked { return }

            // Seal all attached files individually under new encrypted blob hashes.
            // Uses `try` (not `try?`) so an unreadable attachment aborts & rolls back safely instead of dropping it!
            let attachments = try conn.query(
                "SELECT id, blob_hash, filename, mime_type, size, width, height FROM attachments WHERE note_id = ?;",
                bindings: [.text(id)]
            ) { ($0.string(0), $0.string(1), $0.string(2), $0.string(3), $0.int64(4), $0.optionalInt(5), $0.optionalInt(6)) }

            var sealedFiles: [SealedNotePayload.SealedFile] = []
            var candidateOldHashes: [String] = []
            for (_, blobHash, filename, mime, size, w, h) in attachments {
                let plainBytes = try blobStore.read(hash: blobHash)
                let sealedBytes = try VaultCrypto.sealBytes(plainBytes, using: dataKey)
                let (sealedHash, sealedSize) = try blobStore.store(sealedBytes)
                try conn.run(
                    "INSERT OR IGNORE INTO blobs(hash, size, mime_type, encrypted, created_at) VALUES (?, ?, 'application/octet-stream', 1, ?);",
                    bindings: [.text(sealedHash), .int(sealedSize), .int(nowMs)]
                )
                sealedFiles.append(SealedNotePayload.SealedFile(
                    filename: filename, sealedBlobHash: sealedHash, mimeType: mime, size: size, width: w, height: h
                ))
                candidateOldHashes.append(blobHash)
            }

            let payload = SealedNotePayload(body: row.body, files: sealedFiles)
            let cipher = try VaultCrypto.sealNotePayload(payload, using: dataKey)

            // Scrub FTS5 entry using exact old values BEFORE clearing body
            if row.indexedRev > 0 {
                try conn.run(
                    "INSERT INTO notes_fts(notes_fts, rowid, title, body) VALUES('delete', ?, ?, ?);",
                    bindings: [.int(row.pk), .text(row.title), .text(row.body)]
                )
            }

            // Only scrub OCR/transcripts and schedule deletion for blobs NOT referenced by any other note!
            var scrubbedOCR = false
            var scrubbedTranscripts = false
            for oldHash in candidateOldHashes {
                let otherRefs: Int = try conn.queryOne(
                    "SELECT COUNT(*) FROM attachments WHERE blob_hash = ? AND note_id != ?;",
                    bindings: [.text(oldHash), .text(id)],
                    map: { $0.int(0) }
                ) ?? 0
                if otherRefs == 0 {
                    unreferencedPlaintextBlobsToDelete.append(oldHash)
                    if let bt: (Int64, String) = try conn.queryOne(
                        "SELECT pk, extracted_text FROM blob_text WHERE blob_hash = ?;",
                        bindings: [.text(oldHash)],
                        map: { ($0.int64(0), $0.string(1)) }
                    ) {
                        try conn.run(
                            "INSERT INTO blob_fts(blob_fts, rowid, extracted_text) VALUES('delete', ?, ?);",
                            bindings: [.int(bt.0), .text(bt.1)]
                        )
                        try conn.run("DELETE FROM blob_text WHERE pk = ?;", bindings: [.int(bt.0)])
                        scrubbedOCR = true
                    }
                    if let tr: (Int64, String) = try conn.queryOne(
                        "SELECT pk, transcript_text FROM blob_transcripts WHERE blob_hash = ?;",
                        bindings: [.text(oldHash)],
                        map: { ($0.int64(0), $0.string(1)) }
                    ) {
                        try conn.run(
                            "INSERT INTO transcript_fts(transcript_fts, rowid, transcript_text) VALUES('delete', ?, ?);",
                            bindings: [.int(tr.0), .text(tr.1)]
                        )
                        try conn.run("DELETE FROM blob_transcripts WHERE pk = ?;", bindings: [.int(tr.0)])
                        scrubbedTranscripts = true
                    }
                }
            }

            // Encrypt any existing plaintext local revisions for this note so zero history leaks
            let plainRevisions = try conn.query(
                "SELECT id, body FROM note_revisions WHERE note_id = ? AND locked = 0;",
                bindings: [.text(id)]
            ) { ($0.string(0), $0.string(1)) }
            for (revID, revBody) in plainRevisions {
                let sealedRev = try VaultCrypto.sealBytes(Data(revBody.utf8), using: dataKey)
                try conn.run(
                    "UPDATE note_revisions SET body = '', locked = 1, cipher = ?, key_id = ? WHERE id = ?;",
                    bindings: [.blob(sealedRev), .text(keyID), .text(revID)]
                )
            }

            try conn.run("DELETE FROM attachments WHERE note_id = ?;", bindings: [.text(id)])
            try conn.run("DELETE FROM note_links WHERE source_id = ?;", bindings: [.text(id)])
            try conn.run("DELETE FROM note_aliases WHERE note_id = ?;", bindings: [.text(id)])
            try conn.run("DELETE FROM note_properties WHERE note_id = ?;", bindings: [.text(id)])
            // Scrub pre-lock plaintext snapshots from sync_base and vault_files
            try conn.run(
                "UPDATE sync_base SET base_body = NULL, base_meta = NULL WHERE entity_kind = 'note' AND entity_id = ?;",
                bindings: [.text(id)]
            )
            try conn.run(
                "UPDATE vault_files SET base_body = NULL WHERE note_id = ?;",
                bindings: [.text(id)]
            )

            try conn.run(
                """
                UPDATE notes SET
                    body = '', snippet = '', locked = 1, cipher = ?, key_id = ?,
                    word_count = 0, char_count = 0, paragraph_count = 0,
                    has_code = 0, has_wikilinks = 0, image_count = 0, file_count = 0,
                    todo_open = 0, todo_done = 0, modified_at = ?, revision = revision + 1, indexed_revision = 0
                WHERE id = ?;
                """,
                bindings: [.blob(cipher), .text(keyID), .int(nowMs), .text(id)]
            )
            if SQLiteConnection.sqliteVersionNumber < 3_042_000 {
                try conn.run("INSERT INTO notes_fts(notes_fts) VALUES('rebuild');")
            } else {
                try conn.run("INSERT INTO notes_fts(notes_fts) VALUES('optimize');")
            }
            if scrubbedOCR {
                try conn.run("INSERT INTO blob_fts(blob_fts) VALUES('optimize');")
            }
            if scrubbedTranscripts {
                try conn.run("INSERT INTO transcript_fts(transcript_fts) VALUES('optimize');")
            }
        }

        // Delete ONLY unreferenced plaintext blobs BEFORE WAL truncate (so a checkpoint throw never leaves plaintext files behind)
        for hash in unreferencedPlaintextBlobsToDelete {
            try? blobStore.delete(hash: hash)
        }
        try checkpointTruncate()
    }

    /// Atomically removes encryption lock from a note in ONE transaction so a crash can never lose both cipher and plaintext.
    func removeLockFromNote(
        id: String,
        keyring: [String: SymmetricKey],
        blobStore: BlobStore,
        nowMs: Int64 = Note.nowMs()
    ) throws -> Note {
        var restoredNote: Note?
        try executeAttachmentTransaction { conn in
            guard let row: (pk: Int64, createdAt: Int64, pinned: Bool, archived: Bool, trashed: Bool, readOnly: Bool, conflictOf: String?, cipher: Data?, keyID: String?, locked: Bool, revision: Int64) = try conn.queryOne(
                "SELECT pk, created_at, pinned, archived, trashed, read_only, conflict_of, cipher, key_id, locked, revision FROM notes WHERE id = ? AND deleted = 0;",
                bindings: [.text(id)],
                map: { ($0.int64(0), $0.int64(1), $0.bool(2), $0.bool(3), $0.bool(4), $0.bool(5), $0.optionalString(6), $0.data(7), $0.optionalString(8), $0.bool(9), $0.int64(10)) }
            ) else {
                throw EngramError.noteNotFound(id)
            }
            guard row.locked, let cipher = row.cipher else {
                throw EngramError.ioError("Note \(id) is not locked.")
            }
            guard let key = row.keyID.flatMap({ keyring[$0] }) ?? keyring.values.first else {
                throw EngramError.vaultLocked
            }
            let payload = try VaultCrypto.openNotePayload(cipher, using: key)
            let parsed = MarkdownParser().parse(payload.body)

            // Restore decrypted blobs using `try` (rolls back transaction if any blob is missing/corrupt!)
            var imageCount = 0
            var fileCount = 0
            for sf in payload.files {
                let sealedBytes = try blobStore.read(hash: sf.sealedBlobHash)
                let plainBytes = try VaultCrypto.openBytes(sealedBytes, using: key)
                let (plainHash, plainSize) = try blobStore.store(plainBytes)
                try conn.run(
                    "INSERT OR IGNORE INTO blobs(hash, size, mime_type, encrypted, created_at) VALUES (?, ?, ?, 0, ?);",
                    bindings: [.text(plainHash), .int(plainSize), .text(sf.mimeType), .int(nowMs)]
                )
                let kind = AttachmentKind.from(filename: sf.filename, mimeType: sf.mimeType)
                if kind == .image || kind == .gif { imageCount += 1 } else { fileCount += 1 }
                try conn.run(
                    """
                    INSERT INTO attachments(id, note_id, blob_hash, filename, mime_type, kind, size, width, height, created_at)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
                    """,
                    bindings: [
                        .text(UUID().uuidString.lowercased()), .text(id), .text(plainHash), .text(sf.filename),
                        .text(sf.mimeType), .text(kind.rawValue), .int(plainSize),
                        .optionalInt(sf.width), .optionalInt(sf.height), .int(nowMs)
                    ]
                )
            }

            let nextRev = row.revision + 1
            // Atomically restore body + metadata + FTS5 + clear cipher in the SAME transaction!
            try conn.run(
                """
                UPDATE notes SET
                    title = ?, body = ?, snippet = ?, modified_at = ?,
                    locked = 0, cipher = NULL, key_id = NULL,
                    word_count = ?, char_count = ?, paragraph_count = ?,
                    has_code = ?, has_wikilinks = ?, image_count = ?, file_count = ?,
                    todo_open = ?, todo_done = ?, revision = ?, indexed_revision = ?
                WHERE id = ?;
                """,
                bindings: [
                    .text(parsed.title), .text(payload.body), .text(parsed.snippet), .int(nowMs),
                    .int(parsed.wordCount), .int(parsed.charCount), .int(parsed.paragraphCount),
                    .bool(parsed.hasCode), .bool(parsed.hasWikilinks),
                    .int(max(parsed.imageCount, imageCount)), .int(max(parsed.fileCount, fileCount)),
                    .int(parsed.todoOpen), .int(parsed.todoDone),
                    .int(nextRev), .int(nextRev), .text(id)
                ]
            )
            try conn.run(
                "INSERT INTO notes_fts(rowid, title, body) VALUES (?, ?, ?);",
                bindings: [.int(row.pk), .text(parsed.title), .text(payload.body)]
            )
            try conn.run("DELETE FROM note_tags WHERE note_id = ?;", bindings: [.text(id)])
            for tag in parsed.tags {
                try conn.run("INSERT OR IGNORE INTO note_tags(note_id, tag_path, display_path) VALUES (?, ?, ?);", bindings: [.text(id), .text(tag), .text(tag)])
            }
            try conn.run("DELETE FROM note_links WHERE source_id = ?;", bindings: [.text(id)])
            for link in parsed.wikiLinks {
                if let target = link.targetNote, !target.isEmpty {
                    try conn.run("INSERT INTO note_links(source_id, target_title, target_heading, alias) VALUES (?, ?, ?, ?);", bindings: [.text(id), .text(target), .optionalText(link.targetHeading), .optionalText(link.alias)])
                }
            }
            for embed in parsed.embeds {
                if let target = embed.targetNote, !target.isEmpty {
                    try conn.run("INSERT INTO note_links(source_id, target_title, target_heading, alias) VALUES (?, ?, ?, ?);", bindings: [.text(id), .text(target), .optionalText(embed.targetHeading), .optionalText(embed.alias)])
                }
            }
            try conn.run("DELETE FROM note_aliases WHERE note_id = ?;", bindings: [.text(id)])
            for alias in parsed.aliases where !alias.isEmpty {
                try conn.run("INSERT OR IGNORE INTO note_aliases(note_id, alias) VALUES (?, ?);", bindings: [.text(id), .text(alias)])
            }
            try conn.run("DELETE FROM note_properties WHERE note_id = ?;", bindings: [.text(id)])
            for prop in parsed.properties where !prop.key.isEmpty {
                try conn.run(
                    "INSERT OR REPLACE INTO note_properties(note_id, key, value_type, value_text) VALUES (?, ?, ?, ?);",
                    bindings: [.text(id), .text(prop.key), .text(prop.valueType.rawValue), .text(prop.valueText)]
                )
            }

            // Decrypt any locked revision snapshots back to plaintext
            let lockedRevisions = try conn.query(
                "SELECT id, cipher, key_id FROM note_revisions WHERE note_id = ? AND locked = 1;",
                bindings: [.text(id)]
            ) { ($0.string(0), $0.data(1), $0.optionalString(2)) }
            for (revID, revCipher, revKeyID) in lockedRevisions {
                guard let revCipher else { continue }
                let plainRev = try DatabaseWriter.decryptRevisionBytes(cipher: revCipher, keyID: revKeyID, keyring: keyring)
                try conn.run(
                    "UPDATE note_revisions SET body = ?, locked = 0, cipher = NULL, key_id = NULL WHERE id = ?;",
                    bindings: [.text(plainRev), .text(revID)]
                )
            }

            restoredNote = Note(
                id: id,
                title: parsed.title,
                body: payload.body,
                snippet: parsed.snippet,
                createdAt: row.createdAt,
                modifiedAt: nowMs,
                pinned: row.pinned,
                archived: row.archived,
                trashed: row.trashed,
                readOnly: row.readOnly,
                locked: false,
                conflictOf: row.conflictOf,
                wordCount: parsed.wordCount,
                charCount: parsed.charCount,
                paragraphCount: parsed.paragraphCount,
                hasCode: parsed.hasCode,
                hasWikilinks: parsed.hasWikilinks,
                imageCount: max(parsed.imageCount, imageCount),
                fileCount: max(parsed.fileCount, fileCount),
                todoOpen: parsed.todoOpen,
                todoDone: parsed.todoDone,
                tags: parsed.tags
            )
        }

        guard let restoredNote else { throw EngramError.noteNotFound(id) }
        return restoredNote
    }

    /// Re-seals an edited unlocked encrypted note atomically without ever writing plaintext
    /// into `notes.body`, `notes.snippet`, `notes_fts`, or `note_links`. Preserves sealed attachment records.
    func updateLockedNoteBody(
        id: String,
        newBody: String,
        keyring: [String: SymmetricKey],
        nowMs: Int64 = Note.nowMs()
    ) throws -> Note {
        var updatedNote: Note?
        try executeAttachmentTransaction { conn in
            try conn.execute("PRAGMA secure_delete = ON;")
            guard let row: (createdAt: Int64, pinned: Bool, archived: Bool, trashed: Bool, readOnly: Bool, conflictOf: String?, cipher: Data?, keyID: String?, locked: Bool, revision: Int64) = try conn.queryOne(
                "SELECT created_at, pinned, archived, trashed, read_only, conflict_of, cipher, key_id, locked, revision FROM notes WHERE id = ? AND deleted = 0;",
                bindings: [.text(id)],
                map: { ($0.int64(0), $0.bool(1), $0.bool(2), $0.bool(3), $0.bool(4), $0.optionalString(5), $0.data(6), $0.optionalString(7), $0.bool(8), $0.int64(9)) }
            ) else {
                throw EngramError.noteNotFound(id)
            }
            guard row.locked, let existingCipher = row.cipher else {
                throw EngramError.ioError("Note \(id) is not locked.")
            }

            // Find the decryption key matching `key_id` (falling back across keyring if key_id absent)
            var matchedKeyID = row.keyID
            var matchedKey: SymmetricKey? = row.keyID.flatMap { keyring[$0] }
            if matchedKey == nil {
                for (kid, candidate) in keyring {
                    if (try? VaultCrypto.openNotePayload(existingCipher, using: candidate)) != nil {
                        matchedKey = candidate
                        matchedKeyID = kid
                        break
                    }
                }
            }
            guard let key = matchedKey, let finalKeyID = matchedKeyID else {
                throw EngramError.vaultLocked
            }

            let existingPayload = try VaultCrypto.openNotePayload(existingCipher, using: key)
            let newPayload = SealedNotePayload(body: newBody, files: existingPayload.files)
            let newCipher = try VaultCrypto.sealNotePayload(newPayload, using: key)

            // Parse in memory ONLY for list-visible title & tags (never store plaintext body/snippet/FTS)
            let parsed = MarkdownParser().parse(newBody)
            let nextRev = row.revision + 1

            try conn.run(
                """
                UPDATE notes SET
                    title = ?, body = '', snippet = '', cipher = ?, key_id = ?,
                    modified_at = ?, revision = ?, indexed_revision = 0
                WHERE id = ?;
                """,
                bindings: [.text(parsed.title), .blob(newCipher), .text(finalKeyID), .int(nowMs), .int(nextRev), .text(id)]
            )

            try conn.run("DELETE FROM note_tags WHERE note_id = ?;", bindings: [.text(id)])
            for tag in parsed.tags {
                try conn.run(
                    "INSERT OR IGNORE INTO tags(path, display_path, modified_at) VALUES (?, ?, ?);",
                    bindings: [.text(tag), .text(tag), .int(nowMs)]
                )
                try conn.run(
                    "INSERT OR IGNORE INTO note_tags(note_id, tag_path, display_path) VALUES (?, ?, ?);",
                    bindings: [.text(id), .text(tag), .text(tag)]
                )
            }

            updatedNote = Note(
                id: id,
                title: parsed.title,
                body: "",
                snippet: "",
                createdAt: row.createdAt,
                modifiedAt: nowMs,
                pinned: row.pinned,
                archived: row.archived,
                trashed: row.trashed,
                readOnly: row.readOnly,
                locked: true,
                cipher: newCipher,
                conflictOf: row.conflictOf,
                tags: parsed.tags
            )
        }

        guard let updatedNote else { throw EngramError.noteNotFound(id) }
        return updatedNote
    }

    /// Encrypts and attaches a file directly to a locked note without ever writing plaintext bytes to disk
    /// or populating the plaintext `attachments` table.
    @discardableResult
    func attachSealedFileToLockedNote(
        noteID: String,
        data: Data,
        filename: String,
        mimeType: String,
        width: Int? = nil,
        height: Int? = nil,
        keyring: [String: SymmetricKey],
        blobStore: BlobStore,
        nowMs: Int64 = Note.nowMs()
    ) throws -> SealedNotePayload.SealedFile {
        var addedFile: SealedNotePayload.SealedFile?
        try executeAttachmentTransaction { conn in
            try conn.execute("PRAGMA secure_delete = ON;")
            guard let row: (cipher: Data?, keyID: String?, locked: Bool, revision: Int64) = try conn.queryOne(
                "SELECT cipher, key_id, locked, revision FROM notes WHERE id = ? AND deleted = 0;",
                bindings: [.text(noteID)],
                map: { ($0.data(0), $0.optionalString(1), $0.bool(2), $0.int64(3)) }
            ) else {
                throw EngramError.noteNotFound(noteID)
            }
            guard row.locked, let existingCipher = row.cipher else {
                throw EngramError.ioError("Note \(noteID) is not locked.")
            }

            var matchedKeyID = row.keyID
            var matchedKey: SymmetricKey? = row.keyID.flatMap { keyring[$0] }
            if matchedKey == nil {
                for (kid, candidate) in keyring {
                    if (try? VaultCrypto.openNotePayload(existingCipher, using: candidate)) != nil {
                        matchedKey = candidate
                        matchedKeyID = kid
                        break
                    }
                }
            }
            guard let key = matchedKey, let finalKeyID = matchedKeyID else {
                throw EngramError.vaultLocked
            }

            var payload = try VaultCrypto.openNotePayload(existingCipher, using: key)
            let existingNames = Set(payload.files.map(\.filename))
            let safeName = BlobStore.sanitizeFilename(filename, existingNames: existingNames)

            let sealedBytes = try VaultCrypto.sealBytes(data, using: key)
            let (sealedHash, sealedSize) = try blobStore.store(sealedBytes)
            try conn.run(
                "INSERT OR IGNORE INTO blobs(hash, size, mime_type, encrypted, created_at) VALUES (?, ?, 'application/octet-stream', 1, ?);",
                bindings: [.text(sealedHash), .int(sealedSize), .int(nowMs)]
            )

            let sealedFile = SealedNotePayload.SealedFile(
                filename: safeName,
                sealedBlobHash: sealedHash,
                mimeType: mimeType,
                size: Int64(data.count),
                width: width,
                height: height
            )
            payload.files.append(sealedFile)
            let newCipher = try VaultCrypto.sealNotePayload(payload, using: key)

            try conn.run(
                "UPDATE notes SET cipher = ?, key_id = ?, modified_at = ?, revision = ? WHERE id = ?;",
                bindings: [.blob(newCipher), .text(finalKeyID), .int(nowMs), .int(row.revision + 1), .text(noteID)]
            )
            addedFile = sealedFile
        }
        guard let addedFile else { throw EngramError.noteNotFound(noteID) }
        return addedFile
    }

    /// Decrypts a locked note's sealed attachments purely in memory without writing plaintext to disk.
    func openLockedNoteAttachments(
        noteID: String,
        keyring: [String: SymmetricKey],
        blobStore: BlobStore
    ) throws -> [(filename: String, mimeType: String, data: Data)] {
        var rowInfo: (cipher: Data?, keyID: String?, locked: Bool)?
        try executeAttachmentTransaction { conn in
            rowInfo = try conn.queryOne(
                "SELECT cipher, key_id, locked FROM notes WHERE id = ? AND deleted = 0;",
                bindings: [.text(noteID)],
                map: { ($0.data(0), $0.optionalString(1), $0.bool(2)) }
            )
        }
        return try Self.decryptLockedAttachments(rowInfo: rowInfo, noteID: noteID, keyring: keyring, blobStore: blobStore)
    }

    internal static func decryptLockedAttachments(
        rowInfo: (cipher: Data?, keyID: String?, locked: Bool)?,
        noteID: String,
        keyring: [String: SymmetricKey],
        blobStore: BlobStore
    ) throws -> [(filename: String, mimeType: String, data: Data)] {
        guard let row = rowInfo else {
            throw EngramError.noteNotFound(noteID)
        }
        guard row.locked, let cipher = row.cipher else {
            return []
        }

        var matchedKey: SymmetricKey? = row.keyID.flatMap { keyring[$0] }
        if matchedKey == nil {
            for candidate in keyring.values {
                if (try? VaultCrypto.openNotePayload(cipher, using: candidate)) != nil {
                    matchedKey = candidate
                    break
                }
            }
        }
        guard let key = matchedKey else {
            throw EngramError.vaultLocked
        }

        let payload = try VaultCrypto.openNotePayload(cipher, using: key)
        var results: [(filename: String, mimeType: String, data: Data)] = []
        results.reserveCapacity(payload.files.count)
        for sf in payload.files {
            let sealedBytes = try blobStore.read(hash: sf.sealedBlobHash)
            let plainBytes = try VaultCrypto.openBytes(sealedBytes, using: key)
            results.append((filename: sf.filename, mimeType: sf.mimeType, data: plainBytes))
        }
        return results
    }

    /// Resets the Note Password vault ONLY when zero locked notes exist (including Trash).
    func resetVault() throws {
        try executeAttachmentTransaction { conn in
            let lockedCount: Int = try conn.queryOne(
                "SELECT COUNT(*) FROM notes WHERE locked = 1 AND deleted = 0;",
                map: { $0.int(0) }
            ) ?? 0
            if lockedCount > 0 {
                throw EngramError.cannotResetVaultWithLockedNotes(lockedCount)
            }
            try conn.run("DELETE FROM vault_keys;")
        }
    }
}

public extension DatabaseReader {
    func listVaultKeys() async throws -> [VaultKeyRecord] {
        try await executeRead { conn in
            try conn.query(
                "SELECT key_id, is_active, salt, kdf_params, wrapped_key, verifier, hint, created_at, modified_at FROM vault_keys ORDER BY is_active DESC, modified_at DESC;"
            ) { row in
                VaultKeyRecord(
                    keyID: row.string(0),
                    isActive: row.bool(1),
                    salt: row.data(2) ?? Data(),
                    kdfParams: row.string(3),
                    wrappedKey: row.data(4) ?? Data(),
                    verifier: row.data(5) ?? Data(),
                    hint: row.optionalString(6),
                    createdAt: row.int64(7),
                    modifiedAt: row.int64(8)
                )
            }
        }
    }

    /// Decrypts a locked note's sealed attachments purely in memory without writing plaintext to disk.
    func openLockedNoteAttachments(
        noteID: String,
        keyring: [String: SymmetricKey],
        blobStore: BlobStore
    ) async throws -> [(filename: String, mimeType: String, data: Data)] {
        let rowInfo: (cipher: Data?, keyID: String?, locked: Bool)? = try await executeRead { conn in
            try conn.queryOne(
                "SELECT cipher, key_id, locked FROM notes WHERE id = ? AND deleted = 0;",
                bindings: [.text(noteID)],
                map: { ($0.data(0), $0.optionalString(1), $0.bool(2)) }
            )
        }
        return try DatabaseWriter.decryptLockedAttachments(rowInfo: rowInfo, noteID: noteID, keyring: keyring, blobStore: blobStore)
    }
}
