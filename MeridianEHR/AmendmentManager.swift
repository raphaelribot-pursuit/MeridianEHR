//
//  AmendmentStatus.swift
//  MeridianEHR
//
//  Created by Max Phoenix on 5/2/26.
//


import Foundation
import Observation

// MARK: - Core Models
enum AmendmentStatus: String, Codable, CaseIterable {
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

enum AmendmentAction: String, Codable {
    case update
    case delete
}

enum AmendmentSource: String, Codable {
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

enum ClinicalSection: String, Codable {
    case medication, condition, allergy, visit, insurance
}

struct EntrySnapshot: Codable {
    let name: String
    let detail: String // Dose, code, amount, etc.
    let code: String?
    let status: String?
}

struct Amendment: Identifiable, Codable {
    let id: String
    let entryId: String
    let section: ClinicalSection
    let action: AmendmentAction
    var status: AmendmentStatus
    let timestamp: Date
    let author: String
    let source: AmendmentSource
    let reason: String
    let before: EntrySnapshot
    let after: EntrySnapshot
    
    var hasConflictingAmendment: Bool {
        return status == .proposed
    }
}

// MARK: - The Manager Class
@Observable
class AmendmentManager {
    var openAmendments: [Amendment] = []
    
    // Check if an entry is locked
    func isLocked(for entryId: String) -> Bool {
        openAmendments.contains { $0.entryId == entryId && $0.status == .proposed }
    }
    
    // Add a new proposal
    func propose(
        forEntryId entryId: String,
        section: ClinicalSection,
        before: EntrySnapshot,
        after: EntrySnapshot,
        author: String,
        source: AmendmentSource = .clinician,
        reason: String,
        action: AmendmentAction = .update
    ) {
        let newAmendment = Amendment(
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
    }
    
    // Approve or Reject
    func resolve(id: String, mode: LocalAmendmentMode) -> Amendment? {
        guard let idx = openAmendments.firstIndex(where: { $0.id == id }) else { return nil }
        var amendment = openAmendments[idx]
        amendment.status = mode == .approve ? .approved : .rejected
        openAmendments.remove(at: idx)
        return amendment
    }
    
    func cleanResolved() {
        openAmendments.removeAll { $0.status == .approved || $0.status == .rejected }
    }
}

enum LocalAmendmentMode { case approve, reject }
