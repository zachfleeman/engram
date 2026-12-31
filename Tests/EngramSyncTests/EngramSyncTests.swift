import Testing
@testable import EngramCore
@testable import EngramSync

@Test func syncVersionMatchesCore() {
    #expect(EngramSyncVersion.current == EngramCoreVersion.current)
}
