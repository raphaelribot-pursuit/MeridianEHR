//
//  ICD11Service.swift
//  MeridianEHR
//

import Foundation

// ── ICD-11 result model ───────────────────────────────────────────────────
struct ICD11Result: Identifiable, Sendable {
    let id:   String
    let code: String
    let desc: String
}

// ── WHO API response models (file-scope, no actor isolation) ─────────────
private struct ICD11TokenResponse: Decodable, Sendable {
    let access_token: String
    let expires_in:   Int
}

private struct ICD11SearchResponse: Decodable, Sendable {
    let destinationEntities: [ICD11Entity]?
    let resultChopped:       Bool?
    let error:               Bool?
    let errorMessage:        String?
}

private struct ICD11Entity: Decodable, Sendable {
    let id:            String
    let theCode:       String?
    let title:         String?      // v2 returns title as a plain string
    let definition:    String?
    let matchingPVs:   [ICD11MatchingPV]?
}

private struct ICD11MatchingPV: Decodable, Sendable {
    let propertyId: String?
    let label:      String?
    let score:      Double?
}

// ── File-scope decode helpers (no actor isolation) ───────────────────────
private func decodeToken(_ data: Data) throws -> ICD11TokenResponse {
    try JSONDecoder().decode(ICD11TokenResponse.self, from: data)
}

private func decodeSearch(_ data: Data) throws -> ICD11SearchResponse {
    try JSONDecoder().decode(ICD11SearchResponse.self, from: data)
}

// ── Errors ───────────────────────────────────────────────────────────────
enum ICD11Error: LocalizedError, Sendable {
    case tokenFailed(String)
    case searchFailed(String)
    case invalidURL

    var errorDescription: String? {
        switch self {
        case .tokenFailed(let msg):  return "ICD-11 auth failed: \(msg)"
        case .searchFailed(let msg): return "ICD-11 search failed: \(msg)"
        case .invalidURL:            return "ICD-11 search URL could not be constructed."
        }
    }
}

// ── Service ──────────────────────────────────────────────────────────────
final class ICD11Service: @unchecked Sendable {
    static let shared = ICD11Service()
    private init() {}

    private let tokenURL  = "https://icdaccessmanagement.who.int/connect/token"
    // Updated to latest supported release 2026-01
    private let searchURL = "https://id.who.int/icd/release/11/2026-01/mms/search"
    private let language  = "en"

    // Thread-safe token cache
    private let lock          = NSLock()
    private var _cachedToken: String?
    private var _tokenExpiry: Date = .distantPast

    private var cachedToken: String? {
        get { lock.withLock { _cachedToken } }
        set { lock.withLock { _cachedToken = newValue } }
    }

    private var tokenExpiry: Date {
        get { lock.withLock { _tokenExpiry } }
        set { lock.withLock { _tokenExpiry = newValue } }
    }

    // ── Credentials from Secrets.plist ─────────────────────────────────────
    private var clientId: String {
        guard let path  = Bundle.main.path(forResource: "Secrets", ofType: "plist"),
              let plist = NSDictionary(contentsOfFile: path),
              let value = plist["ICD11ClientId"] as? String else {
            fatalError("ICD11ClientId missing from Secrets.plist")
        }
        return value
    }

    private var clientSecret: String {
        guard let path  = Bundle.main.path(forResource: "Secrets", ofType: "plist"),
              let plist = NSDictionary(contentsOfFile: path),
              let value = plist["ICD11ClientSecret"] as? String else {
            fatalError("ICD11ClientSecret missing from Secrets.plist")
        }
        return value
    }

    // ── Token exchange ─────────────────────────────────────────────────────
    private func validToken() async throws -> String {
        if let token = cachedToken,
           Date() < tokenExpiry.addingTimeInterval(-60) {
            return token
        }

        var request        = URLRequest(url: URL(string: tokenURL)!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded",
                         forHTTPHeaderField: "Content-Type")

        let body = [
            "client_id":     clientId,
            "client_secret": clientSecret,
            "scope":         "icdapi_access",
            "grant_type":    "client_credentials"
        ]
        .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.value)" }
        .joined(separator: "&")

        request.httpBody = body.data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let body = String(data: data, encoding: .utf8) ?? "unknown"
            throw ICD11Error.tokenFailed("HTTP \(http.statusCode): \(body)")
        }

        let tokenResponse = try decodeToken(data)
        cachedToken = tokenResponse.access_token
        tokenExpiry = Date().addingTimeInterval(Double(tokenResponse.expires_in))
        return tokenResponse.access_token
    }

    // ── Search ─────────────────────────────────────────────────────────────
    func search(term: String) async throws -> [ICD11Result] {
        let token   = try await validToken()
        let encoded = term.addingPercentEncoding(
            withAllowedCharacters: .urlQueryAllowed) ?? term

        var components        = URLComponents(string: searchURL)!
        components.queryItems = [
            URLQueryItem(name: "q",                    value: encoded),
            URLQueryItem(name: "subtreeFilterUsage",   value: "foundationDescendants"),
            URLQueryItem(name: "includeKeywordResult", value: "true"),
            URLQueryItem(name: "useFlexisearch",       value: "true"),
            URLQueryItem(name: "flatResults",          value: "true"),
            URLQueryItem(name: "highlightingEnabled",  value: "false"),
            URLQueryItem(name: "medicalCodingMode",    value: "true"),
        ]

        guard let url = components.url else {
            throw ICD11Error.invalidURL
        }

        var request = URLRequest(url: url)
        request.setValue("Bearer \(token)",  forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(language,           forHTTPHeaderField: "Accept-Language")
        
        // FIX: API-Version header must be "v2", not "true"
        request.setValue("v2",             forHTTPHeaderField: "API-Version")

        let (data, response) = try await URLSession.shared.data(for: request)

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            cachedToken = nil
            throw ICD11Error.searchFailed("HTTP \(http.statusCode)")
        }

        let decoded = try decodeSearch(data)

        // v2 API checks use 'errorMessage' instead of the error string
        if let errorMessage = decoded.errorMessage, !errorMessage.isEmpty {
            throw ICD11Error.searchFailed(errorMessage)
        }

        return (decoded.destinationEntities ?? []).compactMap { entity -> ICD11Result? in
            // v2 API returns title as a plain String, not a Label object
            guard let code = entity.theCode,
                  let desc = entity.title,
                  !code.isEmpty,
                  !desc.isEmpty else { return nil }
            return ICD11Result(id: entity.id, code: code, desc: desc)
        }
    }
}
