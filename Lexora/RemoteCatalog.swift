//
//  RemoteCatalog.swift
//  Lexora
//
//  Fetches and parses the official German federal TOCs:
//    • gesetze-im-internet.de/gii-toc.xml      — all federal laws (~6.5k entries)
//    • rechtsprechung-im-internet.de/rii-toc.xml — federal court decisions
//
//  Output is mapped into `Law` records. Inline full text is not fetched here —
//  that happens on demand (the detail view loads the official page in a WKWebView).
//

import Foundation

enum RemoteCatalog {

    static let gesetzeTOC = URL(string: "https://www.gesetze-im-internet.de/gii-toc.xml")!
    static let rechtsprechungTOC = URL(string: "https://www.rechtsprechung-im-internet.de/rii-toc.xml")!

    /// Fetch federal laws (gesetze-im-internet TOC).
    static func fetchLaws() async throws -> [Law] {
        let (data, _) = try await URLSession.shared.data(from: gesetzeTOC)
        let items = TOCParser.parse(data: data, itemTag: "item")
        return items.compactMap(Self.mapLaw)
    }

    /// Fetch federal court decisions (rechtsprechung-im-internet TOC).
    /// The full feed is ~23 MB / ~250k entries (oldest first). We keep the
    /// most recent `decisionLimit` decisions so the search index stays snappy.
    static let decisionLimit = 5000

    static func fetchDecisions() async throws -> [Law] {
        let (data, _) = try await URLSession.shared.data(from: rechtsprechungTOC)
        let items = TOCParser.parse(data: data, itemTag: "item")
        // Sort by decision date (YYYYMMDD strings sort like dates). Take newest.
        let recent = items
            .sorted { ($0["entsch-datum"] ?? "") > ($1["entsch-datum"] ?? "") }
            .prefix(decisionLimit)
        return recent.compactMap(Self.mapDecision)
    }

    // MARK: - Mapping

    private static func mapLaw(from fields: [String: String]) -> Law? {
        guard let title = fields["title"]?.trimmed, !title.isEmpty,
              let linkString = fields["link"]?.trimmed,
              let url = URL(string: linkString) else { return nil }

        // The link looks like https://www.gesetze-im-internet.de/<slug>/xml.zip.
        // Use the slug as a stable code; if it isn't slug-shaped, fall back to title.
        let slug = url.deletingLastPathComponent().lastPathComponent
        let code = prettifyCode(slug: slug, fallback: title)

        return Law(
            id: "law:\(slug.isEmpty ? title : slug)",
            kind: .law,
            code: code,
            codeFullName: title,
            paragraph: "",
            title: title,
            text: nil,
            url: url,
            keywords: [slug.lowercased(), title.lowercased()]
        )
    }

    private static func mapDecision(from fields: [String: String]) -> Law? {
        // Real rii-toc.xml schema: gericht, entsch-datum, aktenzeichen, link, modified.
        guard let linkString = fields["link"]?.trimmed,
              let url = URL(string: linkString) else { return nil }

        let court  = fields["gericht"]?.trimmed ?? ""
        let date   = fields["entsch-datum"]?.trimmed ?? ""
        let docket = fields["aktenzeichen"]?.trimmed ?? ""

        if court.isEmpty && docket.isEmpty { return nil }

        // Court strings look like "BVerwG 9. Senat" → take the first word
        // ("BVerwG") as the short code shown in the badge.
        let code = court.split(separator: " ").first.map(String.init) ?? defaultCourtCode
        let dateFormatted = formatGermanDate(date)

        // Title is the docket; the row's subtitle gets the date + senate.
        let title = docket.isEmpty
            ? (dateFormatted.isEmpty ? "Entscheidung" : "Entscheidung vom \(dateFormatted)")
            : docket
        let subtitle: String = {
            switch (court.isEmpty, dateFormatted.isEmpty) {
            case (true, true):   return "Gericht"
            case (false, true):  return court
            case (true, false):  return dateFormatted
            case (false, false): return "\(court) · \(dateFormatted)"
            }
        }()

        return Law(
            id: "decision:\(url.absoluteString)",
            kind: .decision,
            code: code,
            codeFullName: subtitle,
            paragraph: "",
            title: title,
            text: nil,
            url: url,
            keywords: [
                court.lowercased(),
                docket.lowercased(),
                code.lowercased(),
                date
            ].filter { !$0.isEmpty }
        )
    }

    // MARK: - Helpers

    /// Map common court names → short codes used as the badge label.
    static let courtCodes: [(needle: String, code: String)] = [
        ("Bundesverfassungsgericht", "BVerfG"),
        ("Bundesgerichtshof",        "BGH"),
        ("Bundesverwaltungsgericht", "BVerwG"),
        ("Bundesfinanzhof",          "BFH"),
        ("Bundesarbeitsgericht",     "BAG"),
        ("Bundessozialgericht",      "BSG"),
        ("Bundespatentgericht",      "BPatG")
    ]

    static let defaultCourtCode = "Gericht"

    private static func courtAbbreviation(for court: String) -> String? {
        let lower = court.lowercased()
        return courtCodes.first(where: { lower.contains($0.needle.lowercased()) })?.code
    }

    /// Slug → display code. Most slugs are already meaningful (`bgb`, `aktg`).
    /// We uppercase short slugs and otherwise keep the casing the BMJ uses.
    private static func prettifyCode(slug: String, fallback: String) -> String {
        let s = slug.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return abbreviation(from: fallback) }
        if s.count <= 8 { return s.uppercased() }
        return abbreviation(from: fallback)
    }

    /// Last-resort abbreviation: take the uppercase letters from the title.
    private static func abbreviation(from title: String) -> String {
        let caps = title.unicodeScalars.filter { CharacterSet.uppercaseLetters.contains($0) }
        if !caps.isEmpty { return String(String.UnicodeScalarView(caps.prefix(6))) }
        return String(title.prefix(4))
    }

    private static func formatGermanDate(_ raw: String) -> String {
        let r = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // rii-toc.xml uses YYYYMMDD.
        if r.count == 8, r.allSatisfy(\.isNumber) {
            let y = r.prefix(4)
            let m = r.dropFirst(4).prefix(2)
            let d = r.suffix(2)
            return "\(d).\(m).\(y)"
        }
        // ISO 8601 fallback.
        let parts = r.split(separator: "-")
        if parts.count == 3 { return "\(parts[2]).\(parts[1]).\(parts[0])" }
        return r
    }
}

// MARK: - XML parsing

private final class TOCParser: NSObject, XMLParserDelegate {

    static func parse(data: Data, itemTag: String) -> [[String: String]] {
        let parser = XMLParser(data: data)
        let delegate = TOCParser(itemTag: itemTag)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = false
        parser.shouldResolveExternalEntities = false
        parser.parse()
        return delegate.items
    }

    private let itemTag: String
    private var items: [[String: String]] = []
    private var current: [String: String] = [:]
    private var currentField: String?
    private var buffer = ""
    private var insideItem = false

    private init(itemTag: String) { self.itemTag = itemTag }

    func parser(_ parser: XMLParser,
                didStartElement name: String,
                namespaceURI: String?,
                qualifiedName qName: String?,
                attributes attrs: [String: String]) {
        if name == itemTag {
            insideItem = true
            current = [:]
        } else if insideItem {
            currentField = name
            buffer = ""
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard insideItem, currentField != nil else { return }
        buffer += string
    }

    func parser(_ parser: XMLParser,
                didEndElement name: String,
                namespaceURI: String?,
                qualifiedName qName: String?) {
        if name == itemTag {
            items.append(current)
            current = [:]
            insideItem = false
        } else if let field = currentField, field == name {
            let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty { current[field] = value }
            currentField = nil
            buffer = ""
        }
    }
}

// MARK: - String helper

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
