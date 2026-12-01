import Foundation

/// A tool call's input in a few words, as the Chat View and the Host's sub-agent activity both show it.
public enum ToolSummary {
    /// The value that names what the call acts on, else its first string.
    public static func of(_ input: String) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any] else { return firstLine(input) }
        for key in ["command", "file_path", "path", "pattern", "url", "query", "description", "prompt", "cmd"] {
            if let value = object[key] as? String { return firstLine(value) }
            if let value = object[key] as? [String] { return firstLine(value.joined(separator: " ")) }
        }
        return object.keys.sorted().lazy.compactMap { object[$0] as? String }.first.map(firstLine) ?? firstLine(input)
    }

    public static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }
}
