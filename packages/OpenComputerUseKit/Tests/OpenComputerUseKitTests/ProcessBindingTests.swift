import AppKit
import XCTest
@testable import OpenComputerUseKit

final class ProcessBindingTests: XCTestCase {
    private let bundle = "org.example.Twin"

    private func twins() -> [RunningAppDescriptor] {
        [Int32(11), 99].map {
            RunningAppDescriptor(name: "Twin", bundleIdentifier: bundle, pid: $0, runningApplication: .current)
        }
    }

    func testActiveThenVisibleBeforeListOrder() {
        for query in ["Twin", bundle] {
            let focused = AppDiscovery.resolvedRunningApp(in: twins(), matching: query,
                frontmost: { 99 }, active: { _ in true }, visible: { [11] })
            XCTAssertEqual(focused?.pid, 99)
            let front = AppDiscovery.resolvedRunningApp(in: twins(), matching: query,
                frontmost: { nil }, active: { $0.pid == 99 }, visible: { XCTFail("No WindowServer lookup needed"); return [11] })
            XCTAssertEqual(front?.pid, 99)
            let visible = AppDiscovery.resolvedRunningApp(in: twins(), matching: query,
                frontmost: { nil }, active: { _ in false }, visible: { [777, 99, 11] })
            XCTAssertEqual(visible?.pid, 99)
        }
    }

    func testExactPIDAndNoFallback() throws {
        let apps = twins()
        try AppDiscovery.$requestedPID.withValue(99) {
            XCTAssertEqual(try AppDiscovery.resolveRunning("Twin", applications: apps).pid, 99)
            XCTAssertEqual(try AppDiscovery.resolveRunning(bundle, applications: apps).pid, 99)
            XCTAssertThrowsError(try AppDiscovery.resolveRunning("Different", applications: apps))
            XCTAssertThrowsError(try AppDiscovery.resolveRunning(bundle, applications: [apps[0]]))
            XCTAssertThrowsError(try AppDiscovery.resolveRunning(bundle, applications: apps, windowID: 777, owner: { _ in 11 }))
        }
        XCTAssertNil(AppDiscovery.requestedPID)
    }

    func testWindowOwnerOverridesOrderAndRequiresMatchingApp() throws {
        let apps = twins()
        let app = try AppDiscovery.resolveRunning(bundle, applications: apps, windowID: 42, owner: {
            XCTAssertEqual($0, 42)
            return 99
        })
        XCTAssertEqual(app.pid, 99)
        for pid in [nil, pid_t(102)] {
            XCTAssertThrowsError(try AppDiscovery.resolveRunning("Twin", applications: apps, windowID: 42, owner: { _ in pid }))
        }
    }

    func testAllAppToolsExposeAndValidatePID() throws {
        let dispatcher = ComputerUseToolDispatcher()
        let tools = ToolDefinitions.all.filter { $0.name != "list_apps" }
        XCTAssertEqual(tools.count, 12)
        for tool in tools {
            let props = try XCTUnwrap(tool.inputSchema["properties"] as? [String: Any])
            let pid = try XCTUnwrap(props["pid"] as? [String: Any])
            XCTAssertEqual(pid["type"] as? String, "integer")
            for value: Any in [true, 1.5, -1, 0, "2", NSNull(), Int64(Int32.max)+1] as [Any] {
                XCTAssertThrowsError(try dispatcher.callTool(name: tool.name, arguments: ["app": "Twin", "pid": value]))
            }
            XCTAssertThrowsError(try dispatcher.callTool(name: tool.name,
                arguments: ["app": "org.example.nonexistent-ocu82", "pid": Int32.max]))
            XCTAssertNil(AppDiscovery.requestedPID)
        }
    }

    func testPinnedPIDDisablesGlobalPointerEvenIfEnabled() {
        let env = ["OPEN_COMPUTER_USE_ALLOW_GLOBAL_POINTER_FALLBACKS": "1"]
        XCTAssertTrue(globalPointerFallbacksEnabled(environment: env))
        AppDiscovery.$requestedPID.withValue(99) {
            XCTAssertFalse(globalPointerFallbacksEnabled(environment: env))
            XCTAssertEqual(dragDeliveryPath(environment: env), .appPost)
        }
    }

    func testSharedFixtureBindingRefusedBeforeReadingOrSending() throws {
        let app = RunningAppDescriptor(name: FixtureBridge.appName, bundleIdentifier: bundle,
                                       pid: 99, runningApplication: .current)
        try AppDiscovery.$requestedPID.withValue(99) {
            XCTAssertThrowsError(try AppDiscovery.resolveRunning(bundle, applications: [app]))
        }
        XCTAssertThrowsError(try AppDiscovery.resolveRunning(bundle, applications: [app], windowID: 42, owner: { _ in 99 }))
        XCTAssertEqual(try AppDiscovery.resolveRunning(bundle, applications: [app]).pid, 99)
    }

    func testSnapshotPIDCLI() throws {
        XCTAssertEqual(try parseOpenComputerUseCLI(arguments: ["snapshot", "--pid", "99", "Twin"]),
                       .snapshot(app: "Twin", pid: 99))
        for invalid in ["0", "-1", "123.4", "2147483648"] {
            XCTAssertThrowsError(try parseOpenComputerUseCLI(arguments: ["snapshot", "--pid", invalid, "Twin"]))
        }
    }
}
