import Foundation

/// File naming is evaluated for each new file; date and time are local to the Mac.
/// No template may introduce a directory or a shell command.
public enum RecordingTemplate {
    public static let defaultTemplate = "TapeBar_{date}_{time}_{id}"
    public static let tokens = ["date", "time", "year", "month", "day", "hour", "minute", "second",
                                "source", "app", "mode", "counter", "id", "format"]
    public static let percentTokens = ["%Y", "%y", "%m", "%d", "%H", "%M", "%S", "%a", "%A", "%b", "%B", "%%"]
    private static let pattern = #"\{[a-z]+\}|%[A-Za-z%]"#

    public static func validated(_ raw: String) -> String? {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t.utf8.count <= 160, !t.contains("/"), !t.contains("\\"),
              t.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = t as NSString
        for match in rx.matches(in: t, range: NSRange(location: 0, length: ns.length)) {
            let token = ns.substring(with: match.range)
            if token.hasPrefix("{") {
                guard tokens.contains(String(token.dropFirst().dropLast())) else { return nil }
            } else if !percentTokens.contains(token) { return nil }
        }
        let remainder = rx.stringByReplacingMatches(in:t, range:NSRange(location:0,length:ns.length), withTemplate:"")
        guard !remainder.contains("{"), !remainder.contains("}"), !remainder.contains("%") else { return nil }
        return t
    }

    public static func fromPrefix(_ prefix: String) -> String {
        (RecordingFilename.validatedPrefix(prefix) ?? RecordingFilename.defaultPrefix) + "_{date}_{time}_{id}"
    }

    public static func render(_ template: String, date: Date, source: String, app: String,
                              mode: String, counter: Int, id: String, format: String,
                              timeZone: TimeZone = .current) -> String? {
        guard let template = validated(template), let rx = try? NSRegularExpression(pattern: pattern) else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        func stamp(_ pattern: String) -> String { formatter.dateFormat = pattern; return formatter.string(from: date) }
        let values = [
            "{date}": stamp("yyyy-MM-dd"), "{time}": stamp("HH-mm-ss"),
            "{year}": stamp("yyyy"), "{month}": stamp("MM"), "{day}": stamp("dd"),
            "{hour}": stamp("HH"), "{minute}": stamp("mm"), "{second}": stamp("ss"),
            "{source}": source, "{app}": app, "{mode}": mode,
            "{counter}": String(format: "%03d", max(1,counter)), "{id}": id, "{format}": format,
            "%Y": stamp("yyyy"), "%y": stamp("yy"), "%m": stamp("MM"), "%d": stamp("dd"),
            "%H": stamp("HH"), "%M": stamp("mm"), "%S": stamp("ss"),
            "%a": stamp("EEE"), "%A": stamp("EEEE"), "%b": stamp("MMM"), "%B": stamp("MMMM"), "%%": "%"
        ]
        let ns = template as NSString
        var rendered = template
        for match in rx.matches(in: template, range: NSRange(location:0,length:ns.length)).reversed() {
            guard let range = Range(match.range, in: rendered),
                  let value = values[ns.substring(with: match.range)] else { return nil }
            rendered.replaceSubrange(range, with: value)
        }
        // Sanitize substitution values, Finder's colon and filename-reserved characters.
        let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
        let sanitized = rendered.unicodeScalars.map { forbidden.contains($0) ? "-" : String($0) }.joined()
        var safe = sanitized.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn:".")))
        // Leave room for a numeric collision suffix and extension on normal filesystems.
        while safe.utf8.count > 180 { safe.removeLast() }
        return safe.isEmpty ? nil : safe
    }
}
