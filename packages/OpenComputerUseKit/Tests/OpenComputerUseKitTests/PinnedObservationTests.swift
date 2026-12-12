import CoreGraphics
import XCTest
@testable import OpenComputerUseKit

final class PinnedObservationTests: XCTestCase {
    private let pin: CGWindowID = 101
    private let otherWindowID: CGWindowID = 102
    private let bounds = CGRect(x: 10, y: 10, width: 500, height: 300)

    func testUnresolvedOrChangedFocusedRootCannotUseAvailableWindowMetadata() {
        for rootID in [nil, otherWindowID] as [CGWindowID?] {
            XCTAssertThrowsError(try SnapshotBuilder.resolvePinnedCapture(pin, rootID: rootID) { _ in
                XCTFail("Must reject an unverified AX root before looking up capture metadata")
                return WindowCapture(windowID: pin, layer: 0, bounds: bounds, image: nil)
            }) { error in
                assertPinnedStateUnavailable(error)
            }
        }
    }

    func testMissingOrMismatchedMetadataCannotProducePinnedCapture() {
        let unrelatedCapture = WindowCapture(windowID: otherWindowID, layer: 0, bounds: bounds, image: nil)
        for candidate in [nil, unrelatedCapture] as [WindowCapture?] {
            var requestedIDs: [CGWindowID] = []
            XCTAssertThrowsError(try SnapshotBuilder.resolvePinnedCapture(pin, rootID: pin) { id in
                requestedIDs.append(id)
                return candidate
            }) { error in
                assertPinnedStateUnavailable(error)
            }
            XCTAssertEqual(requestedIDs, [pin])
        }
    }

    func testMatchingRootAndMetadataProducePinnedCapture() throws {
        let capture = try SnapshotBuilder.resolvePinnedCapture(pin, rootID: pin) { id in
            WindowCapture(windowID: id, layer: 0, bounds: bounds, image: nil)
        }
        XCTAssertEqual(capture.windowID, pin)
        XCTAssertEqual(capture.bounds, bounds)
    }

    private func assertPinnedStateUnavailable(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        guard case let ComputerUseError.stateUnavailable(message) = error else {
            XCTFail("Expected pinned stateUnavailable, got \(error)", file: file, line: line)
            return
        }
        XCTAssertTrue(message.contains("window_id \(pin)"), file: file, line: line)
    }
}
