import CoreGraphics
import Foundation
import ImageIO
import Vision

enum WindowTextRecognition {
    static let languages = ["zh-Hans", "en-US"]
    static let matchLimit = 100

    static func pixelBounds(for normalizedBounds: CGRect, width: Int, height: Int) -> CGRect? {
        // Vision's origin is the lower left. A screenshot-based click uses the upper left.
        guard WindowCaptureGeometry.isValid(normalizedBounds), width > 0, height > 0 else { return nil }
        let unit = normalizedBounds.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
        guard !unit.isEmpty else { return nil }
        return CGRect(
            x: unit.minX * CGFloat(width), y: (1 - unit.maxY) * CGFloat(height),
            width: unit.width * CGFloat(width), height: unit.height * CGFloat(height)
        )
    }

    static func recognize(_ image: CGImage) throws -> (matches: [[String: Any]], truncated: Bool) {
        let request = VNRecognizeTextRequest()
        request.revision = VNRecognizeTextRequestRevision3
        request.recognitionLevel = .accurate
        request.recognitionLanguages = languages
        request.usesLanguageCorrection = false
        try VNImageRequestHandler(cgImage: image, orientation: .up).perform([request])

        var matches: [[String: Any]] = []
        for observation in request.results ?? [] {
            guard let candidate = observation.topCandidates(1).first,
                  !candidate.string.isEmpty,
                  candidate.confidence.isFinite,
                  let bounds = pixelBounds(for: observation.boundingBox, width: image.width, height: image.height) else {
                continue
            }
            guard matches.count < matchLimit else { return (matches, true) }
            matches.append([
                "text": candidate.string,
                "confidence": candidate.confidence,
                "bounds": ["x": bounds.minX, "y": bounds.minY, "w": bounds.width, "h": bounds.height],
                "center": ["x": bounds.midX, "y": bounds.midY],
            ])
        }
        return (matches, false)
    }
}

extension ComputerUseService {
    func ocr(app query: String, windowID: CGWindowID) throws -> [String: Any] {
        try requireUsableComputerUseSession()
        let app = try AppDiscovery.resolveRunning(query, windowID: windowID)
        let context = try SnapshotBuilder.resolveTargetWindow(for: app, windowID: windowID)
        guard context.windowID == windowID,
              let first = WindowCapture.resolve(for: app.pid, exactWindowID: windowID) else {
            throw ComputerUseError.stateUnavailable("OCR could not capture the exact window_id \(windowID) with stable geometry. Observe the window again.")
        }
        let capture = try first.settled(for: app.pid)
        let screenshot = capture.screenshotResult()
        guard let data = screenshot.data,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw ComputerUseError.stateUnavailable(screenshot.note ?? "OCR requires usable screenshot pixels for window_id \(windowID). Check Screen Recording permission and observe the window again.")
        }
        // Recognize the configured screenshot itself, so its output coordinates
        // have the same scale as the pixels cached for coordinate actions.
        let result = try TimingLog.measure("snapshot.ocr") { try WindowTextRecognition.recognize(image) }
        try requireUsableComputerUseSession()
        guard !app.runningApplication.isTerminated,
              SkyLightSPI.shared.windowID(for: context.windowElement) == windowID,
              let latest = WindowCapture.resolve(for: app.pid, exactWindowID: windowID, capture: false),
              latest.bounds == capture.bounds, latest.layer == capture.layer else {
            throw ComputerUseError.stateUnavailable("OCR window_id \(windowID) changed during recognition. Observe the window again.")
        }

        try cacheValidatedSnapshot(AppSnapshot(
            app: app, windowTitle: nil, windowBounds: capture.bounds,
            targetWindowID: windowID, targetWindowLayer: capture.layer,
            screenshotData: data, mode: .accessibility, treeLines: [], focusedSummary: nil,
            focusedElement: nil, selectedText: nil, windowElement: context.windowElement, elements: [:],
            observation: SnapshotObservationOptions(includeAX: false, includeScreenshot: true)
        ), for: query)
        return [
            "pid": Int(app.pid), "window_id": Int(windowID), "image_width": image.width, "image_height": image.height,
            "coordinate_space": "screenshot_pixels_top_left", "matches": result.matches,
            "truncated": result.truncated, "element_indexes_invalidated": true,
        ]
    }
}
