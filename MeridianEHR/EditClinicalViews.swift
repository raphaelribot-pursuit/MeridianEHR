//
//  EditClinicalViews.swift
//  MeridianEHR
//

import SwiftUI

// ── Edit Patient ───────────────────────────────────────────────────────────
struct EditPatientView: View {
    let patient:  Patient
    let onSave:   () async -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var firstName          = ""
    @State private var lastName           = ""
    @State private var dob                = Date()
    @State private var sex                = "unknown"
    @State private var bloodType          = ""
    @State private var language           = ""
    @State private var selectedProviderId = ""
    @State private var providers:         [Provider] = []
    @State private var isSaving           = false
    @State private var saveError:         String? = nil

    private let sexOptions       = ["male", "female", "non-binary", "other", "unknown"]
    private let bloodTypeOptions = ["", "A+", "A-", "B+", "B-", "AB+", "AB-", "O+", "O-"]

    var body: some View {
        NavigationStack {
            Form {
                Section("Identity") {
                    TextField("First name", text: $firstName)
                    TextField("Last name",  text: $lastName)
                }

                Section("Demographics") {
                    DatePicker(
                        "Date of birth",
                        selection: $dob,
                        in: ...Date(),
                        displayedComponents: .date
                    )
                    Picker("Sex", selection: $sex) {
                        ForEach(sexOptions, id: \.self) {
                            Text($0.capitalized).tag($0)
                        }
                    }
                    Picker("Blood type", selection: $bloodType) {
                        Text("Unknown").tag("")
                        ForEach(bloodTypeOptions.dropFirst(), id: \.self) {
                            Text($0).tag($0)
                        }
                    }
                    TextField("Preferred language", text: $language)
                }

                Section("Assigned provider") {
                    if providers.isEmpty {
                        Text("No providers registered")
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    } else {
                        Picker("Provider", selection: $selectedProviderId) {
                            Text("None").tag("")
                            ForEach(providers) { pv in
                                Text("Dr. \(pv.first_name) \(pv.last_name)\(pv.specialty.map { " · \($0)" } ?? "")")
                                    .tag(pv.id)
                            }
                        }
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
            .navigationTitle("Edit Patient")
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
                            .disabled(firstName.isEmpty || lastName.isEmpty)
                            .fontWeight(.semibold)
                    }
                }
            }
            .task { await loadProviders() }
            .onAppear { populate() }
        }
    }

    private func populate() {
        firstName          = patient.first_name
        lastName           = patient.last_name
        sex                = patient.sex        ?? "unknown"
        bloodType          = patient.blood_type ?? ""
        language           = patient.preferred_language ?? ""
        selectedProviderId = patient.provider_id ?? ""

        if let dobStr = patient.date_of_birth {
            let fmt        = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd"
            dob = fmt.date(from: dobStr) ?? Date()
        }
    }

    private func loadProviders() async {
        providers = (try? await APIClient.shared.get("/providers")) ?? []
    }

    private func save() async {
        isSaving  = true
        saveError = nil

        let fmt        = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"

        let payload: [String: Any?] = [
            "first_name":         firstName,
            "last_name":          lastName,
            "date_of_birth":      fmt.string(from: dob),
            "sex":                sex,
            "blood_type":         bloodType.isEmpty ? nil : bloodType,
            "preferred_language": language.isEmpty  ? nil : language,
            "provider_id":        selectedProviderId.isEmpty ? nil : selectedProviderId
        ]

        do {
            try await APIClient.shared.patch("/patients/\(patient.id)", body: payload)
            await onSave()
            dismiss()
        } catch {
            saveError = "Save failed. Is the Flask server running?"
            isSaving  = false
        }
    }
}

// ── Edit Allergy ───────────────────────────────────────────────────────────
struct EditAllergyView: View {
    let allergy: Allergy
    let onSave:  () async -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var substance    = ""
    @State private var reaction     = ""
    @State private var criticality  = "low"
    @State private var isSaving     = false
    @State private var saveError:   String? = nil

    private let criticalities = ["high", "low", "unable-to-assess"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Substance", text: $substance)
                        .font(.subheadline)
                    TextField("Reaction", text: $reaction)
                        .font(.subheadline)
                    Picker("Severity", selection: $criticality) {
                        Text("High / Severe").tag("high")
                        Text("Low / Mild").tag("low")
                        Text("Unable to assess").tag("unable-to-assess")
                    }
                } header: {
                    Text("Allergy details")
                }

                if let err = saveError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("Edit Allergy")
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
            .onAppear {
                substance   = allergy.substance
                reaction    = allergy.reaction    ?? ""
                criticality = allergy.criticality
            }
        }
    }

    private func save() async {
        isSaving  = true
        saveError = nil
        let payload: [String: Any?] = [
            "substance":   substance,
            "reaction":    reaction.isEmpty ? nil : reaction,
            "criticality": criticality
        ]
        do {
            try await APIClient.shared.patch("/allergies/\(allergy.id)", body: payload)
            await onSave()
            dismiss()
        } catch {
            saveError = "Save failed. Is the Flask server running?"
            isSaving  = false
        }
    }
}

// ── Edit Visit ─────────────────────────────────────────────────────────────
struct EditVisitView: View {
    let visit:   Visit
    let onSave:  () async -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var visitType   = ""
    @State private var visitDate   = Date()
    @State private var complaint   = ""
    @State private var duration    = ""
    @State private var severity    = ""
    @State private var notes       = ""
    @State private var providerId  = ""
    @State private var providers:  [Provider] = []
    @State private var providerPreferences = ProviderPreferences.shared
    @State private var isSaving    = false
    @State private var saveError:  String? = nil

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
                        ForEach(visitTypes, id: \.self) { t in
                            Text(t.replacingOccurrences(of: "-", with: " ").capitalized)
                                .tag(t)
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
                            ForEach(providers) { pv in
                                Text("Dr. \(pv.first_name) \(pv.last_name)")
                                    .tag(pv.id)
                            }
                        }
                    }
                }

                Section("Clinical notes") {
                    TextField("Chief complaint", text: $complaint)
                        .font(.subheadline)
                    TextField("Duration", text: $duration, prompt: Text("e.g. 30 min, 3 days"))
                        .font(.subheadline)
                    TextField("Acuity (1–10)", text: $severity)
                        .font(.subheadline)
                        .keyboardType(.numberPad)
                    TextField("Notes", text: $notes, axis: .vertical)
                        .font(.subheadline)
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
            .navigationTitle("Edit Encounter")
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
            .onAppear { populate() }
        }
    }

    private func populate() {
        visitType = visit.visit_type    ?? ""
        complaint = visit.chief_complaint ?? ""
        notes     = visit.notes         ?? ""
        duration  = visit.duration      ?? ""
        severity  = visit.severity.map { String($0) } ?? ""
        providerId = visit.provider_id  ?? ""

        if let dateStr = visit.visit_date {
            let fmt        = DateFormatter()
            fmt.dateFormat = "yyyy-MM-dd"
            visitDate = fmt.date(from: dateStr) ?? Date()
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
        isSaving  = true
        saveError = nil

        let fmt        = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"

        let payload: [String: Any?] = [
            "visit_type":      visitType.isEmpty  ? nil : visitType,
            "visit_date":      fmt.string(from: visitDate),
            "chief_complaint": complaint.isEmpty  ? nil : complaint,
            "duration":        duration.isEmpty   ? nil : duration,
            "severity":        severity.isEmpty   ? nil : severity,
            "notes":           notes.isEmpty      ? nil : notes,
            "provider_id":     providerId.isEmpty ? nil : providerId
        ]

        do {
            try await APIClient.shared.patch("/visits/\(visit.id)", body: payload)
            await onSave()
            dismiss()
        } catch {
            saveError = "Save failed. Is the Flask server running?"
            isSaving  = false
        }
    }
}

// ── Edit Medication ────────────────────────────────────────────────────────
struct EditMedicationView: View {
    let med:    Medication
    let onSave: () async -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var medName      = ""
    @State private var rxcui:       String? = nil
    @State private var dose         = ""
    @State private var status       = "active"
    @State private var showingRxNav = false
    @State private var isSaving     = false
    @State private var saveError:   String? = nil

    private let statuses = ["active", "stopped", "on-hold"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button(action: { showingRxNav = true }) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Medication name")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(medName.isEmpty ? "Search RxNav…" : medName)
                                    .font(.subheadline)
                                    .foregroundStyle(medName.isEmpty ? .tertiary : .primary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            if let code = rxcui {
                                CodeBadge(label: "RxNorm", code: code, color: .green)
                            }
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.blue)
                        }
                    }
                    .buttonStyle(.plain)

                    TextField("Dose / frequency", text: $dose)
                        .font(.subheadline)

                    Picker("Status", selection: $status) {
                        ForEach(statuses, id: \.self) {
                            Text($0.capitalized).tag($0)
                        }
                    }
                } header: {
                    Text("Medication details")
                } footer: {
                    if rxcui != nil {
                        Label("RxNorm code captured.", systemImage: "checkmark.seal.fill")
                            .font(.caption).foregroundStyle(.green)
                    } else {
                        Text("Search to update the RxNorm code, or leave as-is.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if let err = saveError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red).font(.caption)
                    }
                }
            }
            .navigationTitle("Edit Medication")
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
                            .disabled(medName.isEmpty)
                            .fontWeight(.semibold)
                    }
                }
            }
            .sheet(isPresented: $showingRxNav) {
                RxNavSearchView(selectedName: $medName, selectedRxcui: $rxcui)
            }
            .onAppear {
                medName = med.name
                rxcui   = med.rxnorm_code
                dose    = med.dose ?? ""
                status  = med.status
            }
        }
    }

    private func save() async {
        isSaving  = true
        saveError = nil
        let payload: [String: Any?] = [
            "name":        medName,
            "rxnorm_code": rxcui,
            "dose":        dose.isEmpty ? nil : dose,
            "status":      status
        ]
        do {
            try await APIClient.shared.patch("/medications/\(med.id)", body: payload)
            await onSave()
            dismiss()
        } catch {
            saveError = "Save failed. Is the Flask server running?"
            isSaving  = false
        }
    }
}

// ── Edit Condition ─────────────────────────────────────────────────────────
struct EditConditionView: View {
    let cond:   Condition
    let onSave: () async -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var condDesc     = ""
    @State private var icd11Code:   String? = nil
    @State private var status       = "active"
    @State private var showingICD11 = false
    @State private var isSaving     = false
    @State private var saveError:   String? = nil

    private let statuses = ["active", "resolved", "remission"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button(action: { showingICD11 = true }) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Diagnosis")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(condDesc.isEmpty ? "Search ICD-11…" : condDesc)
                                    .font(.subheadline)
                                    .foregroundStyle(condDesc.isEmpty ? .tertiary : .primary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            if let code = icd11Code {
                                CodeBadge(label: "ICD-11", code: code, color: .purple)
                            }
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.purple)
                        }
                    }
                    .buttonStyle(.plain)

                    Picker("Clinical status", selection: $status) {
                        ForEach(statuses, id: \.self) {
                            Text($0.capitalized).tag($0)
                        }
                    }
                } header: {
                    Text("Condition details")
                } footer: {
                    if icd11Code != nil {
                        Label("ICD-11 code captured.", systemImage: "checkmark.seal.fill")
                            .font(.caption).foregroundStyle(.purple)
                    } else {
                        Text("Search to update the ICD-11 code, or leave as-is.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }

                if let err = saveError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red).font(.caption)
                    }
                }
            }
            .navigationTitle("Edit Condition")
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
                            .disabled(condDesc.isEmpty)
                            .fontWeight(.semibold)
                    }
                }
            }
            .sheet(isPresented: $showingICD11) {
                ICD11SearchView(selectedDesc: $condDesc, selectedCode: $icd11Code)
            }
            .onAppear {
                condDesc  = cond.name
                icd11Code = cond.icd10_code
                status    = cond.clinical_status
            }
        }
    }

    private func save() async {
        isSaving  = true
        saveError = nil
        let payload: [String: Any?] = [
            "name":            condDesc,
            "icd10_code":      icd11Code,
            "clinical_status": status
        ]
        do {
            try await APIClient.shared.patch("/conditions/\(cond.id)", body: payload)
            await onSave()
            dismiss()
        } catch {
            saveError = "Save failed. Is the Flask server running?"
            isSaving  = false
        }
    }
}
