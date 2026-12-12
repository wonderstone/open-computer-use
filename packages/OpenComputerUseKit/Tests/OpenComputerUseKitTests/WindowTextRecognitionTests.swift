import CoreGraphics
import CoreText
import XCTest
@testable import OpenComputerUseKit

final class WindowTextRecognitionTests: XCTestCase {
    func testOCRIsExplicitAndRequiresAnExactWindowID() throws {
        let tools = Dictionary(uniqueKeysWithValues: ToolDefinitions.all.map { ($0.name, $0) })
        let ocr = try XCTUnwrap(tools["ocr"])
        XCTAssertEqual(ocr.inputSchema["required"] as? [String], ["app", "window_id"])
        XCTAssertEqual(ocr.annotations["readOnlyHint"] as? Bool, true)
        let stateProperties = tools["get_app_state"]?.inputSchema["properties"] as? [String: Any]
        XCTAssertFalse(stateProperties?.keys.contains(where: { $0.contains("ocr") }) ?? true)
        XCTAssertFalse(ComputerUseBatch.tools.contains("ocr"))

        let dispatcher = ComputerUseToolDispatcher()
        let app = "nonrunning-test-app"
        let missing = dispatcher.callToolAsResult(name: "ocr", arguments: ["app": app])
        XCTAssertTrue(missing.isError)
        XCTAssertEqual(missing.primaryText, "Missing required argument: window_id")
        let invalidWindowIDs: [Any] = [true, 0, -1, 3.5, Int64(UInt32.max) + 1, "17"]
        for invalid in invalidWindowIDs {
            let result = dispatcher.callToolAsResult(name: "ocr", arguments: ["app": app, "window_id": invalid])
            XCTAssertTrue(result.isError)
            XCTAssertTrue(result.primaryText?.contains("window_id must be an integer") ?? false)
        }
    }

    func testConvertsVisionBoundsToTopLeftOfConfiguredScreenshot() throws {
        let bounds = try XCTUnwrap(WindowTextRecognition.pixelBounds(
            for: CGRect(x: 0.125, y: 0.625, width: 0.25, height: 0.125), width: 640, height: 320
        ))
        XCTAssertEqual(bounds, CGRect(x: 80, y: 80, width: 160, height: 40))
        // Existing click conversion maps the OCR center into the same window point.
        XCTAssertEqual(screenshotPixelToWindowPoint(
            CGPoint(x: bounds.midX, y: bounds.midY), screenshotPixelSize: CGSize(width: 640, height: 320),
            windowBounds: CGRect(x: 20, y: 40, width: 800, height: 400)
        ), CGPoint(x: 200, y: 125))
        XCTAssertNil(WindowTextRecognition.pixelBounds(for: CGRect(x: 2, y: 2, width: 1, height: 1), width: 640, height: 320))
        XCTAssertNil(WindowTextRecognition.pixelBounds(for: .null, width: 640, height: 320))
    }

    func testVisionRecognizesEnglishAndSimplifiedChinese() throws {
        let context = try XCTUnwrap(CGContext(
            data: nil, width: 900, height: 360, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 900, height: 360))
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName("PingFangSC-Regular" as CFString, 64, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 0, alpha: 1),
        ]
        for (label, y) in [("Open Settings", 245), ("简体中文", 95)] {
            let text = NSAttributedString(string: label, attributes: attributes)
            let line = CTLineCreateWithAttributedString(text as CFAttributedString)
            context.textPosition = CGPoint(x: 50, y: y)
            CTLineDraw(line, context)
        }
        let result = try WindowTextRecognition.recognize(XCTUnwrap(context.makeImage()))
        let recognized = result.matches.compactMap { $0["text"] as? String }
        XCTAssertTrue(recognized.contains { $0.contains("Open Settings") }, "Recognized \(recognized)")
        XCTAssertTrue(recognized.contains { $0.filter { !$0.isWhitespace }.contains("简体中文") }, "Recognized \(recognized)")
        XCTAssertFalse(result.truncated)
    }
}
