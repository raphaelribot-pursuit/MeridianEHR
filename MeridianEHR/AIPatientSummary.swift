//
//  AIPatientSummary.swift
//  MeridianEHR
//
//  Created by Max Phoenix on 5/6/26.
//


//
//  AIPatientSummary.swift
//  MeridianEHR
//
//  AI-powered patient summary feature:
//    • AIPatientSummaryService  — Anthropic API call + prompt builder
//    • PatientSummaryBar        — collapsible summary UI card
//

import SwiftUI

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Service
// ─────────────────────────────────────────────────────────────────────────────

enum AIPatientSummaryError: LocalizedError {
    case missingAPIKey
    case requestFailed(String)
    case emptyResponse

    var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "Anthropic API key is missing from Secrets.plist."
        case .requestFailed(let msg):
            return "Summary request failed: \(msg)"
        case .emptyResponse:
            return "The model returned an empty response."
        }
    }
}

// ── Minimal Anthropic response models ─────────────────────────────────────

private struct AnthropicResponse: Decodable {
    let content: [AnthropicContentBlock]
}

private struct AnthropicContentBlock: Decodable {
    let type: String
    let text: String?
}

// ── Service ────────────────────────────────────────────────────────────────

final class AIPatientSummaryService {
    static let shared = AIPatientSummaryService()
    private init() {}
    
    // ── Persistence ────────────────────────────────────────────────────────
    private func cacheKey(for patientId: String) -> String {
        "ai_summary_\(patientId)"
    }

    func cachedSummary(for patientId: String) -> String? {
        UserDefaults.standard.string(forKey: cacheKey(for: patientId))
    }

    private func cacheSummary(_ text: String, for patientId: String) {
        UserDefaults.standard.set(text, forKey: cacheKey(for: patientId))
    }

    private var apiKey: String {
        guard
            let path  = Bundle.main.path(forResource: "Secrets", ofType: "plist"),
            let plist = NSDictionary(contentsOfFile: path),
            let value = plist["AnthropicAPIKey"] as? String,
            !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return ""
        }
        return value
    }

    func generateSummary(
        patient:     SMARTPatient,
        medications: [SMARTMedication],
        conditions:  [SMARTCondition],
        allergies:   [SMARTAllergy],
        encounters:  [SMARTEncounter]
    ) async throws -> String {
        let key = apiKey
        guard !key.isEmpty else { throw AIPatientSummaryError.missingAPIKey }

        let prompt = buildPrompt(
            patient:     patient,
            medications: medications,
            conditions:  conditions,
            allergies:   allergies,
            encounters:  encounters
        )

        var request = URLRequest(
            url: URL(string: "https://api.anthropic.com/v1/messages")!
        )
        request.httpMethod = "POST"
        request.setValue(key,               forHTTPHeaderField: "x-api-key")
        request.setValue("2023-06-01",      forHTTPHeaderField: "anthropic-version")
        request.setValue("application/json",forHTTPHeaderField: "Content-Type")

        let body: [String: Any] = [
            "model":      "claude-sonnet-4-20250514",
            "max_tokens": 300,
            "messages": [
                ["role": "user", "content": prompt]
            ]
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)

        if let http = response as? HTTPURLResponse, http.statusCode != 200 {
            let body = String(data: data, encoding: .utf8) ?? "no body"
            throw AIPatientSummaryError.requestFailed("HTTP \(http.statusCode): \(body)")
        }

        let decoded = try JSONDecoder().decode(AnthropicResponse.self, from: data)
        guard let text = decoded.content.first(where: { $0.type == "text" })?.text,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw AIPatientSummaryError.emptyResponse
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        cacheSummary(trimmed, for: patient.id)
        return trimmed
    }

    // ── Prompt builder ─────────────────────────────────────────────────────

    private func buildPrompt(
        patient:     SMARTPatient,
        medications: [SMARTMedication],
        conditions:  [SMARTCondition],
        allergies:   [SMARTAllergy],
        encounters:  [SMARTEncounter]
    ) -> String {
        let age = ageString(from: patient.birthDate)

        // Medications
        let medLines = medications.isEmpty
            ? "None on record"
            : medications.prefix(8).map { med in
                var line = "• \(med.name)"
                if let dose = med.dose { line += " (\(dose))" }
                if let code = med.code { line += " [RxNorm \(code)]" }
                return line
              }.joined(separator: "\n")

        // Conditions
        let condLines = conditions.isEmpty
            ? "None on record"
            : conditions.prefix(8).map { cond in
                var line = "• \(cond.name)"
                if let status = cond.status { line += " — \(status)" }
                if let code   = cond.code   { line += " [ICD-11 \(code)]" }
                return line
              }.joined(separator: "\n")

        // Allergies
        let allergyLines = allergies.isEmpty
            ? "None on record"
            : allergies.prefix(6).map { a in
                var line = "• \(a.substance)"
                if let reaction     = a.reaction     { line += ": \(reaction)" }
                if let criticality  = a.criticality  { line += " (\(criticality))" }
                return line
              }.joined(separator: "\n")

        // Encounters — most recent 3
        let encLines = encounters.isEmpty
            ? "None on record"
            : encounters.prefix(3).map { enc in
                var line = "• \(enc.visitType)"
                if let date      = enc.visitDate  { line += " on \(String(date.prefix(10)))" }
                if let complaint = enc.complaint  { line += " — \(complaint)" }
                return line
              }.joined(separator: "\n")

        return """
        You are a clinical documentation assistant embedded in Meridian EHR. \
        Write a concise patient summary for a clinician in 150 words or fewer. \
        Use clinical tone. State only facts present in the data below. \
        Do not speculate or add information not provided. \
        Do not include a heading or title — begin directly with the summary text.

        PATIENT
        Name: \(patient.name)
        Age: \(age)
        Gender: \(patient.gender?.capitalized ?? "Not recorded")
        DOB: \(patient.birthDate ?? "Not recorded")
        Language: \(patient.preferredLanguage ?? "Not recorded")
        Deceased: \(patient.isDeceased ? "Yes" : "No")

        ACTIVE MEDICATIONS (\(medications.count))
        \(medLines)

        CONDITIONS (\(conditions.count))
        \(condLines)

        ALLERGIES (\(allergies.count))
        \(allergyLines)

        RECENT ENCOUNTERS (\(encounters.count))
        \(encLines)
        """
    }

    private func ageString(from birthDate: String?) -> String {
        guard let birthDate else { return "Unknown" }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        guard let date = formatter.date(from: birthDate) else { return "Unknown" }
        let years = Calendar.current.dateComponents([.year], from: date, to: Date()).year ?? 0
        return "\(years)y"
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Summary Bar
// ─────────────────────────────────────────────────────────────────────────────

struct PatientSummaryBar: View {
    let patient:      SMARTPatient
    let medications:  [SMARTMedication]
    let conditions:   [SMARTCondition]
    let allergies:    [SMARTAllergy]
    let encounters:   [SMARTEncounter]
    @Binding var autoGenerate: Bool

    @State private var summaryText:  String? = nil
    @State private var isGenerating  = false
    @State private var errorMessage: String? = nil
    @State private var isExpanded    = true

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // ── Header row ─────────────────────────────────────────────────
            HStack(spacing: 10) {
                // AI badge
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.semibold))
                    Text("AI Summary")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    LinearGradient(
                        colors: [Color.purple, Color.indigo],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    in: Capsule()
                )

                Text("· Meridian Clinical Assistant")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                // Collapse / expand toggle — only when summary exists
                if summaryText != nil {
                    Button {
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                            isExpanded.toggle()
                        }
                    } label: {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }

                // Regenerate / Generate button
                Button {
                    Task { await generate() }
                } label: {
                    if isGenerating {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.purple)
                    } else {
                        Label(
                            summaryText == nil ? "Generate" : "Regenerate",
                            systemImage: summaryText == nil ? "sparkles" : "arrow.clockwise"
                        )
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.purple)
                    }
                }
                .disabled(isGenerating)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            // ── Body ───────────────────────────────────────────────────────
            if isExpanded {
                Divider()
                    .padding(.horizontal, 16)

                Group {
                    if isGenerating {
                        generatingPlaceholder
                    } else if let error = errorMessage {
                        errorView(error)
                    } else if let summary = summaryText {
                        summaryView(summary)
                    } else {
                        emptyPrompt
                    }
                }
                .padding(16)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(
                    LinearGradient(
                        colors: [Color.purple.opacity(0.35), Color.indigo.opacity(0.20)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
        )
        .shadow(color: Color.purple.opacity(0.06), radius: 12, y: 4)
        .animation(.spring(response: 0.35, dampingFraction: 0.8), value: isExpanded)
        .animation(.easeInOut(duration: 0.2), value: isGenerating)
        .onAppear {
            if summaryText == nil {
                summaryText = AIPatientSummaryService.shared.cachedSummary(for: patient.id)
            }
        }
        .task(id: autoGenerate) {
            guard autoGenerate, summaryText == nil else { return }
            await generate()
        }
    }

    // ── Sub-views ──────────────────────────────────────────────────────────

    private var emptyPrompt: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .foregroundStyle(.purple.opacity(0.5))
            Text("Tap Generate to produce a 150-word AI clinical summary of this chart.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var generatingPlaceholder: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(.purple)
                Text("Reading chart and generating summary…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            // Shimmer placeholder lines
            VStack(alignment: .leading, spacing: 7) {
                ForEach([0.95, 0.88, 0.75, 0.60], id: \.self) { width in
                    RoundedRectangle(cornerRadius: 4)
                        .fill(Color.secondary.opacity(0.12))
                        .frame(maxWidth: .infinity)
                        .frame(height: 10)
                        .frame(maxWidth: UIScreen.main.bounds.width * width,
                               alignment: .leading)
                }
            }
            .padding(.top, 4)
        }
    }

    @ViewBuilder
    private func summaryView(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)

            // Word count + disclaimer
            HStack(spacing: 6) {
                Text("\(wordCount(text)) words")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Text("·")
                    .foregroundStyle(.tertiary)
                Text("AI-generated. Verify against source record.")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private func errorView(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.orange)
                .font(.subheadline)
            VStack(alignment: .leading, spacing: 4) {
                Text("Could not generate summary")
                    .font(.subheadline.weight(.medium))
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // ── Generation ─────────────────────────────────────────────────────────

    private func generate() async {
        isGenerating = true
        errorMessage = nil
        withAnimation { isExpanded = true }

        do {
            let text = try await AIPatientSummaryService.shared.generateSummary(
                patient:     patient,
                medications: medications,
                conditions:  conditions,
                allergies:   allergies,
                encounters:  encounters
            )
            await MainActor.run {
                summaryText  = text
                isGenerating = false
            }
        } catch {
            await MainActor.run {
                errorMessage = (error as? LocalizedError)?.errorDescription
                           ?? error.localizedDescription
                isGenerating = false
            }
        }
    }

    private func wordCount(_ text: String) -> Int {
        text.components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }.count
    }
}
