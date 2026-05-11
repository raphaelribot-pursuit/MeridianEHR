//
//  PatientDetailView.swift
//  MeridianEHR
//

import SwiftUI


// ── Detail response model ──────────────────────────────────────────────────
struct PatientDetail: Decodable {
    let patient:     Patient
    let medications: [Medication]
    let allergies:   [Allergy]
    let conditions:  [Condition]
    let visits:      [Visit]
}

struct Allergy: Codable, Identifiable {
    let id:          String
    let patient_id:  String
    let substance:   String
    let reaction:    String?
    let criticality: String
}

struct Visit: Codable, Identifiable {
    let id:              String
    let patient_id:      String
    let provider_id:     String?
    let visit_type:      String?
    let visit_date:      String?
    let chief_complaint: String?
    let duration:        String?
    let severity:        Int?
    let notes:           String?
    let pv_first:        String?
    let pv_last:         String?
    let status:          String?
}

// ── Main view ──────────────────────────────────────────────────────────────
struct PatientDetailView: View {
    let patient: Patient

    @State private var amendmentManager = AmendmentManager()
    @State private var showingQueue = false
    @State private var detail:              PatientDetail? = nil
    @State private var isLoading            = true
    @State private var error:               String? = nil
    @State private var showingAddMed        = false
    @State private var showingAddCondition  = false
    @State private var showingAddAllergy    = false
    @State private var showingAddEncounter  = false
    @State private var showingEditPatient   = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                if isLoading {
                    ProgressView("Loading chart…")
                        .frame(maxWidth: .infinity, minHeight: 200)
                } else if let error {
                    ContentUnavailableView(
                        error,
                        systemImage: "exclamationmark.triangle"
                    )
                } else if let detail {
                    PatientHeroCard(patient: detail.patient) {
                        showingEditPatient = true
                    }

                    ClinicalSectionCard(
                        title:       "Medications",
                        systemImage: "pill.fill",
                        accentColor: .green,
                        count:       detail.medications.count,
                        onAdd:       { showingAddMed = true }
                    ) {
                        if detail.medications.isEmpty {
                            EmptyRecord(label: "No medications recorded")
                        } else {
                            ForEach(detail.medications) { med in
                                MedicationRow(med: med, manager: amendmentManager, onRefresh: loadDetail)
                            }
                        }
                    }

                    ClinicalSectionCard(
                        title:       "Diagnoses",
                        systemImage: "cross.case.fill",
                        accentColor: .purple,
                        count:       detail.conditions.count,
                        onAdd:       { showingAddCondition = true }
                    ) {
                        if detail.conditions.isEmpty {
                            EmptyRecord(label: "No conditions recorded")
                        } else {
                            ForEach(detail.conditions) { cond in
                                ConditionRow(cond: cond, manager: amendmentManager, onRefresh: loadDetail)
                            }
                        }
                    }

                    ClinicalSectionCard(
                        title:       "Allergies",
                        systemImage: "allergens.fill",
                        accentColor: .orange,
                        count:       detail.allergies.count,
                        onAdd:       { showingAddAllergy = true }
                    ) {
                        if detail.allergies.isEmpty {
                            EmptyRecord(label: "No allergies recorded")
                        } else {
                            ForEach(detail.allergies) { allergy in
                                AllergyRow(allergy: allergy, manager: amendmentManager, onRefresh: loadDetail)
                            }
                        }
                    }

                    ClinicalSectionCard(
                        title:       "Encounters",
                        systemImage: "stethoscope",
                        accentColor: .blue,
                        count:       detail.visits.count,
                        onAdd:       { showingAddEncounter = true }
                    ) {
                        if detail.visits.isEmpty {
                            EmptyRecord(label: "No encounters logged")
                        } else {
                            ForEach(detail.visits) { visit in
                                VisitRow(visit: visit, manager: amendmentManager, onRefresh: loadDetail)
                            }
                        }
                    }
                    ClinicalSectionCard(
                        title: "Amendments & Corrections",
                        systemImage: "pencil.circle",
                        accentColor: .orange,
                        count: amendmentManager.openAmendments.count,
                        onAdd: { showingQueue = true }
                    ) {
                        Button {
                            showingQueue = true
                        } label: {
                            HStack {
                                Text("\(amendmentManager.openAmendments.count) Pending")
                                Spacer()
                                Image(systemName: "chevron.right")
                            }
                            .foregroundStyle(.primary)
                        }
                        .sheet(isPresented: $showingQueue) {
                            AmendmentQueueView(manager: amendmentManager, onApprove: applyApprovedAmendment)
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle("\(patient.first_name) \(patient.last_name)")
        .navigationBarTitleDisplayMode(.large)
        .task { await loadDetail() }
        .sheet(isPresented: $showingAddMed, onDismiss: {
            Task { await loadDetail() }
        }) {
            AddMedicationView(patientId: patient.id)
        }
        .sheet(isPresented: $showingAddCondition, onDismiss: {
            Task { await loadDetail() }
        }) {
            AddConditionView(patientId: patient.id)
        }
        .sheet(isPresented: $showingAddAllergy, onDismiss: {
            Task { await loadDetail() }
        }) {
            AddAllergyView(patientId: patient.id)
        }
        .sheet(isPresented: $showingAddEncounter, onDismiss: {
            Task { await loadDetail() }
        }) {
            AddEncounterView(patientId: patient.id)
        }
        .sheet(isPresented: $showingEditPatient, onDismiss: {
            Task { await loadDetail() }
        }) {
            if let detail {
                EditPatientView(patient: detail.patient, onSave: loadDetail)
            }
        }
    }

    private func loadDetail() async {
        isLoading = true
        error     = nil
        do {
            detail    = try await APIClient.shared.get("/patients/\(patient.id)")
            isLoading = false
        } catch {
            self.error = "Could not load patient chart."
            isLoading  = false
        }
    }

    private func applyApprovedAmendment(_ amendment: Amendment) async -> Bool {
        guard amendment.action == .delete else { return true }

        let path: String
        switch amendment.section {
        case .medication:
            path = "/medications/\(amendment.entryId)"
        case .condition:
            path = "/conditions/\(amendment.entryId)"
        case .allergy:
            path = "/allergies/\(amendment.entryId)"
        case .visit:
            path = "/visits/\(amendment.entryId)"
        case .insurance:
            error = "Insurance deletion approval is not implemented."
            return false
        }

        do {
            try await APIClient.shared.delete(path)
            await loadDetail()
            return true
        } catch {
            self.error = "Failed to apply approved amendment: \(error.localizedDescription)"
            return false
        }
    }
}

// ── Hero card — now accepts an onEdit closure ──────────────────────────────
struct PatientHeroCard: View {
    let patient:  Patient
    let onEdit:   () -> Void

    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color.blue.opacity(0.12))
                    .frame(width: 56, height: 56)
                Text(initials)
                    .font(.title2.bold())
                    .foregroundStyle(.blue)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text("\(patient.first_name) \(patient.last_name)")
                    .font(.title3.bold())
                Text(patient.mrn)
                    .font(.caption)
                    .fontDesign(.monospaced)
                    .foregroundStyle(.secondary)
                HStack(spacing: 12) {
                    if let dob = patient.date_of_birth {
                        Label(dob, systemImage: "calendar")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let sex = patient.sex {
                        Label(sex.capitalized, systemImage: "person")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
            // Edit button top-right of card
            Button(action: onEdit) {
                Image(systemName: "pencil.circle.fill")
                    .font(.title2)
                    .foregroundStyle(.blue.opacity(0.7))
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
    }

    private var initials: String {
        "\(patient.first_name.prefix(1))\(patient.last_name.prefix(1))"
    }
}

// ── Clinical section card ──────────────────────────────────────────────────
struct ClinicalSectionCard<Content: View>: View {
    let title:       String
    let systemImage: String
    let accentColor: Color
    let count:       Int
    let onAdd:       () -> Void
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Label(title, systemImage: systemImage)
                    .font(.subheadline.bold())
                    .foregroundStyle(accentColor)
                Spacer()
                Text("\(count)")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                Button(action: onAdd) {
                    Image(systemName: "plus.circle.fill")
                        .foregroundStyle(accentColor)
                }
                .padding(.leading, 8)
            }
            .padding(.horizontal)
            .padding(.vertical, 12)
            .background(accentColor.opacity(0.06))

            Divider()

            VStack(spacing: 0) {
                content
            }
        }
        .background(.background, in: RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(Color.secondary.opacity(0.15), lineWidth: 0.5)
        )
    }
}

// ── Medication row ─────────────────────────────────────────────────────────
struct MedicationRow: View {
    let med:       Medication
    var manager:   AmendmentManager
    let onRefresh: () async -> Void

    @State private var showingEdit   = false
    @State private var showingDelete = false
    @State private var amendmentTarget: DeleteAmendmentTarget?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(med.name)
                    .font(.subheadline.weight(.medium))
                if let dose = med.dose {
                    Text(dose)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let code = med.rxnorm_code {
                    CodeBadge(label: "RxNorm", code: code, color: .green)
                        .padding(.top, 2)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                StatusBadge(text: med.status, color: statusColor(med.status))
                Menu {
                    Button { showingEdit = true } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    Button(role: .destructive) { showingDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Divider().padding(.leading) }
        .confirmationDialog(
            "Delete \(med.name)?",
            isPresented: $showingDelete,
            titleVisibility: .visible
        ) {
            Button("Request Deletion", role: .destructive) {
                amendmentTarget = DeleteAmendmentTarget(
                    id: med.id,
                    section: .medication,
                    snapshot: EntrySnapshot(
                        name: med.name,
                        detail: med.dose ?? "",
                        code: med.rxnorm_code,
                        status: med.status
                    )
                )
            }
            Button("Cancel", role: .cancel) { }
        }
        .sheet(isPresented: $showingEdit) {
            EditMedicationView(med: med, onSave: onRefresh)
        }
        .sheet(item: $amendmentTarget) { target in
            ProposeAmendmentView(
                entryId: target.id,
                section: target.section,
                currentSnapshot: target.snapshot,
                action: .delete,
                manager: manager
            )
        }
    }

    private func statusColor(_ s: String) -> Color {
        switch s {
        case "active":  return .green
        case "stopped": return .secondary
        case "on-hold": return .orange
        default:        return .secondary
        }
    }
}

// ── Condition row ──────────────────────────────────────────────────────────
struct ConditionRow: View {
    let cond:      Condition
    var manager:   AmendmentManager
    let onRefresh: () async -> Void

    @State private var showingEdit   = false
    @State private var showingDelete = false
    @State private var amendmentTarget: DeleteAmendmentTarget?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(cond.name)
                    .font(.subheadline.weight(.medium))
                if let code = cond.icd10_code {
                    CodeBadge(label: "ICD-10", code: code, color: .purple)
                        .padding(.top, 2)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                StatusBadge(
                    text:  cond.clinical_status,
                    color: statusColor(cond.clinical_status)
                )
                Menu {
                    Button { showingEdit = true } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    Button(role: .destructive) { showingDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Divider().padding(.leading) }
        .confirmationDialog(
            "Delete \(cond.name)?",
            isPresented: $showingDelete,
            titleVisibility: .visible
        ) {
            Button("Request Deletion", role: .destructive) {
                amendmentTarget = DeleteAmendmentTarget(
                    id: cond.id,
                    section: .condition,
                    snapshot: EntrySnapshot(
                        name: cond.name,
                        detail: cond.name,
                        code: cond.icd10_code,
                        status: cond.clinical_status
                    )
                )
            }
            Button("Cancel", role: .cancel) { }
        }
        .sheet(isPresented: $showingEdit) {
            EditConditionView(cond: cond, onSave: onRefresh)
        }
        .sheet(item: $amendmentTarget) { target in
            ProposeAmendmentView(
                entryId: target.id,
                section: target.section,
                currentSnapshot: target.snapshot,
                action: .delete,
                manager: manager
            )
        }
    }

    private func statusColor(_ s: String) -> Color {
        switch s {
        case "active":    return .red
        case "resolved":  return .green
        case "remission": return .orange
        default:          return .secondary
        }
    }
}

// ── Allergy row ────────────────────────────────────────────────────────────
struct AllergyRow: View {
    let allergy:   Allergy
    var manager:   AmendmentManager
    let onRefresh: () async -> Void

    @State private var showingEdit   = false
    @State private var showingDelete = false
    @State private var amendmentTarget: DeleteAmendmentTarget?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(allergy.substance)
                    .font(.subheadline.weight(.medium))
                if let reaction = allergy.reaction {
                    Text(reaction)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            HStack(spacing: 8) {
                StatusBadge(
                    text:  allergy.criticality,
                    color: allergy.criticality == "high" ? .red : .orange
                )
                Menu {
                    Button { showingEdit = true } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    Button(role: .destructive) { showingDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Divider().padding(.leading) }
        .confirmationDialog(
            "Delete \(allergy.substance) allergy?",
            isPresented: $showingDelete,
            titleVisibility: .visible
        ) {
            Button("Request Deletion", role: .destructive) {
                amendmentTarget = DeleteAmendmentTarget(
                    id: allergy.id,
                    section: .allergy,
                    snapshot: EntrySnapshot(
                        name: allergy.substance,
                        detail: allergy.reaction ?? "",
                        code: nil,
                        status: allergy.criticality
                    )
                )
            }
            Button("Cancel", role: .cancel) { }
        }
        .sheet(isPresented: $showingEdit) {
            EditAllergyView(allergy: allergy, onSave: onRefresh)
        }
        .sheet(item: $amendmentTarget) { target in
            ProposeAmendmentView(
                entryId: target.id,
                section: target.section,
                currentSnapshot: target.snapshot,
                action: .delete,
                manager: manager
            )
        }
    }
}

// ── Visit row ──────────────────────────────────────────────────────────────
struct VisitRow: View {
    let visit:     Visit
    var manager:   AmendmentManager
    let onRefresh: () async -> Void

    @State private var showingEdit   = false
    @State private var showingDelete = false
    @State private var amendmentTarget: DeleteAmendmentTarget?

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text(
                    visit.visit_type?
                        .replacingOccurrences(of: "-", with: " ")
                        .capitalized ?? "Visit"
                )
                .font(.subheadline.weight(.medium))
                if let complaint = visit.chief_complaint {
                    Text(complaint)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                if let pvFirst = visit.pv_first, let pvLast = visit.pv_last {
                    Text("Dr. \(pvFirst) \(pvLast)")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                if let date = visit.visit_date {
                    Text(date)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Menu {
                    Button { showingEdit = true } label: {
                        Label("Edit", systemImage: "pencil")
                    }
                    Button(role: .destructive) { showingDelete = true } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .overlay(alignment: .bottom) { Divider().padding(.leading) }
        .confirmationDialog(
            "Delete this encounter?",
            isPresented: $showingDelete,
            titleVisibility: .visible
        ) {
            Button("Request Deletion", role: .destructive) {
                amendmentTarget = DeleteAmendmentTarget(
                    id: visit.id,
                    section: .visit,
                    snapshot: EntrySnapshot(
                        name: visit.visit_type?.replacingOccurrences(of: "-", with: " ").capitalized ?? "Visit",
                        detail: visit.chief_complaint ?? "",
                        code: nil,
                        status: visit.status
                    )
                )
            }
            Button("Cancel", role: .cancel) { }
        }
        .sheet(isPresented: $showingEdit) {
            EditVisitView(visit: visit, onSave: onRefresh)
        }
        .sheet(item: $amendmentTarget) { target in
            ProposeAmendmentView(
                entryId: target.id,
                section: target.section,
                currentSnapshot: target.snapshot,
                action: .delete,
                manager: manager
            )
        }
    }
}

struct DeleteAmendmentTarget: Identifiable {
    let id: String
    let section: ClinicalSection
    let snapshot: EntrySnapshot
}

// ── Shared badge + empty state components ──────────────────────────────────
struct StatusBadge: View {
    let text:  String
    let color: Color

    var body: some View {
        Text(text.capitalized)
            .font(.caption2.bold())
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.12), in: Capsule())
            .foregroundStyle(color)
    }
}

struct CodeBadge: View {
    let label: String
    let code:  String
    let color: Color

    var body: some View {
        Text("\(label) \(code)")
            .font(.caption2.bold())
            .fontDesign(.monospaced)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(color.opacity(0.10), in: Capsule())
            .foregroundStyle(color)
    }
}

struct EmptyRecord: View {
    let label: String

    var body: some View {
        Text(label)
            .font(.subheadline)
            .foregroundStyle(.tertiary)
            .frame(maxWidth: .infinity)
            .padding()
    }
}
