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

    /// The decoded contents of every double-quoted JavaScript string literal whose source text starts
    /// with `prefix`, e.g. the JSON responses x.com writes into its pages as `"{\"data\":…}"`.
    func javaScriptStringLiterals(beginningWith prefix: String) -> [String] {
        var results: [String] = []
        var searchStart = startIndex
        while let marker = range(of: "\"" + prefix, range: searchStart..<endIndex) {
            guard let (content, end) = javaScriptStringLiteral(openingAt: marker.lowerBound) else { break }
            results.append(content)
            searchStart = end
        }
        return results
    }

    /// Decodes the JavaScript string literal whose opening double quote is at `quote`; returns its
    /// contents and the index just past the closing quote, or nil if the literal never ends.
    private func javaScriptStringLiteral(openingAt quote: Index) -> (String, Index)? {
        let scalars = unicodeScalars
        var decoded = String.UnicodeScalarView()
        var index = scalars.index(after: quote)

        /// Reads `count` hex digits starting at `start`.
        func hexValue(at start: Index, count: Int) -> (UInt32, Index)? {
            var value: UInt32 = 0
            var cursor = start
            for _ in 0..<count {
                guard cursor < scalars.endIndex, let digit = Character(scalars[cursor]).hexDigitValue else { return nil }
                value = value * 16 + UInt32(digit)
                cursor = scalars.index(after: cursor)
            }
            return (value, cursor)
        }

        while index < scalars.endIndex {
            let scalar = scalars[index]
            if scalar == "\"" { return (String(decoded), scalars.index(after: index)) }
            guard scalar == "\\" else {
                decoded.append(scalar)
                index = scalars.index(after: index)
                continue
            }
            let escapeIndex = scalars.index(after: index)
            guard escapeIndex < scalars.endIndex else { return nil }
            let escape = scalars[escapeIndex]
            var next = scalars.index(after: escapeIndex)
            switch escape {
            case "n": decoded.append("\n")
            case "r": decoded.append("\r")
            case "t": decoded.append("\t")
            case "b": decoded.append("\u{08}")
            case "f": decoded.append("\u{0C}")
            case "v": decoded.append("\u{0B}")
            case "0": decoded.append("\u{00}")
            case "\n": break // line continuation
            case "x":
                guard let (value, end) = hexValue(at: next, count: 2), let character = Unicode.Scalar(value) else { return nil }
                decoded.append(character)
                next = end
            case "u":
                var value: UInt32
                if next < scalars.endIndex, scalars[next] == "{" {
                    guard let close = scalars[next...].firstIndex(of: "}"),
                          let parsed = UInt32(String(scalars[scalars.index(after: next)..<close]), radix: 16) else { return nil }
                    value = parsed
                    next = scalars.index(after: close)
                } else {
                    guard let (parsed, end) = hexValue(at: next, count: 4) else { return nil }
                    value = parsed
                    next = end
                    // A UTF-16 surrogate pair is written as two escapes.
                    if (0xD800...0xDBFF).contains(value), next < scalars.endIndex, scalars[next] == "\\" {
                        let u = scalars.index(after: next)
                        if u < scalars.endIndex, scalars[u] == "u",
                           let (low, end) = hexValue(at: scalars.index(after: u), count: 4), (0xDC00...0xDFFF).contains(low) {
                            value = 0x10000 + ((value - 0xD800) << 10) + (low - 0xDC00)
                            next = end
                        }
                    }
                }
                decoded.append(Unicode.Scalar(value) ?? "\u{FFFD}")
            default:
                decoded.append(escape) // \" \\ \/ \' and characters that need no escaping
            }
            index = next
        }
        return nil
    }
}
