import CoreGraphics
import Foundation

struct BatchWindow: Equatable {
    let app: TargetedAppIdentity
    let id: CGWindowID?
}

struct BatchObservationFailure: Error {
    let underlying: Error
}

enum ComputerUseBatch {
    static let maximumSteps = 16
    static let tools: Set<String> = [
        "click", "drag", "get_app_state", "perform_secondary_action", "press_key",
        "query", "scroll", "select_text", "set_value", "type_text",
    ]

    static func run(
        arguments: [String: Any],
        toolDefinitions: [ToolDefinition],
        currentWindow: (String) throws -> BatchWindow,
        call: (OpenComputerUseCallSpec, BatchWindow?, Bool) throws -> ToolCallResult
    ) throws -> ToolCallResult {
        guard Set(arguments.keys).subtracting(["pid"]) == ["app", "steps"],
              let app = arguments["app"] as? String,
              !app.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let items = arguments["steps"] as? [Any],
              (1...maximumSteps).contains(items.count) else {
            return try response(reason: "batch requires a non-empty app and 1–\(maximumSteps) steps")
        }

        let schemas = Dictionary(uniqueKeysWithValues: toolDefinitions.filter {
            tools.contains($0.name)
        }.map { ($0.name, $0.inputSchema) })
        var steps: [OpenComputerUseCallSpec] = []
        for (index, item) in items.enumerated() {
            do {
                steps.append(try prepare(item, app: app, schemas: schemas, final: index == items.count - 1))
            } catch {
                return try response(failedStep: index + 1, reason: reason(for: error))
            }
        }

        var completed: [[String: Any]] = []
        var pinnedWindow: BatchWindow?
        var finalContent: [ToolResultContentItem] = []
        for (index, step) in steps.enumerated() {
            let final = index == steps.count - 1
            do {
                let window = try currentWindow(app)
                guard pinnedWindow == nil || pinnedWindow == window else {
                    throw ComputerUseError.stateUnavailable("The app's current window changed during the batch. Observe it before issuing further actions.")
                }
                pinnedWindow = window
                let result = try call(step, window, !final)
                if result.isError {
                    return try response(completed: completed, failedStep: index + 1,
                                        reason: result.textContent, currentWindow: try? currentWindow(app))
                }
                var receipt: [String: Any] = ["step": index + 1, "tool": step.tool]
                if step.tool == "click", let note = result.content.last(where: {
                    ($0.dictionary["text"] as? String)?.hasPrefix("click_observation=") == true
                })?.dictionary["text"] as? String {
                    receipt["observation"] = String(note.dropFirst("click_observation=".count))
                }
                completed.append(receipt)
                if final { finalContent = result.content }
            } catch let failure as BatchObservationFailure {
                completed.append(["step": index + 1, "tool": step.tool])
                return try response(completed: completed, observationError: reason(for: failure.underlying),
                                    currentWindow: try? currentWindow(app))
            } catch {
                return try response(completed: completed, failedStep: index + 1,
                                    reason: reason(for: error), currentWindow: try? currentWindow(app))
            }
        }
        return try response(completed: completed, content: finalContent)
    }

    private static func isObservation(_ tool: String) -> Bool {
        tool == "get_app_state" || tool == "query"
    }

    private static func prepare(
        _ item: Any, app: String, schemas: [String: [String: Any]], final: Bool
    ) throws -> OpenComputerUseCallSpec {
        guard let step = item as? [String: Any], Set(step.keys) == ["tool", "arguments"],
              let tool = step["tool"] as? String, let schema = schemas[tool],
              var arguments = step["arguments"] as? [String: Any] else {
            throw ComputerUseError.invalidArguments("A batch step must specify a supported tool and an arguments object. Nested batches are unsupported.")
        }
        if isObservation(tool), !final {
            throw ComputerUseError.invalidArguments("An observation is supported only as the final batch step.")
        }

        let properties = schema["properties"] as? [String: [String: Any]] ?? [:]
        for key in (schema["required"] as? [String] ?? []) where key != "app" {
            guard let value = arguments[key], key == "value" || (value as? String) != "" else {
                throw ComputerUseError.missingArgument(key)
            }
        }
        for (key, value) in arguments {
            guard key != "app", key != "pid", let property = properties[key] else {
                throw ComputerUseError.invalidArguments("Unsupported argument for batch step \(tool): \(key)")
            }
            if key == "element_index" {
                let index = (value as? String).flatMap { Int($0) } ?? elementNumber(value)
                guard let index, index >= 0 else {
                    throw ComputerUseError.invalidArguments("element_index must identify an observed element")
                }
                arguments[key] = String(index)
            } else if !matches(value, property: property) {
                throw ComputerUseError.invalidArguments("Invalid value for \(tool) argument \(key)")
            }
        }
        try validateCombinations(tool: tool, arguments: arguments)
        arguments["app"] = app
        return OpenComputerUseCallSpec(tool: tool, arguments: arguments)
    }

    private static func elementNumber(_ value: Any) -> Int? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        return Int(exactly: number.doubleValue)
    }

    private static func matches(_ value: Any, property: [String: Any]) -> Bool {
        if let choices = property["anyOf"] as? [[String: Any]] {
            return choices.contains { matches(value, property: $0) }
        }
        switch property["type"] as? String {
        case "string":
            guard let string = value as? String else { return false }
            return (property["enum"] as? [String])?.contains(string) ?? true
        case "boolean":
            guard let number = value as? NSNumber else { return false }
            return CFGetTypeID(number) == CFBooleanGetTypeID()
        case "integer", "number":
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return false }
            let double = number.doubleValue
            guard double.isFinite, double >= (property["minimum"] as? Double ?? -Double.infinity) else {
                return false
            }
            return property["type"] as? String != "integer" || Int(exactly: double) != nil
        default:
            return false
        }
    }

    private static func validateCombinations(tool: String, arguments: [String: Any]) throws {
        switch tool {
        case "click":
            let hasIndex = arguments["element_index"] != nil
            let hasCoordinates = arguments["x"] != nil && arguments["y"] != nil
            guard hasIndex ? (arguments["x"] == nil && arguments["y"] == nil) : hasCoordinates else {
                throw ComputerUseError.invalidArguments("click requires element_index or x and y")
            }
            let clickCount = (arguments["click_count"] as? NSNumber)?.intValue ?? 1
            guard clickCount > 0 else {
                throw ComputerUseError.invalidArguments("click_count must be positive")
            }
            let method = try parseClickMethod(arguments["click_method"] as? String)
            // AXPress on a canvas can report success at (0,0) irrespective of the requested pixel.
            guard hasIndex || method == .skyClick else {
                throw ComputerUseError.invalidArguments("Batch pixel clicks require click_method=sky_click and a fresh screenshot")
            }
            try validateClickMethod(method, hasElementIndex: hasIndex, environment: ProcessInfo.processInfo.environment)
            try validateSkyClickArguments(method: method, mouseButton: arguments["mouse_button"] as? String ?? "left", clickCount: clickCount)
        case "drag":
            guard ["from_x", "from_y", "to_x", "to_y"].allSatisfy({
                (arguments[$0] as? NSNumber).flatMap { Int(exactly: $0.doubleValue.rounded(.towardZero)) } != nil
            }) else { throw ComputerUseError.invalidArguments("Drag coordinates are out of range") }
        case "press_key":
            if let key = arguments["key"] as? String { _ = try KeyPressParser.parse(key) }
        case "scroll":
            let pages = (arguments["pages"] as? NSNumber)?.doubleValue ?? 1
            guard let direction = arguments["direction"] as? String,
                  ["up", "down", "left", "right"].contains(direction),
                  pages > 0, Int(exactly: pages.rounded()) != nil else {
                throw ComputerUseError.invalidArguments("scroll requires a valid direction and positive pages within the supported range")
            }
        case "get_app_state":
            guard arguments["window_placement"] as? String ?? "keep" == "keep" else {
                throw ComputerUseError.invalidArguments("batch does not move or restore windows")
            }
            if arguments["include_ax"] as? Bool == false, arguments["include_screenshot"] as? Bool != true {
                throw ComputerUseError.invalidArguments("Request AX, screenshot, or both for the final observation")
            }
        case "query":
            let text = try validatedQueryString(arguments["text"], key: "text")
            let role = try validatedQueryString(arguments["role"], key: "role")
            guard arguments["window_id"] == nil else {
                throw ComputerUseError.invalidArguments("A batch query must use the current window. Omit window_id.")
            }
            guard [text, role].compactMap({ $0 }).contains(where: {
                !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }) else { throw ComputerUseError.invalidArguments("query requires text or role") }
        default:
            break
        }
    }

    private static func reason(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }

    private static func response(
        completed: [[String: Any]] = [],
        failedStep: Int? = nil,
        reason: String? = nil,
        observationError: String? = nil,
        currentWindow: BatchWindow? = nil,
        content: [ToolResultContentItem] = []
    ) throws -> ToolCallResult {
        var summary: [String: Any] = ["completed_steps": completed.count, "steps": completed]
        if let observationError {
            summary["observation_error"] = observationError
            summary["window_id"] = (currentWindow?.id.map { Int($0) } as Any?) ?? NSNull()
        }
        if let reason {
            summary["reason"] = reason
            summary["failed_step"] = (failedStep as Any?) ?? NSNull()
            summary["window_id"] = (currentWindow?.id.map { Int($0) } as Any?) ?? NSNull()
        }
        let data = try JSONSerialization.data(withJSONObject: summary, options: [.sortedKeys])
        return ToolCallResult(content: [.text(String(decoding: data, as: UTF8.self))] + content, isError: reason != nil)
    }
}
