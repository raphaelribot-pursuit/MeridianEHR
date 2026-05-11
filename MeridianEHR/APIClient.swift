
//  APIClient.swift
//  MeridianEHR
//
//  Created by Max Phoenix on 4/27/26.
//

import Foundation

class APIClient {
    static let shared = APIClient()
    let base = "http://localhost:5001/api"
    
    func get<T: Decodable>(_ path: String) async throws -> T {
        let url = URL(string: base + path)!
        let (data, _) = try await URLSession.shared.data(from: url)
        return try JSONDecoder().decode(T.self, from: data)
    }
    
    func post<T: Encodable>(_ path: String, body: T) async throws {
        var request = URLRequest(url: URL(string: base + path)!)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(body)
        _ = try await URLSession.shared.data(for: request)
    }
    
    // Add these to APIClient.swift

    func patch(_ path: String, body: [String: Any?]) async throws {
        var request = URLRequest(url: URL(string: base + path)!)
        request.httpMethod = "PATCH"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        // Filter out nil values then serialize
        let cleaned = body.compactMapValues { $0 }
        request.httpBody = try JSONSerialization.data(withJSONObject: cleaned)
        _ = try await URLSession.shared.data(for: request)
    }

    func delete(_ path: String) async throws {
        var request = URLRequest(url: URL(string: base + path)!)
        request.httpMethod = "DELETE"
        _ = try await URLSession.shared.data(for: request)
    }
}

