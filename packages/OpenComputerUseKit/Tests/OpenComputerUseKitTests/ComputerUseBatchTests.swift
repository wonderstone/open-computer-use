import CoreGraphics
import XCTest
@testable import OpenComputerUseKit

final class ComputerUseBatchTests: XCTestCase {
    private let app = "com.example.fixture"

    func testLaterMalformedStepPreventsAllActions() throws {
        let invalidSteps: [[String: Any]] = [
            step("batch", ["steps": []]),
            step("list_apps", [:]),
            step("press_key", ["key": "Return", "app": "com.other.app"]),
            step("press_key", ["key": "Return", "pid": 99]),
            step("press_key", [:]),
            step("press_key", ["key": "not-a-key"]),
            step("click", ["x": 1]),
            step("click", ["x": 1, "y": 2]),
            step("click", ["x": 1, "y": 2, "element_index": "3"]),
            step("click", ["element_index": true]),
            step("click", ["element_index": 9.223372036854776e18]),
            step("scroll", ["element_index": "2", "direction": "down", "pages": 1e30]),
            step("get_app_state", ["include_ax": false]),
            step("query", [:]),
            step("query", ["role": "button", "window_id": 8]),
        ]
        for invalid in invalidSteps {
            let result = try ComputerUseBatch.run(
                arguments: arguments([step("press_key", ["key": "Return"]), invalid]),
                toolDefinitions: ToolDefinitions.all,
                currentWindow: { _ in
                    XCTFail("Malformed input must not inspect an app")
                    return self.window(7)
                },
                call: { _, _, _ in
                    XCTFail("Malformed input must not dispatch any steps")
                    return .text("unexpected")
                }
            )
            XCTAssertTrue(result.isError)
            let summary = try summary(result)
            XCTAssertEqual(summary["completed_steps"] as? Int, 0)
            XCTAssertEqual(summary["failed_step"] as? Int, 2)
            XCTAssertTrue(summary["window_id"] is NSNull)
        }
    }

    func testActionFailureReportsCompletedPrefixAndCurrentWindow() throws {
        var calls: [String] = []
        let result = try ComputerUseBatch.run(
            arguments: arguments([
                step("set_value", ["element_index": "2", "value": ""]),
                step("click", ["element_index": 3]),
                step("press_key", ["key": "Escape"]),
            ]),
            toolDefinitions: ToolDefinitions.all,
            currentWindow: { _ in self.window(calls.count < 2 ? 17 : 18) },
            call: { call, window, suppressReadBack in
                XCTAssertEqual(call.arguments["app"] as? String, self.app)
                XCTAssertEqual(window?.id, 17)
                XCTAssertTrue(suppressReadBack)
                calls.append(call.tool)
                if call.tool == "click" {
                    XCTAssertEqual(call.arguments["element_index"] as? String, "3")
                    return .text("Element is disabled.", isError: true)
                }
                XCTAssertEqual(call.arguments["value"] as? String, "")
                return .text("ok")
            }
        )

        XCTAssertEqual(calls, ["set_value", "click"])
        XCTAssertTrue(result.isError)
        let summary = try summary(result)
        XCTAssertEqual(summary["completed_steps"] as? Int, 1)
        XCTAssertEqual(summary["failed_step"] as? Int, 2)
        XCTAssertEqual(summary["reason"] as? String, "Element is disabled.")
        XCTAssertEqual(summary["window_id"] as? Int, 18)
    }

    func testBatchStopsWhenCurrentWindowChanges() throws {
        var callCount = 0
        let result = try ComputerUseBatch.run(
            arguments: arguments([step("click", ["element_index": "2"]), step("press_key", ["key": "Return"])]),
            toolDefinitions: ToolDefinitions.all,
            currentWindow: { _ in self.window(callCount == 0 ? 7 : 8) },
            call: { _, _, _ in
                callCount += 1
                return .text("ok")
            }
        )

        XCTAssertEqual(callCount, 1)
        XCTAssertTrue(result.isError)
        let summary = try summary(result)
        XCTAssertEqual(summary["completed_steps"] as? Int, 1)
        XCTAssertEqual(summary["failed_step"] as? Int, 2)
        XCTAssertEqual(summary["window_id"] as? Int, 8)
    }

    func testFinalObservationCannotSwitchToAnotherWindow() throws {
        for last in [step("get_app_state", [:]), step("query", ["text": "ok"])] {
            var calls = 0
            let result = try ComputerUseBatch.run(
                arguments: arguments([step("press_key", ["key": "Return"]), last]),
                toolDefinitions: ToolDefinitions.all,
                currentWindow: { _ in self.window(calls == 0 ? 7 : 8) },
                call: { _, _, _ in calls += 1; return .text("ok") }
            )
            XCTAssertTrue(result.isError)
            XCTAssertEqual(calls, 1)
            XCTAssertEqual(try summary(result)["failed_step"] as? Int, 2)
            XCTAssertEqual(try summary(result)["window_id"] as? Int, 8)
        }
    }

    func testDeliveredKeyStillCountsWhenNewWindowBreaksImplicitReadBack() throws {
        let service = ComputerUseService()
        var delivered = 0
        let result = try ComputerUseBatch.run(
            arguments: arguments([step("press_key", ["key": "Return"])]),
            toolDefinitions: ToolDefinitions.all,
            currentWindow: { _ in self.window(delivered == 0 ? 7 : 8) },
            call: { _, pin, suppress in
                try service.withBatchActionWindow(pin, suppressReadBack: suppress) {
                    delivered += 1
                    return try service.readAfterDelivery {
                        throw ComputerUseError.stateUnavailable("window changed")
                    }
                }
            }
        )
        let info = try summary(result)
        XCTAssertFalse(result.isError)
        XCTAssertEqual(delivered, 1)
        XCTAssertEqual(info["completed_steps"] as? Int, 1)
        XCTAssertEqual(info["window_id"] as? Int, 8)
        XCTAssertEqual(info["observation_error"] as? String, "window changed")
        XCTAssertNil(info["failed_step"])
        XCTAssertThrowsError(try service.readAfterDelivery { throw ComputerUseError.stateUnavailable("standalone") }) {
            XCTAssertTrue($0 is ComputerUseError)
        }
    }

    func testUnverifiedDeliveredClickStopsBeforeTypingWithoutReplay() throws {
        for note in [clickFocusDeliveredUnverifiedNote, clickRowSelectionDeliveredUnverifiedNote] {
            var calls = 0
            let result = try ComputerUseBatch.run(
                arguments: arguments([step("click", ["element_index": "7"]), step("type_text", ["text": "test"])]),
                toolDefinitions: ToolDefinitions.all, currentWindow: { _ in self.window(7) },
                call: { _, _, _ in
                    calls += 1
                    throw BatchObservationFailure(underlying: ComputerUseError.stateUnavailable(note))
                })
            let info = try summary(result)
            XCTAssertEqual(calls, 1)
            XCTAssertEqual(info["completed_steps"] as? Int, 1)
            XCTAssertEqual(info["observation_error"] as? String, note)
            XCTAssertNil(info["failed_step"])
            XCTAssertFalse(result.isError)
        }
    }

    func testFinalObservationKeepsNormalContent() throws {
        let result = try ComputerUseBatch.run(
            arguments: arguments([step("press_key", ["key": "Return"]), step("get_app_state", ["include_screenshot": true])]),
            toolDefinitions: ToolDefinitions.all,
            currentWindow: { _ in self.window(7) },
            call: { call, window, suppressReadBack in
                if call.tool == "get_app_state" {
                    XCTAssertEqual(window?.id, 7)
                    XCTAssertFalse(suppressReadBack)
                    return ToolCallResult(content: [.text("Final state"), .pngImage(Data([1, 2, 3]))])
                }
                XCTAssertEqual(window?.id, 7)
                XCTAssertTrue(suppressReadBack)
                return .text("intermediate action result")
            }
        )

        XCTAssertFalse(result.isError)
        XCTAssertEqual(try summary(result)["completed_steps"] as? Int, 2)
        XCTAssertEqual(result.content.map { $0.dictionary["type"] as? String }, ["text", "text", "image"])
        XCTAssertEqual(result.content[1].dictionary["text"] as? String, "Final state")
    }

    func testBatchToolRejectsOversizedRequestThroughDispatcher() throws {
        let result = try ComputerUseToolDispatcher().callTool(
            name: "batch",
            arguments: arguments(Array(repeating: step("click", ["element_index": "2"]), count: ComputerUseBatch.maximumSteps + 1))
        )

        XCTAssertTrue(result.isError)
        XCTAssertEqual(try summary(result)["completed_steps"] as? Int, 0)
    }

    private func step(_ tool: String, _ arguments: [String: Any]) -> [String: Any] {
        ["tool": tool, "arguments": arguments]
    }

    private func arguments(_ steps: [[String: Any]]) -> [String: Any] {
        ["app": app, "steps": steps]
    }

    private func window(_ id: CGWindowID) -> BatchWindow {
        BatchWindow(app: TargetedAppIdentity(pid: 123, bundleIdentifier: app, launchedAt: nil), id: id)
    }

    private func summary(_ result: ToolCallResult) throws -> [String: Any] {
        let text = try XCTUnwrap(result.primaryText)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }
}
