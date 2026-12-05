import Foundation

enum HTTPError: LocalizedError {
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidResponse: return "The server returned an invalid response."
        }
    }
}

/// Thin URLSession wrapper shared by all extractors.
///
/// Requests are sent with a desktop browser User-Agent unless the caller overrides it,
/// and cookies are kept for the lifetime of the client (some sites hand out CSRF tokens).
final class HTTPClient: Sendable {
    static let shared = HTTPClient()

    static let browserUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"
    /// Safari on iPhone, for sites that serve a lighter or server-rendered page to phones.
    static let mobileUserAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_5 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.5 Mobile/15E148 Safari/604.1"

    let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.default
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.httpAdditionalHeaders = ["Accept-Language": "en-US,en;q=0.9"]
        session = URLSession(configuration: configuration)
    }

    func request(_ url: URL, method: String = "GET", headers: [String: String] = [:], body: Data? = nil) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(Self.browserUserAgent, forHTTPHeaderField: "User-Agent")
        for (field, value) in headers {
            request.setValue(value, forHTTPHeaderField: field)
        }
        request.httpBody = body
        return request
    }

    /// Sends a request. Non-2xx statuses are returned, not thrown, so callers can map them to domain errors.
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw HTTPError.invalidResponse }
        return (data, http)
    }

    func data(_ url: URL, headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        try await send(request(url, headers: headers))
    }

    func text(_ url: URL, headers: [String: String] = [:]) async throws -> (String, HTTPURLResponse) {
        let (data, response) = try await data(url, headers: headers)
        return (String(decoding: data, as: UTF8.self), response)
    }

    func json(_ url: URL, headers: [String: String] = [:]) async throws -> (JSON, HTTPURLResponse) {
        let (data, response) = try await data(url, headers: headers)
        return (try JSON(data: data), response)
    }

    func postJSON(_ url: URL, body: [String: Any], headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        let payload = try JSONSerialization.data(withJSONObject: body)
        var merged = headers
        merged["Content-Type"] = merged["Content-Type"] ?? "application/json"
        return try await send(request(url, method: "POST", headers: merged, body: payload))
    }

    func postForm(_ url: URL, fields: [(String, String)], headers: [String: String] = [:]) async throws -> (Data, HTTPURLResponse) {
        var merged = headers
        merged["Content-Type"] = merged["Content-Type"] ?? "application/x-www-form-urlencoded"
        let body = Data(Self.formEncode(fields).utf8)
        return try await send(request(url, method: "POST", headers: merged, body: body))
    }

    static func formEncode(_ fields: [(String, String)]) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return fields.map { key, value in
            let encodedKey = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let encodedValue = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(encodedKey)=\(encodedValue)"
        }.joined(separator: "&")
    }

    func cookieValue(named name: String, for url: URL) -> String? {
        session.configuration.httpCookieStorage?.cookies(for: url)?.first { $0.name == name }?.value
    }

    /// Follows redirects (short links, share links) and returns where the URL ends up.
    func finalURL(for url: URL) async -> URL {
        var head = request(url, method: "HEAD")
        head.timeoutInterval = 15
        if let result = try? await send(head), let resolved = result.1.url {
            return resolved
        }
        if let result = try? await send(request(url)), let resolved = result.1.url {
            return resolved
        }
        return url
    }
}
