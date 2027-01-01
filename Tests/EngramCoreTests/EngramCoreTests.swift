import Testing
@testable import EngramCore

@Test func coreVersionIsDefined() {
    #expect(EngramCoreVersion.current == "0.1.5")
    #expect(EngramCoreVersion.cloudKitContainerIdentifier == "iCloud.com.zfleeman.engram")
}
