//
//  SMARTSandboxView.swift
//  MeridianEHR
//

import SwiftUI
import Observation

@Observable
final class SMARTPatientStore {
    static let shared = SMARTPatientStore()

    private static let persistenceKey = "smart_patient_overrides"
    private(set) var overridesByID: [String: SMARTPatient] = [:]

    private init() {
        loadPersistedOverrides()
    }

    func record(_ patient: SMARTPatient) {
        overridesByID[patient.id] = patient
        persistOverrides()
    }

    func remove(id: String) {
        overridesByID.removeValue(forKey: id)
        persistOverrides()
    }

    func merge(with fetchedPatients: [SMARTPatient]) -> [SMARTPatient] {
        var mergedPatients: [SMARTPatient] = []
        var seenIDs = Set<String>()

        for patient in fetchedPatients {
            let resolvedPatient = overridesByID[patient.id] ?? patient
            mergedPatients.append(resolvedPatient)
            seenIDs.insert(patient.id)
        }

        let missingLocalPatients = overridesByID.values
            .filter { !seenIDs.contains($0.id) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }

        mergedPatients.insert(contentsOf: missingLocalPatients, at: 0)
        return mergedPatients
    }

    private func loadPersistedOverrides() {
        guard let data = UserDefaults.standard.data(forKey: Self.persistenceKey) else { return }
        guard let decoded = try? JSONDecoder().decode([String: SMARTPatient].self, from: data) else { return }
        overridesByID = decoded
    }

    private func persistOverrides() {
        guard let data = try? JSONEncoder().encode(overridesByID) else { return }
        UserDefaults.standard.set(data, forKey: Self.persistenceKey)
    }
}

struct SMARTSandboxView: View {
    @State private var patientStore = SMARTPatientStore.shared
    @State private var amendmentRegistry = SMARTAmendmentRegistry.shared
    @State private var authSession = SMARTClient.shared.authSession
    @State private var showingFHIRImport = false
    @State private var importError: String? = nil  // ADD THIS
    @State private var importedPatient: SMARTPatient? = nil
    @State private var autoGenerateSummary = false

    var body: some View {
        NavigationStack {
            SMARTPatientListView(
                patientStore: patientStore,
                amendmentRegistry: amendmentRegistry
            )
            .navigationTitle("Patients")
            .navigationBarTitleDisplayMode(.large)
            .navigationDestination(item: $importedPatient) { patient in
                SMARTPatientDetailView(
                    patient:             patient,
                    entryContext:        .patients,
                    autoGenerateSummary: autoGenerateSummary,
                    onPatientUpdated:    { _ in },
                    onPatientDeleted:    { _ in }
                )
            }
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        WorkspaceToolbarButtons()
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            showingFHIRImport = true
                        } label: {
                            Image(systemName: "square.and.arrow.down")
                        }
                    }
                   // ToolbarItem(placement: .topBarTrailing) {
                   //      // Server info button
                   //     Menu {
                   //         Label(authSession.configuration?.fhirBaseURL.absoluteString ?? "Configured SMART server", systemImage: "server.rack")
                   //         Label(
                   //             authSession.mode == .protected ? "FHIR R4 · OAuth 2.0 PKCE" : "FHIR R4 · Open access",
                   //             systemImage: authSession.mode == .protected ? "lock.shield.fill" : "lock.open.fill"
                    //        )
                    //        if authSession.mode == .protected, let signedInUser = authSession.signedInUserDescription {
                    //            Label(signedInUser, systemImage: "person.crop.circle.badge.checkmark")
                    //        }
                    //        if authSession.mode == .protected {
                    //            Divider()
                    //            Button("Sign Out", role: .destructive) {
                    //                authSession.signOut()
                    //            }
                    //        }
                    //    } label: {
                    //        Image(systemName: "info.circle")
                    //    }
                   // }
                }
        }
        .task {
            amendmentRegistry.reload()
        }
        .fhirImport(isPresented: $showingFHIRImport, onImport: handleFHIRImport)
        .alert("Import Failed", isPresented: Binding(        // ADD THIS BLOCK
            get: { importError != nil },
            set: { if !$0 { importError = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importError ?? "The import could not be completed.")
        //.navigationDestination(item: $importedPatient) { patient in
         //   SMARTPatientDetailView(
         //       patient:          patient,
         //       entryContext:     .patients,
         //       autoGenerateSummary: autoGenerateSummary,
         //       onPatientUpdated: { _ in },
         //       onPatientDeleted: { _ in }
         //   )
         //   }
        }
    }
    private func handleFHIRImport(_ result: FHIRImportResult, generateSummary: Bool) async {
        let p = result.patient
        do {
            let created = try await SMARTClient.shared.createPatient(
                SMARTPatientCreate(
                    firstName:             p.firstName,
                    lastName:              p.lastName,
                    birthDate:             p.birthDate ?? "1900-01-01",
                    gender:                p.gender    ?? "unknown",
                    preferredLanguage:     p.preferredLanguage,
                    generalPractitionerID: p.generalPractitionerID
                )
            )
            let pid = created.id
            patientStore.record(created)

            await withTaskGroup(of: Void.self) { group in
                for med in result.medications {
                    group.addTask {
                        _ = try? await SMARTClient.shared.createMedication(
                            SMARTMedicationUpdate(id: med.id, name: med.name, code: med.code,
                                                 dose: med.dose, status: med.status ?? "active"),
                            patientId: pid)
                    }
                }
                for cond in result.conditions {
                    group.addTask {
                        _ = try? await SMARTClient.shared.createCondition(
                            SMARTConditionUpdate(id: cond.id, name: cond.name, code: cond.code,
                                                status: cond.status ?? "active"),
                            patientId: pid)
                    }
                }
                for allergy in result.allergies {
                    group.addTask {
                        _ = try? await SMARTClient.shared.createAllergy(
                            SMARTAllergyUpdate(id: allergy.id, substance: allergy.substance,
                                              reaction: allergy.reaction,
                                              criticality: allergy.criticality ?? "low"),
                            patientId: pid)
                    }
                }
                for enc in result.encounters {
                    group.addTask {
                        _ = try? await SMARTClient.shared.createEncounter(
                            SMARTEncounterUpdate(id: enc.id, visitType: enc.visitType,
                                                visitDate: enc.visitDate ?? ISO8601DateFormatter().string(from: Date()),
                                                complaint: enc.complaint, status: enc.status),
                            patientId: pid)
                    }
                }
            }

            // Navigate into the chart and optionally trigger summary generation
            await MainActor.run {
                autoGenerateSummary = generateSummary
            }
            try? await Task.sleep(for: .milliseconds(50))
            await MainActor.run {
                importedPatient = created
            }

        } catch {
            await MainActor.run {
                importError = "Import failed: \(error.localizedDescription)"
            }
        }
    }
}

// ── Patient list ───────────────────────────────────────────────────────────
struct SMARTPatientListView: View {
    let patientStore: SMARTPatientStore
    let amendmentRegistry: SMARTAmendmentRegistry

    @State private var patients:  [SMARTPatient] = []
    @State private var practitionerDirectory = SMARTPractitionerDirectory.shared
    @State private var isLoading  = true
    @State private var isLoadingMore = false
    @State private var error:     String? = nil
    @State private var searchText = ""
    @State private var showingNewPatient = false
    @State private var showingAmendmentCenter = false
    @State private var totalPatients: Int? = nil
    @State private var nextPatientsPageURL: URL? = nil

    var filtered: [SMARTPatient] {
        guard !searchText.isEmpty else { return patients }
        return patients.filter {
            $0.name.localizedCaseInsensitiveContains(searchText) ||
            ($0.mrn ?? "").localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        Group {
            if isLoading {
                VStack(spacing: 16) {
                    ProgressView()
                        .scaleEffect(1.2)
                    Text("Connecting to SMART sandbox…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                ContentUnavailableView(
                    "Could not load patients",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
            } else if patients.isEmpty {
                ContentUnavailableView(
                    "No patients found",
                    systemImage: "person.2.slash",
                    description: Text("The sandbox returned no patient records.")
                )
            } else if filtered.isEmpty {
                ContentUnavailableView.search(text: searchText)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        patientListSummary

                        LazyVStack(spacing: 14) {
                            ForEach(filtered) { patient in
                                NavigationLink(
                                    destination: SMARTPatientDetailView(
                                        patient: patient,
                                        entryContext: .patients,
                                        onPatientUpdated: { updatedPatient in
                                            applyPatientUpdate(updatedPatient)
                                        },
                                        onPatientDeleted: { deletedPatientID in
                                            removePatient(id: deletedPatientID)
                                        }
                                    )
                                ) {
                                    SMARTPatientRow(
                                        patient: patient,
                                        pendingAmendments: pendingAmendmentCount(for: patient),
                                        providerName: practitionerDirectory.displayName(for: patient.generalPractitionerID)
                                    )
                                }
                                .buttonStyle(.plain)
                            }

                            if shouldShowLoadMore {
                                loadMoreButton
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.vertical, 18)
                }
                .refreshable { await load() }
            }
        }
        .background(
            LinearGradient(
                colors: [
                    Color(uiColor: .systemGroupedBackground),
                    Color(uiColor: .secondarySystemGroupedBackground)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: "Search patients…"
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    showingAmendmentCenter = true
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "tray.full")
                        if amendmentRegistry.totalPendingCount > 0 {
                            Circle()
                                .fill(.red)
                                .frame(width: 10, height: 10)
                                .offset(x: 7, y: -5)
                        }
                    }
                    .accessibilityLabel("Amendment Center")
                }
            }

       //     ToolbarItem(placement: .primaryAction) {
       //         Button {
       //             showingNewPatient = true
       //         } label: {
       //             Image(systemName: "person.badge.plus")
       //         }
       //     }
        }
        .task {
            amendmentRegistry.reload()
            await practitionerDirectory.preload()
            await load()
        }
        .sheet(isPresented: $showingNewPatient) {
            SMARTNewPatientView { patient in
                patientStore.record(patient)
                patients = patientStore.merge(with: patients)
            }
        }
        .sheet(isPresented: $showingAmendmentCenter) {
            SMARTAmendmentCenterView(registry: amendmentRegistry)
        }
    }

    private func load() async {
        isLoading = true
        nextPatientsPageURL = nil
        totalPatients = nil
        error     = nil
        do {
            let page = try await SMARTClient.shared.fetchPatientsPage()
            totalPatients = page.total
            nextPatientsPageURL = page.nextPageURL
            patients = patientStore.merge(with: page.patients)
            isLoading = false
        } catch {
            self.error = "Failed to reach sandbox: \(error.localizedDescription)"
            isLoading  = false
        }
    }

    private func loadMorePatients() async {
        guard let nextPatientsPageURL, !isLoadingMore else { return }
        isLoadingMore = true
        defer { isLoadingMore = false }

        do {
            let page = try await SMARTClient.shared.fetchPatientsPage(nextPageURL: nextPatientsPageURL)
            totalPatients = page.total
            self.nextPatientsPageURL = page.nextPageURL
            let combinedPatients = patients + page.patients.filter { nextPatient in
                !patients.contains(where: { $0.id == nextPatient.id })
            }
            patients = patientStore.merge(with: combinedPatients)
        } catch {
            self.error = "Failed to load more patients: \(error.localizedDescription)"
        }
    }

    private func applyPatientUpdate(_ updatedPatient: SMARTPatient) {
        patientStore.record(updatedPatient)
        patients = patientStore.merge(with: patients)
    }

    private func removePatient(id: String) {
        patientStore.remove(id: id)
        amendmentRegistry.removeArchive(patientID: id)
        patients.removeAll { $0.id == id }
    }

    private var patientListSummary: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Clinical Workspace")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Search the SMART panel, review pending patient-entered changes, and move directly into chart work.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "stethoscope")
                    .font(.title2)
                    .foregroundStyle(Color(red: 0.15, green: 0.48, blue: 0.63))
                    .padding(12)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            HStack(spacing: 12) {
                patientSummaryTile(
                    title: "Visible Patients",
                    value: "\(filtered.count)",
                    detail: patientCountDetail,
                    tint: Color(red: 0.15, green: 0.48, blue: 0.63)
                )
                patientSummaryTile(
                    title: "Pending Reviews",
                    value: "\(amendmentRegistry.totalPendingCount)",
                    detail: amendmentRegistry.totalPendingCount == 0 ? "Inbox clear" : "Needs attention",
                    tint: .orange
                )
                patientSummaryTile(
                    title: "Sources",
                    value: "SMART",
                    detail: "FHIR R4 sandbox",
                    tint: Color(red: 0.23, green: 0.58, blue: 0.45)
                )
            }
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [
                    Color(uiColor: .secondarySystemGroupedBackground),
                    Color(uiColor: .tertiarySystemGroupedBackground)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.05), radius: 18, y: 10)
    }

    private func patientSummaryTile(title: String, value: String, detail: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(tint)
            Text(value)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.primary)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func pendingAmendmentCount(for patient: SMARTPatient) -> Int {
        amendmentRegistry.pendingEntries.filter { $0.patientID == patient.id }.count
    }

    private var patientCountDetail: String {
        if !searchText.isEmpty {
            return "Search results"
        }
        if let totalPatients {
            return "\(patients.count) of \(totalPatients) loaded"
        }
        return "Current panel"
    }

    private var shouldShowLoadMore: Bool {
        nextPatientsPageURL != nil && searchText.isEmpty
    }

    @ViewBuilder
    private var loadMoreButton: some View {
        Button {
            Task { await loadMorePatients() }
        } label: {
            HStack(spacing: 10) {
                if isLoadingMore {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: "arrow.down.circle")
                }
                Text(isLoadingMore ? "Loading more patients…" : "Load more patients")
                    .font(.subheadline.weight(.semibold))
                if let totalPatients {
                    Text("\(patients.count)/\(totalPatients)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(Color(uiColor: .separator).opacity(0.16), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .disabled(isLoadingMore)
    }
}

struct SMARTAmendmentCenterView: View {
    let registry: SMARTAmendmentRegistry
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filteredPending: [SMARTAmendmentArchiveEntry] {
        filter(entries: registry.pendingEntries)
    }

    private var filteredHistory: [SMARTAmendmentArchiveEntry] {
        filter(entries: registry.historyEntries)
    }

    var body: some View {
        NavigationStack {
            Group {
                if filteredPending.isEmpty && filteredHistory.isEmpty {
                    ContentUnavailableView(
                        "No amendment activity",
                        systemImage: "text.badge.clock",
                        description: Text("Pending and resolved SMART amendments will appear here.")
                    )
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            amendmentInboxSummary

                            if !filteredPending.isEmpty {
                                amendmentSectionHeader(
                                    title: "Pending Review",
                                    detail: filteredPending.count == 1 ? "1 request needs action" : "\(filteredPending.count) requests need action",
                                    tint: .orange
                                )

                                LazyVStack(spacing: 12) {
                                    ForEach(filteredPending) { entry in
                                        NavigationLink {
                                            SMARTAmendmentReviewView(entry: entry, registry: registry)
                                        } label: {
                                            amendmentEntryRow(entry, emphasizesAction: true)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            if !filteredHistory.isEmpty {
                                amendmentSectionHeader(
                                    title: "History",
                                    detail: filteredHistory.count == 1 ? "1 resolved amendment" : "\(filteredHistory.count) resolved amendments",
                                    tint: .teal
                                )

                                LazyVStack(spacing: 12) {
                                    ForEach(filteredHistory) { entry in
                                        amendmentEntryRow(entry, emphasizesAction: false)
                                    }
                                }
                            }
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 18)
                    }
                }
            }
            .navigationTitle("Amendments")
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $searchText, prompt: "Search patient, author, or reason")
            .background(
                LinearGradient(
                    colors: [
                        Color(uiColor: .systemGroupedBackground),
                        Color(uiColor: .secondarySystemGroupedBackground)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
            )
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private func filter(entries: [SMARTAmendmentArchiveEntry]) -> [SMARTAmendmentArchiveEntry] {
        guard !searchText.isEmpty else { return entries }
        return entries.filter {
            $0.patientName.localizedCaseInsensitiveContains(searchText) ||
            $0.amendment.author.localizedCaseInsensitiveContains(searchText) ||
            $0.amendment.reason.localizedCaseInsensitiveContains(searchText)
        }
    }

    @ViewBuilder
    private func amendmentEntryRow(_ entry: SMARTAmendmentArchiveEntry, emphasizesAction: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Circle()
                    .fill(statusColor(entry.amendment.status).opacity(0.15))
                    .frame(width: 42, height: 42)
                    .overlay(
                        Image(systemName: iconName(for: entry.amendment))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(statusColor(entry.amendment.status))
                    )

                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.patientName)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(title(for: entry.amendment))
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                }

                Spacer(minLength: 10)

                if emphasizesAction {
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 4)
                }
            }

            HStack(spacing: 8) {
                amendmentPill(entry.amendment.status.displayName, tint: statusColor(entry.amendment.status))
                amendmentPill(entry.amendment.author, tint: .blue)
                amendmentPill(entry.amendment.source.displayName, tint: sourceColor(entry.amendment.source))
                amendmentPill(sectionTitle(entry.amendment.section), tint: .secondary)
            }

            Text(entry.amendment.reason)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                Label(entry.amendment.timestamp.formatted(date: .abbreviated, time: .shortened), systemImage: "clock")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(entry.patientID)
                    .font(.caption2)
                    .fontDesign(.monospaced)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(16)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 1)
        )
    }

    private var amendmentInboxSummary: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Review Inbox")
                        .font(.title3.weight(.semibold))
                    Text("Patient-entered amendments move through this queue before becoming part of the working record.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "tray.full.fill")
                    .font(.title2)
                    .foregroundStyle(.orange)
                    .padding(12)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            HStack(spacing: 12) {
                amendmentMetricTile(
                    title: "Pending",
                    value: "\(filteredPending.count)",
                    detail: filteredPending.isEmpty ? "Inbox clear" : "Awaiting review",
                    tint: .orange
                )
                amendmentMetricTile(
                    title: "History",
                    value: "\(filteredHistory.count)",
                    detail: "Resolved activity",
                    tint: .teal
                )
                amendmentMetricTile(
                    title: "Scope",
                    value: "SMART",
                    detail: "FHIR chart changes",
                    tint: .blue
                )
            }
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [
                    Color(uiColor: .secondarySystemGroupedBackground),
                    Color(uiColor: .tertiarySystemGroupedBackground)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 26, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 1)
        )
    }

    private func amendmentSectionHeader(title: String, detail: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.headline)
                .foregroundStyle(.primary)
            Text(detail)
                .font(.caption)
                .foregroundStyle(tint)
        }
    }

    private func amendmentMetricTile(title: String, value: String, detail: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(tint)
            Text(value)
                .font(.title3.weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func amendmentPill(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(tint.opacity(0.12), in: Capsule())
    }

    private func title(for amendment: SMARTAmendment) -> String {
        switch amendment.action {
        case .update:
            return "Proposed: \(amendment.before.name)"
        case .delete:
            return "Delete: \(amendment.before.name)"
        }
    }

    private func statusColor(_ status: SMARTAmendmentStatus) -> Color {
        switch status {
        case .proposed: return .orange
        case .approved: return .green
        case .rejected: return .red
        }
    }

    private func iconName(for amendment: SMARTAmendment) -> String {
        switch amendment.action {
        case .update:
            return "square.and.pencil"
        case .delete:
            return "trash"
        }
    }

    private func sectionTitle(_ section: SMARTClinicalSection) -> String {
        switch section {
        case .condition:
            return "Condition"
        case .medication:
            return "Medication"
        case .allergy:
            return "Allergy"
        case .visit:
            return "Encounter"
        case .insurance:
            return "Insurance"
        }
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

struct SMARTAmendmentReviewView: View {
    let entry: SMARTAmendmentArchiveEntry
    let registry: SMARTAmendmentRegistry

    @Environment(\.dismiss) private var dismiss
    @State private var isApplying = false
    @State private var errorMessage: String? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                reviewHeaderCard

                reviewSectionCard("Request") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(title(for: entry.amendment))
                            .font(.headline)
                    HStack(spacing: 8) {
                        reviewPill(entry.amendment.status.displayName, tint: statusColor(entry.amendment.status))
                        reviewPill(entry.amendment.author, tint: .blue)
                        reviewPill(entry.amendment.source.displayName, tint: sourceColor(entry.amendment.source))
                        reviewPill(sectionTitle(entry.amendment.section), tint: .secondary)
                    }
                        Label(entry.amendment.timestamp.formatted(date: .abbreviated, time: .shortened), systemImage: "clock")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(entry.amendment.reason)
                            .font(.body)
                            .foregroundStyle(.primary)
                    }
                }

                HStack(alignment: .top, spacing: 14) {
                    reviewSectionCard("Current Value") {
                        amendmentSnapshotView(entry.amendment.before, tint: .secondary)
                    }

                    reviewSectionCard(entry.amendment.action == .delete ? "Requested Deletion" : "Proposed Value") {
                        if entry.amendment.action == .delete {
                            Label("This request removes the current SMART record.", systemImage: "trash")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.red)
                        } else {
                            amendmentSnapshotView(entry.amendment.after, tint: .teal)
                        }
                    }
                }

                if let errorMessage {
                    Label(errorMessage, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                        .font(.caption)
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }

                HStack(spacing: 12) {
                    Button("Reject", role: .destructive) {
                        reject()
                    }
                    .buttonStyle(.bordered)
                    .disabled(isApplying)

                    Button {
                        Task { await approve() }
                    } label: {
                        HStack(spacing: 8) {
                            if isApplying {
                                ProgressView()
                                    .controlSize(.small)
                            }
                            Text("Approve Amendment")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(isApplying)
                }
            }
            .padding(20)
        }
        .navigationTitle("Review Amendment")
        .navigationBarTitleDisplayMode(.inline)
        .background(
            LinearGradient(
                colors: [
                    Color(uiColor: .systemGroupedBackground),
                    Color(uiColor: .secondarySystemGroupedBackground)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isApplying {
                    ProgressView()
                }
            }
        }
    }

    @ViewBuilder
    private func amendmentSnapshotView(_ snapshot: SMARTEntrySnapshot, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(snapshot.name)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            if !snapshot.detail.isEmpty {
                Text(snapshot.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let code = snapshot.code, !code.isEmpty {
                Text(code)
                    .font(.caption)
                    .fontDesign(.monospaced)
                    .foregroundStyle(.secondary)
            }
            if let status = snapshot.status, !status.isEmpty {
                reviewPill(status.capitalized, tint: tint)
            }
        }
    }

    private var reviewHeaderCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.patientName)
                        .font(.title3.weight(.semibold))
                    Text(entry.patientID)
                        .font(.caption)
                        .fontDesign(.monospaced)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: entry.amendment.action == .delete ? "trash.fill" : "square.and.pencil")
                    .font(.title2)
                    .foregroundStyle(statusColor(entry.amendment.status))
                    .padding(12)
                    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            }

            Text("Review the requested chart change, compare the current and proposed values, and then approve or reject the amendment.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .background(
            LinearGradient(
                colors: [
                    Color(uiColor: .secondarySystemGroupedBackground),
                    Color(uiColor: .tertiarySystemGroupedBackground)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 24, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 1)
        )
    }

    private func reviewSectionCard<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title)
                .font(.headline)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color(uiColor: .separator).opacity(0.18), lineWidth: 1)
        )
    }

    private func reviewPill(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(tint.opacity(0.12), in: Capsule())
    }

    private func approve() async {
        isApplying = true
        errorMessage = nil

        do {
            try await applyApprovedAmendment(entry.amendment)
            _ = registry.resolve(patientID: entry.patientID, amendmentID: entry.amendment.id, mode: .approve)
            await MainActor.run { dismiss() }
        } catch {
            errorMessage = "Failed to apply amendment: \(error.localizedDescription)"
        }

        isApplying = false
    }

    private func reject() {
        errorMessage = nil
        _ = registry.resolve(patientID: entry.patientID, amendmentID: entry.amendment.id, mode: .reject)
        dismiss()
    }

    private func title(for amendment: SMARTAmendment) -> String {
        switch amendment.action {
        case .update:
            return "Proposed: \(amendment.before.name)"
        case .delete:
            return "Delete: \(amendment.before.name)"
        }
    }

    private func statusColor(_ status: SMARTAmendmentStatus) -> Color {
        switch status {
        case .proposed: return .orange
        case .approved: return .green
        case .rejected: return .red
        }
    }

    private func sectionTitle(_ section: SMARTClinicalSection) -> String {
        switch section {
        case .condition:
            return "Condition"
        case .medication:
            return "Medication"
        case .allergy:
            return "Allergy"
        case .visit:
            return "Encounter"
        case .insurance:
            return "Insurance"
        }
    }

    private func sourceColor(_ source: SMARTAmendmentSource) -> Color {
        switch source {
        case .clinician:
            return .indigo
        case .smartImport:
            return .teal
        }
    }

    private func applyApprovedAmendment(_ amendment: SMARTAmendment) async throws {
        if amendment.action == .delete {
            switch amendment.section {
            case .condition:
                try await SMARTClient.shared.deleteCondition(id: amendment.entryId)
            case .medication:
                try await SMARTClient.shared.deleteMedication(id: amendment.entryId)
            case .allergy:
                try await SMARTClient.shared.deleteAllergy(id: amendment.entryId)
            case .visit:
                try await SMARTClient.shared.deleteEncounter(id: amendment.entryId)
            case .insurance:
                throw NSError(domain: "MeridianEHR", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "Insurance deletion approval is not implemented for SMART records."
                ])
            }
            return
        }

        switch amendment.section {
        case .condition:
            _ = try await SMARTClient.shared.updateCondition(
                SMARTConditionUpdate(
                    id: amendment.entryId,
                    name: amendment.after.name,
                    code: amendment.after.code,
                    status: amendment.after.status ?? amendment.before.status ?? "active"
                )
            )
        case .medication:
            _ = try await SMARTClient.shared.updateMedication(
                SMARTMedicationUpdate(
                    id: amendment.entryId,
                    name: amendment.after.name,
                    code: amendment.after.code,
                    dose: amendment.after.detail.isEmpty ? nil : amendment.after.detail,
                    status: amendment.after.status ?? amendment.before.status ?? "active"
                )
            )
        case .allergy:
            _ = try await SMARTClient.shared.updateAllergy(
                SMARTAllergyUpdate(
                    id: amendment.entryId,
                    substance: amendment.after.name,
                    reaction: amendment.after.detail.isEmpty ? nil : amendment.after.detail,
                    criticality: amendment.after.status ?? amendment.before.status ?? "low"
                )
            )
        case .visit:
            _ = try await SMARTClient.shared.updateEncounter(
                SMARTEncounterUpdate(
                    id: amendment.entryId,
                    visitType: amendment.after.name,
                    visitDate: ISO8601DateFormatter().string(from: Date()),
                    complaint: amendment.after.detail.isEmpty ? nil : amendment.after.detail,
                    status: amendment.after.status ?? amendment.before.status ?? "finished"
                )
            )
        case .insurance:
            throw NSError(domain: "MeridianEHR", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "Insurance amendment approval is not implemented for SMART records."
            ])
        }
    }
}

struct SMARTNewPatientView: View {
    var title: String = "Add Patient"
    var actionTitle: String = "Save"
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
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Begin a new patient intake")
                            .font(.headline)
                        Text("Start with identity and care-team assignment. After save, the full chart opens so medications, diagnoses, allergies, and encounters can be documented in context.")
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
                    Text("First and last name are required before the intake can be created.")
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
                    Text("Use the demographic values you want written to the SMART patient record. Language is optional.")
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
                    Text("Provider assignment is optional. You can continue without one and add it later from the chart.")
                }

                if let err = saveError {
                    Section {
                        Label(err, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                            .font(.caption)
                    }
                }
            }
            .scrollContentBackground(.hidden)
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
            )
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if isSaving {
                        ProgressView()
                    } else {
                        Button(actionTitle) { Task { await save() } }
                            .disabled(!isFormValid)
                            .fontWeight(.semibold)
                    }
                }
            }
            .task { await loadPractitioners() }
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
            let patient = try await SMARTClient.shared.createPatient(
                SMARTPatientCreate(
                    firstName: firstName,
                    lastName: lastName,
                    birthDate: formatter.string(from: birthDate),
                    gender: gender,
                    preferredLanguage: preferredLanguage.isEmpty ? nil : preferredLanguage,
                    generalPractitionerID: generalPractitionerID.isEmpty ? nil : generalPractitionerID
                )
            )
            onSave(patient)
            dismiss()
        } catch {
            saveError = "Save failed: \(error.localizedDescription)"
            isSaving = false
        }
    }
}

// ── Patient row ────────────────────────────────────────────────────────────
struct SMARTPatientRow: View {
    let patient: SMARTPatient
    let pendingAmendments: Int
    let providerName: String?

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            ZStack(alignment: .topTrailing) {
                ZStack {
                    Circle()
                        .fill(avatarColor.opacity(0.14))
                        .frame(width: 52, height: 52)
                    Text(initials)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(avatarColor)
                }
                if pendingAmendments > 0 {
                    Circle()
                        .fill(.orange)
                        .frame(width: 12, height: 12)
                        .overlay(Circle().stroke(Color(.systemBackground), lineWidth: 2))
                        .offset(x: 3, y: -2)
                }
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(patient.name)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(.primary)
                        if let mrn = patient.mrn {
                            Text("MRN \(mrn)").font(.caption.weight(.medium)).fontDesign(.monospaced).foregroundStyle(.secondary)
                        } else {
                            Text("SMART patient record").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 12)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.tertiary)
                        .padding(.top, 4)
                }

                // Badges
                HStack(spacing: 6) {
                    if let gender = patient.gender, !gender.isEmpty {
                        rowPill(gender.capitalized, tint: Color(red: 0.26, green: 0.54, blue: 0.76))
                    }
                    if patient.isDeceased { rowPill("Deceased", tint: .red) }
                    if pendingAmendments > 0 {
                        rowPill(pendingAmendments == 1 ? "1 pending review" : "\(pendingAmendments) pending reviews", tint: .orange)
                    }
                }

                // Meta Info
                VStack(alignment: .leading, spacing: 4) {
                    if let dob = patient.birthDate, !dob.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "calendar").font(.caption2).foregroundStyle(.secondary)
                            Text("\(dobSummary(dob))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let language = patient.preferredLanguage, !language.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "globe").font(.caption2).foregroundStyle(.secondary)
                            Text(language).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if let providerName, !providerName.isEmpty {
                        HStack(spacing: 4) {
                            Image(systemName: "stethoscope").font(.caption2).foregroundStyle(.secondary)
                            Text("Assigned: \(providerName)").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
        .padding(14)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color(.separator).opacity(0.25), lineWidth: 1)
        )
        .shadow(color: Color.black.opacity(0.04), radius: 8, y: 4)
    }

    // --- Required Helpers ---
    private var initials: String {
        patient.name.split(separator: " ")
            .prefix(2)
            .compactMap { $0.first.map { String($0) } }
            .joined()
    }

    private var avatarColor: Color {
        let colours: [Color] = [.teal, .blue, .purple, .green, .orange, .indigo]
        return colours[abs(patient.id.hashValue) % colours.count]
    }

    private func dobSummary(_ dob: String) -> String {
        if let age = age(from: dob) {
            return "\(dob)  •  \(age)y"
        }
        return dob
    }

    private func age(from dob: String) -> Int? {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        guard let birthDate = formatter.date(from: dob) else { return nil }
        return Calendar.current.dateComponents([.year], from: birthDate, to: Date()).year
    }

    private var deceasedSummary: String {
        if let deceasedDateTime = patient.deceasedDateTime, !deceasedDateTime.isEmpty {
            return "Deceased \(formattedDeceasedDate(from: deceasedDateTime))"
        }
        return "Marked deceased"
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

    private func rowPill(_ title: String, tint: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.12), in: Capsule())
    }
}
