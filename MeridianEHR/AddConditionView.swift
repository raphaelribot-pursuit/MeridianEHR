//
//  AddConditionView.swift
//  MeridianEHR
//
//  Created by Max Phoenix on 4/27/26.
//

import SwiftUI

// ── ICD-11 result model ────────────────────────────────────────────────────
// ICD11Result is defined in ICD11Service.swift — no redeclaration needed here

// ── ICD-11 search sheet ────────────────────────────────────────────────────
struct ICD11SearchView: View {
    @Binding var selectedDesc: String
    @Binding var selectedCode: String?
    @Environment(\.dismiss) private var dismiss

    @State private var query       = ""
    @State private var results:    [ICD11Result] = []
    @State private var isSearching = false
    @State private var hasSearched = false
    @State private var searchTask: Task<Void, Never>? = nil
    @State private var searchError: String? = nil

    var body: some View {
        NavigationStack {
            List {
                if isSearching {
                    HStack {
                        Spacer()
                        ProgressView("Searching ICD-11…")
                        Spacer()
                    }
                    .listRowBackground(Color.clear)

                } else if let error = searchError {
                    VStack(spacing: 8) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.largeTitle)
                            .foregroundStyle(.orange.opacity(0.6))
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .listRowBackground(Color.clear)

                } else if results.isEmpty && hasSearched {
                    ContentUnavailableView(
                        "No results",
                        systemImage: "magnifyingglass",
                        description: Text("Try a broader term — e.g. \"diabetes\" instead of \"type 2 diabetes mellitus\"")
                    )
                    .listRowBackground(Color.clear)

                } else if !hasSearched {
                    VStack(spacing: 10) {
                        Image(systemName: "cross.case.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.purple.opacity(0.4))
                        Text("Search ICD-11 diagnoses")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Text("e.g. hypertension, asthma, type 2 diabetes")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                            .multilineTextAlignment(.center)
                        Text("Powered by WHO ICD-11 API")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .padding(.top, 4)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 40)
                    .listRowBackground(Color.clear)

                } else {
                    ForEach(results) { result in
                        Button(action: { pick(result) }) {
                            HStack(alignment: .center, spacing: 12) {
                                // ICD-11 code badge
                                Text(result.code)
                                    .font(.caption.bold())
                                    .fontDesign(.monospaced)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(
                                        Color.purple.opacity(0.10),
                                        in: RoundedRectangle(cornerRadius: 6)
                                    )
                                    .foregroundStyle(.purple)
                                    .fixedSize()

                                // Description
                                Text(result.desc)
                                    .font(.subheadline)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(.leading)

                                Spacer()
                            }
                            .padding(.vertical, 4)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Search Diagnoses")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(
                text: $query,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "e.g. hypertension, asthma…"
            )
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
        searchError = nil
        let trimmed = term.trimmingCharacters(in: .whitespaces)
        guard trimmed.count >= 3 else {
            results     = []
            hasSearched = false
            return
        }
        searchTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await search(trimmed)
        }
    }

    private func search(_ term: String) async {
        isSearching = true
        defer { isSearching = false }
        do {
            let hits = try await ICD11Service.shared.search(term: term)
            await MainActor.run {
                results     = hits
                hasSearched = true
                searchError = nil
            }
        } catch {
            await MainActor.run {
                results     = []
                hasSearched = true
                searchError = error.localizedDescription
            }
        }
    }

    private func pick(_ result: ICD11Result) {
        selectedDesc = result.desc
        selectedCode = result.code
        dismiss()
    }
}

// ── Add Condition sheet ────────────────────────────────────────────────────
struct AddConditionView: View {
    let patientId: String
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
                        ForEach(statuses, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                } header: {
                    Text("Condition details")
                } footer: {
                    if icd11Code != nil {
                        Label(
                            "ICD-11 code captured — this condition will export as coded FHIR.",
                            systemImage: "checkmark.seal.fill"
                        )
                        .font(.caption)
                        .foregroundStyle(.purple)
                    } else {
                        Text("Search by description to capture the official ICD-11 code.")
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
            .navigationTitle("Add Condition")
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
        }
    }

    private func save() async {
        isSaving  = true
        saveError = nil
        let payload = NewCondition(
            id:              UUID().uuidString,
            patient_id:      patientId,
            name:            condDesc,
            icd10_code:      icd11Code,   // column name stays, value is now ICD-11
            clinical_status: status,
            source:          "patient",
            recorded_at:     ISO8601DateFormatter().string(from: Date())
        )
        do {
            try await APIClient.shared.post(
                "/clinical",
                body: ConditionPayload(medications: [], allergies: [], conditions: [payload])
            )
            dismiss()
        } catch {
            saveError = "Save failed. Is the Flask server running?"
            isSaving  = false
        }
    }
}

// ── POST payload models ────────────────────────────────────────────────────
struct NewCondition: Encodable {
    let id, patient_id, name: String
    let icd10_code:      String?   // column name unchanged for DB compatibility
    let clinical_status: String
    let source:          String
    let recorded_at:     String
}

struct ConditionPayload: Encodable {
    let medications: [String]
    let allergies:   [String]
    let conditions:  [NewCondition]
}
