import SweepPkgCore
import XCTest

final class SweepPkgCoreTests: XCTestCase {
    func testInitialVersion() {
        XCTAssertEqual(SweepPkgVersion.current, "0.1.1")
    }
}
