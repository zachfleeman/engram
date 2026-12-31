import Foundation
import EngramCore

/// Cross-process Linux Secret Service (`org.freedesktop.secrets` — GNOME Keyring, KWallet, KeePassXC)
/// credential store backed by `secret-tool` over stdin (never passing secrets on argv).
/// Falls back gracefully when no Secret Service daemon or `secret-tool` binary is available.
public enum LinuxSecretStore {
    public static let serviceName = EngramCoreVersion.bundleIdentifier

    public static let cloudKitWebAuthAccount = "cloudkit-web-auth-token"
    public static let webDAVPasswordAccount = "webdav-password"
    public static let webDAVPassphraseAccount = "webdav-e2ee-passphrase"

    #if os(Linux)
    private static func secretToolPath() -> String? {
        for candidate in ["/usr/bin/secret-tool", "/usr/local/bin/secret-tool", "/bin/secret-tool"] {
            if FileManager.default.isExecutableFile(atPath: candidate) {
                return candidate
            }
        }
        return nil
    }

    /// Stores a secret in the system keyring. Returns `true` if persisted in the keyring.
    @discardableResult
    public static func store(account: String, label: String, secret: String) -> Bool {
        guard !secret.isEmpty else {
            clear(account: account)
            return true
        }
        guard let tool = secretToolPath() else { return false }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: tool)
        proc.arguments = [
            "store",
            "--label=\(label)",
            "service", serviceName,
            "account", account
        ]

        let stdinPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = Pipe()
        proc.standardError = stderrPipe

        do {
            try proc.run()
            stdinPipe.fileHandleForWriting.write(Data(secret.utf8))
            try? stdinPipe.fileHandleForWriting.close()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }

    /// Retrieves a secret from the system keyring, or `nil` if absent/unavailable.
    public static func lookup(account: String) -> String? {
        guard let tool = secretToolPath() else { return nil }

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: tool)
        proc.arguments = [
            "lookup",
            "service", serviceName,
            "account", account
        ]

        let stdoutPipe = Pipe()
        proc.standardOutput = stdoutPipe
        proc.standardError = Pipe()

        do {
            try proc.run()
            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            guard proc.terminationStatus == 0 else { return nil }
            let raw = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
            return raw.isEmpty ? nil : raw
        } catch {
            return nil
        }
    }

    /// Removes a secret from the system keyring.
    public static func clear(account: String) {
        guard let tool = secretToolPath() else { return }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: tool)
        proc.arguments = [
            "clear",
            "service", serviceName,
            "account", account
        ]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        try? proc.run()
        proc.waitUntilExit()
    }

    /// Checks whether the `engram-sync.timer` systemd user unit is installed and enabled.
    public static func isBackgroundSyncTimerEnabled() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/systemctl") else { return false }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/systemctl")
        proc.arguments = ["--user", "is-enabled", "engram-sync.timer"]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = Pipe()
        do {
            try proc.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            let out = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            return proc.terminationStatus == 0 && out == "enabled"
        } catch {
            return false
        }
    }

    /// Checks whether systemd user units are available on this Linux host.
    public static func isSystemdUserAvailable() -> Bool {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/systemctl") else { return false }
        let unitPath = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/systemd/user/engram-sync.timer").path
        return FileManager.default.fileExists(atPath: unitPath)
    }

    /// Enables or disables the `engram-sync.timer` systemd user unit.
    @discardableResult
    public static func setBackgroundSyncTimer(enabled: Bool) -> Bool {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/systemctl") else { return false }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/systemctl")
        proc.arguments = ["--user", enabled ? "enable" : "disable", "--now", "engram-sync.timer"]
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus == 0
        } catch {
            return false
        }
    }
    #else
    @discardableResult
    public static func store(account: String, label: String, secret: String) -> Bool { false }
    public static func lookup(account: String) -> String? { nil }
    public static func clear(account: String) {}
    public static func isBackgroundSyncTimerEnabled() -> Bool { false }
    public static func isSystemdUserAvailable() -> Bool { false }
    @discardableResult
    public static func setBackgroundSyncTimer(enabled: Bool) -> Bool { false }
    #endif
}
