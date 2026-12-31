import Testing
@testable import EngramCore

@Test func coreVersionIsDefined() {
    #expect(EngramCoreVersion.current == "0.1.3")
    #expect(EngramCoreVersion.cloudKitContainerIdentifier == "iCloud.com.zfleeman.engram")
}
