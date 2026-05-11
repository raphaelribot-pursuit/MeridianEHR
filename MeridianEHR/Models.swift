//
//  Models.swift
//  MeridianEHR
//
//  Created by Max Phoenix on 4/27/26.
//
import Foundation

struct Patient: Codable, Identifiable, Hashable {
    let id:                 String
    let mrn:                String
    let first_name:         String
    let last_name:          String
    let date_of_birth:      String?
    let sex:                String?
    let blood_type:         String?
    let preferred_language: String?
    let provider_id:        String?
    let pv_first:           String?
    let pv_last:            String?
}

struct Provider: Codable, Identifiable {
    let id: String
    let first_name: String
    let last_name: String
    let specialty: String?
    let facility: String?
    let npi: String?
}

struct Medication: Codable, Identifiable {
    let id: String
    let patient_id: String
    let name: String
    let rxnorm_code: String?
    let dose: String?
    let status: String
}

struct Condition: Codable, Identifiable {
    let id: String
    let patient_id: String
    let name: String
    let icd10_code: String?
    let clinical_status: String
}
