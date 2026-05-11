//
//  Untitled.swift
//  MeridianEHR
//
//  Created by Max Phoenix on 4/27/26.
//

import SwiftUI

// ── RxNav result model ─────────────────────────────────────────────────────
struct RxNavResult: Identifiable {
    let id = UUID()
    let name: String
    let rxcui: String
    let tty: String   // term type e.g. SCD, IN, BN
}

// ── The search sheet ───────────────────────────────────────────────────────
struct RxNavSearchView: View {
    @Binding var selectedName: String
    @Binding var selectedRxcui: String?
    @Environment(\.dismiss) private var dismiss

    @State private var query = ""
    @State private var results: [RxNavResult] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var searchTask: Task<Void, Never>? = nil

    var body: some View {
        NavigationStack {
            List {
                if isSearching {
                    HStack {
                        Spacer()
                        ProgressView("Searching RxNav…")
                        Spacer()
                    }
                    .listRowBackground(Color.clear)
                } else if results.isEmpty && hasSearched {
                    ContentUnavailableView(
                        "No results",
                        systemImage: "magnifyingglass",
                        description: Text("Try a different name or spelling")
                    )
                    .listRowBackground(Color.clear)
                } else {
                    ForEach(results) { result in
                        Button(action: { pick(result) }) {
                            HStack(alignment: .center) {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(result.name)
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.primary)
                                        .multilineTextAlignment(.leading)
                                    Text(ttyLabel(result.tty))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("RxNorm \(result.rxcui)")
                                    .font(.caption2.bold())
                                    .fontDesign(.monospaced)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(Color.green.opacity(0.10),
                                        in: Capsule())
                                    .foregroundStyle(.green)
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Search Medications")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always),
                prompt: "e.g. metformin, lisinopril…")
            .onChange(of: query) { _, newValue in
                scheduleSearch(newValue)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    // ── Debounced search ───────────────────────────────────────────────────
    private func scheduleSearch(_ term: String) {
        searchTask?.cancel()
        let trimmed = term.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 2 else {
            results = []
            hasSearched = false
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(320))
            guard !Task.isCancelled else { return }
            await search(trimmed)
        }
    }

    private func search(_ term: String) async {
        isSearching = true
        defer { isSearching = false }

        guard let url = URL(string:
            "https://rxnav.nlm.nih.gov/REST/drugs.json?name=\(term.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? term)"
        ) else { return }

        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            let decoded = try JSONDecoder().decode(RxNavResponse.self, from: data)
            let groups = decoded.drugGroup.conceptGroup ?? []
            var items: [RxNavResult] = []
            for group in groups {
                for concept in group.conceptProperties ?? [] {
                    items.append(RxNavResult(
                        name: concept.name,
                        rxcui: concept.rxcui,
                        tty: concept.tty ?? ""
                    ))
                    if items.count >= 12 { break }
                }
                if items.count >= 12 { break }
            }
            await MainActor.run {
                results = items
                hasSearched = true
            }
        } catch {
            await MainActor.run {
                results = []
                hasSearched = true
            }
        }
    }

    private func pick(_ result: RxNavResult) {
        selectedName  = result.name
        selectedRxcui = result.rxcui
        dismiss()
    }

    // ── Term type human labels ─────────────────────────────────────────────
    private func ttyLabel(_ tty: String) -> String {
        switch tty {
        case "SCD":  return "Clinical drug"
        case "SBD":  return "Branded drug"
        case "IN":   return "Ingredient"
        case "BN":   return "Brand name"
        case "GPCK": return "Generic pack"
        case "BPCK": return "Brand pack"
        case "MIN":  return "Multiple ingredients"
        default:     return tty
        }
    }
}

// ── RxNav API response models ──────────────────────────────────────────────
struct RxNavResponse: Decodable {
    let drugGroup: DrugGroup
}
struct DrugGroup: Decodable {
    let conceptGroup: [ConceptGroup]?
}
struct ConceptGroup: Decodable {
    let conceptProperties: [ConceptProperty]?
}
struct ConceptProperty: Decodable {
    let rxcui: String
    let name: String
    let tty: String?
}

// ── Add Medication sheet (uses RxNavSearchView) ────────────────────────────
struct AddMedicationView: View {
    let patientId: String
    @Environment(\.dismiss) private var dismiss

    @State private var medName  = ""
    @State private var rxcui: String? = nil
    @State private var dose     = ""
    @State private var status   = "active"
    @State private var showingRxNav = false
    @State private var isSaving = false
    @State private var saveError: String? = nil

    private let statuses = ["active", "stopped", "on-hold"]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    // Medication name — tapping opens the RxNav search sheet
                    Button(action: { showingRxNav = true }) {
                        HStack {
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
                        ForEach(statuses, id: \.self) { s in
                            Text(s.capitalized).tag(s)
                        }
                    }
                } header: {
                    Text("Medication details")
                } footer: {
                    if rxcui != nil {
                        Label("RxNorm code captured — this medication will export as coded FHIR.", systemImage: "checkmark.seal.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Text("Search by name to capture the RxNorm code for FHIR compliance.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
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
            .navigationTitle("Add Medication")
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
        }
    }

    private func save() async {
        isSaving = true
        saveError = nil
        let payload = NewMedication(
            id: UUID().uuidString,
            patient_id: patientId,
            name: medName,
            rxnorm_code: rxcui,
            dose: dose.isEmpty ? nil : dose,
            status: status,
            source: "patient",
            recorded_at: ISO8601DateFormatter().string(from: Date())
        )
        do {
            try await APIClient.shared.post("/clinical",
                body: ClinicalPayload(medications: [payload], allergies: [], conditions: []))
            dismiss()
        } catch {
            saveError = "Save failed. Is the Flask server running?"
            isSaving = false
        }
    }
}

// ── POST payload models ────────────────────────────────────────────────────
struct NewMedication: Encodable {
    let id, patient_id, name: String
    let rxnorm_code: String?
    let dose: String?
    let status, source, recorded_at: String
}

struct ClinicalPayload: Encodable {
    let medications: [NewMedication]
    let allergies: [String]
    let conditions: [String]
}
