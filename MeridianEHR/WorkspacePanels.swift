//
//  WorkspacePanels.swift
//  MeridianEHR
//

import SwiftUI
import Observation

@Observable
final class ProviderPreferences {
    static let shared = ProviderPreferences()

    private static let defaultProviderKey = "default_provider_id"
    private static let defaultPractitionerKey = "default_practitioner_id"

    var defaultProviderID: String = UserDefaults.standard.string(forKey: defaultProviderKey) ?? "" {
        didSet {
            UserDefaults.standard.set(defaultProviderID, forKey: Self.defaultProviderKey)
        }
    }

    var defaultPractitionerID: String = UserDefaults.standard.string(forKey: defaultPractitionerKey) ?? "" {
        didSet {
            UserDefaults.standard.set(defaultPractitionerID, forKey: Self.defaultPractitionerKey)
        }
    }

    private init() {}

    func applyDefaultProviderIfNeeded(currentID: inout String, providers: [Provider]) {
        guard currentID.isEmpty, !defaultProviderID.isEmpty else { return }
        guard providers.contains(where: { $0.id == defaultProviderID }) else { return }
        currentID = defaultProviderID
    }

    func applyDefaultPractitionerIfNeeded(currentID: inout String, practitioners: [SMARTPractitioner]) {
        guard currentID.isEmpty, !defaultPractitionerID.isEmpty else { return }
        guard practitioners.contains(where: { $0.id == defaultPractitionerID }) else { return }
        currentID = defaultPractitionerID
    }
}

enum WorkspacePanel: String, Identifiable {
    case accounts
    case settings

    var id: String { rawValue }
}

@Observable
final class WorkspacePanelCoordinator {
    static let shared = WorkspacePanelCoordinator()

    var activePanel: WorkspacePanel?

    private init() {}

    func present(_ panel: WorkspacePanel) {
        activePanel = panel
    }

    func dismiss() {
        activePanel = nil
    }
}

struct WorkspaceToolbarButtons: View {
    @State private var coordinator = WorkspacePanelCoordinator.shared

    var body: some View {
        HStack(spacing: 16) {
            Button {
                coordinator.present(.accounts)
            } label: {
                Image(systemName: "person.crop.circle")
                    .font(.title3)
            }

            Button {
                coordinator.present(.settings)
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.title3)
            }
        }
    }

    @ViewBuilder
    private func toolbarButton(title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.primary)
    }
}

struct AccountsView: View {
    @State private var authSession = SMARTClient.shared.authSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Workspace") {
                    accountRow(
                        title: "Sandbox Mode",
                        value: authSession.mode.displayName
                    )
                    accountRow(
                        title: "SMART Endpoint",
                        value: authSession.configuration?.fhirBaseURL.absoluteString ?? "Not configured"
                    )
                    if authSession.mode == .protected {
                        accountRow(
                            title: "FHIR User",
                            value: authSession.signedInUserDescription ?? "Not signed in"
                        )
                    }
                }

                Section("Access") {
                    if authSession.mode == .protected {
                        Button(role: .destructive) {
                            authSession.signOut()
                            dismiss()
                        } label: {
                            Label("Sign Out of SMART", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } else {
                        Label("Open sandbox active", systemImage: "lock.open.fill")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Accounts")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func accountRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}

struct SettingsView: View {
    @State private var authSession = SMARTClient.shared.authSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("SMART Configuration") {
                    settingsRow(
                        title: "Mode",
                        value: authSession.mode.rawValue.capitalized
                    )
                    settingsRow(
                        title: "FHIR Base URL",
                        value: authSession.configuration?.fhirBaseURL.absoluteString ?? "Not configured"
                    )
                    settingsRow(
                        title: "Launch URL",
                        value: authSession.configuration?.launchURLDescription ?? "None"
                    )
                    settingsRow(
                        title: "Client ID",
                        value: authSession.configuration?.clientID.isEmpty == false ? authSession.configuration?.clientID ?? "Not configured" : "Not required"
                    )
                    settingsRow(
                        title: "Scopes",
                        value: authSession.configuration?.scope.isEmpty == false ? authSession.configuration?.scope ?? "Not configured" : "Not required"
                    )
                }

                Section("App") {
                    settingsRow(
                        title: "Version",
                        value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "Unknown"
                    )
                    settingsRow(
                        title: "Build",
                        value: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "Unknown"
                    )
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func settingsRow(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline)
                .textSelection(.enabled)
        }
        .padding(.vertical, 2)
    }
}

struct AssociatesView: View {
    @State private var preferences = ProviderPreferences.shared
    @State private var practitioners: [SMARTPractitioner] = []
    @State private var isLoading = true
    @State private var errorMessage: String? = nil

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading associates…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let errorMessage {
                    ContentUnavailableView(
                        "Could not load associates",
                        systemImage: "exclamationmark.triangle",
                        description: Text(errorMessage)
                    )
                } else if practitioners.isEmpty {
                    ContentUnavailableView(
                        "No SMART practitioners available",
                        systemImage: "stethoscope",
                        description: Text("This SMART workspace did not return any practitioner records to assign as the default associate.")
                    )
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 18) {
                            associatesHero

                            VStack(spacing: 12) {
                                ForEach(practitioners) { practitioner in
                                    practitionerCard(practitioner)
                                }
                            }
                        }
                        .padding()
                    }
                }
            }
            .background(
                LinearGradient(
                    colors: [
                        Color(.systemGroupedBackground),
                        Color.teal.opacity(0.05),
                        Color(.secondarySystemGroupedBackground)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .ignoresSafeArea()
            )
            .navigationTitle("Associates")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    WorkspaceToolbarButtons()
                }
            }
            .refreshable { await loadPractitioners() }
            .task { await loadPractitioners() }
        }
    }

    @ViewBuilder
    private var associatesHero: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Choose the default SMART practitioner used to prefill chart workflows.")
                .font(.title3.weight(.semibold))
            Text("SMART patient intake, demographic edits, and SMART amendment proposals will start with this associate when no practitioner has been selected yet.")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            if let defaultPractitioner = practitioners.first(where: { $0.id == preferences.defaultPractitionerID }) {
                Label(defaultPractitioner.name, systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.teal)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(Color.teal.opacity(0.10), in: Capsule())
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .fill(Color(.secondarySystemBackground))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(Color.teal.opacity(0.12), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func practitionerCard(_ practitioner: SMARTPractitioner) -> some View {
        let isDefault = practitioner.id == preferences.defaultPractitionerID

        HStack(alignment: .top, spacing: 14) {
            Circle()
                .fill(isDefault ? Color.teal.opacity(0.18) : Color.blue.opacity(0.10))
                .frame(width: 46, height: 46)
                .overlay(
                    Text(practitionerInitials(practitioner.name))
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(isDefault ? .teal : .blue)
                )

            VStack(alignment: .leading, spacing: 6) {
                Text(practitioner.name)
                    .font(.headline)
                Text("SMART practitioner")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text("Used as the default associate for SMART patient workflows when a practitioner has not been chosen yet.")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer()

            Button {
                preferences.defaultPractitionerID = practitioner.id
            } label: {
                Label(isDefault ? "Default" : "Set Default", systemImage: isDefault ? "checkmark.circle.fill" : "circle")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background((isDefault ? Color.teal : Color.secondary).opacity(0.12), in: Capsule())
                    .foregroundStyle(isDefault ? .teal : .secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(isDefault ? Color.teal.opacity(0.18) : Color.primary.opacity(0.06), lineWidth: 1)
        )
    }

    private func loadPractitioners() async {
        isLoading = true
        errorMessage = nil
        do {
            practitioners = try await SMARTClient.shared.fetchPractitioners()
            isLoading = false
        } catch {
            errorMessage = "Failed to load practitioners from the SMART workspace."
            isLoading = false
        }
    }

    private func practitionerInitials(_ name: String) -> String {
        let initials = name
            .split(separator: " ")
            .prefix(2)
            .compactMap(\.first)
        return initials.isEmpty ? "MD" : String(initials)
    }
}
