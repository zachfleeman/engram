#if !canImport(CryptoKit)
import Foundation
import COpenSSL

public enum SymmetricKeySize: Sendable {
    case bits256
}

public struct SymmetricKey: Sendable, Equatable {
    private let storage: Data

    public init(size: SymmetricKeySize) {
        switch size {
        case .bits256:
            self.storage = LinuxCryptoHelpers.randomBytes(32)
        }
    }

    public init(data: Data) {
        self.storage = data
    }

    public func withUnsafeBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) rethrows -> R {
        try storage.withUnsafeBytes(body)
    }
}

public enum SHA256 {
    public static func hash(data: Data) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: 32)
        var outLen: UInt32 = 0
        data.withUnsafeBytes { ptr in
            let base = ptr.baseAddress
            _ = EVP_Digest(base, data.count, &out, &outLen, EVP_sha256(), nil)
        }
        return out
    }
}

public enum ChaChaPoly {
    public struct SealedBox: Sendable, Equatable {
        public let combined: Data

        public init(combined: Data) throws {
            guard combined.count >= 28 else {
                throw EngramError.invalidPassword
            }
            self.combined = combined
        }
    }

    public static func seal(_ plaintext: Data, using key: SymmetricKey) throws -> SealedBox {
        try seal(plaintext, using: key, authenticating: Data())
    }

    public static func seal(_ plaintext: Data, using key: SymmetricKey, authenticating aad: Data) throws -> SealedBox {
        let keyData = key.withUnsafeBytes { Data($0) }
        guard keyData.count == 32 else { throw EngramError.invalidPassword }
        let nonce = LinuxCryptoHelpers.randomBytes(12)

        guard let ctx = EVP_CIPHER_CTX_new() else {
            throw EngramError.ioError("Failed to allocate OpenSSL cipher context.")
        }
        defer { EVP_CIPHER_CTX_free(ctx) }

        let initOK = keyData.withUnsafeBytes { kPtr in
            nonce.withUnsafeBytes { nPtr in
                EVP_EncryptInit_ex(
                    ctx,
                    EVP_chacha20_poly1305(),
                    nil,
                    kPtr.bindMemory(to: UInt8.self).baseAddress,
                    nPtr.bindMemory(to: UInt8.self).baseAddress
                )
            }
        }
        guard initOK == 1 else { throw EngramError.ioError("ChaCha20-Poly1305 encrypt init failed.") }

        if !aad.isEmpty {
            var aadLen: Int32 = 0
            let aadOK = aad.withUnsafeBytes { aadPtr in
                EVP_EncryptUpdate(ctx, nil, &aadLen, aadPtr.bindMemory(to: UInt8.self).baseAddress, Int32(aad.count))
            }
            guard aadOK == 1 else { throw EngramError.ioError("ChaCha20-Poly1305 AAD failed.") }
        }

        var ciphertext = Data(count: plaintext.count + 16)
        var len1: Int32 = 0
        if !plaintext.isEmpty {
            let updOK = ciphertext.withUnsafeMutableBytes { outPtr in
                plaintext.withUnsafeBytes { inPtr in
                    EVP_EncryptUpdate(
                        ctx,
                        outPtr.bindMemory(to: UInt8.self).baseAddress,
                        &len1,
                        inPtr.bindMemory(to: UInt8.self).baseAddress,
                        Int32(plaintext.count)
                    )
                }
            }
            guard updOK == 1 else { throw EngramError.ioError("ChaCha20-Poly1305 encrypt update failed.") }
        }

        var len2: Int32 = 0
        let finOK = ciphertext.withUnsafeMutableBytes { outPtr in
            let base = outPtr.bindMemory(to: UInt8.self).baseAddress!.advanced(by: Int(len1))
            return EVP_EncryptFinal_ex(ctx, base, &len2)
        }
        guard finOK == 1 else { throw EngramError.ioError("ChaCha20-Poly1305 encrypt final failed.") }
        ciphertext.count = Int(len1 + len2)

        var tag = Data(count: 16)
        let tagOK = tag.withUnsafeMutableBytes { tagPtr in
            EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_GET_TAG, 16, tagPtr.baseAddress)
        }
        guard tagOK == 1 else { throw EngramError.ioError("ChaCha20-Poly1305 tag extraction failed.") }

        var combined = Data(capacity: 12 + ciphertext.count + 16)
        combined.append(nonce)
        combined.append(ciphertext)
        combined.append(tag)
        return try SealedBox(combined: combined)
    }

    public static func open(_ box: SealedBox, using key: SymmetricKey) throws -> Data {
        try open(box, using: key, authenticating: Data())
    }

    public static func open(_ box: SealedBox, using key: SymmetricKey, authenticating aad: Data) throws -> Data {
        let keyData = key.withUnsafeBytes { Data($0) }
        guard keyData.count == 32 else { throw EngramError.invalidPassword }
        let combined = box.combined
        guard combined.count >= 28 else { throw EngramError.invalidPassword }

        let nonce = Data(combined.prefix(12))
        let tagStart = combined.count - 16
        let ciphertext = Data(combined[12..<tagStart])
        var tag = Data(combined[tagStart...])

        guard let ctx = EVP_CIPHER_CTX_new() else {
            throw EngramError.ioError("Failed to allocate OpenSSL cipher context.")
        }
        defer { EVP_CIPHER_CTX_free(ctx) }

        let initOK = keyData.withUnsafeBytes { kPtr in
            nonce.withUnsafeBytes { nPtr in
                EVP_DecryptInit_ex(
                    ctx,
                    EVP_chacha20_poly1305(),
                    nil,
                    kPtr.bindMemory(to: UInt8.self).baseAddress,
                    nPtr.bindMemory(to: UInt8.self).baseAddress
                )
            }
        }
        guard initOK == 1 else { throw EngramError.invalidPassword }

        if !aad.isEmpty {
            var aadLen: Int32 = 0
            let aadOK = aad.withUnsafeBytes { aadPtr in
                EVP_DecryptUpdate(ctx, nil, &aadLen, aadPtr.bindMemory(to: UInt8.self).baseAddress, Int32(aad.count))
            }
            guard aadOK == 1 else { throw EngramError.invalidPassword }
        }

        var plaintext = Data(count: ciphertext.count + 16)
        var len1: Int32 = 0
        if !ciphertext.isEmpty {
            let updOK = plaintext.withUnsafeMutableBytes { outPtr in
                ciphertext.withUnsafeBytes { inPtr in
                    EVP_DecryptUpdate(
                        ctx,
                        outPtr.bindMemory(to: UInt8.self).baseAddress,
                        &len1,
                        inPtr.bindMemory(to: UInt8.self).baseAddress,
                        Int32(ciphertext.count)
                    )
                }
            }
            guard updOK == 1 else { throw EngramError.invalidPassword }
        }

        let setTagOK = tag.withUnsafeMutableBytes { tagPtr in
            EVP_CIPHER_CTX_ctrl(ctx, EVP_CTRL_AEAD_SET_TAG, 16, tagPtr.baseAddress)
        }
        guard setTagOK == 1 else { throw EngramError.invalidPassword }

        var len2: Int32 = 0
        let finOK = plaintext.withUnsafeMutableBytes { outPtr in
            let base = outPtr.bindMemory(to: UInt8.self).baseAddress!.advanced(by: Int(len1))
            return EVP_DecryptFinal_ex(ctx, base, &len2)
        }
        guard finOK == 1 else { throw EngramError.invalidPassword }
        plaintext.count = Int(len1 + len2)
        return plaintext
    }
}

public enum LinuxCryptoHelpers {
    public static func randomBytes(_ count: Int) -> Data {
        var buf = [UInt8](repeating: 0, count: count)
        if count > 0 {
            let rc = RAND_bytes(&buf, Int32(count))
            precondition(rc == 1, "OpenSSL RAND_bytes CSPRNG failure")
        }
        return Data(buf)
    }

    public static func hmacSHA256(key: Data, data: Data) -> Data {
        var out = [UInt8](repeating: 0, count: 32)
        var outLen: UInt32 = 0
        let emptyByte: UInt8 = 0
        withUnsafePointer(to: emptyByte) { emptyPtr in
            key.withUnsafeBytes { kPtr in
                data.withUnsafeBytes { dPtr in
                    let kBase = kPtr.baseAddress ?? UnsafeRawPointer(emptyPtr)
                    let dBase = dPtr.bindMemory(to: UInt8.self).baseAddress ?? emptyPtr
                    let res = HMAC(
                        EVP_sha256(),
                        kBase,
                        Int32(key.count),
                        dBase,
                        data.count,
                        &out,
                        &outLen
                    )
                    precondition(res != nil, "OpenSSL HMAC-SHA256 failure")
                }
            }
        }
        return Data(out.prefix(Int(outLen)))
    }

    public static func pbkdf2HMACSHA512(
        password: String,
        salt: Data,
        iterations: UInt32,
        keyLength: Int = 32
    ) throws -> Data {
        guard iterations >= 1_000, iterations <= 5_000_000 else {
            throw EngramError.invalidPassword
        }
        let passData = Data(password.utf8)
        var derived = Data(count: keyLength)
        let rc = derived.withUnsafeMutableBytes { outPtr in
            salt.withUnsafeBytes { saltPtr in
                passData.withUnsafeBytes { passPtr in
                    PKCS5_PBKDF2_HMAC(
                        passPtr.bindMemory(to: CChar.self).baseAddress,
                        Int32(passData.count),
                        saltPtr.bindMemory(to: UInt8.self).baseAddress,
                        Int32(salt.count),
                        Int32(iterations),
                        EVP_sha512(),
                        Int32(keyLength),
                        outPtr.bindMemory(to: UInt8.self).baseAddress
                    )
                }
            }
        }
        guard rc == 1 else { throw EngramError.invalidPassword }
        return derived
    }
}
#endif
