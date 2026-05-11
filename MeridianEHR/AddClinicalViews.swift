import SwiftUI

struct AddAllergyView: View {
    let patientId: String
    @Environment(\.dismiss) private var dismiss

    @State private var substance = ""
    @State private var reaction = ""
    @State private var criticality = "low"
    @State private var isSaving = false
    @State private var saveError: String? = nil

    private let criticalities = ["high", "low", "unable-to-assess"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Allergy details") {
                    TextField("Substance", text: $substance)
                    TextField("Reaction", text: $reaction)
                    Picker("Severity", selection: $criticality) {
                        Text("High / Severe").tag("high")
                        Text("Low / Mild").tag("low")
                        Text("Unable to assess").tag("unable-to-assess")
                    }
                }

                if let err = saveError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("Add Allergy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .disabled(substance.isEmpty)
                            .fontWeight(.semibold)
                    }
                }
            }
        }
    }

    private func save() async {
        isSaving = true
        saveError = nil

        let payload = NewAllergy(
            id: UUID().uuidString,
            patient_id: patientId,
            substance: substance,
            reaction: reaction.isEmpty ? nil : reaction,
            criticality: criticality,
            source: "patient",
            recorded_at: ISO8601DateFormatter().string(from: Date())
        )

        do {
            try await APIClient.shared.post(
                "/clinical",
                body: AllergyPayload(
                    medications: [],
                    allergies: [payload],
                    conditions: []
                )
            )
            dismiss()
        } catch {
            saveError = "Save failed. Is the Flask server running?"
            isSaving = false
        }
    }
}

struct AddEncounterView: View {
    let patientId: String
    @Environment(\.dismiss) private var dismiss

    @State private var visitType = ""
    @State private var visitDate = Date()
    @State private var complaint = ""
    @State private var duration = ""
    @State private var severity = ""
    @State private var notes = ""
    @State private var providerId = ""
    @State private var providers: [Provider] = []
    @State private var providerPreferences = ProviderPreferences.shared
    @State private var isSaving = false
    @State private var saveError: String? = nil

    private let visitTypes = [
        "primary-care", "emergency", "specialist",
        "telehealth", "inpatient", "follow-up"
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section("Encounter details") {
                    Picker("Visit type", selection: $visitType) {
                        Text("— Select —").tag("")
                        ForEach(visitTypes, id: \.self) { type in
                            Text(type.replacingOccurrences(of: "-", with: " ").capitalized)
                                .tag(type)
                        }
                    }

                    DatePicker(
                        "Date of visit",
                        selection: $visitDate,
                        displayedComponents: .date
                    )

                    if providers.isEmpty {
                        Text("No providers registered")
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    } else {
                        Picker("Provider", selection: $providerId) {
                            Text("None").tag("")
                            ForEach(providers) { provider in
                                Text("Dr. \(provider.first_name) \(provider.last_name)")
                                    .tag(provider.id)
                            }
                        }
                    }
                }

                Section("Clinical notes") {
                    TextField("Chief complaint", text: $complaint)
                    TextField("Duration", text: $duration, prompt: Text("e.g. 30 min, 3 days"))
                    TextField("Acuity (1–10)", text: $severity)
                        .keyboardType(.numberPad)
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(4...8)
                }

                if let err = saveError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("Add Encounter")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save") { Task { await save() } }
                            .fontWeight(.semibold)
                    }
                }
            }
            .task { await loadProviders() }
        }
    }

    private func loadProviders() async {
        providers = (try? await APIClient.shared.get("/providers")) ?? []
        providerPreferences.applyDefaultProviderIfNeeded(
            currentID: &providerId,
            providers: providers
        )
    }

    private func save() async {
        isSaving = true
        saveError = nil

        let dateFormatter = DateFormatter()
        dateFormatter.dateFormat = "yyyy-MM-dd"

        let payload = NewVisit(
            id: UUID().uuidString,
            patient_id: patientId,
            provider_id: providerId.isEmpty ? nil : providerId,
            visit_type: visitType.isEmpty ? nil : visitType,
            visit_date: dateFormatter.string(from: visitDate),
            chief_complaint: complaint.isEmpty ? nil : complaint,
            duration: duration.isEmpty ? nil : duration,
            severity: Int(severity),
            notes: notes.isEmpty ? nil : notes,
            status: "finished"
        )

        do {
            try await APIClient.shared.post("/visits", body: payload)
            dismiss()
        } catch {
            saveError = "Save failed. Is the Flask server running?"
            isSaving = false
        }
    }
}

struct NewAllergy: Encodable {
    let id: String
    let patient_id: String
    let substance: String
    let reaction: String?
    let criticality: String
    let source: String
    let recorded_at: String
}

struct AllergyPayload: Encodable {
    let medications: [String]
    let allergies: [NewAllergy]
    let conditions: [String]
}

struct NewVisit: Encodable {
    let id: String
    let patient_id: String
    let provider_id: String?
    let visit_type: String?
    let visit_date: String
    let chief_complaint: String?
    let duration: String?
    let severity: Int?
    let notes: String?
    let status: String
}
