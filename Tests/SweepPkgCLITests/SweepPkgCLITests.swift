import SweepPkgCore
import XCTest

final class SweepPkgCLITests: XCTestCase {
    func testSharedVersionFitsOnOneLine() {
        let version = SweepPkgVersion.current
        XCTAssertFalse(version.isEmpty)
        XCTAssertFalse(version.contains(where: \.isNewline))
    }
}
