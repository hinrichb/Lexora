//
//  Law.swift
//  Lexora
//

import Foundation
import SwiftUI

struct Law: Identifiable, Hashable, Codable {

    enum Kind: String, Codable, Hashable {
        case law       // Federal law / regulation
        case decision  // Court decision
    }

    let id: String
    let kind: Kind
    let code: String          // "BGB", "AktG", "BVerfG", …
    let codeFullName: String  // "Bürgerliches Gesetzbuch" / court name
    let paragraph: String     // "§ 433", "Art. 1", case number, or ""
    let title: String         // human-readable title
    let text: String?         // inline full text (seed only)
    let url: URL?             // remote URL (TOC entries)
    let keywords: [String]

    /// Seed convenience init — keeps existing call sites compiling.
    nonisolated init(
        code: String,
        codeFullName: String,
        paragraph: String,
        title: String,
        text: String,
        keywords: [String] = []
    ) {
        self.id = "\(code) \(paragraph)"
        self.kind = .law
        self.code = code
        self.codeFullName = codeFullName
        self.paragraph = paragraph
        self.title = title
        self.text = text
        self.url = nil
        self.keywords = keywords
    }

    /// Generic init used by remote-catalog importers.
    nonisolated init(
        id: String,
        kind: Kind,
        code: String,
        codeFullName: String,
        paragraph: String,
        title: String,
        text: String? = nil,
        url: URL? = nil,
        keywords: [String] = []
    ) {
        self.id = id
        self.kind = kind
        self.code = code
        self.codeFullName = codeFullName
        self.paragraph = paragraph
        self.title = title
        self.text = text
        self.url = url
        self.keywords = keywords
    }
}

// MARK: - Visual accent

extension Law {
    /// Stable accent color per code so rows are visually scannable.
    var accent: Color {
        switch code {
        // Federal laws
        case "GG":     return Color(red: 0.55, green: 0.32, blue: 0.86)
        case "BGB":    return Color(red: 0.20, green: 0.55, blue: 0.95)
        case "StGB":   return Color(red: 0.95, green: 0.36, blue: 0.40)
        case "StVO":   return Color(red: 0.96, green: 0.60, blue: 0.20)
        case "ArbZG":  return Color(red: 0.30, green: 0.78, blue: 0.55)
        case "HGB":    return Color(red: 0.20, green: 0.72, blue: 0.74)
        case "GmbHG":  return Color(red: 0.45, green: 0.45, blue: 0.85)
        // Federal courts
        case "BVerfG": return Color(red: 0.66, green: 0.45, blue: 0.25)
        case "BGH":    return Color(red: 0.45, green: 0.48, blue: 0.55)
        case "BVerwG": return Color(red: 0.22, green: 0.55, blue: 0.62)
        case "BFH":    return Color(red: 0.60, green: 0.58, blue: 0.20)
        case "BAG":    return Color(red: 0.30, green: 0.55, blue: 0.45)
        case "BSG":    return Color(red: 0.55, green: 0.30, blue: 0.52)
        case "BPatG":  return Color(red: 0.35, green: 0.50, blue: 0.65)
        default:       return Self.deterministicAccent(for: code)
        }
    }

    /// Stable hash → hue for codes we don't have a hand-picked color for.
    private static func deterministicAccent(for seed: String) -> Color {
        var hash: UInt64 = 5381
        for byte in seed.utf8 { hash = (hash &* 33) &+ UInt64(byte) }
        let hue = Double(hash % 360) / 360.0
        return Color(hue: hue, saturation: 0.42, brightness: 0.86)
    }
}
