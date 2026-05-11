//
//  ContentView.swift
//  MeridianEHR
//
//  Created by Max Phoenix on 4/27/26.
//

import SwiftUI
import Charts

struct ContentView: View {
    @State private var authSession = SMARTClient.shared.authSession
    @State private var workspacePanels = WorkspacePanelCoordinator.shared

    var body: some View {
        Group {
            if authSession.canAccessSandbox {
                TabView {
                    AssociatesView()
                        .tabItem {
                            Label("Associates", systemImage: "stethoscope.circle.fill")
                        }
                    SMARTSandboxView()
                        .tabItem {
                            Label("Patients", systemImage: "person.2.fill")
                        }


                    NewIntakeTabView()
                        .tabItem {
                            Label("New Intake", systemImage: "person.text.rectangle")
                        }

                    SMARTAnalyticsDashboardView()
                        .tabItem {
                            Label("Analytics", systemImage: "chart.bar.fill")
                        }
                }
            } else {
                NavigationStack {
                    SMARTSandboxAccessView(session: authSession)
                }
            }
        }
        .sheet(item: workspacePanelBinding) { panel in
            switch panel {
            case .accounts:
                AccountsView()
            case .settings:
                SettingsView()
            }
        }
    }

    private var workspacePanelBinding: Binding<WorkspacePanel?> {
        Binding(
            get: { workspacePanels.activePanel },
            set: { workspacePanels.activePanel = $0 }
        )
    }
}

struct SMARTSandboxAccessView: View {
    let session: SMARTAuthSession

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 12) {
                    Text(session.mode == .open ? "SMART Open Sandbox" : "SMART Protected Sandbox")
                        .font(.title2.weight(.bold))
                    Text(descriptionText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 12) {
                    statusRow(
                        title: "Mode",
                        value: session.mode.displayName
                    )
                    statusRow(
                        title: "FHIR Base URL",
                        value: session.configuration?.fhirBaseURL.absoluteString ?? "Missing"
                    )
                    if let launchURL = session.configuration?.launchURLDescription {
                        statusRow(
                            title: "Launch URL",
                            value: launchURL
                        )
                    }
                    statusRow(
                        title: "Client ID",
                        value: session.configuration?.clientID.isEmpty == false ? session.configuration?.clientID ?? "Missing" : "Not required"
                    )
                    statusRow(
                        title: "Scopes",
                        value: session.configuration?.scope.isEmpty == false ? session.configuration?.scope ?? "Missing" : "Not required"
                    )
                }
                .padding(18)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))

                if let lastError = session.lastError {
                    Label(lastError, systemImage: "exclamationmark.triangle.fill")
                        .font(.subheadline)
                        .foregroundStyle(.red)
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }

                if session.isConfigured && session.mode == .protected {
                    Button {
                        Task { await session.signIn() }
                    } label: {
                        HStack {
                            if session.isAuthenticating {
                                ProgressView()
                                    .tint(.white)
                            }
                            Text(session.isAuthenticating ? "Connecting…" : "Sign In to SMART")
                                .font(.headline.weight(.semibold))
                            Spacer()
                            Image(systemName: "arrow.right.circle.fill")
                                .font(.title3)
                        }
                        .foregroundStyle(.white)
                        .padding(18)
                        .frame(maxWidth: .infinity)
                        .background(
                            LinearGradient(
                                colors: [Color.teal, Color.blue],
                                startPoint: .leading,
                                endPoint: .trailing
                            ),
                            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                    .disabled(session.isAuthenticating)
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Update `Secrets.plist` with:")
                            .font(.headline)
                        Text("`SMARTMode` set to `open` or `protected`")
                        Text("`SMARTFHIRBaseURL`")
                        Text("`SMARTLaunchURL` with `iss=` and optional `launch=`")
                        if session.mode == .protected {
                            Text("`SMARTClientID`")
                            Text("`SMARTScopes`")
                        }
                    }
                    .font(.subheadline)
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                }
            }
            .padding()
        }
        .background(
            LinearGradient(
                colors: [
                    Color(.systemGroupedBackground),
                    Color.teal.opacity(0.06),
                    Color(.systemBackground)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        )
        .navigationTitle("Connect SMART")
        .task {
            session.reloadConfiguration()
        }
    }

    private var descriptionText: String {
        switch session.mode {
        case .open:
            return "This workspace uses the open SMART sandbox and loads records directly without OAuth."
        case .protected:
            return "This workspace expects a SMART on FHIR app registration and signs in with OAuth 2.0 + PKCE before loading patient records."
        }
    }

    @ViewBuilder
    private func statusRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline)
                .textSelection(.enabled)
        }
    }
}

struct NewIntakeTabView: View {
    @State private var patientStore = SMARTPatientStore.shared
    @State private var intakePatient: SMARTPatient? = nil
    @State private var showingNewPatient = false

    var body: some View {
        NavigationStack {
            if let intakePatient {
                SMARTPatientDetailView(
                    patient: intakePatient,
                    entryContext: .newIntake,
                    onPatientUpdated: { updatedPatient in
                        patientStore.record(updatedPatient)
                        self.intakePatient = updatedPatient
                    },
                    onPatientDeleted: { deletedPatientID in
                        patientStore.remove(id: deletedPatientID)
                        if self.intakePatient?.id == deletedPatientID {
                            self.intakePatient = nil
                        }
                    }
                )
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        WorkspaceToolbarButtons()
                    }
                }
                .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button("New Intake") {
                                self.intakePatient = nil
                                showingNewPatient = true
                            }
                        }
                    }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        intakeHero

                        Button {
                            showingNewPatient = true
                        } label: {
                            HStack {
                                Text("Start New Intake")
                                    .font(.headline.weight(.semibold))
                                Spacer()
                                Image(systemName: "arrow.right.circle.fill")
                                    .font(.title2)
                            }
                            .foregroundStyle(.white)
                            .padding(18)
                            .frame(maxWidth: .infinity)
                            .background(
                                LinearGradient(
                                    colors: [Color.teal, Color.blue],
                                    startPoint: .leading,
                                    endPoint: .trailing
                                ),
                                in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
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
                .navigationTitle("New Intake")
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        WorkspaceToolbarButtons()
                    }
                }
                .sheet(isPresented: $showingNewPatient) {
                    SMARTNewPatientView(
                        title: "New Intake",
                        actionTitle: "Create Intake"
                    ) { patient in
                        patientStore.record(patient)
                        intakePatient = patient
                    }
                }
                .onAppear {
                    if intakePatient == nil {
                        showingNewPatient = true
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var intakeHero: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Create a new chart and complete intake in one continuous flow.")
                .font(.title2.weight(.bold))
            Text("Capture patient identity, assign the care team, then document medications, diagnoses, allergies, and the first encounter without jumping between tabs.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            HStack(spacing: 10) {
                intakePill("SMART-backed patient", systemImage: "bolt.horizontal.circle.fill")
                intakePill("Chart opens immediately", systemImage: "rectangle.on.rectangle")
                intakePill("Ready for documentation", systemImage: "stethoscope")
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [
                    Color(uiColor: .secondarySystemGroupedBackground),
                    Color(uiColor: .tertiarySystemGroupedBackground)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(Color.teal.opacity(0.12), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var intakeStepStrip: some View {
        HStack(spacing: 10) {
            intakeStepCard(number: "01", title: "Identity", subtitle: "Name and demographics", tint: .teal)
            intakeStepCard(number: "02", title: "Care Team", subtitle: "Assign provider", tint: .blue)
            intakeStepCard(number: "03", title: "Chart", subtitle: "Document history", tint: .indigo)
        }
    }

    @ViewBuilder
    private var intakeChecklist: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("What happens next")
                .font(.headline)
            intakeChecklistRow("Create the patient record in the SMART sandbox.")
            intakeChecklistRow("Land directly in the chart workspace after save.")
            intakeChecklistRow("Use section actions to add medications, diagnoses, allergies, and encounters.")
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
    }

    @ViewBuilder
    private func intakePill(_ label: String, systemImage: String) -> some View {
        Label(label, systemImage: systemImage)
            .font(.caption.weight(.medium))
            .foregroundStyle(.teal)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.teal.opacity(0.10), in: Capsule())
    }

    @ViewBuilder
    private func intakeStepCard(number: String, title: String, subtitle: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(number)
                .font(.caption.weight(.bold))
                .foregroundStyle(tint)
            Text(title)
                .font(.subheadline.weight(.semibold))
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(tint.opacity(0.08))
        )
    }

    @ViewBuilder
    private func intakeChecklistRow(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.teal)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.primary)
            Spacer()
        }
    }
}

struct SMARTAnalyticsDashboardView: View {
    @State private var snapshot: SMARTAnalyticsSnapshot?
    @State private var isLoading = true
    @State private var error: String? = nil

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Building analytics…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let error {
                    ContentUnavailableView(
                        "Could not load analytics",
                        systemImage: "exclamationmark.triangle",
                        description: Text(error)
                    )
                } else if let snapshot {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 20) {
                            analyticsHero(snapshot: snapshot)
                            analyticsSummaryGrid(snapshot: snapshot)
                            analyticsInsightStrip(snapshot: snapshot)
                            analyticsSectionCard(
                                "Patient Demographics",
                                subtitle: "Age distribution across patients with a documented birth date."
                            ) {
                                AnalyticsBarChart(
                                    data: snapshot.ageBands,
                                    valueLabel: "Patients",
                                    accent: .blue
                                )
                            }
                            analyticsSectionCard(
                                "Administrative Gender",
                                subtitle: "Current breakdown of recorded administrative gender values."
                            ) {
                                AnalyticsBarChart(
                                    data: snapshot.genderBreakdown,
                                    valueLabel: "Patients",
                                    accent: .teal
                                )
                            }
                            analyticsSectionCard(
                                "Clinical Footprint",
                                subtitle: "Total volume of charted problems, medications, allergies, and encounters."
                            ) {
                                AnalyticsBarChart(
                                    data: snapshot.clinicalVolumes,
                                    valueLabel: "Records",
                                    accent: .green
                                )
                            }
                            analyticsSectionCard(
                                "Encounter Mix",
                                subtitle: "Most common encounter classes and visit types in the active sample."
                            ) {
                                AnalyticsBarChart(
                                    data: snapshot.encounterMix,
                                    valueLabel: "Encounters",
                                    accent: .orange
                                )
                            }
                            analyticsSectionCard(
                                "Language Preferences",
                                subtitle: "Top preferred languages captured on SMART patient records."
                            ) {
                                AnalyticsBarChart(
                                    data: snapshot.languageBreakdown,
                                    valueLabel: "Patients",
                                    accent: .purple
                                )
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Analytics")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    WorkspaceToolbarButtons()
                }
            }
            .background(
                LinearGradient(
                    colors: [
                        Color(.systemGroupedBackground),
                        Color.cyan.opacity(0.05),
                        Color(.secondarySystemGroupedBackground)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
            )
            .task { await loadAnalytics() }
            .refreshable { await loadAnalytics() }
        }
    }

    @ViewBuilder
    private func analyticsHero(snapshot: SMARTAnalyticsSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Population Overview")
                        .font(.title3.weight(.semibold))
                    Text("A fast view of patient volume, documentation density, and the dominant characteristics of the current SMART dataset.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 6) {
                    Text(snapshot.averageAge.map { "\($0) yrs" } ?? "N/A")
                        .font(.title2.weight(.bold))
                    Text("Average age")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(14)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }

            HStack(spacing: 12) {
                analyticsHeroPill(
                    title: "Clinical Load",
                    value: "\(snapshot.totalClinicalRecords)",
                    tint: .green
                )
                analyticsHeroPill(
                    title: "Records / Patient",
                    value: snapshot.averageRecordsPerPatient,
                    tint: .blue
                )
                analyticsHeroPill(
                    title: "Top Language",
                    value: snapshot.leadingLanguage ?? "N/A",
                    tint: .orange
                )
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [
                    Color(red: 0.07, green: 0.24, blue: 0.34),
                    Color(red: 0.05, green: 0.38, blue: 0.40),
                    Color(red: 0.11, green: 0.45, blue: 0.53)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 28, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
        .foregroundStyle(.white)
    }

    @ViewBuilder
    private func analyticsHeroPill(title: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(Color.white.opacity(0.75))
            Text(value)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(tint.opacity(0.18), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    @ViewBuilder
    private func analyticsSummaryGrid(snapshot: SMARTAnalyticsSnapshot) -> some View {
        LazyVGrid(columns: [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12)
        ], spacing: 12) {
            AnalyticsMetricCard(
                title: "Patients",
                value: "\(snapshot.totalPatients)",
                subtitle: "SMART records in scope",
                tint: .blue
            )
            AnalyticsMetricCard(
                title: "Average Age",
                value: snapshot.averageAge.map { "\($0)" } ?? "N/A",
                subtitle: "Years across dated charts",
                tint: .teal
            )
            AnalyticsMetricCard(
                title: "Conditions",
                value: "\(snapshot.totalConditions)",
                subtitle: "Documented problem records",
                tint: .purple
            )
            AnalyticsMetricCard(
                title: "Medications",
                value: "\(snapshot.totalMedications)",
                subtitle: "Medication requests",
                tint: .green
            )
            AnalyticsMetricCard(
                title: "Allergies",
                value: "\(snapshot.totalAllergies)",
                subtitle: "Allergy intolerance records",
                tint: .orange
            )
            AnalyticsMetricCard(
                title: "Encounters",
                value: "\(snapshot.totalEncounters)",
                subtitle: "Clinical visits and events",
                tint: .indigo
            )
        }
    }

    @ViewBuilder
    private func analyticsInsightStrip(snapshot: SMARTAnalyticsSnapshot) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 12) {
                AnalyticsInsightCard(
                    title: "Top Encounter",
                    value: snapshot.leadingEncounterLabel ?? "No encounter data",
                    subtitle: "Most frequent encounter label",
                    tint: .orange
                )
                AnalyticsInsightCard(
                    title: "Top Gender",
                    value: snapshot.leadingGenderLabel ?? "No gender data",
                    subtitle: "Largest administrative gender segment",
                    tint: .teal
                )
                AnalyticsInsightCard(
                    title: "Age Coverage",
                    value: "\(snapshot.ageBandCoverage)",
                    subtitle: "Patients with usable birth dates",
                    tint: .blue
                )
            }
            .padding(.horizontal, 1)
        }
    }

    @ViewBuilder
    private func analyticsSectionCard<Content: View>(_ title: String, subtitle: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.headline)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(Color.primary.opacity(0.05), lineWidth: 1)
        )
    }

    private func loadAnalytics() async {
        isLoading = true
        error = nil

        do {
            let patients = try await SMARTClient.shared.fetchPatients()
            let bundles = await withTaskGroup(of: SMARTPatientAnalyticsBundle.self) { group in
                for patient in patients {
                    group.addTask {
                        await makeAnalyticsBundle(for: patient)
                    }
                }

                var collected: [SMARTPatientAnalyticsBundle] = []
                for await bundle in group {
                    collected.append(bundle)
                }
                return collected
            }

            snapshot = SMARTAnalyticsSnapshot(bundles: bundles)
            isLoading = false
        } catch {
            self.error = "Failed to load SMART analytics: \(error.localizedDescription)"
            isLoading = false
        }
    }

    private func makeAnalyticsBundle(for patient: SMARTPatient) async -> SMARTPatientAnalyticsBundle {
        async let conditions = safeFetchConditions(patientId: patient.id)
        async let allergies = safeFetchAllergies(patientId: patient.id)
        async let encounters = safeFetchEncounters(patientId: patient.id)
        async let medications = safeFetchMedications(patientId: patient.id)

        return SMARTPatientAnalyticsBundle(
            patient: patient,
            conditions: await conditions,
            allergies: await allergies,
            encounters: await encounters,
            medications: await medications
        )
    }

    private func safeFetchConditions(patientId: String) async -> [SMARTCondition] {
        do {
            return try await SMARTClient.shared.fetchConditions(patientId: patientId)
        } catch {
            return []
        }
    }

    private func safeFetchAllergies(patientId: String) async -> [SMARTAllergy] {
        do {
            return try await SMARTClient.shared.fetchAllergies(patientId: patientId)
        } catch {
            return []
        }
    }

    private func safeFetchEncounters(patientId: String) async -> [SMARTEncounter] {
        do {
            return try await SMARTClient.shared.fetchEncounters(patientId: patientId)
        } catch {
            return []
        }
    }

    private func safeFetchMedications(patientId: String) async -> [SMARTMedication] {
        do {
            return try await SMARTClient.shared.fetchMedications(patientId: patientId)
        } catch {
            return []
        }
    }
}

private struct AnalyticsMetricCard: View {
    let title: String
    let value: String
    let subtitle: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Circle()
                    .fill(tint.opacity(0.18))
                    .frame(width: 34, height: 34)
                    .overlay(
                        Circle()
                            .stroke(tint.opacity(0.35), lineWidth: 1)
                    )
                Spacer()
                Text(title.uppercased())
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(tint)
            }

            Text(value)
                .font(.title.weight(.bold))

            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        .padding(16)
        .background(
            LinearGradient(
                colors: [tint.opacity(0.16), Color(.secondarySystemBackground)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 22, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(tint.opacity(0.14), lineWidth: 1)
        )
    }
}

private struct AnalyticsBarChart: View {
    let data: [AnalyticsDatum]
    let valueLabel: String
    let accent: Color

    var body: some View {
        if data.isEmpty {
            ContentUnavailableView(
                "No data available",
                systemImage: "chart.bar.xaxis",
                description: Text("The current SMART patient sample did not return enough data for this metric.")
            )
        } else {
            Chart(data) { item in
                BarMark(
                    x: .value(valueLabel, item.value),
                    y: .value("Category", item.label)
                )
                .foregroundStyle(accent.gradient)
                .cornerRadius(6)
                .annotation(position: .trailing) {
                    Text("\(item.value)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .frame(height: max(220, CGFloat(data.count) * 42))
            .chartXAxisLabel(valueLabel, alignment: .trailing)
            .chartXAxis {
                AxisMarks(position: .bottom)
            }
            .chartYAxis {
                AxisMarks(position: .leading)
            }
        }
    }
}

private struct AnalyticsDatum: Identifiable {
    let label: String
    let value: Int

    var id: String { label }
}

private struct AnalyticsInsightCard: View {
    let title: String
    let value: String
    let subtitle: String
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title.uppercased())
                .font(.caption2.weight(.bold))
                .foregroundStyle(tint)
            Text(value)
                .font(.headline.weight(.semibold))
                .lineLimit(2)
            Text(subtitle)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(width: 210, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(tint.opacity(0.16), lineWidth: 1)
        )
    }
}

private struct SMARTPatientAnalyticsBundle {
    let patient: SMARTPatient
    let conditions: [SMARTCondition]
    let allergies: [SMARTAllergy]
    let encounters: [SMARTEncounter]
    let medications: [SMARTMedication]
}

private struct SMARTAnalyticsSnapshot {
    let totalPatients: Int
    let averageAge: Int?
    let totalConditions: Int
    let totalAllergies: Int
    let totalEncounters: Int
    let totalMedications: Int
    let ageBands: [AnalyticsDatum]
    let genderBreakdown: [AnalyticsDatum]
    let clinicalVolumes: [AnalyticsDatum]
    let encounterMix: [AnalyticsDatum]
    let languageBreakdown: [AnalyticsDatum]
    let totalClinicalRecords: Int
    let averageRecordsPerPatient: String
    let leadingLanguage: String?
    let leadingEncounterLabel: String?
    let leadingGenderLabel: String?
    let ageBandCoverage: Int

    init(bundles: [SMARTPatientAnalyticsBundle]) {
        totalPatients = bundles.count
        totalConditions = bundles.reduce(0) { $0 + $1.conditions.count }
        totalAllergies = bundles.reduce(0) { $0 + $1.allergies.count }
        totalEncounters = bundles.reduce(0) { $0 + $1.encounters.count }
        totalMedications = bundles.reduce(0) { $0 + $1.medications.count }
        totalClinicalRecords = totalConditions + totalAllergies + totalEncounters + totalMedications

        let ages = bundles.compactMap { Self.age(from: $0.patient.birthDate) }
        ageBandCoverage = ages.count
        averageAge = ages.isEmpty ? nil : Int((Double(ages.reduce(0, +)) / Double(ages.count)).rounded())
        averageRecordsPerPatient = bundles.isEmpty
            ? "0.0"
            : String(format: "%.1f", Double(totalClinicalRecords) / Double(bundles.count))

        ageBands = Self.makeData([
            "0-17": ages.filter { $0 < 18 }.count,
            "18-34": ages.filter { (18 ... 34).contains($0) }.count,
            "35-49": ages.filter { (35 ... 49).contains($0) }.count,
            "50-64": ages.filter { (50 ... 64).contains($0) }.count,
            "65+": ages.filter { $0 >= 65 }.count
        ])

        genderBreakdown = Self.makeData(
            Dictionary(grouping: bundles, by: { Self.normalizedGender($0.patient.gender) })
                .mapValues(\.count)
        )
        leadingGenderLabel = genderBreakdown.first?.label

        clinicalVolumes = [
            AnalyticsDatum(label: "Conditions", value: totalConditions),
            AnalyticsDatum(label: "Medications", value: totalMedications),
            AnalyticsDatum(label: "Allergies", value: totalAllergies),
            AnalyticsDatum(label: "Encounters", value: totalEncounters)
        ]

        encounterMix = Self.makeData(
            bundles
                .flatMap(\.encounters)
                .reduce(into: [String: Int]()) { counts, encounter in
                    counts[Self.encounterLabel(for: encounter)] = (counts[Self.encounterLabel(for: encounter)] ?? 0) + 1
                }
        )
        leadingEncounterLabel = encounterMix.first?.label

        languageBreakdown = Self.makeData(
            Dictionary(grouping: bundles, by: { Self.normalizedLanguage($0.patient.preferredLanguage) })
                .mapValues(\.count)
        )
        .prefix(6)
        .map { $0 }
        leadingLanguage = languageBreakdown.first?.label
    }

    private static func age(from birthDate: String?) -> Int? {
        guard let birthDate else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        guard let date = formatter.date(from: birthDate) else { return nil }
        return Calendar.current.dateComponents([.year], from: date, to: Date()).year
    }

    private static func encounterLabel(for encounter: SMARTEncounter) -> String {
        if let classCode = encounter.classCode, !classCode.isEmpty {
            return classCode.uppercased()
        }
        return encounter.visitType.isEmpty ? "Unknown" : encounter.visitType
    }

    private static func makeData(_ dictionary: [String: Int]) -> [AnalyticsDatum] {
        dictionary
            .map { AnalyticsDatum(label: $0.key, value: $0.value) }
            .filter { $0.value > 0 }
            .sorted {
                if $0.value == $1.value {
                    return $0.label < $1.label
                }
                return $0.value > $1.value
            }
    }

    private static func normalizedGender(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "Unknown" }
        return value.capitalized
    }

    private static func normalizedLanguage(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "Unspecified" }
        return value.capitalized
    }
}
