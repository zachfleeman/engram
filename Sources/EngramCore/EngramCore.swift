import Foundation

public enum EngramCoreVersion {
    public static let current = "0.1.3"
    public static let bundleIdentifier = "com.zfleeman.engram"
    public static let cloudKitContainerIdentifier = "iCloud.com.zfleeman.engram"
    #if os(iOS)
    public static let appGroupIdentifier = "group.com.zfleeman.engram"
    #else
    public static let appGroupIdentifier = "52D8QSC59S.com.zfleeman.engram"
    #endif
    /// Public CloudKit Web Services API token for `iCloud.com.zfleeman.engram` (grants no data access;
    /// identifies the container so Linux/Android users can sign in with their own Apple ID in one click).
    public static let defaultCloudKitWebAPIToken = "aadf498290ff016cbcda0e79f90a5c2a2975822b805d4c29c5b9a63fd5095f59"
}
