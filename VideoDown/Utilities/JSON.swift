import Foundation

/// Lightweight accessor for loosely-typed JSON responses.
///
/// Missing keys and type mismatches yield an empty value instead of crashing, so
/// deep paths such as `json.data.media[0].video_url.urlValue` are safe to write.
@dynamicMemberLookup
struct JSON: @unchecked Sendable {
    let raw: Any?

    init(_ raw: Any?) {
        self.raw = raw
    }

    init(data: Data) throws {
        raw = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    subscript(dynamicMember key: String) -> JSON {
        self[key]
    }

    subscript(key: String) -> JSON {
        JSON((raw as? [String: Any])?[key])
    }

    subscript(index: Int) -> JSON {
        guard let array = raw as? [Any], array.indices.contains(index) else { return JSON(nil) }
        return JSON(array[index])
    }

    var exists: Bool {
        guard let raw else { return false }
        return !(raw is NSNull)
    }

    var string: String? { raw as? String }

    var int: Int? {
        if let value = raw as? Int { return value }
        if let value = raw as? Double { return Int(value) }
        if let value = raw as? String { return Int(value) }
        return nil
    }

    var int64: Int64? {
        if let value = raw as? Int64 { return value }
        if let value = raw as? Int { return Int64(value) }
        if let value = raw as? Double { return Int64(value) }
        if let value = raw as? String { return Int64(value) }
        return nil
    }

    var double: Double? {
        if let value = raw as? Double { return value }
        if let value = raw as? Int { return Double(value) }
        if let value = raw as? String { return Double(value) }
        return nil
    }

    var bool: Bool? { raw as? Bool }

    var array: [JSON] { (raw as? [Any])?.map(JSON.init) ?? [] }

    var dictionary: [String: JSON] { (raw as? [String: Any])?.mapValues(JSON.init) ?? [:] }

    /// Depth-first search for the first value stored under `key` anywhere below this value.
    func firstValue(forKey key: String) -> JSON? {
        if let dictionary = raw as? [String: Any] {
            if let value = dictionary[key] { return JSON(value) }
            for value in dictionary.values {
                if let found = JSON(value).firstValue(forKey: key) { return found }
            }
        } else if let array = raw as? [Any] {
            for value in array {
                if let found = JSON(value).firstValue(forKey: key) { return found }
            }
        }
        return nil
    }

    /// Depth-first search for the first object (dictionary) at or below this value that satisfies `predicate`.
    func firstObject(where predicate: (JSON) -> Bool) -> JSON? {
        if let dictionary = raw as? [String: Any] {
            if predicate(self) { return self }
            for value in dictionary.values {
                if let found = JSON(value).firstObject(where: predicate) { return found }
            }
        } else if let array = raw as? [Any] {
            for value in array {
                if let found = JSON(value).firstObject(where: predicate) { return found }
            }
        }
        return nil
    }

    var urlValue: URL? {
        guard let string, !string.isEmpty else { return nil }
        return URL(string: string)
    }
}
