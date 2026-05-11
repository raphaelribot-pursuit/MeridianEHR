//
//  FHIRExportImport.swift
//  MeridianEHR
//
//  Created by Max Phoenix on 5/5/26.
//

//
//  FHIRExportImport.swift
//  MeridianEHR
//
//  Full FHIR R4 export + import pipeline:
//    • FHIRBundleExporter   — builds a valid R4 Bundle JSON from SMART view models
//    • MeridianPDFRenderer  — renders a clinical summary PDF via CoreGraphics
//    • ChartExportSheet     — pre-flight sheet; user confirms records + formats
//    • ShareSheet           — UIActivityViewController wrapper
//    • FHIRBundleImporter   — parses an incoming R4 Bundle JSON back to SMART view models
//    • FHIRImportPreviewSheet — shows what will be imported before committing
//    • FHIRImportModifier   — .fhirImport() view modifier for easy wiring
//

import SwiftUI
import PDFKit
import UniformTypeIdentifiers

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - FHIR R4 Bundle Encoder
// ─────────────────────────────────────────────────────────────────────────────

struct FHIRBundleExporter {

    static func buildBundle(
        patient:     SMARTPatient,
        medications: [SMARTMedication],
        conditions:  [SMARTCondition],
        allergies:   [SMARTAllergy],
        encounters:  [SMARTEncounter]
    ) throws -> Data {
        let bundle = makeBundle(
            patient: patient, medications: medications,
            conditions: conditions, allergies: allergies, encounters: encounters
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(bundle)
    }

    // ── Codable bundle tree ────────────────────────────────────────────────

    private struct ExportBundle: Encodable {
        let resourceType = "Bundle"
        let id:        String
        let type:      String
        let timestamp: String
        let meta:      BundleMeta
        let entry:     [BundleEntry]
    }

    private struct BundleMeta: Encodable {
        let profile: [String]
    }

    private struct BundleEntry: Encodable {
        let fullUrl:  String
        let resource: AnyEncodable
    }

    private struct AnyEncodable: Encodable {
        private let _encode: (Encoder) throws -> Void
        init<T: Encodable>(_ value: T) { _encode = value.encode }
        func encode(to encoder: Encoder) throws { try _encode(encoder) }
    }

    // ── R4 Resource shapes ─────────────────────────────────────────────────

    private struct R4Patient: Encodable {
        let resourceType = "Patient"
        let id:          String
        let meta:        R4Meta
        let identifier:  [R4Identifier]
        let name:        [R4HumanName]
        let gender:      String
        let birthDate:   String?
        let communication: [R4Communication]
    }

    private struct R4MedicationRequest: Encodable {
        let resourceType = "MedicationRequest"
        let id:          String
        let meta:        R4Meta
        let status:      String
        let intent       = "order"
        let subject:     R4Reference
        let medicationCodeableConcept: R4CodeableConcept
        let dosageInstruction: [R4Dosage]
    }

    private struct R4Condition: Encodable {
        let resourceType = "Condition"
        let id:          String
        let meta:        R4Meta
        let clinicalStatus:     R4CodeableConcept
        let verificationStatus: R4CodeableConcept
        let code:    R4CodeableConcept
        let subject: R4Reference
    }

    private struct R4AllergyIntolerance: Encodable {
        let resourceType = "AllergyIntolerance"
        let id:          String
        let meta:        R4Meta
        let clinicalStatus:     R4CodeableConcept
        let verificationStatus: R4CodeableConcept
        let criticality: String
        let code:        R4CodeableConcept
        let patient:     R4Reference
        let reaction:    [R4AllergyReaction]
    }

    private struct R4AllergyReaction: Encodable {
        let manifestation: [R4CodeableConcept]
    }

    private struct R4Encounter: Encodable {
        let resourceType = "Encounter"
        let id:     String
        let meta:   R4Meta
        let status: String
        let `class`: R4Coding
        let type:    [R4CodeableConcept]
        let subject: R4Reference
        let period:  R4Period?
        let reasonCode: [R4CodeableConcept]
    }

    private struct R4Composition: Encodable {
        let resourceType = "Composition"
        let id:      String
        let meta:    R4Meta
        let status   = "final"
        let type:    R4CodeableConcept
        let subject: R4Reference
        let date:    String
        let title:   String
        let author:  [R4Reference]
        let section: [R4Section]
    }

    private struct R4Section: Encodable {
        let title: String
        let code:  R4CodeableConcept
        let entry: [R4Reference]
    }

    // ── Shared primitives ──────────────────────────────────────────────────

    private struct R4Meta: Encodable { let profile: [String] }

    private struct R4Identifier: Encodable {
        let system: String
        let value:  String
    }

    private struct R4HumanName: Encodable {
        let use:    String
        let family: String
        let given:  [String]
    }

    private struct R4Communication: Encodable {
        let language:  R4CodeableConcept
        let preferred: Bool
    }

    private struct R4CodeableConcept: Encodable {
        let coding: [R4Coding]
        let text:   String
    }

    private struct R4Coding: Encodable {
        let system:  String
        let code:    String
        let display: String
    }

    private struct R4Reference: Encodable {
        let reference: String
        let display:   String?
        init(_ reference: String, display: String? = nil) {
            self.reference = reference; self.display = display
        }
    }

    private struct R4Dosage: Encodable { let text: String }
    private struct R4Period: Encodable { let start: String }

    // ── Assembly ───────────────────────────────────────────────────────────

    private static func makeBundle(
        patient:     SMARTPatient,
        medications: [SMARTMedication],
        conditions:  [SMARTCondition],
        allergies:   [SMARTAllergy],
        encounters:  [SMARTEncounter]
    ) -> ExportBundle {

        let now        = ISO8601DateFormatter().string(from: Date())
        let patientRef = "Patient/\(patient.id)"
        var entries:   [BundleEntry] = []

        // Patient
        entries.append(BundleEntry(
            fullUrl: "urn:uuid:\(patient.id)",
            resource: AnyEncodable(R4Patient(
                id:   patient.id,
                meta: R4Meta(profile: ["http://hl7.org/fhir/us/core/StructureDefinition/us-core-patient"]),
                identifier: patient.mrn.map {
                    [R4Identifier(system: "urn:oid:2.16.840.1.113883.4.3", value: $0)]
                } ?? [],
                name: [R4HumanName(use: "official", family: patient.lastName, given: [patient.firstName])],
                gender:    administrativeGender(from: patient.gender),
                birthDate: patient.birthDate,
                communication: patient.preferredLanguage.map {
                    [R4Communication(language: R4CodeableConcept(coding: [], text: $0), preferred: true)]
                } ?? []
            ))
        ))

        // MedicationRequests
        var medRefs: [R4Reference] = []
        for med in medications {
            entries.append(BundleEntry(
                fullUrl: "urn:uuid:\(med.id)",
                resource: AnyEncodable(R4MedicationRequest(
                    id:      med.id,
                    meta:    R4Meta(profile: ["http://hl7.org/fhir/us/core/StructureDefinition/us-core-medicationrequest"]),
                    status:  med.status ?? "active",
                    subject: R4Reference(patientRef),
                    medicationCodeableConcept: medicationConcept(name: med.name, rxnorm: med.code),
                    dosageInstruction: med.dose.map { [R4Dosage(text: $0)] } ?? []
                ))
            ))
            medRefs.append(R4Reference("MedicationRequest/\(med.id)", display: med.name))
        }

        // Conditions
        var condRefs: [R4Reference] = []
        for cond in conditions {
            entries.append(BundleEntry(
                fullUrl: "urn:uuid:\(cond.id)",
                resource: AnyEncodable(R4Condition(
                    id:      cond.id,
                    meta:    R4Meta(profile: ["http://hl7.org/fhir/us/core/StructureDefinition/us-core-condition"]),
                    clinicalStatus:     clinicalStatusConcept(cond.status ?? "active"),
                    verificationStatus: verificationStatusConcept(),
                    code:    conditionConcept(name: cond.name, icd11: cond.code),
                    subject: R4Reference(patientRef)
                ))
            ))
            condRefs.append(R4Reference("Condition/\(cond.id)", display: cond.name))
        }

        // AllergyIntolerances
        var allergyRefs: [R4Reference] = []
        for allergy in allergies {
            entries.append(BundleEntry(
                fullUrl: "urn:uuid:\(allergy.id)",
                resource: AnyEncodable(R4AllergyIntolerance(
                    id:          allergy.id,
                    meta:        R4Meta(profile: ["http://hl7.org/fhir/us/core/StructureDefinition/us-core-allergyintolerance"]),
                    clinicalStatus:     allergyClinicalStatus(),
                    verificationStatus: allergyVerificationStatus(),
                    criticality: allergy.criticality ?? "low",
                    code:    R4CodeableConcept(coding: [], text: allergy.substance),
                    patient: R4Reference(patientRef),
                    reaction: allergy.reaction.map {
                        [R4AllergyReaction(manifestation: [R4CodeableConcept(coding: [], text: $0)])]
                    } ?? []
                ))
            ))
            allergyRefs.append(R4Reference("AllergyIntolerance/\(allergy.id)", display: allergy.substance))
        }

        // Encounters
        var encRefs: [R4Reference] = []
        for enc in encounters {
            entries.append(BundleEntry(
                fullUrl: "urn:uuid:\(enc.id)",
                resource: AnyEncodable(R4Encounter(
                    id:      enc.id,
                    meta:    R4Meta(profile: ["http://hl7.org/fhir/us/core/StructureDefinition/us-core-encounter"]),
                    status:  enc.status,
                    class:   encounterClassCoding(for: enc.visitType, classCode: enc.classCode),
                    type:    [R4CodeableConcept(coding: [], text: enc.visitType)],
                    subject: R4Reference(patientRef),
                    period:  enc.visitDate.map { R4Period(start: $0) },
                    reasonCode: enc.complaint.map {
                        [R4CodeableConcept(coding: [], text: $0)]
                    } ?? []
                ))
            ))
            encRefs.append(R4Reference("Encounter/\(enc.id)", display: enc.visitType))
        }

        // Composition — document header, inserted after Patient
        let compositionID = UUID().uuidString
        entries.insert(BundleEntry(
            fullUrl: "urn:uuid:\(compositionID)",
            resource: AnyEncodable(R4Composition(
                id:      compositionID,
                meta:    R4Meta(profile: []),
                type:    R4CodeableConcept(
                    coding: [R4Coding(system: "http://loinc.org", code: "34133-9", display: "Summary of episode note")],
                    text: "Clinical Summary"
                ),
                subject: R4Reference(patientRef, display: patient.name),
                date:    now,
                title:   "Meridian EHR — Clinical Summary for \(patient.name)",
                author:  [R4Reference("Organization/meridian-ehr", display: "Meridian EHR")],
                section: [
                    R4Section(
                        title: "Medications",
                        code:  R4CodeableConcept(coding: [R4Coding(system: "http://loinc.org", code: "10160-0", display: "Medication use")], text: "Medications"),
                        entry: medRefs
                    ),
                    R4Section(
                        title: "Problems",
                        code:  R4CodeableConcept(coding: [R4Coding(system: "http://loinc.org", code: "11450-4", display: "Problem list")], text: "Problems"),
                        entry: condRefs
                    ),
                    R4Section(
                        title: "Allergies",
                        code:  R4CodeableConcept(coding: [R4Coding(system: "http://loinc.org", code: "48765-2", display: "Allergies and adverse reactions")], text: "Allergies"),
                        entry: allergyRefs
                    ),
                    R4Section(
                        title: "Encounters",
                        code:  R4CodeableConcept(coding: [R4Coding(system: "http://loinc.org", code: "46240-8", display: "Encounter history")], text: "Encounters"),
                        entry: encRefs
                    )
                ]
            ))
        ), at: 1)

        return ExportBundle(
            id:        UUID().uuidString,
            type:      "document",
            timestamp: now,
            meta:      BundleMeta(profile: ["http://hl7.org/fhir/uv/ips/StructureDefinition/Bundle-uv-ips"]),
            entry:     entries
        )
    }

    // ── Coding helpers ─────────────────────────────────────────────────────

    private static func administrativeGender(from gender: String?) -> String {
        switch gender?.lowercased() {
        case "male":   return "male"
        case "female": return "female"
        case "non-binary": return "other"
        default:       return "unknown"
        }
    }

    private static func medicationConcept(name: String, rxnorm: String?) -> R4CodeableConcept {
        R4CodeableConcept(
            coding: rxnorm.map { [R4Coding(system: "http://www.nlm.nih.gov/research/umls/rxnorm", code: $0, display: name)] } ?? [],
            text: name
        )
    }

    private static func conditionConcept(name: String, icd11: String?) -> R4CodeableConcept {
        R4CodeableConcept(
            coding: icd11.map { [R4Coding(system: "http://hl7.org/fhir/sid/icd-10-cm", code: $0, display: name)] } ?? [],
            text: name
        )
    }

    private static func clinicalStatusConcept(_ status: String) -> R4CodeableConcept {
        R4CodeableConcept(
            coding: [R4Coding(system: "http://terminology.hl7.org/CodeSystem/condition-clinical", code: status, display: status.capitalized)],
            text: status.capitalized
        )
    }

    private static func verificationStatusConcept() -> R4CodeableConcept {
        R4CodeableConcept(
            coding: [R4Coding(system: "http://terminology.hl7.org/CodeSystem/condition-ver-status", code: "confirmed", display: "Confirmed")],
            text: "Confirmed"
        )
    }

    private static func allergyClinicalStatus() -> R4CodeableConcept {
        R4CodeableConcept(
            coding: [R4Coding(system: "http://terminology.hl7.org/CodeSystem/allergyintolerance-clinical", code: "active", display: "Active")],
            text: "Active"
        )
    }

    private static func allergyVerificationStatus() -> R4CodeableConcept {
        R4CodeableConcept(
            coding: [R4Coding(system: "http://terminology.hl7.org/CodeSystem/allergyintolerance-verification", code: "confirmed", display: "Confirmed")],
            text: "Confirmed"
        )
    }

    private static func encounterClassCoding(for visitType: String, classCode: String?) -> R4Coding {
        let code = classCode ?? inferEncounterClass(for: visitType)
        let display: String
        switch code {
        case "EMER": display = "emergency"
        case "IMP":  display = "inpatient encounter"
        case "VR":   display = "virtual"
        default:     display = "ambulatory"
        }
        return R4Coding(system: "http://terminology.hl7.org/CodeSystem/v3-ActCode", code: code, display: display)
    }

    private static func inferEncounterClass(for visitType: String) -> String {
        let lower = visitType.lowercased()
        if lower.contains("emergency") { return "EMER" }
        if lower.contains("inpatient") { return "IMP"  }
        if lower.contains("telehealth") || lower.contains("virtual") { return "VR" }
        return "AMB"
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - PDF Renderer
// ─────────────────────────────────────────────────────────────────────────────

struct MeridianPDFRenderer {

    static func render(
        patient:        SMARTPatient,
        medications:    [SMARTMedication],
        conditions:     [SMARTCondition],
        allergies:      [SMARTAllergy],
        encounters:     [SMARTEncounter],
        bundleFilename: String
    ) -> Data {
        let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
        return UIGraphicsPDFRenderer(bounds: pageRect).pdfData { ctx in
            ctx.beginPage()
            drawPage(
                patient: patient, medications: medications, conditions: conditions,
                allergies: allergies, encounters: encounters,
                bundleFilename: bundleFilename, in: pageRect
            )
        }
    }

    // ── Constants ──────────────────────────────────────────────────────────

    private static let margin:     CGFloat = 48
    private static let lineH:      CGFloat = 18
    private static let sectionGap: CGFloat = 14
    private static var colW:       CGFloat { 612 - margin * 2 }

    private static let teal      = UIColor(red: 0.00, green: 0.56, blue: 0.55, alpha: 1)
    private static let lightTeal = UIColor(red: 0.88, green: 0.97, blue: 0.97, alpha: 1)
    private static let divider   = UIColor.separator

    // ── Page layout ────────────────────────────────────────────────────────

    private static func drawPage(
        patient:        SMARTPatient,
        medications:    [SMARTMedication],
        conditions:     [SMARTCondition],
        allergies:      [SMARTAllergy],
        encounters:     [SMARTEncounter],
        bundleFilename: String,
        in pageRect:    CGRect
    ) {
        var y = drawHeader(patient: patient, pageRect: pageRect)
        y += sectionGap
        y = drawDemographics(patient: patient, y: y)
        y += sectionGap

        y = drawSection(
            title: "Active Medications",
            items: medications.map { PDFItem($0.name, $0.dose ?? "", $0.code.map { "RxNorm \($0)" }, $0.status) },
            empty: "No medications on record", y: y)
        y += sectionGap

        y = drawSection(
            title: "Diagnoses",
            items: conditions.map { PDFItem($0.name, "", $0.code.map { "ICD-11 \($0)" }, $0.status) },
            empty: "No conditions on record", y: y)
        y += sectionGap

        y = drawSection(
            title: "Allergies",
            items: allergies.map { PDFItem($0.substance, $0.reaction ?? "", nil, $0.criticality) },
            empty: "No allergies on record", y: y)
        y += sectionGap

        y = drawSection(
            title: "Recent Encounters",
            items: encounters.prefix(3).map { PDFItem($0.visitType, $0.complaint ?? "", $0.visitDate.map { String($0.prefix(10)) }, $0.status) },
            empty: "No encounters on record", y: y)

        drawFooter(bundleFilename: bundleFilename, pageRect: pageRect)
    }

    // ── Header ─────────────────────────────────────────────────────────────

    @discardableResult
    private static func drawHeader(patient: SMARTPatient, pageRect: CGRect) -> CGFloat {
        teal.setFill()
        UIBezierPath(rect: CGRect(x: 0, y: 0, width: pageRect.width, height: 100)).fill()

        drawText("MERIDIAN EHR",
                 at: CGPoint(x: margin, y: 16),
                 font: .systemFont(ofSize: 9, weight: .bold),
                 color: UIColor.white.withAlphaComponent(0.70))
        drawText(patient.name,
                 at: CGPoint(x: margin, y: 32),
                 font: .systemFont(ofSize: 22, weight: .bold),
                 color: .white)

        let mrnLabel = patient.mrn.map { "MRN: \($0)" } ?? "MRN: —"
        drawText(mrnLabel,
                 at: CGPoint(x: margin, y: 62),
                 font: .monospacedSystemFont(ofSize: 10, weight: .regular),
                 color: UIColor.white.withAlphaComponent(0.82))

        let badge = "Clinical Summary"
        let bFont = UIFont.systemFont(ofSize: 10, weight: .semibold)
        let bW    = (badge as NSString).size(withAttributes: [.font: bFont]).width + 16
        let bX    = pageRect.width - margin - bW
        UIColor.white.withAlphaComponent(0.18).setFill()
        UIBezierPath(roundedRect: CGRect(x: bX, y: 54, width: bW, height: 20), cornerRadius: 10).fill()
        drawText(badge, at: CGPoint(x: bX + 8, y: 57), font: bFont, color: .white)

        return 100
    }

    // ── Demographics ───────────────────────────────────────────────────────

    @discardableResult
    private static func drawDemographics(patient: SMARTPatient, y: CGFloat) -> CGFloat {
        let h: CGFloat = 52
        lightTeal.setFill()
        UIBezierPath(roundedRect: CGRect(x: margin, y: y, width: colW, height: h), cornerRadius: 8).fill()

        let fields: [(String, String)] = [
            ("Date of Birth", patient.birthDate ?? "—"),
            ("Gender",        (patient.gender ?? "—").capitalized),
            ("Language",      patient.preferredLanguage ?? "—")
        ]
        let fieldColW = colW / CGFloat(fields.count)
        for (i, field) in fields.enumerated() {
            let x = margin + CGFloat(i) * fieldColW + 12
            drawText(field.0.uppercased(), at: CGPoint(x: x, y: y + 10),
                     font: .systemFont(ofSize: 8, weight: .semibold), color: teal)
            drawText(field.1, at: CGPoint(x: x, y: y + 24),
                     font: .systemFont(ofSize: 11, weight: .regular), color: .label)
        }
        return y + h
    }

    // ── Clinical section ───────────────────────────────────────────────────

    private struct PDFItem {
        let primary, secondary: String
        let badge, status: String?
        init(_ p: String, _ s: String, _ b: String?, _ st: String?) {
            primary = p; secondary = s; badge = b; status = st
        }
    }

    @discardableResult
    private static func drawSection(title: String, items: [PDFItem], empty: String, y: CGFloat) -> CGFloat {
        var y = y
        UIColor.separator.setStroke()
        let rule = UIBezierPath()
        rule.move(to: CGPoint(x: margin, y: y))
        rule.addLine(to: CGPoint(x: margin + colW, y: y))
        rule.lineWidth = 0.5; rule.stroke()
        y += 6

        drawText(title.uppercased(), at: CGPoint(x: margin, y: y),
                 font: .systemFont(ofSize: 9, weight: .bold), color: teal)
        y += lineH

        guard !items.isEmpty else {
            drawText(empty, at: CGPoint(x: margin, y: y),
                     font: .systemFont(ofSize: 10, weight: .regular), color: .secondaryLabel)
            return y + lineH
        }

        for item in items {
            drawText("• \(item.primary)", at: CGPoint(x: margin, y: y),
                     font: .systemFont(ofSize: 11, weight: .semibold), color: .label, maxW: colW * 0.65)

            if let badge = item.badge {
                let bFont = UIFont.monospacedSystemFont(ofSize: 8, weight: .regular)
                let bW    = (badge as NSString).size(withAttributes: [.font: bFont]).width + 12
                let bX    = margin + colW - bW
                teal.withAlphaComponent(0.12).setFill()
                UIBezierPath(roundedRect: CGRect(x: bX, y: y + 1, width: bW, height: 14), cornerRadius: 7).fill()
                drawText(badge, at: CGPoint(x: bX + 6, y: y + 2), font: bFont, color: teal)
            }
            y += lineH - 4

            if !item.secondary.isEmpty {
                drawText(item.secondary, at: CGPoint(x: margin + 10, y: y),
                         font: .systemFont(ofSize: 9, weight: .regular), color: .secondaryLabel, maxW: colW * 0.70)
                y += lineH - 6
            }

            if let status = item.status, !status.isEmpty {
                let pFont  = UIFont.systemFont(ofSize: 8, weight: .semibold)
                let pLabel = status.capitalized
                let pW     = (pLabel as NSString).size(withAttributes: [.font: pFont]).width + 12
                UIColor.systemGray5.setFill()
                UIBezierPath(roundedRect: CGRect(x: margin + 10, y: y, width: pW, height: 13), cornerRadius: 6).fill()
                drawText(pLabel, at: CGPoint(x: margin + 16, y: y + 1), font: pFont, color: .secondaryLabel)
                y += 16
            }
            y += 2
        }
        return y
    }

    // ── Footer ─────────────────────────────────────────────────────────────

    private static func drawFooter(bundleFilename: String, pageRect: CGRect) {
        let fy: CGFloat = pageRect.height - 36
        UIColor.separator.setStroke()
        let rule = UIBezierPath()
        rule.move(to: CGPoint(x: margin, y: fy))
        rule.addLine(to: CGPoint(x: pageRect.width - margin, y: fy))
        rule.lineWidth = 0.5; rule.stroke()

        let dateStr = Date().formatted(date: .abbreviated, time: .shortened)
        let caption = UIFont.systemFont(ofSize: 8, weight: .regular)
        let mono    = UIFont.monospacedSystemFont(ofSize: 8, weight: .regular)
        drawText("Generated by Meridian EHR · \(dateStr)", at: CGPoint(x: margin, y: fy + 8),
                 font: caption, color: .secondaryLabel)
        let fnW = (bundleFilename as NSString).size(withAttributes: [.font: mono]).width
        drawText(bundleFilename, at: CGPoint(x: pageRect.width - margin - fnW, y: fy + 8),
                 font: mono, color: .secondaryLabel)
    }

    // ── Text primitive ─────────────────────────────────────────────────────

    private static func drawText(_ s: String, at p: CGPoint, font: UIFont, color: UIColor, maxW: CGFloat? = nil) {
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        if let maxW {
            (s as NSString).draw(
                with: CGRect(x: p.x, y: p.y, width: maxW, height: 200),
                options: .usesLineFragmentOrigin, attributes: attrs, context: nil)
        } else {
            (s as NSString).draw(at: p, withAttributes: attrs)
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Export Sheet
// ─────────────────────────────────────────────────────────────────────────────

struct ChartExportSheet: View {
    let patient:     SMARTPatient
    let medications: [SMARTMedication]
    let conditions:  [SMARTCondition]
    let allergies:   [SMARTAllergy]
    let encounters:  [SMARTEncounter]

    @Environment(\.dismiss) private var dismiss
    @State private var includePDF   = true
    @State private var includeFHIR  = true
    @State private var isGenerating = false
    @State private var exportError: String? = nil
    @State private var shareItems:  [Any]? = nil
    @State private var showingShare = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 14) {
                        ZStack {
                            Circle().fill(Color.teal.opacity(0.15)).frame(width: 48, height: 48)
                            Text(initials).font(.headline.bold()).foregroundStyle(.teal)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(patient.name).font(.headline)
                            if let mrn = patient.mrn {
                                Text(mrn).font(.caption).fontDesign(.monospaced).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }

                Section("Records to export") {
                    recordRow("Medications",  count: medications.count, coded: medications.filter { $0.code != nil }.count, color: .green)
                    recordRow("Diagnoses",    count: conditions.count,  coded: conditions.filter  { $0.code != nil }.count, color: .purple)
                    recordRow("Allergies",    count: allergies.count,   coded: nil,  color: .orange)
                    recordRow("Encounters",   count: encounters.count,  coded: nil,  color: .blue)
                }

                Section {
                    Toggle(isOn: $includePDF) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Clinical Summary PDF").font(.subheadline)
                                Text("Human-readable one-page summary").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "doc.richtext.fill").foregroundStyle(.red) }
                    }
                    Toggle(isOn: $includeFHIR) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("FHIR R4 Bundle JSON").font(.subheadline)
                                Text("Machine-readable, importable by any FHIR system").font(.caption).foregroundStyle(.secondary)
                            }
                        } icon: { Image(systemName: "doc.badge.gearshape.fill").foregroundStyle(.teal) }
                    }
                } header: {
                    Text("Export formats")
                } footer: {
                    Text("Both formats share the same clinical data. The FHIR Bundle can be imported back into Meridian or any FHIR R4-compliant system.")
                        .font(.caption)
                }

                if let exportError {
                    Section {
                        Label(exportError, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red).font(.caption)
                    }
                }
            }
            .navigationTitle("Export Chart")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isGenerating { ProgressView() }
                    else {
                        Button("Export") { Task { await generate() } }
                            .fontWeight(.semibold)
                            .disabled(!includePDF && !includeFHIR)
                    }
                }
            }
            .sheet(isPresented: $showingShare) {
                if let items = shareItems { ShareSheet(items: items) }
            }
        }
    }

    private var initials: String {
        patient.name.split(separator: " ").prefix(2)
            .compactMap { $0.first.map { String($0) } }.joined()
    }

    @ViewBuilder
    private func recordRow(_ label: String, count: Int, coded: Int?, color: Color) -> some View {
        HStack {
            Text(label).font(.subheadline)
            Spacer()
            if let coded, coded > 0 {
                Text("\(coded) coded").font(.caption).foregroundStyle(color)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(color.opacity(0.10), in: Capsule())
            }
            Text("\(count)").font(.caption.bold()).foregroundStyle(.secondary)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(Color.secondary.opacity(0.10), in: Capsule())
        }
    }

    private func generate() async {
        isGenerating = true
        exportError  = nil
        var items: [Any] = []
        let tmp     = FileManager.default.temporaryDirectory
        let safe    = patient.name.components(separatedBy: .whitespacesAndNewlines).joined(separator: "_")
        let dateTag = String(ISO8601DateFormatter().string(from: Date()).prefix(10))
        let bundleFN = "\(safe)_FHIR_\(dateTag).json"

        if includeFHIR {
            do {
                let data = try FHIRBundleExporter.buildBundle(
                    patient: patient, medications: medications,
                    conditions: conditions, allergies: allergies, encounters: encounters)
                let url = tmp.appendingPathComponent(bundleFN)
                try data.write(to: url)
                items.append(url)
            } catch {
                exportError  = "FHIR export failed: \(error.localizedDescription)"
                isGenerating = false; return
            }
        }

        if includePDF {
            let data  = MeridianPDFRenderer.render(
                patient: patient, medications: medications, conditions: conditions,
                allergies: allergies, encounters: encounters, bundleFilename: bundleFN)
            let url = tmp.appendingPathComponent("\(safe)_Summary_\(dateTag).pdf")
            do {
                try data.write(to: url)
                items.insert(url, at: 0)
            } catch {
                exportError  = "PDF export failed: \(error.localizedDescription)"
                isGenerating = false; return
            }
        }

        await MainActor.run {
            shareItems   = items
            isGenerating = false
            showingShare = true
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Share Sheet
// ─────────────────────────────────────────────────────────────────────────────

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - FHIR Bundle Importer
// ─────────────────────────────────────────────────────────────────────────────

enum FHIRImportError: LocalizedError {
    case notABundle, missingPatient, unreadable
    var errorDescription: String? {
        switch self {
        case .notABundle:     return "The file is not a FHIR Bundle."
        case .missingPatient: return "The bundle does not contain a Patient resource."
        case .unreadable:     return "The file could not be read."
        }
    }
}

struct FHIRImportResult {
    let patient:     SMARTPatient
    let medications: [SMARTMedication]
    let conditions:  [SMARTCondition]
    let allergies:   [SMARTAllergy]
    let encounters:  [SMARTEncounter]
    var codedMedicationCount: Int { medications.filter { $0.code != nil }.count }
    var codedConditionCount:  Int { conditions.filter  { $0.code != nil }.count }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - FHIR Bundle Importer (JSONSerialization-based — tolerant of any R4 shape)
// ─────────────────────────────────────────────────────────────────────────────

struct FHIRBundleImporter {

    static func parse(data: Data) throws -> FHIRImportResult {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw FHIRImportError.notABundle
        }
        guard json["resourceType"] as? String == "Bundle",
              let entries = json["entry"] as? [[String: Any]],
              !entries.isEmpty else {
            throw FHIRImportError.notABundle
        }

        let resources = entries.compactMap { $0["resource"] as? [String: Any] }

        guard let patientJSON = resources.first(where: { $0["resourceType"] as? String == "Patient" }) else {
            throw FHIRImportError.missingPatient
        }

        let patient = parsePatient(patientJSON)
        return FHIRImportResult(
            patient:     patient,
            medications: resources.filter { $0["resourceType"] as? String == "MedicationRequest"  }.compactMap { parseMedication($0, pid: patient.id) },
            conditions:  resources.filter { $0["resourceType"] as? String == "Condition"           }.compactMap { parseCondition($0,  pid: patient.id) },
            allergies:   resources.filter { $0["resourceType"] as? String == "AllergyIntolerance"  }.compactMap { parseAllergy($0,   pid: patient.id) },
            encounters:  resources.filter { $0["resourceType"] as? String == "Encounter"           }.compactMap { parseEncounter($0,  pid: patient.id) }
        )
    }

    // ── Convenience ────────────────────────────────────────────────────────
    private static func str(_ r: [String: Any], _ key: String) -> String? {
        r[key] as? String
    }

    // ── Patient ────────────────────────────────────────────────────────────
    private static func parsePatient(_ r: [String: Any]) -> SMARTPatient {
        let names    = r["name"] as? [[String: Any]] ?? []
        let namePart = names.first(where: { $0["use"] as? String == "official" }) ?? names.first
        let first    = (namePart?["given"] as? [String])?.first ?? ""
        let last     = namePart?["family"] as? String ?? ""
        let full     = "\(first) \(last)".trimmingCharacters(in: .whitespaces)

        let comms        = r["communication"] as? [[String: Any]] ?? []
        let preferredComm = comms.first(where: { $0["preferred"] as? Bool == true }) ?? comms.first
        let lang          = (preferredComm?["language"] as? [String: Any])?["text"] as? String

        let identifiers = r["identifier"] as? [[String: Any]] ?? []
        let mrn         = identifiers.first?["value"] as? String

        let gps   = r["generalPractitioner"] as? [[String: Any]] ?? []
        let gpRef = gps.first?["reference"] as? String
        let gpID  = gpRef?.replacingOccurrences(of: "Practitioner/", with: "")

        let deceasedBool = r["deceasedBoolean"] as? Bool ?? false
        let deceasedDT   = r["deceasedDateTime"] as? String

        return SMARTPatient(
            id:                    str(r, "id") ?? UUID().uuidString,
            name:                  full.isEmpty ? "Unknown" : full,
            birthDate:             str(r, "birthDate"),
            gender:                str(r, "gender"),
            deceasedDateTime:      deceasedDT,
            isDeceased:            deceasedBool || deceasedDT != nil,
            mrn:                   mrn,
            firstName:             first,
            lastName:              last,
            preferredLanguage:     lang,
            generalPractitionerID: gpID
        )
    }

    // ── MedicationRequest ──────────────────────────────────────────────────
    private static func parseMedication(_ r: [String: Any], pid: String) -> SMARTMedication? {
        let concept = r["medicationCodeableConcept"] as? [String: Any]
        let codings = concept?["coding"] as? [[String: Any]] ?? []
        let name    = concept?["text"] as? String ?? codings.first?["display"] as? String
        guard let name, !name.isEmpty else { return nil }

        let rxnorm = codings.first(where: {
            ($0["system"] as? String)?.localizedCaseInsensitiveContains("rxnorm") == true
        })?["code"] as? String ?? codings.first?["code"] as? String

        let dose = (r["dosageInstruction"] as? [[String: Any]])?.first?["text"] as? String

        return SMARTMedication(
            id:        str(r, "id") ?? UUID().uuidString,
            patientId: pid,
            name:      name,
            code:      rxnorm,
            status:    str(r, "status"),
            dose:      dose
        )
    }

    // ── Condition ──────────────────────────────────────────────────────────
    private static func parseCondition(_ r: [String: Any], pid: String) -> SMARTCondition? {
        let concept = r["code"] as? [String: Any]
        let codings = concept?["coding"] as? [[String: Any]] ?? []
        let name    = concept?["text"] as? String ?? codings.first?["display"] as? String
        guard let name, !name.isEmpty else { return nil }

        let icd = codings.first(where: {
            ($0["system"] as? String)?.localizedCaseInsensitiveContains("icd") == true
        })?["code"] as? String ?? codings.first?["code"] as? String

        let statusCode = ((r["clinicalStatus"] as? [String: Any])?["coding"] as? [[String: Any]])?.first?["code"] as? String

        return SMARTCondition(
            id:        str(r, "id") ?? UUID().uuidString,
            patientId: pid,
            name:      name,
            code:      icd,
            status:    statusCode
        )
    }

    // ── AllergyIntolerance ─────────────────────────────────────────────────
    private static func parseAllergy(_ r: [String: Any], pid: String) -> SMARTAllergy? {
        let concept   = r["code"] as? [String: Any]
        let codings   = concept?["coding"] as? [[String: Any]] ?? []
        let substance = concept?["text"] as? String ?? codings.first?["display"] as? String
        guard let substance, !substance.isEmpty else { return nil }

        let manifestation = ((r["reaction"] as? [[String: Any]])?.first?["manifestation"] as? [[String: Any]])?.first
        let reaction      = manifestation?["text"] as? String ?? manifestation?["display"] as? String

        return SMARTAllergy(
            id:          str(r, "id") ?? UUID().uuidString,
            patientId:   pid,
            substance:   substance,
            reaction:    reaction,
            criticality: str(r, "criticality")
        )
    }

    // ── Encounter ──────────────────────────────────────────────────────────
    private static func parseEncounter(_ r: [String: Any], pid: String) -> SMARTEncounter? {
        let types     = r["type"] as? [[String: Any]] ?? []
        let typeCodings = (types.first?["coding"] as? [[String: Any]]) ?? []
        let visitType = types.first?["text"] as? String ?? typeCodings.first?["display"] as? String
        guard let visitType, !visitType.isEmpty else { return nil }

        let visitDate   = (r["period"] as? [String: Any])?["start"] as? String
        let reasonCodes = r["reasonCode"] as? [[String: Any]] ?? []
        let complaint   = reasonCodes.first?["text"] as? String
                       ?? (reasonCodes.first?["coding"] as? [[String: Any]])?.first?["display"] as? String
        let classCode   = (r["class"] as? [String: Any])?["code"] as? String

        return SMARTEncounter(
            id:        str(r, "id") ?? UUID().uuidString,
            patientId: pid,
            visitType: visitType,
            visitDate: visitDate,
            complaint: complaint,
            status:    str(r, "status") ?? "finished",
            classCode: classCode
        )
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Import Preview Sheet
// ─────────────────────────────────────────────────────────────────────────────

struct FHIRImportPreviewSheet: View {
    let result:   FHIRImportResult
    let onImport: (FHIRImportResult, Bool) async -> Void  // Bool = generateSummary

    @Environment(\.dismiss) private var dismiss
    @State private var isImporting      = false
    @State private var generateSummary  = true            // on by default

    var body: some View {
        NavigationStack {
            List {
                Section("Patient") {
                    HStack(spacing: 14) {
                        ZStack {
                            Circle().fill(Color.teal.opacity(0.15)).frame(width: 46, height: 46)
                            Text(initials).font(.headline.bold()).foregroundStyle(.teal)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(result.patient.name).font(.headline)
                            HStack(spacing: 8) {
                                if let dob = result.patient.birthDate {
                                    Label(dob, systemImage: "calendar").font(.caption).foregroundStyle(.secondary)
                                }
                                if let gender = result.patient.gender {
                                    Label(gender.capitalized, systemImage: "person").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section("Records in bundle") {
                    importRow("Medications", count: result.medications.count, coded: result.codedMedicationCount,  color: .green,  img: "pill.fill")
                    importRow("Diagnoses",   count: result.conditions.count,  coded: result.codedConditionCount,   color: .purple, img: "cross.case.fill")
                    importRow("Allergies",   count: result.allergies.count,   coded: nil, color: .orange, img: "allergens.fill")
                    importRow("Encounters",  count: result.encounters.count,  coded: nil, color: .blue,   img: "stethoscope")
                }

                let totalCoded = result.codedMedicationCount + result.codedConditionCount
                if totalCoded > 0 {
                    Section {
                        Label("\(totalCoded) record\(totalCoded == 1 ? "" : "s") carry RxNorm or ICD codes and will export as fully coded FHIR.",
                              systemImage: "checkmark.seal.fill")
                            .font(.caption).foregroundStyle(.teal)
                    }
                }

                Section {
                    Toggle(isOn: $generateSummary) {
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Generate AI Summary")
                                    .font(.subheadline)
                                Text("Produce a 150-word clinical overview after import")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "sparkles")
                                .foregroundStyle(.purple)
                        }
                    }
                } header: {
                    Text("After import")
                } footer: {
                    Text("The summary reads the full chart and is generated once the patient record is created on the FHIR server.")
                        .font(.caption)
                }

                Section {
                    Label("Records will be posted to the connected SMART FHIR endpoint as new resources under this patient identity.",
                          systemImage: "arrow.up.doc.fill")
                        .font(.caption).foregroundStyle(.secondary)
                } header: { Text("Import destination") }
            }
            .navigationTitle("Import Preview")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if isImporting { ProgressView() }
                    else {
                        Button("Import") {
                            Task {
                                isImporting = true
                                await onImport(result, generateSummary)
                                isImporting = false
                                dismiss()
                            }
                        }
                        .fontWeight(.semibold).tint(.teal)
                    }
                }
            }
        }
    }

    private var initials: String {
        result.patient.name.split(separator: " ").prefix(2)
            .compactMap { $0.first.map { String($0) } }.joined()
    }

    @ViewBuilder
    private func importRow(_ label: String, count: Int, coded: Int?, color: Color, img: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: img).foregroundStyle(color).frame(width: 22)
            Text(label).font(.subheadline)
            Spacer()
            if let coded, coded > 0 {
                Text("\(coded) coded").font(.caption).foregroundStyle(color)
                    .padding(.horizontal, 7).padding(.vertical, 3).background(color.opacity(0.10), in: Capsule())
            }
            Text("\(count)").font(.caption.bold()).foregroundStyle(.secondary)
                .padding(.horizontal, 7).padding(.vertical, 3).background(Color.secondary.opacity(0.10), in: Capsule())
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - Document Picker (import entry point)
// ─────────────────────────────────────────────────────────────────────────────

struct FHIRDocumentPicker: UIViewControllerRepresentable {
    let onPicked: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: [.json],
            asCopy: true
        )
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPicked: (URL) -> Void
        init(onPicked: @escaping (URL) -> Void) { self.onPicked = onPicked }
        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            onPicked(url)
        }
    }
}

// ─────────────────────────────────────────────────────────────────────────────
// MARK: - .fhirImport() view modifier
// ─────────────────────────────────────────────────────────────────────────────

struct FHIRImportModifier: ViewModifier {
    @Binding var isPresented: Bool
    let onImport: (FHIRImportResult, Bool) async -> Void  // updated signature

    @State private var parseError:    String? = nil
    @State private var importResult:  FHIRImportResult? = nil
    @State private var showingPreview = false
    @State private var showingError   = false

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $isPresented, onDismiss: {
                if importResult != nil {
                    showingPreview = true
                }
            }) {
                FHIRDocumentPicker { url in Task { await parseFile(at: url) } }
            }
            .sheet(isPresented: $showingPreview) {
                if let result = importResult {
                    FHIRImportPreviewSheet(result: result, onImport: onImport)
                }
            }
            .alert("Import Failed", isPresented: $showingError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(parseError ?? "The selected file could not be imported.")
            }
    }

    private func parseFile(at url: URL) async {
        do {
            let data   = try Data(contentsOf: url)
            let result = try FHIRBundleImporter.parse(data: data)
            await MainActor.run {
                importResult = result
                isPresented  = false   // triggers onDismiss → showingPreview = true
            }
        } catch {
            await MainActor.run {
                parseError   = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                showingError = true
                isPresented  = false
            }
        }
    }
}

extension View {
    func fhirImport(
        isPresented: Binding<Bool>,
        onImport: @escaping (FHIRImportResult, Bool) async -> Void
    ) -> some View {
        modifier(FHIRImportModifier(isPresented: isPresented, onImport: onImport))
    }
}
