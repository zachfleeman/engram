import Testing
@testable import EngramSync

@Test func syncVersionMatchesCore() {
    #expect(EngramSyncVersion.current == "0.1.0")
}
