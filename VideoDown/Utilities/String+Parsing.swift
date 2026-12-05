import Foundation

extension String {
    /// Capture groups of the first match of `pattern` (index 0 is the whole match), or nil.
    func firstMatch(_ pattern: String, options: NSRegularExpression.Options = []) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return nil }
        let range = NSRange(startIndex..., in: self)
        guard let match = regex.firstMatch(in: self, range: range) else { return nil }
        return (0..<match.numberOfRanges).map { index in
            guard let groupRange = Range(match.range(at: index), in: self) else { return "" }
            return String(self[groupRange])
        }
    }

    /// Capture groups of every match of `pattern`.
    func allMatches(_ pattern: String, options: NSRegularExpression.Options = []) -> [[String]] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else { return [] }
        let range = NSRange(startIndex..., in: self)
        return regex.matches(in: self, range: range).map { match in
            (0..<match.numberOfRanges).map { index in
                guard let groupRange = Range(match.range(at: index), in: self) else { return "" }
                return String(self[groupRange])
            }
        }
    }

    /// Decodes JSON string escapes (`&`, `\/`, `\"`) found in JSON blobs embedded in HTML.
    var jsonStringUnescaped: String {
        if let data = "\"\(self)\"".data(using: .utf8),
           let decoded = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) as? String {
            return decoded
        }
        return replacingOccurrences(of: "\\/", with: "/")
            .replacingOccurrences(of: "\\u0026", with: "&")
    }

    var htmlUnescaped: String {
        var result = self
        let entities = ["&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'", "&#x27;": "'", "&#x2F;": "/", "&nbsp;": " "]
        for (entity, character) in entities {
            result = result.replacingOccurrences(of: entity, with: character)
        }
        return result
    }

    /// Returns the JSON object or array whose opening bracket directly follows `marker` (after optional
    /// whitespace and a colon), e.g. `balancedJSON(after: "\"xdt_shortcode_media\"")`.
    func balancedJSON(after marker: String) -> String? {
        guard let markerRange = range(of: marker) else { return nil }
        var start = markerRange.upperBound
        while start < endIndex, self[start] == ":" || self[start].isWhitespace {
            start = index(after: start)
        }
        guard start < endIndex, self[start] == "{" || self[start] == "[" else { return nil }
        let open = self[start]
        let close: Character = open == "{" ? "}" : "]"
        var depth = 0
        var inString = false
        var escaped = false
        var cursor = start
        while cursor < endIndex {
            let character = self[cursor]
            if inString {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == "\"" {
                    inString = false
                }
            } else if character == "\"" {
                inString = true
            } else if character == open {
                depth += 1
            } else if character == close {
                depth -= 1
                if depth == 0 { return String(self[start...cursor]) }
            }
            cursor = index(after: cursor)
        }
        return nil
    }

    func truncated(to limit: Int) -> String {
        guard count > limit else { return self }
        return String(prefix(limit - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }
}
