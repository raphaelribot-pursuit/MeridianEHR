import SwiftUI

struct PatientListView: View {
    @State private var patients:        [Patient] = []
    @State private var isLoading        = true
    @State private var error:           String?   = nil
    @State private var searchText       = ""
    @State private var showingNewPt     = false
    @State private var selectedPatient: Patient?  = nil
    
    // State to handle the confirmation dialog
    @State private var patientToDelete: Patient?  = nil

    var filtered: [Patient] {
        guard !searchText.isEmpty else { return patients }
        return patients.filter {
            $0.first_name.localizedCaseInsensitiveContains(searchText) ||
            $0.last_name.localizedCaseInsensitiveContains(searchText)  ||
            $0.mrn.localizedCaseInsensitiveContains(searchText)
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading Patients")
                } else if let error {
                    ContentUnavailableView(
                        "Could not load patients",
                        systemImage: "exclamationmark.triangle",
                        description: Text(error)
                    )
                } else if patients.isEmpty {
                    ContentUnavailableView(
                        "No patients yet",
                        systemImage: "person.crop.circle.badge.plus",
                        description: Text("Tap + to register your first patient")
                    )
                } else if filtered.isEmpty {
                    ContentUnavailableView.search(text: searchText)
                } else {
                    List {
                        ForEach(filtered) { patient in
                            PatientListRow(patient: patient)
                                .contentShape(Rectangle())
                                .onTapGesture { selectedPatient = patient }
                                // Context menu allows deleting via 3D Touch / long press
                                .contextMenu {
                                    Button("Delete Patient", role: .destructive) {
                                        patientToDelete = patient
                                    }
                                }
                        }
                        .onDelete(perform: deletePatients)
                    }
                    .listStyle(.plain)
                    .refreshable { await loadPatients() }
                    .navigationDestination(item: $selectedPatient) { patient in
                        PatientDetailView(patient: patient)
                    }
                }
            }
            .task { await loadPatients() }
            .navigationTitle("Patients")
            .searchable(
                text: $searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Name or MRN…"
            )
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button(action: { showingNewPt = true }) {
                        Image(systemName: "person.badge.plus")
                    }
                }
                ToolbarItem {
                    Text("\(patients.count) patient\(patients.count == 1 ? "" : "s")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            // Confirmation Dialog for destructive actions
            .confirmationDialog(
                "Delete Patient",
                isPresented: Binding(
                    get: { patientToDelete != nil },
                    set: { if !$0 { patientToDelete = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let patient = patientToDelete {
                    Button("Delete", role: .destructive) {
                        Task { await deletePatient(byID: patient.id) }
                        patientToDelete = nil
                    }
                }
            } message: {
                Text("Are you sure you want to remove this patient? This action cannot be undone.")
            }
            .sheet(isPresented: $showingNewPt, onDismiss: {
                Task { await loadPatients() }
            }) {
                NewPatientView()
            }
        }
    }

    private func loadPatients() async {
        error = nil
        do {
            patients  = try await APIClient.shared.get("/patients")
            isLoading = false
        } catch {
            self.error = "Could not reach the Meridian server. Make sure Flask is running on port 5001."
            isLoading  = false
        }
    }

    // ── Deletion Logic ───────────────────────────────────────────────────
    /// Function bound to list swipe-to-delete
    private func deletePatients(at offsets: IndexSet) {
        let patientsToRemove = offsets.map { filtered[$0] }
        let idsToRemove = Set(patientsToRemove.map(\.id))
        patients.removeAll { idsToRemove.contains($0.id) }
        
        // Fire off the API request
        for patient in patientsToRemove {
            Task { await deletePatient(byID: patient.id) }
        }
    }
    
    /// Actual API communication for deletion
    private func deletePatient(byID id: String) async {
        do {
            try await APIClient.shared.delete("/patients/\(id)")
        } catch {
            // In a production app, you might want to show an alert here about failure
            self.error = "Failed to delete patient: \(error.localizedDescription)"
            // Also, since we did an optimistic UI update, you might want to reload the list
            // if the deletion fails.
            Task { await loadPatients() }
        }
    }
}

// ── List row ──────────────────────────────────────────────────────────────────
struct PatientListRow: View {
    let patient: Patient

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(avatarColor.opacity(0.14))
                    .frame(width: 42, height: 42)
                Text(initials)
                    .font(.subheadline.bold())
                    .foregroundStyle(avatarColor)
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("\(patient.first_name) \(patient.last_name)")
                    .font(.subheadline.weight(.semibold))
                HStack(spacing: 8) {
                    Text(patient.mrn)
                        .font(.caption)
                        .fontDesign(.monospaced)
                        .foregroundStyle(.secondary)
                    if let pvFirst = patient.pv_first,
                       let pvLast  = patient.pv_last {
                        Text("·").foregroundStyle(.tertiary)
                        Text("Dr. \(pvFirst) \(pvLast)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            if let dob = patient.date_of_birth {
                Text(dob)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 4)
    }

    private var initials: String {
        "\(patient.first_name.prefix(1))\(patient.last_name.prefix(1))"
    }

    private var avatarColor: Color {
        let colours: [Color] = [.blue, .purple, .green, .orange, .pink, .teal, .indigo]
        return colours[abs(patient.id.hashValue) % colours.count]
    }
}

// ── New Patient form ─────────────────────────────────────────────────────────
struct NewPatientView: View {
    var title: String = "New Patient"
    var actionTitle: String = "Register"
    var onRegistered: (Patient) -> Void = { _ in }
    @Environment(\.dismiss) private var dismiss

    @State private var firstName          = ""
    @State private var lastName           = ""
    @State private var dob                = Date()
    @State private var sex                = "unknown"
    @State private var bloodType          = ""
    @State private var language           = ""
    @State private var providers:         [Provider] = []
    @State private var selectedProviderId = ""
    @State private var providerPreferences = ProviderPreferences.shared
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
                    DatePicker("Date of birth",
                        selection: $dob,
                        in: ...Date(),
                        displayedComponents: .date)
                    Picker("Sex", selection: $sex) {
                        ForEach(sexOptions, id: \.self) { Text($0.capitalized).tag($0) }
                    }
                    Picker("Blood type", selection: $bloodType) {
                        Text("Unknown").tag("")
                        ForEach(bloodTypeOptions.dropFirst(), id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Preferred language", text: $language)
                }
                Section("Assigned provider") {
                    if providers.isEmpty {
                        Text("No providers registered yet")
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
                            .foregroundStyle(.red).font(.caption)
                    }
                }
            }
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
                            .disabled(firstName.isEmpty || lastName.isEmpty)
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
            currentID: &selectedProviderId,
            providers: providers
        )
    }

    private func save() async {
        isSaving  = true
        saveError = nil
        let fmt        = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd"
        let payload = NewPatient(
            id:                 UUID().uuidString,
            mrn:                "MRN-\(Int(Date().timeIntervalSince1970) % 100_000_000)",
            first_name:         firstName,
            last_name:          lastName,
            date_of_birth:      fmt.string(from: dob),
            sex:                sex,
            blood_type:         bloodType.isEmpty  ? nil : bloodType,
            preferred_language: language.isEmpty   ? nil : language,
            provider_id:        selectedProviderId.isEmpty ? nil : selectedProviderId,
            created_at:         ISO8601DateFormatter().string(from: Date())
        )
        do {
            try await APIClient.shared.post("/patients", body: payload)
            onRegistered(
                Patient(
                    id: payload.id,
                    mrn: payload.mrn,
                    first_name: payload.first_name,
                    last_name: payload.last_name,
                    date_of_birth: payload.date_of_birth,
                    sex: payload.sex,
                    blood_type: payload.blood_type,
                    preferred_language: payload.preferred_language,
                    provider_id: payload.provider_id,
                    pv_first: nil,
                    pv_last: nil
                )
            )
            dismiss()
        } catch {
            saveError = "Registration failed. Is the Flask server running?"
            isSaving  = false
        }
    }
}

// ── New patient POST model ───────────────────────────────────────────────────
struct NewPatient: Encodable {
    let id, mrn, first_name, last_name: String
    let date_of_birth:      String?
    let sex:                String?
    let blood_type:         String?
    let preferred_language: String?
    let provider_id:        String?
    let created_at:         String
}
