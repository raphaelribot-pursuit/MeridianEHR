//
//  AmendmentQueueView.swift
//  MeridianEHR
//
//  Created by Max Phoenix on 5/2/26.
//


import SwiftUI

// MARK: - Queue View
struct AmendmentQueueView: View {
    var manager: AmendmentManager
    let onApprove: (Amendment) async -> Bool
    @Environment(\.dismiss) private var dismiss
    
    @State private var searchText = ""
    
    var filtered: [Amendment] {
        guard !searchText.isEmpty else { return manager.openAmendments }
        return manager.openAmendments.filter {
            $0.reason.localizedCaseInsensitiveContains(searchText) ||
            $0.author.localizedCaseInsensitiveContains(searchText)
        }
    }
    
    var body: some View {
        NavigationStack {
            List {
                if filtered.isEmpty {
                    ContentUnavailableView("No pending corrections",
                        systemImage: "checkmark.seal",
                        description: Text("All record amendments have been reviewed."))
                } else {
                    ForEach(filtered) { amendment in
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(title(for: amendment)).font(.subheadline.bold())
                                Spacer()
                                Text(amendment.status.displayName)
                                    .font(.caption2.bold())
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 2)
                                    .background(statusColor(amendment.status).opacity(0.15), in: Capsule())
                                    .foregroundStyle(statusColor(amendment.status))
                            }
                            
                            if amendment.action == .delete {
                                Label("Deletion requested", systemImage: "trash")
                                    .font(.caption)
                                    .foregroundStyle(.red)
                            } else if amendment.before.detail != amendment.after.detail {
                                HStack {
                                    Text("\(detailLabel(for: amendment.section)): \(amendment.before.detail)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("→")
                                    Spacer()
                                    Text("\(detailLabel(for: amendment.section)): \(amendment.after.detail)")
                                        .font(.caption)
                                        .foregroundStyle(.blue)
                                }
                            }

                            if amendment.before.code != amendment.after.code,
                               let afterCode = amendment.after.code {
                                HStack(spacing: 8) {
                                    if let beforeCode = amendment.before.code {
                                        CodeBadge(
                                            label: codeLabel(for: amendment.section),
                                            code: beforeCode,
                                            color: codeColor(for: amendment.section)
                                        )
                                    }
                                    Image(systemName: "arrow.right")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    CodeBadge(
                                        label: codeLabel(for: amendment.section),
                                        code: afterCode,
                                        color: codeColor(for: amendment.section)
                                    )
                                }
                            }

                            if amendment.before.status != amendment.after.status,
                               let afterStatus = amendment.after.status,
                               !afterStatus.isEmpty {
                                HStack {
                                    Text("Status")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    if let beforeStatus = amendment.before.status, !beforeStatus.isEmpty {
                                        Text(beforeStatus.capitalized)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Image(systemName: "arrow.right")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Text(afterStatus.capitalized)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.blue)
                                }
                            }

                            HStack(spacing: 6) {
                                Image(systemName: "person.crop.circle")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(amendment.author)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                sourceBadge(amendment.source)
                                Spacer()
                            }
                            
                            Text("Reason: \(amendment.reason)").font(.caption).foregroundStyle(.secondary)
                            
                            if amendment.status == .proposed {
                                HStack(spacing: 12) {
                                    Button("✓ Approve") {
                                        Task { await resolve(amendment, true) }
                                    }
                                        .buttonStyle(.borderedProminent).tint(.green)
                                    Button("✕ Reject") {
                                        Task { await resolve(amendment, false) }
                                    }
                                        .buttonStyle(.bordered).tint(.red)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
            }
            .navigationTitle("Amendment Queue")
            .searchable(text: $searchText, prompt: "Search reason or author…")
        }
    }
    
    private func resolve(_ amendment: Amendment, _ approve: Bool) async {
        if approve {
            let applied = await onApprove(amendment)
            guard applied else { return }
        }

        _ = manager.resolve(id: amendment.id, mode: approve ? LocalAmendmentMode.approve : .reject)
    }
    
    private func statusColor(_ status: AmendmentStatus) -> Color {
        switch status {
        case .proposed: return .orange
        case .approved: return .green
        case .rejected: return .red
        }
    }

    private func detailLabel(for section: ClinicalSection) -> String {
        switch section {
        case .medication: return "Dose"
        case .condition: return "Description"
        case .allergy: return "Reaction"
        case .visit: return "Complaint"
        case .insurance: return "Detail"
        }
    }

    private func codeLabel(for section: ClinicalSection) -> String {
        switch section {
        case .medication: return "RxNorm"
        case .condition: return "ICD-10"
        default: return "Code"
        }
    }

    private func codeColor(for section: ClinicalSection) -> Color {
        switch section {
        case .medication: return .green
        case .condition: return .purple
        default: return .blue
        }
    }

    private func title(for amendment: Amendment) -> String {
        switch amendment.action {
        case .update:
            return "Proposed: \(amendment.before.name)"
        case .delete:
            return "Delete: \(amendment.before.name)"
        }
    }

    private func sourceBadge(_ source: AmendmentSource) -> some View {
        Text(source.displayName)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(sourceColor(source).opacity(0.14), in: Capsule())
            .foregroundStyle(sourceColor(source))
    }

    private func sourceColor(_ source: AmendmentSource) -> Color {
        switch source {
        case .clinician:
            return .indigo
        case .smartImport:
            return .teal
        }
    }
}

// MARK: - Proposal View (The Drawer replacement)
struct ProposeAmendmentView: View {
    let entryId: String
    let section: ClinicalSection
    let currentSnapshot: EntrySnapshot
    let action: AmendmentAction
    var manager: AmendmentManager
    @Environment(\.dismiss) private var dismiss
    
    @State private var proposedName = ""
    @State private var proposedDetail = ""
    @State private var proposedCode: String? = nil
    @State private var proposedStatus = ""
    @State private var reason = ""
    @State private var author = ""
    @State private var providers: [Provider] = []
    @State private var selectedProviderId = ""
    @State private var providerPreferences = ProviderPreferences.shared
    @State private var showingRxNav = false
    @State private var showingICD10 = false
    @State private var isSaving = false

    private let medicationStatuses = ["active", "stopped", "on-hold"]
    private let conditionStatuses = ["active", "resolved", "remission"]
    
    var body: some View {
        NavigationStack {
            Form {
                Section("Current Record Value") {
                    amendmentSnapshotSummary(
                        name: currentSnapshot.name,
                        detail: currentSnapshot.detail,
                        code: currentSnapshot.code,
                        status: currentSnapshot.status
                    )
                }
                
                Section("Proposed Correction") {
                    amendmentEditor
                }

                Section {
                    TextEditor(text: $reason)
                        .frame(minHeight: 60)
                    if providers.isEmpty {
                        TextField("Proposed by", text: $author)
                    } else {
                        Picker("Proposed by", selection: $selectedProviderId) {
                            Text("Select provider").tag("")
                            ForEach(providers) { provider in
                                Text(providerName(provider))
                                    .tag(provider.id)
                            }
                        }

                        if selectedProviderId.isEmpty {
                            TextField("Proposed by", text: $author)
                        }
                    }
                } header: {
                    Text("Submission Details")
                } footer: {
                    Text("This does not overwrite the chart. It submits a proposed amendment for review.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Propose Correction")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Submitting…" : "Submit for Review") {
                        Task { await submit() }
                    }
                    .fontWeight(.semibold)
                    .disabled(
                        proposedName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        isSaving
                    )
                }
            }
            .sheet(isPresented: $showingRxNav) {
                RxNavSearchView(selectedName: $proposedName, selectedRxcui: $proposedCode)
            }
            .sheet(isPresented: $showingICD10) {
                ICD11SearchView(selectedDesc: $proposedName, selectedCode: $proposedCode)
            }
            .onAppear {
                proposedName = currentSnapshot.name
                proposedDetail = currentSnapshot.detail
                proposedCode = currentSnapshot.code
                proposedStatus = currentSnapshot.status ?? defaultStatus
            }
            .task { await loadProviders() }
            .onChange(of: selectedProviderId) { _, newValue in
                guard let provider = providers.first(where: { $0.id == newValue }) else { return }
                author = providerName(provider)
            }
        }
    }
    
    private func submit() async {
        isSaving = true
        manager.propose(
            forEntryId: entryId,
            section: section,
            before: currentSnapshot,
            after: EntrySnapshot(
                name: proposedName,
                detail: proposedDetail,
                code: proposedCode,
                status: proposedStatus.isEmpty ? nil : proposedStatus
            ),
            author: author,
            reason: reason,
            action: action
        )
        await MainActor.run { dismiss() }
        isSaving = false
    }

    @ViewBuilder
    private var amendmentEditor: some View {
        switch section {
        case .medication:
            if action == .delete {
                deletionSummary
            } else {
                Button(action: { showingRxNav = true }) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Medication name")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(proposedName.isEmpty ? "Search RxNav…" : proposedName)
                                .font(.subheadline)
                                .foregroundStyle(proposedName.isEmpty ? .tertiary : .primary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer()
                        if let code = proposedCode {
                            CodeBadge(label: "RxNorm", code: code, color: .green)
                        }
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.blue)
                    }
                }
                .buttonStyle(.plain)

                TextField("Dose / frequency", text: $proposedDetail)
                    .font(.subheadline)

                Picker("Status", selection: $proposedStatus) {
                    ForEach(medicationStatuses, id: \.self) { status in
                        Text(status.capitalized).tag(status)
                    }
                }
            }

        case .condition:
            if action == .delete {
                deletionSummary
            } else {
                Button(action: { showingICD10 = true }) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Diagnosis")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text(proposedName.isEmpty ? "Search ICD-11…" : proposedName)
                                .font(.subheadline)
                                .foregroundStyle(proposedName.isEmpty ? .tertiary : .primary)
                                .multilineTextAlignment(.leading)
                        }
                        Spacer()
                        if let code = proposedCode {
                            CodeBadge(label: "ICD-10", code: code, color: .purple)
                        }
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.purple)
                    }
                }
                .buttonStyle(.plain)

                Picker("Clinical status", selection: $proposedStatus) {
                    ForEach(conditionStatuses, id: \.self) { status in
                        Text(status.capitalized).tag(status)
                    }
                }
            }

        case .allergy:
            if action == .delete {
                deletionSummary
            } else {
                TextField("Substance", text: $proposedName)
                TextField("Reaction", text: $proposedDetail)
            }

        case .visit:
            if action == .delete {
                deletionSummary
            } else {
                TextField("Visit type", text: $proposedName)
                TextField("Chief complaint", text: $proposedDetail)
            }

        case .insurance:
            if action == .delete {
                deletionSummary
            } else {
                TextField("Value", text: $proposedName)
                TextField("Detail", text: $proposedDetail)
            }
        }
    }

    @ViewBuilder
    private func amendmentSnapshotSummary(
        name: String,
        detail: String,
        code: String?,
        status: String?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(name)
                .font(.subheadline.weight(.medium))

            if !detail.isEmpty {
                Text("\(detailLabel): \(detail)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let code {
                CodeBadge(label: codeLabel, code: code, color: codeColor)
            }

            if let status, !status.isEmpty {
                Text(status.capitalized)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var defaultStatus: String {
        switch section {
        case .medication:
            return medicationStatuses[0]
        case .condition:
            return conditionStatuses[0]
        default:
            return ""
        }
    }

    private var detailLabel: String {
        switch section {
        case .medication: return "Dose"
        case .condition: return "Description"
        case .allergy: return "Reaction"
        case .visit: return "Complaint"
        case .insurance: return "Detail"
        }
    }

    private var codeLabel: String {
        switch section {
        case .medication: return "RxNorm"
        case .condition: return "ICD-10"
        default: return "Code"
        }
    }

    private var codeColor: Color {
        switch section {
        case .medication: return .green
        case .condition: return .purple
        default: return .blue
        }
    }

    private func loadProviders() async {
        providers = (try? await APIClient.shared.get("/providers")) ?? []
        providerPreferences.applyDefaultProviderIfNeeded(
            currentID: &selectedProviderId,
            providers: providers
        )
        if let provider = providers.first(where: { $0.id == selectedProviderId }) {
            author = providerName(provider)
        }
    }

    private func providerName(_ provider: Provider) -> String {
        "Dr. \(provider.first_name) \(provider.last_name)"
    }

    private var deletionSummary: some View {
        Label("This request proposes removing the current record from the chart after review.", systemImage: "trash")
            .font(.subheadline)
            .foregroundStyle(.red)
    }
}
