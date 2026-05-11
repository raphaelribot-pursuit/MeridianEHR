
//
//  SMARTPatientDetailView.swift
//  MeridianEHR
//

import SwiftUI
import Observation

// ═══════════════════════════════════════════════════════════════
// AMENDMENT SYSTEM (NEW)
// ═══════════════════════════════════════════════════════════════

enum SMARTAmendmentStatus: String, Codable, CaseIterable {
    case proposed = "open"
    case approved
    case rejected
    
    var displayName: String {
        switch self {
        case .proposed: return "Open"
        case .approved: return "Approved"
        case .rejected: return "Rejected"
        }
    }
}

enum SMARTAmendmentAction: String, Codable {
    case update
    case delete
}

enum SMARTAmendmentSource: String, Codable {
    case clinician
    case smartImport

    var displayName: String {
        switch self {
        case .clinician:
            return "Clinician"
        case .smartImport:
            return "SMART Import"
        }
    }
}

enum SMARTClinicalSection: String, Codable {
    case medication, condition, allergy, visit, insurance
}

struct SMARTEntrySnapshot: Codable {
    let name: String
    let detail: String // Dose, code, amount, provider, etc.
    let code: String?
    let status: String?
}

struct SMARTAmendmentArchive: Codable {
    let patientID: String
    let patientName: String
    var openAmendments: [SMARTAmendment]
    var historyAmendments: [SMARTAmendment]
}

struct SMARTAmendmentArchiveEntry: Identifiable {
    let patientID: String
    let patientName: String
    let amendment: SMARTAmendment

    var id: String { "\(patientID)-\(amendment.id)-\(amendment.status.rawValue)" }
}

@Observable
final class SMARTAmendmentRegistry {
    static let shared = SMARTAmendmentRegistry()

    private static let archivesKey = "smart_amendment_archives"
    private(set) var archivesByPatientID: [String: SMARTAmendmentArchive] = [:]

    private init() {
        loadArchives()
    }

    func reload() {
        loadArchives()
    }

    var totalPendingCount: Int {
        archivesByPatientID.values.reduce(0) { $0 + $1.openAmendments.count }
    }

    var pendingEntries: [SMARTAmendmentArchiveEntry] {
        archivesByPatientID.values
            .flatMap { archive in
                archive.openAmendments.map {
                    SMARTAmendmentArchiveEntry(
                        patientID: archive.patientID,
                        patientName: archive.patientName,
                        amendment: $0
                    )
                }
            }
            .sorted { $0.amendment.timestamp > $1.amendment.timestamp }
    }

    var historyEntries: [SMARTAmendmentArchiveEntry] {
        archivesByPatientID.values
            .flatMap { archive in
                archive.historyAmendments.map {
                    SMARTAmendmentArchiveEntry(
                        patientID: archive.patientID,
                        patientName: archive.patientName,
                        amendment: $0
                    )
                }
            }
            .sorted { $0.amendment.timestamp > $1.amendment.timestamp }
    }

    func archive(patientID: String, patientName: String) -> SMARTAmendmentArchive {
        archivesByPatientID[patientID] ?? SMARTAmendmentArchive(
            patientID: patientID,
            patientName: patientName,
            openAmendments: [],
            historyAmendments: []
        )
    }

    func saveArchive(_ archive: SMARTAmendmentArchive) {
        archivesByPatientID[archive.patientID] = archive
        persistArchives()
    }

    func resolve(patientID: String, amendmentID: String, mode: SMARTAmendmentMode) -> SMARTAmendment? {
        guard var archive = archivesByPatientID[patientID] else { return nil }
        guard let index = archive.openAmendments.firstIndex(where: { $0.id == amendmentID }) else { return nil }

        var amendment = archive.openAmendments[index]
        amendment.status = mode == .approve ? .approved : .rejected
        archive.openAmendments.remove(at: index)
        archive.historyAmendments.insert(amendment, at: 0)
        saveArchive(archive)
        return amendment
    }

    func removeArchive(patientID: String) {
        archivesByPatientID.removeValue(forKey: patientID)
        persistArchives()
    }

    private func loadArchives() {
        guard let data = UserDefaults.standard.data(forKey: Self.archivesKey) else { return }
        guard let decoded = try? JSONDecoder().decode([String: SMARTAmendmentArchive].self, from: data) else { return }
        archivesByPatientID = decoded
    }

    private func persistArchives() {
        guard let data = try? JSONEncoder().encode(archivesByPatientID) else { return }
        UserDefaults.standard.set(data, forKey: Self.archivesKey)
        UserDefaults.standard.synchronize()
    }
}

@Observable
class SMARTAmendmentManager {
    private let patientID: String
    private let patientName: String
    private let registry = SMARTAmendmentRegistry.shared
    var openAmendments: [SMARTAmendment] = []
    var historyAmendments: [SMARTAmendment] = []

    init(patientID: String, patientName: String) {
        self.patientID = patientID
        self.patientName = patientName
        loadPersistedAmendments()
    }
    
    func isLocked(for entryId: String) -> Bool {
        openAmendments.contains { $0.entryId == entryId && $0.status == .proposed }
    }
    
    func propose(
        forEntryId entryId: String,
        section: SMARTClinicalSection,
        before: SMARTEntrySnapshot,
        after: SMARTEntrySnapshot,
        author: String,
        source: SMARTAmendmentSource = .clinician,
        reason: String,
        action: SMARTAmendmentAction = .update
    ) -> SMARTAmendment {
        let newAmendment = SMARTAmendment(
            id: UUID().uuidString,
            entryId: entryId,
            section: section,
            action: action,
            status: .proposed,
            timestamp: Date(),
            author: author,
            source: source,
            reason: reason,
            before: before,
            after: after
        )
        openAmendments.insert(newAmendment, at: 0)
        persistAmendments()
        return newAmendment
    }
    
    func resolve(id: String, mode: SMARTAmendmentMode) -> SMARTAmendment? {
        guard let idx = openAmendments.firstIndex(where: { $0.id == id }) else { return nil }
        var amendment = openAmendments[idx]
        amendment.status = mode == .approve ? .approved : .rejected
        openAmendments.remove(at: idx)
        historyAmendments.insert(amendment, at: 0)
        persistAmendments()
        return amendment
    }
    
    func cleanResolved() {
        historyAmendments.removeAll { $0.status == .approved || $0.status == .rejected }
        persistAmendments()
    }

    private func loadPersistedAmendments() {
        let archive = registry.archive(patientID: patientID, patientName: patientName)
        openAmendments = archive.openAmendments
        historyAmendments = archive.historyAmendments
    }

    private func persistAmendments() {
        registry.saveArchive(
            SMARTAmendmentArchive(
                patientID: patientID,
                patientName: patientName,
                openAmendments: openAmendments,
                historyAmendments: historyAmendments
            )
        )
    }
}

struct SMARTAmendment: Identifiable, Codable {
    let id: String
    let entryId: String
    let section: SMARTClinicalSection
    let action: SMARTAmendmentAction
    var status: SMARTAmendmentStatus
    let timestamp: Date
    let author: String
    let source: SMARTAmendmentSource
    let reason: String
    let before: SMARTEntrySnapshot
    let after: SMARTEntrySnapshot

    enum CodingKeys: String, CodingKey {
        case id
        case entryId
        case section
        case action
        case status
        case timestamp
        case author
        case source
        case reason
        case before
        case after
    }

    init(
        id: String,
        entryId: String,
        section: SMARTClinicalSection,
        action: SMARTAmendmentAction,
        status: SMARTAmendmentStatus,
        timestamp: Date,
        author: String,
        source: SMARTAmendmentSource,
        reason: String,
        before: SMARTEntrySnapshot,
        after: SMARTEntrySnapshot
    ) {
        self.id = id
        self.entryId = entryId
        self.section = section
        self.action = action
        self.status = status
        self.timestamp = timestamp
        self.author = author
        self.source = source
        self.reason = reason
        self.before = before
        self.after = after
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        entryId = try container.decode(String.self, forKey: .entryId)
        section = try container.decode(SMARTClinicalSection.self, forKey: .section)
        action = try container.decode(SMARTAmendmentAction.self, forKey: .action)
        status = try container.decode(SMARTAmendmentStatus.self, forKey: .status)
        timestamp = try container.decode(Date.self, forKey: .timestamp)
        author = try container.decode(String.self, forKey: .author)
        source = try container.decodeIfPresent(SMARTAmendmentSource.self, forKey: .source) ?? .smartImport
        reason = try container.decode(String.self, forKey: .reason)
        before = try container.decode(SMARTEntrySnapshot.self, forKey: .before)
        after = try container.decode(SMARTEntrySnapshot.self, forKey: .after)
    }
}

enum SMARTAmendmentMode { case approve, reject }

// MARK: - Amendment Queue UI
struct SMARTAmendmentQueueView: View {
    var manager: SMARTAmendmentManager
    let entryContext: SMARTChartEntryContext
    let onApprove: (SMARTAmendment) async -> Bool
    @Environment(\.dismiss) private var dismiss
    
    @State private var searchText = ""
    
    var filteredPending: [SMARTAmendment] {
        guard !searchText.isEmpty else { return manager.openAmendments }
        return manager.openAmendments.filter {
            $0.reason.localizedCaseInsensitiveContains(searchText) ||
            $0.author.localizedCaseInsensitiveContains(searchText)
        }
    }

    var filteredHistory: [SMARTAmendment] {
        guard !searchText.isEmpty else { return manager.historyAmendments }
        return manager.historyAmendments.filter {
            $0.reason.localizedCaseInsensitiveContains(searchText) ||
            $0.author.localizedCaseInsensitiveContains(searchText)
        }
    }
    
    var body: some View {
        NavigationStack {
            List {
                if filteredPending.isEmpty && filteredHistory.isEmpty {
                    ContentUnavailableView("No pending corrections",
                        systemImage: "checkmark.seal",
                        description: Text("All record amendments have been reviewed."))
                } else {
                    Section {
                        SMARTFlowContextBanner(entryContext: entryContext)
                            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
                            .listRowBackground(Color.clear)
                    }

                    if !filteredPending.isEmpty {
                        Section("Pending Review") {
                            ForEach(filteredPending) { amendment in
                                amendmentRow(amendment, showsReviewActions: true)
                            }
                        }
                    }

                    if !filteredHistory.isEmpty {
                        Section("History") {
                            ForEach(filteredHistory) { amendment in
                                amendmentRow(amendment, showsReviewActions: false)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Amendment Queue")
            .searchable(text: $searchText, prompt: "Search reason or author…")
        }
    }

    @ViewBuilder
        private func amendmentRow(_ amendment: SMARTAmendment, showsReviewActions: Bool) -> some View {
            VStack(alignment: .leading, spacing: 8) {
                // Header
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

                // Content
                if amendment.action == .delete {
                    Label("Deletion requested", systemImage: "trash")
                        .font(.caption)
                        .foregroundStyle(.red)
                } else if amendment.before.detail != amendment.after.detail {
                    HStack {
                        Text("\(detailLabel(for: amendment.section)): \(amendment.before.detail)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text("→").font(.caption2).foregroundStyle(.tertiary)
                        Text("\(detailLabel(for: amendment.section)): \(amendment.after.detail)")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.blue)
                            .lineLimit(1)
                    }
                }

                // Codes & Status
                if amendment.before.code != amendment.after.code, let afterCode = amendment.after.code {
                    HStack(spacing: 8) {
                        if let beforeCode = amendment.before.code {
                            CodeBadge(label: codeLabel(for: amendment.section), code: beforeCode, color: codeColor(for: amendment.section))
                        }
                        Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                        CodeBadge(label: codeLabel(for: amendment.section), code: afterCode, color: codeColor(for: amendment.section))
                    }
                }

                if amendment.before.status != amendment.after.status, let afterStatus = amendment.after.status, !afterStatus.isEmpty {
                    HStack {
                        Text("Status").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        if let beforeStatus = amendment.before.status, !beforeStatus.isEmpty {
                            Text(beforeStatus.capitalized).font(.caption).foregroundStyle(.secondary)
                        }
                        Image(systemName: "arrow.right").font(.caption2).foregroundStyle(.secondary)
                        Text(afterStatus.capitalized).font(.caption.weight(.medium)).foregroundStyle(.blue)
                    }
                }

                // Meta
                HStack(spacing: 6) {
                    Image(systemName: "person.crop.circle").font(.caption).foregroundStyle(.secondary)
                    Text(amendment.author).font(.caption).foregroundStyle(.secondary)
                    sourceBadge(amendment.source)
                    Spacer()
                    Text(amendment.timestamp.formatted(date: .abbreviated, time: .shortened))
                        .font(.caption2).foregroundStyle(.tertiary)
                }

                Text("Reason: \(amendment.reason)").font(.caption).foregroundStyle(.secondary)

                // Actions
                if showsReviewActions && amendment.status == .proposed {
                    HStack(spacing: 12) {
                        Button("✓ Approve") {
                            Task { await resolve(amendment, true) }
                        }.buttonStyle(.borderedProminent).tint(.green)
                        Button("✕ Reject") {
                            Task { await resolve(amendment, false) }
                        }.buttonStyle(.bordered).tint(.red)
                    }
                }
            }
            .padding(.vertical, 4)
        }

    
    private func resolve(_ amendment: SMARTAmendment, _ approve: Bool) async {
        if approve {
            let applied = await onApprove(amendment)
            guard applied else { return }
        }

        _ = manager.resolve(id: amendment.id, mode: approve ? SMARTAmendmentMode.approve : .reject)
    }
    
    private func statusColor(_ status: SMARTAmendmentStatus) -> Color {
        switch status {
        case .proposed: return .orange
        case .approved: return .green
        case .rejected: return .red
        }
    }

    private func detailLabel(for section: SMARTClinicalSection) -> String {
        switch section {
        case .medication: return "Dose"
        case .condition: return "Description"
        case .allergy: return "Reaction"
        case .visit: return "Complaint"
        case .insurance: return "Detail"
        }
    }

    private func codeLabel(for section: SMARTClinicalSection) -> String {
        switch section {
        case .medication: return "RxNorm"
        case .condition: return "ICD-10"
        default: return "Code"
        }
    }

    private func codeColor(for section: SMARTClinicalSection) -> Color {
        switch section {
        case .medication: return .green
        case .condition: return .purple
        default: return .blue
        }
    }

    private func title(for amendment: SMARTAmendment) -> String {
        switch amendment.action {
        case .update:
            return "Proposed: \(amendment.before.name)"
        case .delete:
            return "Delete: \(amendment.before.name)"
        }
    }

    private func sourceBadge(_ source: SMARTAmendmentSource) -> some View {
        Text(source.displayName)
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(sourceColor(source).opacity(0.14), in: Capsule())
            .foregroundStyle(sourceColor(source))
    }

    private func sourceColor(_ source: SMARTAmendmentSource) -> Color {
        switch source {
        case .clinician:
            return .indigo
        case .smartImport:
            return .teal
        }
    }
}

// MARK: - Proposal View (The "Drawer" replacement)
struct SMARTProposeAmendmentView: View {
    let entryId: String
    let section: SMARTClinicalSection
    let currentSnapshot: SMARTEntrySnapshot
    let action: SMARTAmendmentAction
    var manager: SMARTAmendmentManager
    @Environment(\.dismiss) private var dismiss
    
    @State private var proposedName = ""
    @State private var proposedDetail = ""
    @State private var proposedCode: String? = nil
    @State private var proposedStatus = ""
    @State private var reason = ""
    @State private var author = ""
    @State private var practitioners: [SMARTPractitioner] = []
    @State private var selectedPractitionerId = ""
    @State private var showingRxNav = false
    @State private var showingICD10 = false
    @State private var isSaving = false
    @State private var providerPreferences = ProviderPreferences.shared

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
                    TextEditor(text: $reason).frame(minHeight: 60)
                    if practitioners.isEmpty {
                        TextField("Proposed by", text: $author)
                    } else {
                        Picker("Proposed by", selection: $selectedPractitionerId) {
                            Text("Select provider").tag("")
                            ForEach(practitioners) { practitioner in
                                Text(practitioner.name)
                                    .tag(practitioner.id)
                            }
                        }

                        if selectedPractitionerId.isEmpty {
                            TextField("Proposed by", text: $author)
                        }
                    }
                } header: {
                    Text("Submission Details")
                } footer: {
                    Text("This does not update the SMART record directly. It submits a proposed amendment for review.")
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
            .task { await loadPractitioners() }
            .onChange(of: selectedPractitionerId) { _, newValue in
                guard let practitioner = practitioners.first(where: { $0.id == newValue }) else { return }
                author = practitioner.name
            }
        }
    }
    
    private func submit() async {
        isSaving = true
        _ = manager.propose(
            forEntryId: entryId,
            section: section,
            before: currentSnapshot,
            after: SMARTEntrySnapshot(
                name: proposedName,
                detail: proposedDetail,
                code: proposedCode,
                status: proposedStatus.isEmpty ? nil : proposedStatus
            ),
            author: author,
            source: .smartImport,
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

    private func loadPractitioners() async {
        practitioners = (try? await SMARTClient.shared.fetchPractitioners()) ?? []
        providerPreferences.applyDefaultPractitionerIfNeeded(
            currentID: &selectedPractitionerId,
            practitioners: practitioners
        )
        if let practitioner = practitioners.first(where: { $0.id == selectedPractitionerId }),
           author.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            author = practitioner.name
        }
    }

    private var deletionSummary: some View {
        Label("This request proposes removing the current SMART record after review.", systemImage: "trash")
            .font(.subheadline)
            .foregroundStyle(.red)
    }
}

// ═══════════════════════════════════════════════════════════════
// SMART PATIENT DETAILS (EXISTING)
// ═══════════════════════════════════════════════════════════════

enum SMARTChartEntryContext {
    case patients
    case newIntake

    var sourceTitle: String {
        switch self {
        case .patients:
            return "Opened from Patients"
        case .newIntake:
            return "Opened from New Intake"
        }
    }

    var sourceDescription: String {
        switch self {
        case .patients:
            return "Use the back button to return to the patient list. Chart actions and reviews remain tied to this patient."
        case .newIntake:
            return "This chart continues the intake workflow. Use the back button to return to the intake landing screen."
        }
    }

    var returnDestinationLabel: String {
        switch self {
        case .patients:
            return "Patients"
        case .newIntake:
            return "New Intake"
        }
    }

    var amendmentDescription: String {
        switch self {
        case .patients:
            return "Review requests without losing chart context. Closing the queue returns you to this patient."
        case .newIntake:
            return "Review requests without leaving the intake chart. Closing the queue returns you to this patient."
        }
    }
}

struct SMARTPatientDetailView: View {
    let onPatientUpdated: (SMARTPatient) -> Void
    let onPatientDeleted: (String) -> Void
    let entryContext: SMARTChartEntryContext
    let autoGenerateSummary: Bool

    @State private var patient: SMARTPatient

    @State private var conditions:  [SMARTCondition]  = []
    @State private var allergies:   [SMARTAllergy]    = []
    @State private var encounters:  [SMARTEncounter]  = []
    @State private var medications: [SMARTMedication] = []
    @State private var isLoading    = true
    @State private var triggerSummary = false
    @State private var error:       String? = nil
    
    // UI State for Sheets
    @State private var showingExport = false
    @State private var showingEditPatient = false
    @State private var showingAddCondition = false
    @State private var showingAddAllergy = false
    @State private var showingAddEncounter = false
    @State private var showingAddMedication = false
    @State private var showingQueue = false
    @State private var showingDeletePatientWarning = false
    @State private var showingFinalDeleteAlert = false
    @State private var isDeletingPatient = false
    @State private var practitionerDirectory = SMARTPractitionerDirectory.shared
    
    // Amendment State
    @State private var amendmentManager: SMARTAmendmentManager
    @State private var amendmentTarget: (id: String, type: SMARTClinicalSection, snapshot: SMARTEntrySnapshot, action: SMARTAmendmentAction)?
    @State private var lastDocumentingPractitionerName: String = ""
    @Environment(\.dismiss) private var dismiss

    // Add to the init parameters
    init(
        patient:             SMARTPatient,
        entryContext:        SMARTChartEntryContext = .patients,
        autoGenerateSummary: Bool = false,             // ADD
        onPatientUpdated:    @escaping (SMARTPatient) -> Void = { _ in },
        onPatientDeleted:    @escaping (String) -> Void = { _ in }
    ) {
        self.entryContext        = entryContext
        self.autoGenerateSummary = autoGenerateSummary // ADD
        self.onPatientUpdated    = onPatientUpdated
        self.onPatientDeleted    = onPatientDeleted
        _patient          = State(initialValue: patient)
        _amendmentManager = State(initialValue: SMARTAmendmentManager(
            patientID: patient.id, patientName: patient.name))
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 18) {
                if isLoading {
                    ProgressView("Loading chart…")
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else if let error {
                    ContentUnavailableView(
                        error,
                        systemImage: "exclamationmark.triangle"
                    )
                } else {
                    SMARTHeroCard(
                        patient: patient,
                        providerName: practitionerDirectory.displayName(for: patient.generalPractitionerID),
                        pendingCount: amendmentManager.openAmendments.count,
                        medicationCount: medications.count,
                        conditionCount: conditions.count,
                        allergyCount: allergies.count,
                        encounterCount: encounters.count
                    ) {
                        showingEditPatient = true
                    }

                    SMARTFlowContextBanner(entryContext: entryContext)

                    // ADD THIS BLOCK
                    PatientSummaryBar(
                        patient:             patient,
                        medications:         medications,
                        conditions:          conditions,
                        allergies:           allergies,
                        encounters:          encounters,
                        autoGenerate:        $triggerSummary
                    )
                    
                    SMARTWorkspaceStrip(
                        entryContext: entryContext,
                        pendingCount: amendmentManager.openAmendments.count,
                        onEditPatient: { showingEditPatient = true },
                        onReviewAmendments: { showingQueue = true },
                        onAddMedication: { showingAddMedication = true },
                        onAddCondition: { showingAddCondition = true },
                        onAddAllergy: { showingAddAllergy = true },
                        onAddEncounter: { showingAddEncounter = true }
                    )

                    SMARTClinicalCard(
                        title:       "Medications",
                        systemImage: "pill.fill",
                        accentColor: .green,
                        count:       medications.count,
                        onAdd:       { showingAddMedication = true }
                    ) {
                        if medications.isEmpty {
                            Text("No medications on record")
                                .font(.subheadline)
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity)
                                .padding()
                        } else {
                            ForEach(medications) { med in
                                SMARTMedicationRow(
                                    med: med,
                                    manager: amendmentManager,
                                    onSave: saveMedication,
                                    onDelete: deleteMedication
                                )
                            }
                        }
                    }

                    SMARTClinicalCard(
                        title:       "Conditions",
                        systemImage: "cross.case.fill",
                        accentColor: .purple,
                        count:       conditions.count,
                        onAdd:       { showingAddCondition = true }
                    ) {
                        if conditions.isEmpty {
                            Text("No conditions on record")
                                .font(.subheadline)
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity)
                                .padding()
                        } else {
                            ForEach(conditions) { cond in
                                SMARTConditionRow(
                                    cond: cond,
                                    manager: amendmentManager,
                                    onSave: saveCondition,
                                    onDelete: deleteCondition
                                )
                            }
                        }
                    }

                    SMARTClinicalCard(
                        title:       "Allergies",
                        systemImage: "allergens.fill",
                        accentColor: .orange,
                        count:       allergies.count,
                        onAdd:       { showingAddAllergy = true }
                    ) {
                        if allergies.isEmpty {
                            Text("No allergies on record")
                                .font(.subheadline)
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity)
                                .padding()
                        } else {
                            ForEach(allergies) { allergy in
                                SMARTAllergyRow(
                                    allergy: allergy,
                                    manager: amendmentManager,
                                    onSave: saveAllergy,
                                    onDelete: deleteAllergy
                                )
                            }
                        }
                    }

                    SMARTClinicalCard(
                        title:       "Encounters",
                        systemImage: "stethoscope",
                        accentColor: .blue,
                        count:       encounters.count,
                        onAdd:       { showingAddEncounter = true }
                    ) {
                        if encounters.isEmpty {
                            Text("No encounters on record")
                                .font(.subheadline)
                                .foregroundStyle(.tertiary)
                                .frame(maxWidth: .infinity)
                                .padding()
                        } else {
                            ForEach(encounters) { encounter in
                                SMARTEncounterRow(
                                    encounter: encounter,
                                    manager: amendmentManager,
                                    onSave: saveEncounter,
                                    onDelete: deleteEncounter
                                )
                            }
                        }
                    }

                    // Source attribution
                    SMARTSourceBanner()
                }
            }
            .padding()
        }
        .background(
            LinearGradient(
                colors: [
                    Color(.systemGroupedBackground),
                    Color.teal.opacity(0.05),
                    Color(.systemBackground)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
        .navigationTitle(patient.name)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(role: .destructive) {
                    showingDeletePatientWarning = true
                } label: {
                    if isDeletingPatient {
                        ProgressView()
                    } else {
                        Label("Delete Patient", systemImage: "trash")
                    }
                }
                .disabled(isDeletingPatient)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingExport = true
                } label: {
                    Label("Export Chart", systemImage: "square.and.arrow.up")
                }
                .disabled(isLoading)
            }
        }
        .task {
            await practitionerDirectory.preload()
            await load()
            if autoGenerateSummary {
                triggerSummary = true
            }
        }
        .confirmationDialog(
            "Delete \(patient.name)?",
            isPresented: $showingDeletePatientWarning,
            titleVisibility: .visible
        ) {
            Button("Continue to Delete Warning", role: .destructive) {
                showingFinalDeleteAlert = true
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This opens a final warning before permanent deletion. If you cancel, you will stay in this chart and can return to \(entryContext.returnDestinationLabel) later.")
        }
        .alert(
            "Permanently Delete Patient?",
            isPresented: $showingFinalDeleteAlert
        ) {
            Button("Delete Patient Record", role: .destructive) {
                Task { await deletePatientRecord() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This permanently removes \(patient.name)'s patient record from the SMART server and local cache. After deletion, you will return to \(entryContext.returnDestinationLabel). This action cannot be undone.")
        }
        
        // Sheets
        .sheet(isPresented: $showingEditPatient) {
            SMARTEditPatientView(patient: patient) { updatedPatient in
                self.patient = updatedPatient
                onPatientUpdated(updatedPatient)
            }
        }
        .sheet(isPresented: $showingAddCondition) {
            SMARTConditionEditorView(
                patientId: patient.id,
                documentingPractitionerName: $lastDocumentingPractitionerName
            ) { saved, practitionerName in
                saveCondition(saved)
                _ = amendmentManager.propose(
                    forEntryId: saved.id,
                    section: .condition,
                    before: SMARTEntrySnapshot(name: "", detail: "", code: nil, status: nil),
                    after: SMARTEntrySnapshot(name: saved.name, detail: saved.name, code: saved.code, status: saved.status),
                    author: practitionerName,
                    source: .clinician,
                    reason: "New condition added",
                    action: .update
                )
            }
        }
        .sheet(isPresented: $showingAddAllergy) {
            SMARTAllergyEditorView(
                patientId: patient.id,
                documentingPractitionerName: $lastDocumentingPractitionerName
            ) { saved, practitionerName in
                saveAllergy(saved)
                _ = amendmentManager.propose(
                    forEntryId: saved.id,
                    section: .allergy,
                    before: SMARTEntrySnapshot(name: "", detail: "", code: nil, status: nil),
                    after: SMARTEntrySnapshot(name: saved.substance, detail: saved.reaction ?? "", code: nil, status: saved.criticality),
                    author: practitionerName,
                    source: .clinician,
                    reason: "New allergy added",
                    action: .update
                )
            }
        }
        .sheet(isPresented: $showingAddEncounter) {
            SMARTEncounterEditorView(
                patientId: patient.id,
                documentingPractitionerName: $lastDocumentingPractitionerName
            ) { saved, practitionerName in
                saveEncounter(saved)
                _ = amendmentManager.propose(
                    forEntryId: saved.id,
                    section: .visit,
                    before: SMARTEntrySnapshot(name: "", detail: "", code: nil, status: nil),
                    after: SMARTEntrySnapshot(name: saved.visitType, detail: saved.complaint ?? "", code: nil, status: saved.status),
                    author: practitionerName,
                    source: .clinician,
                    reason: "New encounter added",
                    action: .update
                )
            }
        }
        .sheet(isPresented: $showingAddMedication) {
            SMARTMedicationEditorView(
                patientId: patient.id,
                documentingPractitionerName: $lastDocumentingPractitionerName
            ) { saved, practitionerName in
                saveMedication(saved)
                _ = amendmentManager.propose(
                    forEntryId: saved.id,
                    section: .medication,
                    before: SMARTEntrySnapshot(name: "", detail: "", code: nil, status: nil),
                    after: SMARTEntrySnapshot(name: saved.name, detail: saved.dose ?? "", code: saved.code, status: saved.status),
                    author: practitionerName,
                    source: .clinician,
                    reason: "New medication added",
                    action: .update
                )
            }
        }
        .sheet(isPresented: $showingExport) {
            ChartExportSheet(
                patient:     patient,
                medications: medications,
                conditions:  conditions,
                allergies:   allergies,
                encounters:  encounters
            )
        }
        // Amendment Sheets
        .sheet(isPresented: $showingQueue) {
            SMARTAmendmentQueueView(
                manager: amendmentManager,
                entryContext: entryContext,
                onApprove: applyApprovedAmendment
            )
        }
        .sheet(isPresented: amendmentTargetSheetBinding) {
            if let target = amendmentTarget {
                SMARTProposeAmendmentView(
                    entryId: target.id,
                    section: target.type,
                    currentSnapshot: target.snapshot,
                    action: .update,
                    manager: amendmentManager
                )
            }
        }
    }

    private func load() async {
        isLoading = true
        error     = nil
        do {
            async let refreshedPatient = SMARTClient.shared.fetchPatient(patientId: patient.id)
            async let fetchedAllergies = SMARTClient.shared.fetchAllergies(patientId: patient.id)
            async let fetchedEncounters = SMARTClient.shared.fetchEncounters(patientId: patient.id)
            async let meds  = SMARTClient.shared.fetchMedications(patientId: patient.id)
            patient = try await refreshedPatient
            conditions  = try await SMARTClient.shared.fetchConditions(patientId: patient.id)
            allergies = try await fetchedAllergies
            encounters = try await fetchedEncounters
            medications = try await meds
            isLoading   = false
        } catch {
            self.error = "Failed to load chart: \(error.localizedDescription)"
            isLoading  = false
        }
    }

    private func loadConditions() async {
        do {
            conditions = try await SMARTClient.shared.fetchConditions(patientId: patient.id)
        } catch {
            self.error = "Failed to load conditions: \(error.localizedDescription)"
        }
    }

    private func deleteCondition(_ condition: SMARTCondition) async {
        do {
            try await SMARTClient.shared.deleteCondition(id: condition.id)
            await loadConditions()
        } catch {
            self.error = "Failed to delete condition: \(error.localizedDescription)"
        }
    }

    private func saveCondition(_ condition: SMARTCondition) {
        if let index = conditions.firstIndex(where: { $0.id == condition.id }) {
            conditions[index] = condition
        } else {
            conditions.insert(condition, at: 0)
        }
    }

    private func loadAllergies() async {
        do {
            allergies = try await SMARTClient.shared.fetchAllergies(patientId: patient.id)
        } catch {
            self.error = "Failed to load allergies: \(error.localizedDescription)"
        }
    }

    private func deleteAllergy(_ allergy: SMARTAllergy) async {
        do {
            try await SMARTClient.shared.deleteAllergy(id: allergy.id)
            await loadAllergies()
        } catch {
            self.error = "Failed to delete allergy: \(error.localizedDescription)"
        }
    }

    private func saveAllergy(_ allergy: SMARTAllergy) {
        if let index = allergies.firstIndex(where: { $0.id == allergy.id }) {
            allergies[index] = allergy
        } else {
            allergies.insert(allergy, at: 0)
        }
    }

    private func loadEncounters() async {
        do {
            encounters = try await SMARTClient.shared.fetchEncounters(patientId: patient.id)
        } catch {
            self.error = "Failed to load encounters: \(error.localizedDescription)"
        }
    }

    private func deleteEncounter(_ encounter: SMARTEncounter) async {
        do {
            try await SMARTClient.shared.deleteEncounter(id: encounter.id)
            await loadEncounters()
        } catch {
            self.error = "Failed to delete encounter: \(error.localizedDescription)"
        }
    }

    private func saveEncounter(_ encounter: SMARTEncounter) {
        if let index = encounters.firstIndex(where: { $0.id == encounter.id }) {
            encounters[index] = encounter
        } else {
            encounters.insert(encounter, at: 0)
        }
    }

    private func loadMedications() async {
        do {
            medications = try await SMARTClient.shared.fetchMedications(patientId: patient.id)
        } catch {
            self.error = "Failed to load medications: \(error.localizedDescription)"
        }
    }

    private func deleteMedication(_ medication: SMARTMedication) async {
        do {
            try await SMARTClient.shared.deleteMedication(id: medication.id)
            await loadMedications()
        } catch {
            self.error = "Failed to delete medication: \(error.localizedDescription)"
        }
    }

    private func saveMedication(_ medication: SMARTMedication) {
        if let index = medications.firstIndex(where: { $0.id == medication.id }) {
            medications[index] = medication
        } else {
            medications.insert(medication, at: 0)
        }
    }

    private func deletePatientRecord() async {
        isDeletingPatient = true
        defer { isDeletingPatient = false }

        do {
            try await SMARTClient.shared.deletePatient(id: patient.id)
            onPatientDeleted(patient.id)
            await MainActor.run { dismiss() }
        } catch {
            self.error = "Failed to delete patient: \(error.localizedDescription)"
        }
    }

    private func applyApprovedAmendment(_ amendment: SMARTAmendment) async -> Bool {
        do {
            if amendment.action == .delete {
                switch amendment.section {
                case .condition:
                    try await SMARTClient.shared.deleteCondition(id: amendment.entryId)
                    await loadConditions()
                    return true
                case .medication:
                    try await SMARTClient.shared.deleteMedication(id: amendment.entryId)
                    await loadMedications()
                    return true
                case .allergy:
                    try await SMARTClient.shared.deleteAllergy(id: amendment.entryId)
                    await loadAllergies()
                    return true
                case .visit:
                    try await SMARTClient.shared.deleteEncounter(id: amendment.entryId)
                    await loadEncounters()
                    return true
                case .insurance:
                    error = "Insurance deletion approval is not implemented for SMART records."
                    return false
                }
            }

            switch amendment.section {
            case .condition:
                let existing = conditions.first(where: { $0.id == amendment.entryId })
                let updated = try await SMARTClient.shared.updateCondition(
                    SMARTConditionUpdate(
                        id: amendment.entryId,
                        name: amendment.after.name,
                        code: amendment.after.code,
                        status: amendment.after.status ?? existing?.status ?? "active"
                    )
                )
                saveCondition(updated)
                return true

            case .medication:
                let existing = medications.first(where: { $0.id == amendment.entryId })
                let updated = try await SMARTClient.shared.updateMedication(
                    SMARTMedicationUpdate(
                        id: amendment.entryId,
                        name: amendment.after.name,
                        code: amendment.after.code,
                        dose: amendment.after.detail.isEmpty ? nil : amendment.after.detail,
                        status: amendment.after.status ?? existing?.status ?? "active"
                    )
                )
                saveMedication(updated)
                return true

            case .allergy:
                let existing = allergies.first(where: { $0.id == amendment.entryId })
                let updated = try await SMARTClient.shared.updateAllergy(
                    SMARTAllergyUpdate(
                        id: amendment.entryId,
                        substance: amendment.after.name,
                        reaction: amendment.after.detail.isEmpty ? nil : amendment.after.detail,
                        criticality: amendment.after.status ?? existing?.criticality ?? "low"
                    )
                )
                saveAllergy(updated)
                return true

            case .visit:
                let existing = encounters.first(where: { $0.id == amendment.entryId })
                let updated = try await SMARTClient.shared.updateEncounter(
                    SMARTEncounterUpdate(
                        id: amendment.entryId,
                        visitType: amendment.after.name,
                        visitDate: existing?.visitDate ?? ISO8601DateFormatter().string(from: Date()),
                        complaint: amendment.after.detail.isEmpty ? nil : amendment.after.detail,
                        status: existing?.status ?? "finished"
                    )
                )
                saveEncounter(updated)
                return true

            case .insurance:
                error = "Insurance amendment approval is not implemented for SMART records."
                return false
            }
        } catch {
            self.error = "Failed to apply approved amendment: \(error.localizedDescription)"
            return false
        }
    }

    private var amendmentTargetSheetBinding: Binding<Bool> {
        Binding(
            get: { amendmentTarget != nil },
            set: { isPresented in
                if !isPresented {
                    amendmentTarget = nil
                }
            }
        )
    }
}

private struct SMARTWorkspaceStrip: View {
    let entryContext: SMARTChartEntryContext
    let pendingCount: Int
    let onEditPatient: () -> Void
    let onReviewAmendments: () -> Void
    let onAddMedication: () -> Void
    let onAddCondition: () -> Void
    let onAddAllergy: () -> Void
    let onAddEncounter: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Workspace")
                        .font(.headline)
                    Text(entryContext.amendmentDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 8) {
                    Circle()
                        .fill(pendingCount > 0 ? .orange : .green)
                        .frame(width: 8, height: 8)
                    Text(pendingCount > 0 ? "\(pendingCount) pending amendments" : "No pending amendments")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            LazyVGrid(columns: [
                GridItem(.flexible(), spacing: 10),
                GridItem(.flexible(), spacing: 10)
            ], spacing: 10) {
                SMARTActionTile(
                    title: "Edit Demographics",
                    subtitle: "Update identity and care team",
                    systemImage: "person.text.rectangle",
                    tint: .teal,
                    action: onEditPatient
                )
                SMARTActionTile(
                    title: "Review Amendments",
                    subtitle: pendingCount > 0 ? "\(pendingCount) items need review" : "Open request history",
                    systemImage: "tray.full",
                    tint: .orange,
                    action: onReviewAmendments
                )
                SMARTActionTile(
                    title: "Add Medication",
                    subtitle: "Search and document therapy",
                    systemImage: "pill.circle.fill",
                    tint: .green,
                    action: onAddMedication
                )
                SMARTActionTile(
                    title: "Add Condition",
                    subtitle: "Capture a diagnosis or problem",
                    systemImage: "cross.case.circle.fill",
                    tint: .purple,
                    action: onAddCondition
                )
                SMARTActionTile(
                    title: "Add Allergy",
                    subtitle: "Document reactions and severity",
                    systemImage: "allergens.fill",
                    tint: .orange,
                    action: onAddAllergy
                )
                SMARTActionTile(
                    title: "Add Encounter",
                    subtitle: "Capture a visit or follow-up",
                    systemImage: "stethoscope.circle.fill",
                    tint: .blue,
                    action: onAddEncounter
                )
            }
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(.thinMaterial)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.white.opacity(0.45), lineWidth: 1)
        )
    }
}

private struct SMARTFlowContextBanner: View {
    let entryContext: SMARTChartEntryContext

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "arrowshape.turn.up.left.circle.fill")
                .font(.title3)
                .foregroundStyle(.teal)

            VStack(alignment: .leading, spacing: 4) {
                Text("Workflow Context")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(entryContext.sourceDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)

            Text(entryContext.sourceTitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.teal)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.teal.opacity(0.12), in: Capsule())
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .secondarySystemGroupedBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.teal.opacity(0.12), lineWidth: 1)
        )
    }
}

private struct SMARTActionTile: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: systemImage)
                    .font(.title3)
                    .foregroundStyle(tint)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
            }
            .frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(tint.opacity(0.10))
            )
        }
        .buttonStyle(.plain)
    }
}

private struct SMARTSourceBanner: View {
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "bolt.horizontal.circle.fill")
                .foregroundStyle(.teal)
            VStack(alignment: .leading, spacing: 4) {
                Text("Connected Source")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.teal)
                Text("SMART Health IT sandbox · FHIR R4 test data · write-enabled for demo workflows")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.teal.opacity(0.08))
        )
    }
}

// ═══════════════════════════════════════════════════════════════
// SMART CARDS & ROWS
// ═══════════════════════════════════════════════════════════════

struct SMARTHeroCard: View {
    let patient: SMARTPatient
    let providerName: String?
    let pendingCount: Int
    let medicationCount: Int
    let conditionCount: Int
    let allergyCount: Int
    let encounterCount: Int
    let onEdit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Top: Avatar + Info
            HStack(alignment: .top, spacing: 16) {
                // Avatar
                ZStack {
                    Circle()
                        .fill(Color.white.opacity(0.15))
                        .frame(width: 64, height: 64)
                    Text(initials)
                        .font(.title2.bold())
                        .foregroundStyle(.white)
                }

                // Info Column
                VStack(alignment: .leading, spacing: 8) {
                    Text(patient.name)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                    
                    // Provider
                    if let providerName, !providerName.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "stethoscope")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.8))
                            Text(providerName)
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.white.opacity(0.9))
                        }
                    }

                    // Badges Row 1
                    HStack(spacing: 6) {
                        if let dob = patient.birthDate {
                            heroPill(systemImage: "calendar", label: dob)
                        }
                        if let gender = patient.gender {
                            heroPill(systemImage: "person", label: gender.capitalized)
                        }
                    }

                    // Badges Row 2
                    HStack(spacing: 6) {
                        if patient.isDeceased {
                            heroPill(systemImage: "cross.case.fill", label: deceasedStatusLabel)
                        }
                        if pendingCount > 0 {
                            heroPill(systemImage: "bell.badge", label: "\(pendingCount) pending")
                        }
                    }
                }
                .padding(.leading, 4)

                Spacer()

                // Edit Button
                Button(action: onEdit) {
                    Image(systemName: "gearshape")
                        .font(.title3.bold())
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Color.white.opacity(0.15), in: Circle())
                }
            }

            // Divider
            Rectangle()
                .fill(Color.white.opacity(0.2))
                .frame(height: 1)

            // Summary Grid
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                summaryStat(title: "Meds", value: medicationCount, tint: .green)
                summaryStat(title: "Dx", value: conditionCount, tint: .purple)
                summaryStat(title: "All", value: allergyCount, tint: .orange)
                summaryStat(title: "Vis", value: encounterCount, tint: .blue)
            }
            .padding(.top, 8)
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [Color.teal, Color.blue.opacity(0.9)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .shadow(color: Color.black.opacity(0.15), radius: 10, y: 4)
    }

    // Keep your existing computed properties here
    private var initials: String {
        patient.name.split(separator: " ")
            .prefix(2)
            .compactMap { $0.first.map { String($0) } }
            .joined()
    }

    private var deceasedStatusLabel: String {
        if let deceasedDateTime = patient.deceasedDateTime, !deceasedDateTime.isEmpty {
            return "Deceased \(formattedDeceasedDate(from: deceasedDateTime))"
        }
        return "Deceased"
    }

    private func formattedDeceasedDate(from value: String) -> String {
        let isoFormatter = ISO8601DateFormatter()
        if let date = isoFormatter.date(from: value) {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
        let dateFormatter = DateFormatter()
        dateFormatter.calendar = Calendar(identifier: .gregorian)
        dateFormatter.locale = Locale(identifier: "en_US_POSIX")
        dateFormatter.dateFormat = "yyyy-MM-dd"
        if let date = dateFormatter.date(from: value) {
            return date.formatted(date: .abbreviated, time: .omitted)
        }
        return value
    }

    @ViewBuilder
    private func heroPill(systemImage: String, label: String) -> some View {
        Label(label, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .foregroundStyle(.white.opacity(0.92))
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color.white.opacity(0.12), in: Capsule())
    }

    @ViewBuilder
    private func summaryStat(title: String, value: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(value)")
                .font(.headline.weight(.bold))
                .foregroundStyle(.white)
            Text(title)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white.opacity(0.78))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}


struct SMARTEditPatientView: View {
    let patient: SMARTPatient
    let onSave: (SMARTPatient) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var firstName = ""
    @State private var lastName = ""
    @State private var birthDate = Date()
    @State private var gender = "unknown"
    @State private var preferredLanguage = ""
    @State private var generalPractitionerID = ""
    @State private var practitioners: [SMARTPractitioner] = []
    @State private var isSaving = false
    @State private var saveError: String? = nil
    @State private var providerPreferences = ProviderPreferences.shared

    private let genderOptions = ["male", "female", "non-binary", "other", "unknown"]
    private var isFormValid: Bool {
        !firstName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !lastName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Update patient demographics")
                            .font(.headline)
                        Text("Demographic and provider changes update the SMART patient record. Use this form for chart identity details, not clinical history.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    TextField("First name", text: $firstName, prompt: Text("Required"))
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                    TextField("Last name", text: $lastName, prompt: Text("Required"))
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                } header: {
                    Text("Identity")
                } footer: {
                    Text("First and last name are required to save demographic changes.")
                }

                Section {
                    DatePicker(
                        "Date of birth",
                        selection: $birthDate,
                        in: ...Date(),
                        displayedComponents: .date
                    )
                    Picker("Gender", selection: $gender) {
                        ForEach(genderOptions, id: \.self) { option in
                            Text(option.capitalized).tag(option)
                        }
                    }
                    TextField("Preferred language", text: $preferredLanguage, prompt: Text("Optional"))
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                } header: {
                    Text("Demographics")
                } footer: {
                    Text("Language is optional. Leave it blank if the SMART record should not carry a preferred language.")
                }

                Section {
                    if practitioners.isEmpty {
                        Text("No practitioners available right now")
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    } else {
                        Picker("General practitioner", selection: $generalPractitionerID) {
                            Text("None").tag("")
                            ForEach(practitioners) { practitioner in
                                Text(practitioner.name).tag(practitioner.id)
                            }
                        }
                    }
                } header: {
                    Text("Assigned provider")
                } footer: {
                    Text("Provider assignment is optional and can be cleared by choosing None.")
                }

                if let err = saveError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle("Edit SMART Patient")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button("Save Changes") { Task { await save() } }
                            .disabled(!isFormValid)
                            .fontWeight(.semibold)
                    }
                }
            }
            .task { await loadPractitioners() }
            .onAppear { populate() }
        }
    }

    private func populate() {
        firstName = patient.firstName
        lastName = patient.lastName
        gender = patient.gender ?? "unknown"
        preferredLanguage = patient.preferredLanguage ?? ""
        generalPractitionerID = patient.generalPractitionerID ?? ""

        if let birthDateString = patient.birthDate {
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            birthDate = formatter.date(from: birthDateString) ?? Date()
        }
    }

    private func loadPractitioners() async {
        practitioners = (try? await SMARTClient.shared.fetchPractitioners()) ?? []
        providerPreferences.applyDefaultPractitionerIfNeeded(
            currentID: &generalPractitionerID,
            practitioners: practitioners
        )
    }

    private func save() async {
        isSaving = true
        saveError = nil

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"

        do {
            let updatedPatient = try await SMARTClient.shared.updatePatient(
                SMARTPatientUpdate(
                    id: patient.id,
                    firstName: firstName,
                    lastName: lastName,
                    birthDate: formatter.string(from: birthDate),
                    gender: gender,
                    preferredLanguage: preferredLanguage.isEmpty ? nil : preferredLanguage,
                    generalPractitionerID: generalPractitionerID.isEmpty ? nil : generalPractitionerID
                )
            )
            onSave(updatedPatient)
            dismiss()
        } catch {
            saveError = "Save failed: \(error.localizedDescription)"
            isSaving = false
        }
    }
}

// MARK: - Clinical Cards

struct SMARTClinicalCard<Content: View>: View {
    let title:       String
    let systemImage: String
    let accentColor: Color
    let count:       Int
    let onAdd:       (() -> Void)?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Label(title, systemImage: systemImage)
                        .font(.headline)
                        .foregroundStyle(accentColor)
                    Text(sectionDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("\(count)")
                    .font(.caption.bold())
                    .foregroundStyle(accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(accentColor.opacity(0.14), in: Capsule())
                if let onAdd {
                    Button(action: onAdd) {
                        Label("Add", systemImage: "plus")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(accentColor)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(accentColor.opacity(0.12), in: Capsule())
                    }
                    .padding(.leading, 8)
                }
            }
            .padding(.horizontal)
            .padding(.vertical, 16)
            .background(accentColor.opacity(0.07))

            Divider()

            VStack(spacing: 0) {
                content
            }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.secondary.opacity(0.10), lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: Color.black.opacity(0.04), radius: 12, y: 6)
    }

    private var sectionDescription: String {
        switch title {
        case "Medications":
            return "Active therapies and medication history"
        case "Conditions":
            return "Problem list and working diagnoses"
        case "Allergies":
            return "Safety-critical intolerances and reactions"
        case "Encounters":
            return "Visit documentation and timeline"
        default:
            return "Clinical records"
        }
    }
}

// MARK: - Rows (Integrated with AmendmentManager)

private struct SMARTClinicalRowShell<Leading: View, Meta: View, MenuContent: View>: View {
    let accent: Color
    let isLocked: Bool
    let title: String
    let subtitle: String?
    @ViewBuilder let leading: Leading
    @ViewBuilder let meta: Meta
    @ViewBuilder let menu: MenuContent

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(accent.opacity(0.12))
                    .frame(width: 44, height: 44)
                leading
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                        if let subtitle, !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }
                    }

                    Spacer(minLength: 8)
                    menu
                }

                meta
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .background(Color(uiColor: .secondarySystemGroupedBackground))
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(isLocked ? .orange : accent.opacity(0.18))
                .frame(width: isLocked ? 4 : 2)
                .allowsHitTesting(false)
        }
    }
}

private struct SMARTRowActionMenu: View {
    let editAction: () -> Void
    let deleteAction: () -> Void

    var body: some View {
        Menu {
            Button(action: editAction) {
                Label("Edit", systemImage: "pencil")
            }
            Button(role: .destructive, action: deleteAction) {
                Label("Delete", systemImage: "trash")
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title3)
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
        }
    }
}

struct SMARTConditionRow: View {
    let cond:      SMARTCondition
    var manager:   SMARTAmendmentManager
    
    let onSave: (SMARTCondition) -> Void
    let onDelete: (SMARTCondition) async -> Void

    @State private var showingEdit = false
    @State private var showingDelete = false
    @State private var amendmentTarget: (id: String, type: SMARTClinicalSection, snapshot: SMARTEntrySnapshot, action: SMARTAmendmentAction)?
    @State private var lastDocumentingPractitionerName: String = ""

    var body: some View {
        SMARTClinicalRowShell(
            accent: .purple,
            isLocked: manager.isLocked(for: cond.id),
            title: cond.name,
            subtitle: cond.status.map { "Clinical status: \($0.capitalized)" }
        ) {
            Image(systemName: "cross.case.circle.fill")
                .font(.title3)
        } meta: {
            HStack(spacing: 8) {
                if let code = cond.code {
                    CodeBadge(label: "ICD-10", code: code, color: .purple)
                }
                if let status = cond.status {
                    StatusBadge(
                        text: status,
                        color: status == "active" ? .red : .green
                    )
                }
                if manager.isLocked(for: cond.id) {
                    StatusBadge(text: "Pending Review", color: .orange)
                }
            }
        } menu: {
            SMARTRowActionMenu(
                editAction: {
                    if manager.isLocked(for: cond.id) {
                        print("Conflict detected")
                    } else {
                        amendmentTarget = (
                            cond.id,
                            .condition,
                            SMARTEntrySnapshot(
                                name: cond.name,
                                detail: cond.name,
                                code: cond.code,
                                status: cond.status
                            ),
                            .update
                        )
                    }
                },
                deleteAction: {
                    showingDelete = true
                }
            )
        }
        .onTapGesture {
            if !manager.isLocked(for: cond.id) {
                // Optional: Make the row clickable to edit if desired
            }
        }
        .confirmationDialog(
            "Delete \(cond.name)?",
            isPresented: $showingDelete,
            titleVisibility: .visible
        ) {
            Button("Request Deletion", role: .destructive) {
                amendmentTarget = (
                    cond.id,
                    .condition,
                    SMARTEntrySnapshot(
                        name: cond.name,
                        detail: cond.name,
                        code: cond.code,
                        status: cond.status
                    ),
                    .delete
                )
            }
            Button("Cancel", role: .cancel) { }
        }
        .sheet(isPresented: $showingEdit) {
            SMARTConditionEditorView(condition: cond) { saved, _ in
                onSave(saved)
            }
        }
        .sheet(isPresented: amendmentTargetSheetBinding) {
            if let target = amendmentTarget {
                SMARTProposeAmendmentView(
                    entryId: target.id,
                    section: target.type,
                    currentSnapshot: target.snapshot,
                    action: target.action,
                    manager: manager
                )
            }
        }
    }

    private var amendmentTargetSheetBinding: Binding<Bool> {
        Binding(
            get: { amendmentTarget != nil },
            set: { isPresented in
                if !isPresented {
                    amendmentTarget = nil
                }
            }
        )
    }
}

struct SMARTMedicationRow: View {
    let med:       SMARTMedication
    var manager:   SMARTAmendmentManager

    let onSave: (SMARTMedication) -> Void
    let onDelete: (SMARTMedication) async -> Void

    @State private var showingEdit = false
    @State private var showingDelete = false
    @State private var amendmentTarget: (id: String, type: SMARTClinicalSection, snapshot: SMARTEntrySnapshot, action: SMARTAmendmentAction)?

    var body: some View {
        SMARTClinicalRowShell(
            accent: .green,
            isLocked: manager.isLocked(for: med.id),
            title: med.name,
            subtitle: med.dose
        ) {
            Image(systemName: "pill.circle.fill")
                .font(.title3)
        } meta: {
            HStack(spacing: 8) {
                if let code = med.code {
                    CodeBadge(label: "RxNorm", code: code, color: .green)
                }
                if let status = med.status {
                    StatusBadge(
                        text: status,
                        color: status == "active" ? .green : .secondary
                    )
                }
                if manager.isLocked(for: med.id) {
                    StatusBadge(text: "Pending Review", color: .orange)
                }
            }
        } menu: {
            SMARTRowActionMenu(
                editAction: {
                    if manager.isLocked(for: med.id) {
                        print("Conflict detected")
                    } else {
                        amendmentTarget = (
                            med.id,
                            .medication,
                            SMARTEntrySnapshot(
                                name: med.name,
                                detail: med.dose ?? "",
                                code: med.code,
                                status: med.status
                            ),
                            .update
                        )
                    }
                },
                deleteAction: {
                    showingDelete = true
                }
            )
        }
        .confirmationDialog(
            "Delete \(med.name)?",
            isPresented: $showingDelete,
            titleVisibility: .visible
        ) {
            Button("Request Deletion", role: .destructive) {
                amendmentTarget = (
                    med.id,
                    .medication,
                    SMARTEntrySnapshot(
                        name: med.name,
                        detail: med.dose ?? "",
                        code: med.code,
                        status: med.status
                    ),
                    .delete
                )
            }
            Button("Cancel", role: .cancel) { }
        }
        .sheet(isPresented: $showingEdit) {
            SMARTMedicationEditorView(medication: med) { saved, _ in
                onSave(saved)
            }
        }
        .sheet(isPresented: amendmentTargetSheetBinding) {
            if let target = amendmentTarget {
                SMARTProposeAmendmentView(
                    entryId: target.id,
                    section: target.type,
                    currentSnapshot: target.snapshot,
                    action: target.action,
                    manager: manager
                )
            }
        }
    }

    private var amendmentTargetSheetBinding: Binding<Bool> {
        Binding(
            get: { amendmentTarget != nil },
            set: { isPresented in
                if !isPresented {
                    amendmentTarget = nil
                }
            }
        )
    }
}

struct SMARTEncounterRow: View {
    let encounter: SMARTEncounter
    var manager:   SMARTAmendmentManager

    let onSave: (SMARTEncounter) -> Void
    let onDelete: (SMARTEncounter) async -> Void

    @State private var showingEdit = false
    @State private var showingDelete = false
    @State private var amendmentTarget: (id: String, type: SMARTClinicalSection, snapshot: SMARTEntrySnapshot, action: SMARTAmendmentAction)?

    var body: some View {
        SMARTClinicalRowShell(
            accent: .blue,
            isLocked: manager.isLocked(for: encounter.id),
            title: encounter.visitType,
            subtitle: encounter.complaint
        ) {
            Image(systemName: "stethoscope.circle.fill")
                .font(.title3)
        } meta: {
            HStack(spacing: 8) {
                if let visitDate = encounter.visitDate, !visitDate.isEmpty {
                    StatusBadge(text: encounterDateLabel(from: visitDate), color: .blue)
                }
                StatusBadge(text: encounter.status.capitalized, color: .secondary)
                if manager.isLocked(for: encounter.id) {
                    StatusBadge(text: "Pending Review", color: .orange)
                }
            }
        } menu: {
            SMARTRowActionMenu(
                editAction: {
                    if manager.isLocked(for: encounter.id) {
                        print("Conflict detected")
                    } else {
                        amendmentTarget = (
                            encounter.id,
                            .visit,
                            SMARTEntrySnapshot(
                                name: encounter.visitType,
                                detail: encounter.complaint ?? "",
                                code: nil,
                                status: nil
                            ),
                            .update
                        )
                    }
                },
                deleteAction: {
                    showingDelete = true
                }
            )
        }
        .confirmationDialog(
            "Delete this encounter?",
            isPresented: $showingDelete,
            titleVisibility: .visible
        ) {
            Button("Request Deletion", role: .destructive) {
                amendmentTarget = (
                    encounter.id,
                    .visit,
                    SMARTEntrySnapshot(
                        name: encounter.visitType,
                        detail: encounter.complaint ?? "",
                        code: nil,
                        status: encounter.status
                    ),
                    .delete
                )
            }
            Button("Cancel", role: .cancel) { }
        }
        .sheet(isPresented: $showingEdit) {
            SMARTEncounterEditorView(encounter: encounter) { saved, _ in
                onSave(saved)
            }
        }
        .sheet(isPresented: amendmentTargetSheetBinding) {
            if let target = amendmentTarget {
                SMARTProposeAmendmentView(
                    entryId: target.id,
                    section: target.type,
                    currentSnapshot: target.snapshot,
                    action: target.action,
                    manager: manager
                )
            }
        }
    }

    private var amendmentTargetSheetBinding: Binding<Bool> {
        Binding(
            get: { amendmentTarget != nil },
            set: { isPresented in
                if !isPresented {
                    amendmentTarget = nil
                }
            }
        )
    }

    private func encounterDateLabel(from value: String) -> String {
        String(value.prefix(10))
    }
}

struct SMARTAllergyRow: View {
    let allergy:   SMARTAllergy
    var manager:   SMARTAmendmentManager

    let onSave: (SMARTAllergy) -> Void
    let onDelete: (SMARTAllergy) async -> Void

    @State private var showingEdit = false
    @State private var showingDelete = false
    @State private var amendmentTarget: (id: String, type: SMARTClinicalSection, snapshot: SMARTEntrySnapshot, action: SMARTAmendmentAction)?

    var body: some View {
        SMARTClinicalRowShell(
            accent: .orange,
            isLocked: manager.isLocked(for: allergy.id),
            title: allergy.substance,
            subtitle: allergy.reaction
        ) {
            Image(systemName: "allergens.fill")
                .font(.title3)
        } meta: {
            HStack(spacing: 8) {
                if let criticality = allergy.criticality {
                    StatusBadge(
                        text: criticality,
                        color: criticality == "high" ? .red : .orange
                    )
                }
                if manager.isLocked(for: allergy.id) {
                    StatusBadge(text: "Pending Review", color: .orange)
                }
            }
        } menu: {
            SMARTRowActionMenu(
                editAction: {
                    if manager.isLocked(for: allergy.id) {
                        print("Conflict detected")
                    } else {
                        amendmentTarget = (
                            allergy.id,
                            .allergy,
                            SMARTEntrySnapshot(
                                name: allergy.substance,
                                detail: allergy.reaction ?? "",
                                code: nil,
                                status: allergy.criticality
                            ),
                            .update
                        )
                    }
                },
                deleteAction: {
                    showingDelete = true
                }
            )
        }
        .confirmationDialog(
            "Delete \(allergy.substance)?",
            isPresented: $showingDelete,
            titleVisibility: .visible
        ) {
            Button("Request Deletion", role: .destructive) {
                amendmentTarget = (
                    allergy.id,
                    .allergy,
                    SMARTEntrySnapshot(
                        name: allergy.substance,
                        detail: allergy.reaction ?? "",
                        code: nil,
                        status: allergy.criticality
                    ),
                    .delete
                )
            }
            Button("Cancel", role: .cancel) { }
        }
        .sheet(isPresented: $showingEdit) {
            SMARTAllergyEditorView(allergy: allergy) { saved, _ in
                onSave(saved)
            }
        }
        .sheet(isPresented: amendmentTargetSheetBinding) {
            if let target = amendmentTarget {
                SMARTProposeAmendmentView(
                    entryId: target.id,
                    section: target.type,
                    currentSnapshot: target.snapshot,
                    action: target.action,
                    manager: manager
                )
            }
        }
    }

    private var amendmentTargetSheetBinding: Binding<Bool> {
        Binding(
            get: { amendmentTarget != nil },
            set: { isPresented in
                if !isPresented {
                    amendmentTarget = nil
                }
            }
        )
    }
}

// ═══════════════════════════════════════════════════════════════
// SMART EDITORS (EXISTING)
// ═══════════════════════════════════════════════════════════════

struct SMARTConditionEditorView: View {
    let patientId: String
    let condition: SMARTCondition?
    let onSave: (SMARTCondition, String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var conditionName = ""
    @State private var icd10Code: String? = nil
    @State private var status = "active"
    @State private var showingICD10 = false
    @State private var isSaving = false
    @State private var saveError: String? = nil
    @State private var practitioners: [SMARTPractitioner] = []
    @State private var selectedPractitionerId = ""
    @State private var providerPreferences = ProviderPreferences.shared

    private let statuses = ["active", "resolved", "remission"]
    private var isFormValid: Bool {
        !conditionName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @Binding var documentingPractitionerName: String

    init(
        patientId: String? = nil,
        condition: SMARTCondition? = nil,
        documentingPractitionerName: Binding<String> = .constant(""),
        onSave: @escaping () async -> Void
    ) {
        self.patientId = patientId ?? condition?.patientId ?? ""
        self.condition = condition
        self._documentingPractitionerName = documentingPractitionerName
        self.onSave = { _, _ in
            Task { await onSave() }
        }
    }

    init(
        patientId: String? = nil,
        condition: SMARTCondition? = nil,
        documentingPractitionerName: Binding<String> = .constant(""),
        onSave: @escaping (SMARTCondition, String) -> Void
    ) {
        self.patientId = patientId ?? condition?.patientId ?? ""
        self.condition = condition
        self._documentingPractitionerName = documentingPractitionerName
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(condition == nil ? "Add a diagnosis" : "Update diagnosis details")
                            .font(.headline)
                        Text("Search for the diagnosis name and code first, then choose the clinical status that best matches the chart.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Button(action: { showingICD10 = true }) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Diagnosis")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(conditionName.isEmpty ? "Search ICD-11…" : conditionName)
                                    .font(.subheadline)
                                    .foregroundStyle(conditionName.isEmpty ? .tertiary : .primary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            if let code = icd10Code {
                                CodeBadge(label: "ICD-10", code: code, color: .purple)
                            }
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.purple)
                        }
                    }
                    .buttonStyle(.plain)

                    Picker("Clinical status", selection: $status) {
                        ForEach(statuses, id: \.self) { option in
                            Text(option.capitalized).tag(option)
                        }
                    }
                } header: {
                    Text("Condition details")
                } footer: {
                    Text("A diagnosis selection is required. Clinical status helps distinguish active problems from resolved history.")
                }

                Section {
                    if practitioners.isEmpty {
                        Text("No practitioners available")
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    } else {
                        Picker("Documenting provider", selection: $selectedPractitionerId) {
                            Text("None").tag("")
                            ForEach(practitioners) { practitioner in
                                Text(practitioner.name).tag(practitioner.id)
                            }
                        }
                    }
                } header: {
                    Text("Provider")
                }

                if let err = saveError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle(condition == nil ? "Add SMART Condition" : "Edit SMART Condition")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(condition == nil ? "Add Condition" : "Save Changes") { Task { await save() } }
                            .disabled(!isFormValid)
                            .fontWeight(.semibold)
                    }
                }
            }
            .sheet(isPresented: $showingICD10) {
                ICD11SearchView(
                    selectedDesc: $conditionName,
                    selectedCode: $icd10Code
                )
            }
            .onAppear { populate() }
            .task { await loadPractitioners() }
        }
    }

    private func populate() {
        guard let condition else { return }
        conditionName = condition.name
        icd10Code = condition.code
        status = condition.status ?? "active"
    }
    
    private func loadPractitioners() async {
        practitioners = (try? await SMARTClient.shared.fetchPractitioners()) ?? []
        providerPreferences.applyDefaultPractitionerIfNeeded(
            currentID: &selectedPractitionerId,
            practitioners: practitioners
        )
    }

    private func save() async {
        guard !patientId.isEmpty else {
            saveError = "Missing patient reference for this condition."
            return
        }

        isSaving = true
        saveError = nil

        do {
            let payload = SMARTConditionUpdate(
                id: condition?.id ?? UUID().uuidString,
                name: conditionName,
                code: icd10Code,
                status: status
            )

            let savedCondition: SMARTCondition
            if condition == nil {
                savedCondition = try await SMARTClient.shared.createCondition(payload, patientId: patientId)
            } else {
                savedCondition = try await SMARTClient.shared.updateCondition(payload)
            }

            let practitionerName = practitioners.first(where: { $0.id == selectedPractitionerId })?.name ?? "Clinician"
            documentingPractitionerName = practitionerName
            onSave(savedCondition, practitionerName)
            dismiss()
        } catch {
            saveError = "Save failed: \(error.localizedDescription)"
            isSaving = false
        }
    }
}

struct SMARTMedicationEditorView: View {
    let patientId: String
    let medication: SMARTMedication?
    let onSave: (SMARTMedication, String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var medicationName = ""
    @State private var rxcui: String? = nil
    @State private var dose = ""
    @State private var status = "active"
    @State private var showingRxNav = false
    @State private var isSaving = false
    @State private var saveError: String? = nil
    @State private var practitioners: [SMARTPractitioner] = []
    @State private var selectedPractitionerId = ""
    @State private var providerPreferences = ProviderPreferences.shared

    private let statuses = ["active", "stopped", "on-hold"]
    private var isFormValid: Bool {
        !medicationName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @Binding var documentingPractitionerName: String

    init(
        patientId: String? = nil,
        medication: SMARTMedication? = nil,
        documentingPractitionerName: Binding<String> = .constant(""),
        onSave: @escaping (SMARTMedication, String) -> Void
    ) {
        self.patientId = patientId ?? medication?.patientId ?? ""
        self.medication = medication
        self._documentingPractitionerName = documentingPractitionerName
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(medication == nil ? "Add a medication" : "Update medication details")
                            .font(.headline)
                        Text("Search RxNav for the medication first, then add dosing instructions and the current medication status.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Button(action: { showingRxNav = true }) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Medication name")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Text(medicationName.isEmpty ? "Search RxNav…" : medicationName)
                                    .font(.subheadline)
                                    .foregroundStyle(medicationName.isEmpty ? .tertiary : .primary)
                                    .multilineTextAlignment(.leading)
                            }
                            Spacer()
                            if let rxcui {
                                CodeBadge(label: "RxNorm", code: rxcui, color: .green)
                            }
                            Image(systemName: "magnifyingglass")
                                .foregroundStyle(.green)
                        }
                    }
                    .buttonStyle(.plain)

                    TextField("Dose / frequency", text: $dose)
                        .font(.subheadline)

                    Picker("Status", selection: $status) {
                        ForEach(statuses, id: \.self) { option in
                            Text(option.capitalized).tag(option)
                        }
                    }
                } header: {
                    Text("Medication details")
                } footer: {
                    Text("Medication selection is required. Dose and frequency are optional but improve chart usability.")
                }
                
                Section {
                    if practitioners.isEmpty {
                        Text("No practitioners available")
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    } else {
                        Picker("Documenting provider", selection: $selectedPractitionerId) {
                            Text("None").tag("")
                            ForEach(practitioners) { practitioner in
                                Text(practitioner.name).tag(practitioner.id)
                            }
                        }
                    }
                } header: {
                    Text("Provider")
                }

                if let err = saveError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle(medication == nil ? "Add SMART Medication" : "Edit SMART Medication")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(medication == nil ? "Add Medication" : "Save Changes") { Task { await save() } }
                            .disabled(!isFormValid)
                            .fontWeight(.semibold)
                    }
                }
            }
            .sheet(isPresented: $showingRxNav) {
                RxNavSearchView(selectedName: $medicationName, selectedRxcui: $rxcui)
            }
            .onAppear { populate() }
            .task { await loadPractitioners() }
        }
    }

    private func populate() {
        guard let medication else { return }
        medicationName = medication.name
        rxcui = medication.code
        dose = medication.dose ?? ""
        status = medication.status ?? "active"
    }
    
    private func loadPractitioners() async {
        practitioners = (try? await SMARTClient.shared.fetchPractitioners()) ?? []
        providerPreferences.applyDefaultPractitionerIfNeeded(
            currentID: &selectedPractitionerId,
            practitioners: practitioners
        )
    }

    private func save() async {
        guard !patientId.isEmpty else {
            saveError = "Missing patient reference for this medication."
            return
        }

        isSaving = true
        saveError = nil

        do {
            let payload = SMARTMedicationUpdate(
                id: medication?.id ?? UUID().uuidString,
                name: medicationName,
                code: rxcui,
                dose: dose.isEmpty ? nil : dose,
                status: status
            )

            let savedMedication: SMARTMedication
            if medication == nil {
                savedMedication = try await SMARTClient.shared.createMedication(payload, patientId: patientId)
            } else {
                savedMedication = try await SMARTClient.shared.updateMedication(payload)
            }

            let practitionerName = practitioners.first(where: { $0.id == selectedPractitionerId })?.name ?? "Clinician"
            documentingPractitionerName = practitionerName
            onSave(savedMedication, practitionerName)
            dismiss()
        } catch {
            saveError = "Save failed: \(error.localizedDescription)"
            isSaving = false
        }
    }
}

struct SMARTEncounterEditorView: View {
    let patientId: String
    let encounter: SMARTEncounter?
    let onSave: (SMARTEncounter, String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var visitType = "Follow-up"
    @State private var visitDate = Date()
    @State private var complaint = ""
    @State private var status = "finished"
    @State private var isSaving = false
    @State private var saveError: String? = nil
    @State private var practitioners: [SMARTPractitioner] = []
    @State private var selectedPractitionerId = ""
    @State private var providerPreferences = ProviderPreferences.shared

    private let visitTypes = [
        "Primary Care", "Emergency", "Specialist",
        "Telehealth", "Inpatient", "Follow-up"
    ]
    private let statuses = ["planned", "in-progress", "finished", "cancelled"]

    @Binding var documentingPractitionerName: String

    init(
        patientId: String? = nil,
        encounter: SMARTEncounter? = nil,
        documentingPractitionerName: Binding<String> = .constant(""),
        onSave: @escaping (SMARTEncounter, String) -> Void
    ) {
        self.patientId = patientId ?? encounter?.patientId ?? ""
        self.encounter = encounter
        self._documentingPractitionerName = documentingPractitionerName
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Encounter details") {
                    Picker("Visit type", selection: $visitType) {
                        ForEach(visitTypes, id: \.self) { option in
                            Text(option).tag(option)
                        }
                    }

                    DatePicker(
                        "Date of visit",
                        selection: $visitDate,
                        displayedComponents: .date
                    )

                    Picker("Status", selection: $status) {
                        ForEach(statuses, id: \.self) { option in
                            Text(option.capitalized).tag(option)
                        }
                    }
                }

                Section("Clinical notes") {
                    TextField("Chief complaint", text: $complaint, axis: .vertical)
                        .lineLimit(2...4)
                }

                Section {
                    if practitioners.isEmpty {
                        Text("No practitioners available")
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    } else {
                        Picker("Documenting provider", selection: $selectedPractitionerId) {
                            Text("None").tag("")
                            ForEach(practitioners) { practitioner in
                                Text(practitioner.name).tag(practitioner.id)
                            }
                        }
                    }
                } header: {
                    Text("Provider")
                }

                if let err = saveError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle(encounter == nil ? "Add SMART Encounter" : "Edit SMART Encounter")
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
            .onAppear { populate() }
            .task { await loadPractitioners() }
        }
    }

    private func populate() {
        guard let encounter else { return }
        visitType = encounter.visitType
        complaint = encounter.complaint ?? ""
        status = encounter.status

        if let visitDateString = encounter.visitDate {
            let isoFormatter = ISO8601DateFormatter()
            if let parsed = isoFormatter.date(from: visitDateString) {
                visitDate = parsed
                return
            }

            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd"
            visitDate = formatter.date(from: String(visitDateString.prefix(10))) ?? Date()
        }
    }
    
    private func loadPractitioners() async {
        practitioners = (try? await SMARTClient.shared.fetchPractitioners()) ?? []
        providerPreferences.applyDefaultPractitionerIfNeeded(
            currentID: &selectedPractitionerId,
            practitioners: practitioners
        )
    }

    private func save() async {
        guard !patientId.isEmpty else {
            saveError = "Missing patient reference for this encounter."
            return
        }

        isSaving = true
        saveError = nil

        do {
            let payload = SMARTEncounterUpdate(
                id: encounter?.id ?? UUID().uuidString,
                visitType: visitType,
                visitDate: ISO8601DateFormatter().string(from: visitDate),
                complaint: complaint.isEmpty ? nil : complaint,
                status: status
            )

            let savedEncounter: SMARTEncounter
            if encounter == nil {
                savedEncounter = try await SMARTClient.shared.createEncounter(payload, patientId: patientId)
            } else {
                savedEncounter = try await SMARTClient.shared.updateEncounter(payload)
            }

            let practitionerName = practitioners.first(where: { $0.id == selectedPractitionerId })?.name ?? "Clinician"
            documentingPractitionerName = practitionerName
            onSave(savedEncounter, practitionerName)
            dismiss()
        } catch {
            saveError = "Save failed: \(error.localizedDescription)"
            isSaving = false
        }
    }
}

struct SMARTAllergyEditorView: View {
    let patientId: String
    let allergy: SMARTAllergy?
    let onSave: (SMARTAllergy, String) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var substance = ""
    @State private var reaction = ""
    @State private var criticality = "low"
    @State private var isSaving = false
    @State private var saveError: String? = nil
    @State private var practitioners: [SMARTPractitioner] = []
    @State private var selectedPractitionerId = ""
    @State private var providerPreferences = ProviderPreferences.shared

    private let criticalities = ["high", "low", "unable-to-assess"]

    @Binding var documentingPractitionerName: String

    init(
        patientId: String? = nil,
        allergy: SMARTAllergy? = nil,
        documentingPractitionerName: Binding<String> = .constant(""),
        onSave: @escaping (SMARTAllergy, String) -> Void
    ) {
        self.patientId = patientId ?? allergy?.patientId ?? ""
        self.allergy = allergy
        self._documentingPractitionerName = documentingPractitionerName
        self.onSave = onSave
    }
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
                
                Section {
                    if practitioners.isEmpty {
                        Text("No practitioners available")
                            .foregroundStyle(.secondary)
                            .font(.subheadline)
                    } else {
                        Picker("Documenting provider", selection: $selectedPractitionerId) {
                            Text("None").tag("")
                            ForEach(practitioners) { practitioner in
                                Text(practitioner.name).tag(practitioner.id)
                            }
                        }
                    }
                } header: {
                    Text("Provider")
                }

                if let err = saveError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .navigationTitle(allergy == nil ? "Add SMART Allergy" : "Edit SMART Allergy")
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
            .onAppear { populate() }
            .task { await loadPractitioners() }
        }
    }

    private func populate() {
        guard let allergy else { return }
        substance = allergy.substance
        reaction = allergy.reaction ?? ""
        criticality = allergy.criticality ?? "low"
    }
    
    private func loadPractitioners() async {
        practitioners = (try? await SMARTClient.shared.fetchPractitioners()) ?? []
        providerPreferences.applyDefaultPractitionerIfNeeded(
            currentID: &selectedPractitionerId,
            practitioners: practitioners
        )
    }

    private func save() async {
        guard !patientId.isEmpty else {
            saveError = "Missing patient reference for this allergy."
            return
        }

        isSaving = true
        saveError = nil

        do {
            let payload = SMARTAllergyUpdate(
                id: allergy?.id ?? UUID().uuidString,
                substance: substance,
                reaction: reaction.isEmpty ? nil : reaction,
                criticality: criticality
            )

            let savedAllergy: SMARTAllergy
            if allergy == nil {
                savedAllergy = try await SMARTClient.shared.createAllergy(payload, patientId: patientId)
            } else {
                savedAllergy = try await SMARTClient.shared.updateAllergy(payload)
            }

            let practitionerName = practitioners.first(where: { $0.id == selectedPractitionerId })?.name ?? "Clinician"
            documentingPractitionerName = practitionerName
            onSave(savedAllergy, practitionerName)
            dismiss()
        } catch {
            saveError = "Save failed: \(error.localizedDescription)"
            isSaving = false
        }
    }
}
