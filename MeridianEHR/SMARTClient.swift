//
//  SMARTClient.swift
//  MeridianEHR
//
//  Created by Max Phoenix on 4/28/26.
//

import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import UIKit

struct SMARTWellKnownConfiguration: Decodable {
    let authorization_endpoint: String
    let token_endpoint: String
}

struct SMARTTokenResponse: Decodable {
    let access_token: String
    let token_type: String
    let expires_in: Int?
    let refresh_token: String?
    let scope: String?
    let patient: String?
    let fhirUser: String?
}

struct SMARTTokenState: Codable {
    let accessToken: String
    let tokenType: String
    let refreshToken: String?
    let scope: String?
    let patientID: String?
    let fhirUser: String?
    let expiresAt: Date

    var isExpired: Bool {
        Date() >= expiresAt.addingTimeInterval(-60)
    }
}

enum SMARTSandboxMode: String {
    case open
    case protected

    var displayName: String {
        switch self {
        case .open:
            return "Open Sandbox"
        case .protected:
            return "Protected Sandbox"
        }
    }

    var requiresAuthentication: Bool {
        self == .protected
    }
}

struct SMARTAppConfiguration {
    struct LaunchContext {
        let launchURL: URL
        let launchID: String?
    }

    let mode: SMARTSandboxMode
    let fhirBaseURL: URL
    let clientID: String
    let scope: String
    let redirectURI: URL
    let launchContext: LaunchContext?

    static func load() -> SMARTAppConfiguration? {
        guard
            let path = Bundle.main.path(forResource: "Secrets", ofType: "plist"),
            let plist = NSDictionary(contentsOfFile: path)
        else {
            return nil
        }

        let mode = SMARTSandboxMode(
            rawValue: normalizedConfigValue(plist["SMARTMode"] as? String).lowercased()
        ) ?? .protected
        let launchURLString = normalizedConfigValue(plist["SMARTLaunchURL"] as? String)
        let baseURLString = normalizedConfigValue(plist["SMARTFHIRBaseURL"] as? String)
        let trimmedClientID = normalizedConfigValue(plist["SMARTClientID"] as? String)
        let trimmedScope = normalizedConfigValue(plist["SMARTScopes"] as? String)

        guard
            let redirectURI = URL(string: "meridianehr://auth/callback")
        else {
            return nil
        }

        let resolvedContext = resolveLaunchContext(
            launchURLString: launchURLString,
            baseURLString: baseURLString
        )

        guard let fhirBaseURL = resolvedContext.fhirBaseURL else {
            return nil
        }

        if mode.requiresAuthentication,
           (trimmedClientID.isEmpty || trimmedScope.isEmpty) {
            return nil
        }

        return SMARTAppConfiguration(
            mode: mode,
            fhirBaseURL: fhirBaseURL,
            clientID: trimmedClientID,
            scope: trimmedScope,
            redirectURI: redirectURI,
            launchContext: resolvedContext.launchContext
        )
    }

    var launchID: String? {
        launchContext?.launchID
    }

    var launchURLDescription: String? {
        launchContext?.launchURL.absoluteString
    }

    private static func resolveLaunchContext(
        launchURLString: String,
        baseURLString: String
    ) -> (fhirBaseURL: URL?, launchContext: LaunchContext?) {
        if
            !launchURLString.isEmpty,
            let launchURL = URL(string: launchURLString),
            let components = URLComponents(url: launchURL, resolvingAgainstBaseURL: false),
            let iss = components.queryItems?.first(where: { $0.name == "iss" })?.value,
            let fhirBaseURL = URL(string: iss)
        {
            let launchID = components.queryItems?.first(where: { $0.name == "launch" })?.value
            return (
                fhirBaseURL,
                LaunchContext(
                    launchURL: launchURL,
                    launchID: launchID
                )
            )
        }

        guard !baseURLString.isEmpty, let fhirBaseURL = URL(string: baseURLString) else {
            return (nil, nil)
        }
        return (fhirBaseURL, nil)
    }

    private static func normalizedConfigValue(_ value: String?) -> String {
        let withoutFormatScalars = value?.unicodeScalars
            .filter { $0.properties.generalCategory != .format }
            .map(String.init)
            .joined() ?? ""

        return withoutFormatScalars.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum SMARTAuthError: LocalizedError {
    case missingConfiguration
    case invalidAuthorizationURL
    case missingCallbackScheme
    case authorizationCancelled
    case invalidAuthorizationResponse
    case authorizationFailed(String)
    case stateMismatch
    case tokenRefreshUnavailable
    case notAuthenticated
    case missingWindow

    var errorDescription: String? {
        switch self {
        case .missingConfiguration:
            return "SMART sandbox settings are missing from Secrets.plist."
        case .invalidAuthorizationURL:
            return "The SMART authorization URL could not be created."
        case .missingCallbackScheme:
            return "The app callback URL scheme is not configured."
        case .authorizationCancelled:
            return "SMART sign-in was cancelled."
        case .invalidAuthorizationResponse:
            return "The SMART authorization server did not return a valid code."
        case .authorizationFailed(let message):
            return "SMART authorization failed: \(message)"
        case .stateMismatch:
            return "The SMART authorization response could not be verified."
        case .tokenRefreshUnavailable:
            return "The SMART session expired and no refresh token is available."
        case .notAuthenticated:
            return "Sign in to the SMART sandbox before loading records."
        case .missingWindow:
            return "No active window is available to present SMART sign-in."
        }
    }
}

private final class SMARTWebAuthenticationPresentationContextProvider: NSObject, ASWebAuthenticationPresentationContextProviding {
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
        let anchor = scenes
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        if let anchor {
            return anchor
        }
        guard let scene = scenes.first else {
            preconditionFailure("No active window scene is available for SMART sign-in.")
        }
        return ASPresentationAnchor(windowScene: scene)
    }
}

@MainActor
@Observable
final class SMARTAuthSession {
    static let shared = SMARTAuthSession()

    private static let persistenceKey = "smart_auth_token_state"

    private let presentationContextProvider = SMARTWebAuthenticationPresentationContextProvider()
    private var webAuthenticationSession: ASWebAuthenticationSession?
    private(set) var configuration = SMARTAppConfiguration.load()
    private(set) var tokenState: SMARTTokenState?
    private(set) var isAuthenticating = false
    var lastError: String?

    private init() {
        restorePersistedState()
    }

    var isConfigured: Bool {
        configuration != nil
    }

    var isAuthenticated: Bool {
        guard let configuration else { return false }
        return !configuration.mode.requiresAuthentication || tokenState != nil
    }

    var canAccessSandbox: Bool {
        isAuthenticated
    }

    var mode: SMARTSandboxMode {
        configuration?.mode ?? .protected
    }

    var signedInUserDescription: String? {
        tokenState?.fhirUser ?? tokenState?.patientID
    }

    func reloadConfiguration() {
        configuration = SMARTAppConfiguration.load()
        if configuration == nil {
            clearSession(shouldPersist: true)
        }
    }

    func signIn() async {
        reloadConfiguration()
        guard let configuration else {
            lastError = SMARTAuthError.missingConfiguration.errorDescription
            return
        }

        guard configuration.mode.requiresAuthentication else {
            lastError = nil
            return
        }

        isAuthenticating = true
        lastError = nil
        defer {
            isAuthenticating = false
            webAuthenticationSession = nil
        }

        do {
            let wellKnown = try await fetchWellKnownConfiguration(for: configuration.fhirBaseURL)
            let state = randomURLSafeString()
            let codeVerifier = randomURLSafeString(length: 64)
            let codeChallenge = codeChallenge(for: codeVerifier)
            let authorizationURL = try makeAuthorizationURL(
                configuration: configuration,
                wellKnown: wellKnown,
                state: state,
                codeChallenge: codeChallenge
            )

            let callbackURL = try await startAuthorizationSession(
                authorizationURL: authorizationURL,
                callbackScheme: configuration.redirectURI.scheme
            )

            let response = try authorizationResponse(from: callbackURL)
            guard response.state == state else {
                throw SMARTAuthError.stateMismatch
            }

            let tokenResponse = try await exchangeAuthorizationCode(
                response.code,
                codeVerifier: codeVerifier,
                configuration: configuration,
                wellKnown: wellKnown
            )
            applyTokenResponse(tokenResponse)
        } catch {
            clearSession(shouldPersist: true)
            lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    func signOut() {
        guard mode.requiresAuthentication else { return }
        clearSession(shouldPersist: true)
        lastError = nil
    }

    func authorizationHeader() async throws -> String? {
        guard mode.requiresAuthentication else { return nil }
        let token = try await validAccessToken()
        return "Bearer \(token)"
    }

    func url(forFHIRPath path: String) -> URL? {
        guard let baseURL = configuration?.fhirBaseURL else { return nil }

        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        let trimmedPath = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let querySplit = trimmedPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        let relativePath = querySplit.first.map(String.init) ?? ""
        let existingPath = components?.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")) ?? ""
        let joinedPath = [existingPath, relativePath]
            .filter { !$0.isEmpty }
            .joined(separator: "/")

        components?.path = "/" + joinedPath
        if querySplit.count == 2 {
            components?.percentEncodedQuery = String(querySplit[1])
        }
        return components?.url
    }

    private func validAccessToken() async throws -> String {
        reloadConfiguration()
        guard let configuration else {
            throw SMARTAuthError.missingConfiguration
        }
        guard configuration.mode.requiresAuthentication else {
            throw SMARTAuthError.notAuthenticated
        }
        guard let tokenState else {
            throw SMARTAuthError.notAuthenticated
        }
        if !tokenState.isExpired {
            return tokenState.accessToken
        }
        guard let refreshToken = tokenState.refreshToken, !refreshToken.isEmpty else {
            throw SMARTAuthError.tokenRefreshUnavailable
        }

        let wellKnown = try await fetchWellKnownConfiguration(for: configuration.fhirBaseURL)
        let refreshedToken = try await refreshAccessToken(
            refreshToken,
            configuration: configuration,
            wellKnown: wellKnown
        )
        applyTokenResponse(refreshedToken)
        guard let accessToken = self.tokenState?.accessToken else {
            throw SMARTAuthError.notAuthenticated
        }
        return accessToken
    }

    private func applyTokenResponse(_ tokenResponse: SMARTTokenResponse) {
        tokenState = SMARTTokenState(
            accessToken: tokenResponse.access_token,
            tokenType: tokenResponse.token_type,
            refreshToken: tokenResponse.refresh_token ?? tokenState?.refreshToken,
            scope: tokenResponse.scope,
            patientID: tokenResponse.patient,
            fhirUser: tokenResponse.fhirUser,
            expiresAt: Date().addingTimeInterval(TimeInterval(tokenResponse.expires_in ?? 3600))
        )
        persistState()
    }

    private func clearSession(shouldPersist: Bool) {
        tokenState = nil
        if shouldPersist {
            UserDefaults.standard.removeObject(forKey: Self.persistenceKey)
        }
    }

    private func restorePersistedState() {
        guard let data = UserDefaults.standard.data(forKey: Self.persistenceKey) else { return }
        tokenState = try? JSONDecoder().decode(SMARTTokenState.self, from: data)
    }

    private func persistState() {
        guard let tokenState, let data = try? JSONEncoder().encode(tokenState) else { return }
        UserDefaults.standard.set(data, forKey: Self.persistenceKey)
    }

    private func fetchWellKnownConfiguration(for fhirBaseURL: URL) async throws -> SMARTWellKnownConfiguration {
        let wellKnownURL = fhirBaseURL.appendingPathComponent(".well-known").appendingPathComponent("smart-configuration")
        let (data, response) = try await URLSession.shared.data(from: wellKnownURL)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "No response body"
            throw URLError(.badServerResponse, userInfo: [
                NSLocalizedDescriptionKey: "SMART discovery failed: \(body)"
            ])
        }
        return try JSONDecoder().decode(SMARTWellKnownConfiguration.self, from: data)
    }

    private func makeAuthorizationURL(
        configuration: SMARTAppConfiguration,
        wellKnown: SMARTWellKnownConfiguration,
        state: String,
        codeChallenge: String
    ) throws -> URL {
        guard var components = URLComponents(string: wellKnown.authorization_endpoint) else {
            throw SMARTAuthError.invalidAuthorizationURL
        }

        components.queryItems = [
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "client_id", value: configuration.clientID),
            URLQueryItem(name: "redirect_uri", value: configuration.redirectURI.absoluteString),
            URLQueryItem(name: "scope", value: configuration.scope),
            URLQueryItem(name: "aud", value: configuration.fhirBaseURL.absoluteString),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "code_challenge", value: codeChallenge),
            URLQueryItem(name: "code_challenge_method", value: "S256")
        ]

        if let launchID = configuration.launchID, !launchID.isEmpty {
            components.queryItems?.append(URLQueryItem(name: "launch", value: launchID))
        }

        guard let url = components.url else {
            throw SMARTAuthError.invalidAuthorizationURL
        }
        return url
    }

    private func startAuthorizationSession(
        authorizationURL: URL,
        callbackScheme: String?
    ) async throws -> URL {
        guard let callbackScheme else {
            throw SMARTAuthError.missingCallbackScheme
        }

        return try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(
                url: authorizationURL,
                callbackURLScheme: callbackScheme
            ) { callbackURL, error in
                if let callbackURL {
                    continuation.resume(returning: callbackURL)
                } else if let error {
                    if let authError = error as? ASWebAuthenticationSessionError,
                       authError.code == .canceledLogin {
                        continuation.resume(throwing: SMARTAuthError.authorizationCancelled)
                    } else {
                        continuation.resume(throwing: error)
                    }
                } else {
                    continuation.resume(throwing: SMARTAuthError.authorizationCancelled)
                }
            }

            session.presentationContextProvider = self.presentationContextProvider
            session.prefersEphemeralWebBrowserSession = false
            self.webAuthenticationSession = session

            if !session.start() {
                continuation.resume(throwing: SMARTAuthError.missingWindow)
            }
        }
    }

    private func authorizationResponse(from callbackURL: URL) throws -> (code: String, state: String) {
        guard let components = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false) else {
            throw SMARTAuthError.invalidAuthorizationResponse
        }

        let queryItems = components.queryItems ?? []

        if let error = queryItems.first(where: { $0.name == "error" })?.value {
            let description = queryItems.first(where: { $0.name == "error_description" })?.value
            let message = description.map { "\($0) (\(error))" } ?? error
            throw SMARTAuthError.authorizationFailed(message)
        }

        guard
            let code = queryItems.first(where: { $0.name == "code" })?.value,
            let state = queryItems.first(where: { $0.name == "state" })?.value
        else {
            throw SMARTAuthError.invalidAuthorizationResponse
        }

        return (code, state)
    }

    private func exchangeAuthorizationCode(
        _ code: String,
        codeVerifier: String,
        configuration: SMARTAppConfiguration,
        wellKnown: SMARTWellKnownConfiguration
    ) async throws -> SMARTTokenResponse {
        let body = [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": configuration.redirectURI.absoluteString,
            "client_id": configuration.clientID,
            "code_verifier": codeVerifier
        ]
        return try await tokenRequest(
            urlString: wellKnown.token_endpoint,
            formBody: body
        )
    }

    private func refreshAccessToken(
        _ refreshToken: String,
        configuration: SMARTAppConfiguration,
        wellKnown: SMARTWellKnownConfiguration
    ) async throws -> SMARTTokenResponse {
        let body = [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": configuration.clientID
        ]
        return try await tokenRequest(
            urlString: wellKnown.token_endpoint,
            formBody: body
        )
    }

    private func tokenRequest(urlString: String, formBody: [String: String]) async throws -> SMARTTokenResponse {
        guard let url = URL(string: urlString) else {
            throw SMARTAuthError.invalidAuthorizationURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = formBody
            .map { key, value in
                "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value)"
            }
            .joined(separator: "&")
            .data(using: .utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "No response body"
            throw URLError(.badServerResponse, userInfo: [
                NSLocalizedDescriptionKey: "SMART token request failed: \(body)"
            ])
        }
        return try JSONDecoder().decode(SMARTTokenResponse.self, from: data)
    }

    private func codeChallenge(for verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return Data(digest).base64URLEncodedString()
    }

    private func randomURLSafeString(length: Int = 43) -> String {
        let bytes = (0 ..< length).map { _ in UInt8.random(in: 0 ... 255) }
        return Data(bytes).base64URLEncodedString()
    }
}

private extension Data {
    func base64URLEncodedString() -> String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

// ── Minimal FHIR bundle + resource models ──────────────────────────────────
struct FHIRBundle: Decodable {
    let resourceType: String
    let total:        Int?
    let entry:        [FHIREntry]?
    let link:         [FHIRBundleLink]?
}

struct FHIREntry: Decodable {
    let resource: FHIRResource?
}

struct FHIRBundleLink: Decodable {
    let relation: String?
    let url: String?
}

struct SMARTPatientPage {
    let patients: [SMARTPatient]
    let total: Int?
    let nextPageURL: URL?
}

struct FHIRResource: Decodable {
    let resourceType:     String
    let id:               String?

    // Patient fields
    let name:             [FHIRHumanName]?
    let birthDate:        String?
    let gender:           String?
    let deceasedBoolean:  Bool?
    let deceasedDateTime: String?
    let identifier:       [FHIRIdentifier]?
    let communication:    [FHIRPatientCommunication]?
    let generalPractitioner: [FHIRReference]?
    let `extension`:      [FHIRResourceExtension]?

    // Condition fields
    let code:             FHIRCodeableConcept?
    let clinicalStatus:   FHIRCodeableConcept?
    let subject:          FHIRReference?
    let verificationStatus: FHIRCodeableConcept?
    let criticality:      String?
    let patient:          FHIRReference?
    let reaction:         [FHIRAllergyReaction]?

    // Encounter fields
    let encounterClass:   FHIRCoding?
    let type:             [FHIRCodeableConcept]?
    let period:           FHIRPeriod?
    let reasonCode:       [FHIRCodeableConcept]?

    // MedicationRequest fields
    let medicationCodeableConcept: FHIRCodeableConcept?
    let status:           String?
    let dosageInstruction:[FHIRDosage]?

    enum CodingKeys: String, CodingKey {
        case resourceType
        case id
        case name
        case birthDate
        case gender
        case deceasedBoolean
        case deceasedDateTime
        case identifier
        case communication
        case generalPractitioner
        case `extension`
        case code
        case clinicalStatus
        case subject
        case verificationStatus
        case criticality
        case patient
        case reaction
        case encounterClass = "class"
        case type
        case period
        case reasonCode
        case medicationCodeableConcept
        case status
        case dosageInstruction
    }
}

struct FHIRHumanName: Decodable {
    let use:    String?
    let family: String?
    let given:  [String]?

    var display: String {
        let first = given?.first ?? ""
        let last  = family ?? ""
        return "\(first) \(last)".trimmingCharacters(in: .whitespaces)
    }
}

struct FHIRIdentifier: Decodable {
    let system: String?
    let value:  String?
}

struct FHIRCodeableConcept: Decodable {
    let text:   String?
    let coding: [FHIRCoding]?

    var display: String {
        text ?? coding?.first?.display ?? coding?.first?.code ?? "Unknown"
    }
}

struct FHIRCoding: Decodable {
    let system:  String?
    let code:    String?
    let display: String?
}

struct FHIRReference: Decodable {
    let reference: String?
    let display: String?
}

struct FHIRDosage: Decodable {
    let text: String?
}

struct FHIRPatientCommunication: Decodable {
    let language: FHIRCodeableConcept?
    let preferred: Bool?
}

struct FHIRResourceExtension: Decodable {
    let url: String?
    let valueCodeableConcept: FHIRCodeableConcept?
}

struct FHIRAllergyReaction: Decodable {
    let manifestation: [FHIRCodeableConcept]?
}

struct FHIRPeriod: Decodable {
    let start: String?
    let end: String?
}

// ── Friendly view models ───────────────────────────────────────────────────
struct SMARTPatient: Identifiable, Codable, Hashable {
    let id:        String
    let name:      String
    let birthDate: String?
    let gender:    String?
    let deceasedDateTime: String?
    let isDeceased: Bool
    let mrn:       String?
    let firstName: String
    let lastName:  String
    let preferredLanguage: String?
    let generalPractitionerID: String?
}

struct SMARTPractitioner: Identifiable {
    let id: String
    let name: String
}

@Observable
final class SMARTPractitionerDirectory {
    static let shared = SMARTPractitionerDirectory()

    private(set) var namesByID: [String: String] = [:]
    private var hasLoaded = false
    private var isLoading = false

    private init() {}

    func displayName(for id: String?) -> String? {
        guard let id, !id.isEmpty else { return nil }
        return namesByID[id]
    }

    func preload() async {
        guard !hasLoaded, !isLoading else { return }
        isLoading = true
        defer { isLoading = false }

        do {
            let practitioners = try await SMARTClient.shared.fetchPractitioners()
            store(practitioners)
            hasLoaded = true
        } catch {
            hasLoaded = false
        }
    }

    func store(_ practitioners: [SMARTPractitioner]) {
        for practitioner in practitioners {
            namesByID[practitioner.id] = practitioner.name
        }
    }
}

struct SMARTCondition: Identifiable {
    let id:       String
    let patientId: String?
    let name:     String
    let code:     String?
    let status:   String?
}

struct SMARTAllergy: Identifiable {
    let id:          String
    let patientId:   String?
    let substance:   String
    let reaction:    String?
    let criticality: String?
}

struct SMARTEncounter: Identifiable {
    let id:          String
    let patientId:   String?
    let visitType:   String
    let visitDate:   String?
    let complaint:   String?
    let status:      String
    let classCode:   String?
}

struct SMARTMedication: Identifiable {
    let id:       String
    let patientId: String?
    let name:     String
    let code:     String?
    let status:   String?
    let dose:     String?
}

// ── SMART FHIR client ──────────────────────────────────────────────────────
class SMARTClient {
    static let shared = SMARTClient()
    let authSession = SMARTAuthSession.shared

    private func request(_ path: String) -> URLRequest {
        guard let url = authSession.url(forFHIRPath: path) else {
            preconditionFailure("SMART FHIR base URL is not configured. Update Secrets.plist.")
        }
        return request(for: url)
    }

    private func request(for url: URL) -> URLRequest {
        var req = URLRequest(url: url)
        req.setValue("application/fhir+json", forHTTPHeaderField: "Accept")
        return req
    }

    private func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        var request = request
        if let authorizationHeader = try await authSession.authorizationHeader() {
            request.setValue(authorizationHeader, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response, data: data)
        return (data, response)
    }

    private func validate(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse,
              (200 ..< 300).contains(http.statusCode) else {
            let body = String(data: data, encoding: .utf8) ?? "No response body"
            throw URLError(.badServerResponse, userInfo: [
                NSLocalizedDescriptionKey: "FHIR server error: \(body)"
            ])
        }
    }

    func fetchPatients() async throws -> [SMARTPatient] {
        try await fetchPatientsPage().patients
    }

    func fetchPatientsPage(nextPageURL: URL? = nil, count: Int = 30) async throws -> SMARTPatientPage {
        let pageRequest = if let nextPageURL {
            request(for: nextPageURL)
        } else {
            request("/Patient?_count=\(count)&_sort=family")
        }

        let (data, _) = try await data(for: pageRequest)
        let bundle = try JSONDecoder().decode(FHIRBundle.self, from: data)
        let patients = (bundle.entry ?? []).compactMap { entry -> SMARTPatient? in
            guard let r = entry.resource, r.resourceType == "Patient",
                  r.id != nil else { return nil }
            return makePatient(from: r)
        }

        let nextPageURL = bundle.link?
            .first(where: { $0.relation == "next" })?
            .url
            .flatMap(URL.init(string:))

        return SMARTPatientPage(
            patients: patients,
            total: bundle.total,
            nextPageURL: nextPageURL
        )
    }

    func fetchPatient(patientId: String) async throws -> SMARTPatient {
        let (data, response) = try await data(
            for: request("/Patient/\(patientId)"))
        try validate(response, data: data)
        let resource = try JSONDecoder().decode(FHIRResource.self, from: data)
        return makePatient(from: resource)
    }

    func createPatient(_ patient: SMARTPatientCreate) async throws -> SMARTPatient {
        var createRequest = request("/Patient")
        createRequest.httpMethod = "POST"
        createRequest.setValue("application/fhir+json", forHTTPHeaderField: "Content-Type")
        createRequest.httpBody = try JSONSerialization.data(withJSONObject: patientResourceBody(
            firstName: patient.firstName,
            lastName: patient.lastName,
            birthDate: patient.birthDate,
            gender: patient.gender,
            preferredLanguage: patient.preferredLanguage,
            generalPractitionerID: patient.generalPractitionerID
        ))

        let (createdData, createdResponse) = try await data(for: createRequest)
        try validate(createdResponse, data: createdData)
        let createdResource = try JSONDecoder().decode(FHIRResource.self, from: createdData)
        return makePatient(from: createdResource)
    }

    func fetchPractitioners() async throws -> [SMARTPractitioner] {
        let (data, _) = try await data(
            for: request("/Practitioner?_count=100&_sort=family"))
        let bundle = try JSONDecoder().decode(FHIRBundle.self, from: data)
        let practitioners = (bundle.entry ?? []).compactMap { entry -> SMARTPractitioner? in
            guard let r = entry.resource, r.resourceType == "Practitioner",
                  let id = r.id else { return nil }
            let officialName = r.name?.first(where: { $0.use == "official" }) ?? r.name?.first
            return SMARTPractitioner(
                id: id,
                name: officialName?.display ?? "Unknown Practitioner"
            )
        }
        SMARTPractitionerDirectory.shared.store(practitioners)
        return practitioners
    }

    func updatePatient(_ patient: SMARTPatientUpdate) async throws -> SMARTPatient {
        let (existingData, existingResponse) = try await data(
            for: request("/Patient/\(patient.id)"))
        try validate(existingResponse, data: existingData)

        guard var resource = try JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }

        resource.merge(patientResourceBody(
            firstName: patient.firstName,
            lastName: patient.lastName,
            birthDate: patient.birthDate,
            gender: patient.gender,
            preferredLanguage: patient.preferredLanguage,
            generalPractitionerID: patient.generalPractitionerID
        )) { _, new in new }

        var updateRequest = request("/Patient/\(patient.id)")
        updateRequest.httpMethod = "PUT"
        updateRequest.setValue("application/fhir+json", forHTTPHeaderField: "Content-Type")
        updateRequest.httpBody = try JSONSerialization.data(withJSONObject: resource)

        let (updatedData, updateResponse) = try await data(for: updateRequest)
        try validate(updateResponse, data: updatedData)

        let updatedResource = try JSONDecoder().decode(FHIRResource.self, from: updatedData)
        return makePatient(from: updatedResource)
    }

    func deletePatient(id: String) async throws {
        var deleteRequest = request("/Patient/\(id)")
        deleteRequest.httpMethod = "DELETE"
        let (data, response) = try await data(for: deleteRequest)
        try validate(response, data: data)
    }

    private func patientResourceBody(
        firstName: String,
        lastName: String,
        birthDate: String,
        gender: String,
        preferredLanguage: String?,
        generalPractitionerID: String?
    ) -> [String: Any] {
        var resource: [String: Any] = [
            "resourceType": "Patient",
            "name": [[
                "use": "official",
                "family": lastName,
                "given": [firstName]
            ]],
            "gender": administrativeGender(from: gender),
            "birthDate": birthDate
        ]

        if let preferredLanguage, !preferredLanguage.isEmpty {
            resource["communication"] = [[
                "language": [
                    "text": preferredLanguage
                ],
                "preferred": true
            ]]
        } else {
            resource["communication"] = []
        }

        if let generalPractitionerID, !generalPractitionerID.isEmpty {
            resource["generalPractitioner"] = [[
                "reference": "Practitioner/\(generalPractitionerID)"
            ]]
        } else {
            resource["generalPractitioner"] = []
        }

        if let genderIdentity = genderIdentityExtension(from: gender) {
            resource["extension"] = [genderIdentity]
        }

        return resource
    }

    func fetchConditions(patientId: String) async throws -> [SMARTCondition] {
        let (data, _) = try await data(
            for: request("/Condition?patient=\(patientId)&_count=50"))
        let bundle = try JSONDecoder().decode(FHIRBundle.self, from: data)
        return (bundle.entry ?? []).compactMap { entry -> SMARTCondition? in
            guard let r = entry.resource, r.resourceType == "Condition",
                  r.id != nil else { return nil }
            return makeCondition(from: r)
        }
    }

    func fetchAllergies(patientId: String) async throws -> [SMARTAllergy] {
        let (data, _) = try await data(
            for: request("/AllergyIntolerance?patient=\(patientId)&_count=50"))
        let bundle = try JSONDecoder().decode(FHIRBundle.self, from: data)
        return (bundle.entry ?? []).compactMap { entry -> SMARTAllergy? in
            guard let r = entry.resource, r.resourceType == "AllergyIntolerance",
                  r.id != nil else { return nil }
            return makeAllergy(from: r)
        }
    }

    func fetchEncounters(patientId: String) async throws -> [SMARTEncounter] {
        let (data, _) = try await data(
            for: request("/Encounter?patient=\(patientId)&_count=50"))
        let bundle = try JSONDecoder().decode(FHIRBundle.self, from: data)
        return (bundle.entry ?? []).compactMap { entry -> SMARTEncounter? in
            guard let r = entry.resource, r.resourceType == "Encounter",
                  r.id != nil else { return nil }
            return makeEncounter(from: r)
        }
    }

    func fetchMedications(patientId: String) async throws -> [SMARTMedication] {
        let (data, _) = try await data(
            for: request("/MedicationRequest?patient=\(patientId)&_count=50"))
        let bundle = try JSONDecoder().decode(FHIRBundle.self, from: data)
        return (bundle.entry ?? []).compactMap { entry -> SMARTMedication? in
            guard let r = entry.resource, r.resourceType == "MedicationRequest",
                  r.id != nil else { return nil }
            return makeMedication(from: r)
        }
    }

    func createCondition(_ condition: SMARTConditionUpdate, patientId: String) async throws -> SMARTCondition {
        var createRequest = request("/Condition")
        createRequest.httpMethod = "POST"
        createRequest.setValue("application/fhir+json", forHTTPHeaderField: "Content-Type")
        createRequest.httpBody = try JSONSerialization.data(withJSONObject: conditionResourceBody(
            id: nil,
            patientId: patientId,
            name: condition.name,
            code: condition.code,
            status: condition.status
        ))

        let (createdData, createdResponse) = try await data(for: createRequest)
        try validate(createdResponse, data: createdData)
        return try conditionFromWriteResponse(
            data: createdData,
            fallbackID: condition.id,
            patientId: patientId,
            name: condition.name,
            code: condition.code,
            status: condition.status
        )
    }

    func updateCondition(_ condition: SMARTConditionUpdate) async throws -> SMARTCondition {
        let (existingData, existingResponse) = try await data(
            for: request("/Condition/\(condition.id)"))
        try validate(existingResponse, data: existingData)

        guard var resource = try JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }

        resource["code"] = makeConditionCode(name: condition.name, code: condition.code)
        resource["clinicalStatus"] = makeClinicalStatus(condition.status)
        resource["verificationStatus"] = makeVerificationStatus()

        var updateRequest = request("/Condition/\(condition.id)")
        updateRequest.httpMethod = "PUT"
        updateRequest.setValue("application/fhir+json", forHTTPHeaderField: "Content-Type")
        updateRequest.httpBody = try JSONSerialization.data(withJSONObject: resource)

        let (updatedData, updateResponse) = try await data(for: updateRequest)
        try validate(updateResponse, data: updatedData)
        return try conditionFromWriteResponse(
            data: updatedData,
            fallbackID: condition.id,
            patientId: nil,
            name: condition.name,
            code: condition.code,
            status: condition.status
        )
    }

    func deleteCondition(id: String) async throws {
        var deleteRequest = request("/Condition/\(id)")
        deleteRequest.httpMethod = "DELETE"
        let (data, response) = try await data(for: deleteRequest)
        try validate(response, data: data)
    }

    func createAllergy(_ allergy: SMARTAllergyUpdate, patientId: String) async throws -> SMARTAllergy {
        var createRequest = request("/AllergyIntolerance")
        createRequest.httpMethod = "POST"
        createRequest.setValue("application/fhir+json", forHTTPHeaderField: "Content-Type")
        createRequest.httpBody = try JSONSerialization.data(withJSONObject: allergyResourceBody(
            patientId: patientId,
            substance: allergy.substance,
            reaction: allergy.reaction,
            criticality: allergy.criticality
        ))

        let (createdData, createdResponse) = try await data(for: createRequest)
        try validate(createdResponse, data: createdData)
        return try allergyFromWriteResponse(
            data: createdData,
            fallbackID: allergy.id,
            patientId: patientId,
            substance: allergy.substance,
            reaction: allergy.reaction,
            criticality: allergy.criticality
        )
    }

    func updateAllergy(_ allergy: SMARTAllergyUpdate) async throws -> SMARTAllergy {
        let (existingData, existingResponse) = try await data(
            for: request("/AllergyIntolerance/\(allergy.id)"))
        try validate(existingResponse, data: existingData)

        guard var resource = try JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }

        resource["clinicalStatus"] = makeAllergyClinicalStatus()
        resource["verificationStatus"] = makeAllergyVerificationStatus()
        resource["criticality"] = allergy.criticality
        resource["code"] = ["text": allergy.substance]
        if let reaction = allergy.reaction, !reaction.isEmpty {
            resource["reaction"] = [[
                "manifestation": [["text": reaction]]
            ]]
        } else {
            resource.removeValue(forKey: "reaction")
        }

        var updateRequest = request("/AllergyIntolerance/\(allergy.id)")
        updateRequest.httpMethod = "PUT"
        updateRequest.setValue("application/fhir+json", forHTTPHeaderField: "Content-Type")
        updateRequest.httpBody = try JSONSerialization.data(withJSONObject: resource)

        let (updatedData, updateResponse) = try await data(for: updateRequest)
        try validate(updateResponse, data: updatedData)
        return try allergyFromWriteResponse(
            data: updatedData,
            fallbackID: allergy.id,
            patientId: nil,
            substance: allergy.substance,
            reaction: allergy.reaction,
            criticality: allergy.criticality
        )
    }

    func deleteAllergy(id: String) async throws {
        var deleteRequest = request("/AllergyIntolerance/\(id)")
        deleteRequest.httpMethod = "DELETE"
        let (data, response) = try await data(for: deleteRequest)
        try validate(response, data: data)
    }

    func createEncounter(_ encounter: SMARTEncounterUpdate, patientId: String) async throws -> SMARTEncounter {
        var createRequest = request("/Encounter")
        createRequest.httpMethod = "POST"
        createRequest.setValue("application/fhir+json", forHTTPHeaderField: "Content-Type")
        createRequest.httpBody = try JSONSerialization.data(withJSONObject: encounterResourceBody(
            patientId: patientId,
            visitType: encounter.visitType,
            visitDate: encounter.visitDate,
            complaint: encounter.complaint,
            status: encounter.status
        ))

        let (createdData, createdResponse) = try await data(for: createRequest)
        try validate(createdResponse, data: createdData)
        return try encounterFromWriteResponse(
            data: createdData,
            fallbackID: encounter.id,
            patientId: patientId,
            visitType: encounter.visitType,
            visitDate: encounter.visitDate,
            complaint: encounter.complaint,
            status: encounter.status
        )
    }

    func updateEncounter(_ encounter: SMARTEncounterUpdate) async throws -> SMARTEncounter {
        let (existingData, existingResponse) = try await data(
            for: request("/Encounter/\(encounter.id)"))
        try validate(existingResponse, data: existingData)

        guard var resource = try JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }

        resource["status"] = encounter.status
        resource["class"] = makeEncounterClass(for: encounter.visitType)
        resource["type"] = [["text": encounter.visitType]]
        resource["period"] = ["start": encounter.visitDate]
        if let complaint = encounter.complaint, !complaint.isEmpty {
            resource["reasonCode"] = [["text": complaint]]
        } else {
            resource.removeValue(forKey: "reasonCode")
        }

        var updateRequest = request("/Encounter/\(encounter.id)")
        updateRequest.httpMethod = "PUT"
        updateRequest.setValue("application/fhir+json", forHTTPHeaderField: "Content-Type")
        updateRequest.httpBody = try JSONSerialization.data(withJSONObject: resource)

        let (updatedData, updateResponse) = try await data(for: updateRequest)
        try validate(updateResponse, data: updatedData)
        return try encounterFromWriteResponse(
            data: updatedData,
            fallbackID: encounter.id,
            patientId: nil,
            visitType: encounter.visitType,
            visitDate: encounter.visitDate,
            complaint: encounter.complaint,
            status: encounter.status
        )
    }

    func deleteEncounter(id: String) async throws {
        var deleteRequest = request("/Encounter/\(id)")
        deleteRequest.httpMethod = "DELETE"
        let (data, response) = try await data(for: deleteRequest)
        try validate(response, data: data)
    }

    func createMedication(_ medication: SMARTMedicationUpdate, patientId: String) async throws -> SMARTMedication {
        var createRequest = request("/MedicationRequest")
        createRequest.httpMethod = "POST"
        createRequest.setValue("application/fhir+json", forHTTPHeaderField: "Content-Type")
        createRequest.httpBody = try JSONSerialization.data(withJSONObject: medicationResourceBody(
            patientId: patientId,
            name: medication.name,
            code: medication.code,
            dose: medication.dose,
            status: medication.status
        ))

        let (createdData, createdResponse) = try await data(for: createRequest)
        try validate(createdResponse, data: createdData)
        return try medicationFromWriteResponse(
            data: createdData,
            fallbackID: medication.id,
            patientId: patientId,
            name: medication.name,
            code: medication.code,
            dose: medication.dose,
            status: medication.status
        )
    }

    func updateMedication(_ medication: SMARTMedicationUpdate) async throws -> SMARTMedication {
        let (existingData, existingResponse) = try await data(
            for: request("/MedicationRequest/\(medication.id)"))
        try validate(existingResponse, data: existingData)

        guard var resource = try JSONSerialization.jsonObject(with: existingData) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }

        resource["status"] = medication.status
        resource["medicationCodeableConcept"] = makeMedicationCode(name: medication.name, code: medication.code)
        if let dose = medication.dose, !dose.isEmpty {
            resource["dosageInstruction"] = [["text": dose]]
        } else {
            resource.removeValue(forKey: "dosageInstruction")
        }
        if resource["intent"] == nil {
            resource["intent"] = "order"
        }

        var updateRequest = request("/MedicationRequest/\(medication.id)")
        updateRequest.httpMethod = "PUT"
        updateRequest.setValue("application/fhir+json", forHTTPHeaderField: "Content-Type")
        updateRequest.httpBody = try JSONSerialization.data(withJSONObject: resource)

        let (updatedData, updateResponse) = try await data(for: updateRequest)
        try validate(updateResponse, data: updatedData)
        return try medicationFromWriteResponse(
            data: updatedData,
            fallbackID: medication.id,
            patientId: nil,
            name: medication.name,
            code: medication.code,
            dose: medication.dose,
            status: medication.status
        )
    }

    func deleteMedication(id: String) async throws {
        var deleteRequest = request("/MedicationRequest/\(id)")
        deleteRequest.httpMethod = "DELETE"
        let (data, response) = try await data(for: deleteRequest)
        try validate(response, data: data)
    }

    private func makePatient(from resource: FHIRResource) -> SMARTPatient {
        let officialName = resource.name?.first(where: { $0.use == "official" })
                        ?? resource.name?.first
        let firstName = officialName?.given?.first ?? ""
        let lastName = officialName?.family ?? ""
        let mrn = resource.identifier?.first(where: {
            $0.system?.localizedCaseInsensitiveContains("mrn") == true ||
            $0.system?.localizedCaseInsensitiveContains("MR") == true
        })?.value
        let preferredLanguage = (resource.communication?.first(where: { $0.preferred == true }) ?? resource.communication?.first)?.language?.display
        let generalPractitionerID = resource.generalPractitioner?.first?.reference?.replacingOccurrences(of: "Practitioner/", with: "")
        let genderIdentity = resource.extension?.first(where: {
            $0.url == "http://hl7.org/fhir/StructureDefinition/patient-genderIdentity"
        })?.valueCodeableConcept?.display
        let displayGender = genderIdentity ?? resource.gender
        let deceasedDateTime = resource.deceasedDateTime
        let isDeceased = resource.deceasedBoolean == true || deceasedDateTime != nil

        return SMARTPatient(
            id: resource.id ?? UUID().uuidString,
            name: officialName?.display ?? "Unknown",
            birthDate: resource.birthDate,
            gender: displayGender,
            deceasedDateTime: deceasedDateTime,
            isDeceased: isDeceased,
            mrn: mrn,
            firstName: firstName,
            lastName: lastName,
            preferredLanguage: preferredLanguage,
            generalPractitionerID: generalPractitionerID
        )
    }

    private func makeCondition(from resource: FHIRResource) -> SMARTCondition? {
        let displayName = resource.code?.text ?? resource.code?.coding?.first?.display
        guard let displayName, !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let icdCode = resource.code?.coding?.first(where: {
            $0.system?.localizedCaseInsensitiveContains("icd") == true
        })?.code ?? resource.code?.coding?.first?.code

        return SMARTCondition(
            id: resource.id ?? UUID().uuidString,
            patientId: resource.subject?.reference?.replacingOccurrences(of: "Patient/", with: ""),
            name: displayName,
            code: icdCode,
            status: resource.clinicalStatus?.coding?.first?.code
        )
    }

    private func makeAllergy(from resource: FHIRResource) -> SMARTAllergy? {
        let substance = resource.code?.text ?? resource.code?.coding?.first?.display
        guard let substance, !substance.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        return SMARTAllergy(
            id: resource.id ?? UUID().uuidString,
            patientId: resource.patient?.reference?.replacingOccurrences(of: "Patient/", with: ""),
            substance: substance,
            reaction: resource.reaction?.first?.manifestation?.first?.display,
            criticality: resource.criticality
        )
    }

    private func makeEncounter(from resource: FHIRResource) -> SMARTEncounter? {
        let visitType = resource.type?.first?.text ?? resource.type?.first?.coding?.first?.display
        guard let visitType, !visitType.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        return SMARTEncounter(
            id: resource.id ?? UUID().uuidString,
            patientId: resource.subject?.reference?.replacingOccurrences(of: "Patient/", with: ""),
            visitType: visitType,
            visitDate: resource.period?.start,
            complaint: resource.reasonCode?.first?.text ?? resource.reasonCode?.first?.coding?.first?.display,
            status: resource.status ?? "finished",
            classCode: resource.encounterClass?.code
        )
    }

    private func makeMedication(from resource: FHIRResource) -> SMARTMedication? {
        let displayName = resource.medicationCodeableConcept?.text ?? resource.medicationCodeableConcept?.coding?.first?.display
        guard let displayName, !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }

        let rxnorm = resource.medicationCodeableConcept?.coding?.first(where: {
            $0.system?.localizedCaseInsensitiveContains("rxnorm") == true
        })?.code ?? resource.medicationCodeableConcept?.coding?.first?.code

        return SMARTMedication(
            id: resource.id ?? UUID().uuidString,
            patientId: resource.subject?.reference?.replacingOccurrences(of: "Patient/", with: ""),
            name: displayName,
            code: rxnorm,
            status: resource.status,
            dose: resource.dosageInstruction?.first?.text
        )
    }

    private func conditionFromWriteResponse(
        data: Data,
        fallbackID: String,
        patientId: String?,
        name: String,
        code: String?,
        status: String
    ) throws -> SMARTCondition {
        if let resource = try? JSONDecoder().decode(FHIRResource.self, from: data),
           let condition = makeCondition(from: resource) {
            return condition
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let returnedID = json["id"] as? String ?? fallbackID
            let returnedSubject = (json["subject"] as? [String: Any])?["reference"] as? String
            return SMARTCondition(
                id: returnedID,
                patientId: patientId ?? returnedSubject?.replacingOccurrences(of: "Patient/", with: ""),
                name: name,
                code: code,
                status: status
            )
        }

        throw URLError(.cannotParseResponse)
    }

    private func conditionResourceBody(
        id: String?,
        patientId: String,
        name: String,
        code: String?,
        status: String
    ) -> [String: Any] {
        var resource: [String: Any] = [
            "resourceType": "Condition",
            "subject": [
                "reference": "Patient/\(patientId)"
            ],
            "code": makeConditionCode(name: name, code: code),
            "clinicalStatus": makeClinicalStatus(status),
            "verificationStatus": makeVerificationStatus()
        ]

        if let id {
            resource["id"] = id
        }

        return resource
    }

    private func medicationFromWriteResponse(
        data: Data,
        fallbackID: String,
        patientId: String?,
        name: String,
        code: String?,
        dose: String?,
        status: String
    ) throws -> SMARTMedication {
        if let resource = try? JSONDecoder().decode(FHIRResource.self, from: data),
           let medication = makeMedication(from: resource) {
            return medication
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let returnedID = json["id"] as? String ?? fallbackID
            let returnedSubject = (json["subject"] as? [String: Any])?["reference"] as? String
            return SMARTMedication(
                id: returnedID,
                patientId: patientId ?? returnedSubject?.replacingOccurrences(of: "Patient/", with: ""),
                name: name,
                code: code,
                status: status,
                dose: dose
            )
        }

        throw URLError(.cannotParseResponse)
    }

    private func allergyFromWriteResponse(
        data: Data,
        fallbackID: String,
        patientId: String?,
        substance: String,
        reaction: String?,
        criticality: String
    ) throws -> SMARTAllergy {
        if let resource = try? JSONDecoder().decode(FHIRResource.self, from: data),
           let allergy = makeAllergy(from: resource) {
            return allergy
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let returnedID = json["id"] as? String ?? fallbackID
            let returnedPatient = (json["patient"] as? [String: Any])?["reference"] as? String
            return SMARTAllergy(
                id: returnedID,
                patientId: patientId ?? returnedPatient?.replacingOccurrences(of: "Patient/", with: ""),
                substance: substance,
                reaction: reaction,
                criticality: criticality
            )
        }

        throw URLError(.cannotParseResponse)
    }

    private func encounterFromWriteResponse(
        data: Data,
        fallbackID: String,
        patientId: String?,
        visitType: String,
        visitDate: String,
        complaint: String?,
        status: String
    ) throws -> SMARTEncounter {
        if let resource = try? JSONDecoder().decode(FHIRResource.self, from: data),
           let encounter = makeEncounter(from: resource) {
            return encounter
        }

        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let returnedID = json["id"] as? String ?? fallbackID
            let returnedSubject = (json["subject"] as? [String: Any])?["reference"] as? String
            return SMARTEncounter(
                id: returnedID,
                patientId: patientId ?? returnedSubject?.replacingOccurrences(of: "Patient/", with: ""),
                visitType: visitType,
                visitDate: visitDate,
                complaint: complaint,
                status: status,
                classCode: makeEncounterClassCode(for: visitType)
            )
        }

        throw URLError(.cannotParseResponse)
    }

    private func makeConditionCode(name: String, code: String?) -> [String: Any] {
        var codeableConcept: [String: Any] = ["text": name]
        if let code {
            codeableConcept["coding"] = [[
                "system": "http://hl7.org/fhir/sid/icd-10-cm",
                "code": code,
                "display": name
            ]]
        }
        return codeableConcept
    }

    private func medicationResourceBody(
        patientId: String,
        name: String,
        code: String?,
        dose: String?,
        status: String
    ) -> [String: Any] {
        var resource: [String: Any] = [
            "resourceType": "MedicationRequest",
            "status": status,
            "intent": "order",
            "subject": [
                "reference": "Patient/\(patientId)"
            ],
            "medicationCodeableConcept": makeMedicationCode(name: name, code: code)
        ]

        if let dose, !dose.isEmpty {
            resource["dosageInstruction"] = [["text": dose]]
        }

        return resource
    }

    private func makeMedicationCode(name: String, code: String?) -> [String: Any] {
        var codeableConcept: [String: Any] = ["text": name]
        if let code {
            codeableConcept["coding"] = [[
                "system": "http://www.nlm.nih.gov/research/umls/rxnorm",
                "code": code,
                "display": name
            ]]
        }
        return codeableConcept
    }

    private func allergyResourceBody(
        patientId: String,
        substance: String,
        reaction: String?,
        criticality: String
    ) -> [String: Any] {
        var resource: [String: Any] = [
            "resourceType": "AllergyIntolerance",
            "clinicalStatus": makeAllergyClinicalStatus(),
            "verificationStatus": makeAllergyVerificationStatus(),
            "criticality": criticality,
            "patient": [
                "reference": "Patient/\(patientId)"
            ],
            "code": [
                "text": substance
            ]
        ]

        if let reaction, !reaction.isEmpty {
            resource["reaction"] = [[
                "manifestation": [["text": reaction]]
            ]]
        }

        return resource
    }

    private func encounterResourceBody(
        patientId: String,
        visitType: String,
        visitDate: String,
        complaint: String?,
        status: String
    ) -> [String: Any] {
        var resource: [String: Any] = [
            "resourceType": "Encounter",
            "status": status,
            "class": makeEncounterClass(for: visitType),
            "subject": [
                "reference": "Patient/\(patientId)"
            ],
            "type": [[
                "text": visitType
            ]],
            "period": [
                "start": visitDate
            ]
        ]

        if let complaint, !complaint.isEmpty {
            resource["reasonCode"] = [[
                "text": complaint
            ]]
        }

        return resource
    }

    private func makeAllergyClinicalStatus() -> [String: Any] {
        [
            "coding": [[
                "system": "http://terminology.hl7.org/CodeSystem/allergyintolerance-clinical",
                "code": "active",
                "display": "Active"
            ]],
            "text": "Active"
        ]
    }

    private func makeAllergyVerificationStatus() -> [String: Any] {
        [
            "coding": [[
                "system": "http://terminology.hl7.org/CodeSystem/allergyintolerance-verification",
                "code": "confirmed",
                "display": "Confirmed"
            ]],
            "text": "Confirmed"
        ]
    }

    private func makeClinicalStatus(_ status: String) -> [String: Any] {
        [
            "coding": [[
                "system": "http://terminology.hl7.org/CodeSystem/condition-clinical",
                "code": status,
                "display": status.capitalized
            ]],
            "text": status.capitalized
        ]
    }

    private func makeVerificationStatus() -> [String: Any] {
        [
            "coding": [[
                "system": "http://terminology.hl7.org/CodeSystem/condition-ver-status",
                "code": "confirmed",
                "display": "Confirmed"
            ]],
            "text": "Confirmed"
        ]
    }

    private func makeEncounterClass(for visitType: String) -> [String: Any] {
        let code = makeEncounterClassCode(for: visitType)
        let display: String
        switch code {
        case "EMER":
            display = "emergency"
        case "IMP":
            display = "inpatient encounter"
        case "VR":
            display = "virtual"
        default:
            display = "ambulatory"
        }

        return [
            "system": "http://terminology.hl7.org/CodeSystem/v3-ActCode",
            "code": code,
            "display": display
        ]
    }

    private func makeEncounterClassCode(for visitType: String) -> String {
        let normalized = visitType.lowercased()
        if normalized.contains("emergency") {
            return "EMER"
        }
        if normalized.contains("inpatient") {
            return "IMP"
        }
        if normalized.contains("telehealth") || normalized.contains("virtual") {
            return "VR"
        }
        return "AMB"
    }

    private func administrativeGender(from gender: String) -> String {
        switch gender {
        case "non-binary":
            return "other"
        default:
            return gender
        }
    }

    private func genderIdentityExtension(from gender: String) -> [String: Any]? {
        guard gender == "non-binary" else { return nil }
        return [
            "url": "http://hl7.org/fhir/StructureDefinition/patient-genderIdentity",
            "valueCodeableConcept": [
                "text": "non-binary"
            ]
        ]
    }
}

struct SMARTPatientUpdate {
    let id: String
    let firstName: String
    let lastName: String
    let birthDate: String
    let gender: String
    let preferredLanguage: String?
    let generalPractitionerID: String?
}

struct SMARTPatientCreate {
    let firstName: String
    let lastName: String
    let birthDate: String
    let gender: String
    let preferredLanguage: String?
    let generalPractitionerID: String?
}

struct SMARTConditionUpdate {
    let id: String
    let name: String
    let code: String?
    let status: String
}

struct SMARTMedicationUpdate {
    let id: String
    let name: String
    let code: String?
    let dose: String?
    let status: String
}

struct SMARTAllergyUpdate {
    let id: String
    let substance: String
    let reaction: String?
    let criticality: String
}

struct SMARTEncounterUpdate {
    let id: String
    let visitType: String
    let visitDate: String
    let complaint: String?
    let status: String
}
