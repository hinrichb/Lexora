//
//  LawStore.swift
//  Lexora
//
//  Search store backed by the hand-curated seed corpus PLUS the official
//  federal TOCs:
//    • gesetze-im-internet.de — every federal law / regulation
//    • rechtsprechung-im-internet.de — federal court decisions
//
//  The remote catalog is fetched in the background, parsed, and cached to JSON
//  in the app's Application Support directory. Subsequent launches start
//  instantly from the cache and refresh in the background.
//

import Combine
import Foundation

@MainActor
final class LawStore: ObservableObject {
    static let shared = LawStore()

    enum Status: Equatable {
        case idle
        case loading(message: String)
        case ready
        case failed(String)
    }

    @Published private(set) var allLaws: [Law]
    @Published private(set) var status: Status = .idle

    /// Precomputed lowercased fields per law. All search work reads from this,
    /// so no per-keystroke `lowercased()` or `joined()` happens.
    private struct Indexed {
        let law: Law
        let codeL: String
        let paragraphL: String
        let titleL: String
        let fullL: String
        let keywordsL: [String]
        let haystack: String
        let isSeed: Bool
    }
    private var index: [Indexed] = []
    private var lookupByID: [Law.ID: Law] = [:]
    private static let seedIDs: Set<String> = Set(LawStore.seed.map(\.id))

    /// Empty-query result, computed once whenever the corpus changes.
    private var emptyQueryResult: [Law] = []

    private let cacheFileName = "catalog.json"
    private var refreshTask: Task<Void, Never>?

    init(laws: [Law] = LawStore.seed) {
        self.allLaws = laws
        rebuildIndex()
        // Load disk cache synchronously so the launcher has data immediately
        // (the cache file is small — the catalog is just titles + URLs).
        if let cached = Self.readCache(named: cacheFileName) {
            merge(cached)
            status = .ready
        }
        // Then refresh from the network in the background.
        refreshTask = Task { [weak self] in
            await self?.refreshFromNetwork()
        }
    }

    // MARK: - Network refresh

    func refreshFromNetwork() async {
        if case .loading = status { return }
        status = .loading(message: "Lade Gesetze und Entscheidungen…")

        async let lawsTask: [Law] = {
            do { return try await RemoteCatalog.fetchLaws() }
            catch { return [] }
        }()
        async let decisionsTask: [Law] = {
            do { return try await RemoteCatalog.fetchDecisions() }
            catch { return [] }
        }()

        let (laws, decisions) = await (lawsTask, decisionsTask)
        let remote = laws + decisions

        guard !remote.isEmpty else {
            status = .failed("Quellen nicht erreichbar.")
            return
        }

        merge(remote)
        Self.writeCache(remote, named: cacheFileName)
        status = .ready
    }

    // MARK: - Merge

    private func merge(_ incoming: [Law]) {
        // Seed entries win on duplicate IDs (they carry inline text).
        var byID: [String: Law] = [:]
        for law in incoming { byID[law.id] = law }
        for law in allLaws  { byID[law.id] = law }  // overwrite with seed
        allLaws = Array(byID.values)
        rebuildIndex()
        EmbeddingIndex.shared.build(from: allLaws)
    }

    /// Returns the laws for the given IDs in the order they were requested,
    /// dropping IDs we don't know about anymore.
    func resolve(ids: [String]) -> [Law] {
        ids.compactMap { lookupByID[$0] }
    }

    private func rebuildIndex() {
        var lookup: [Law.ID: Law] = [:]
        lookup.reserveCapacity(allLaws.count)
        for law in allLaws { lookup[law.id] = law }
        lookupByID = lookup

        index = allLaws.map { law in
            let codeL = law.code.lowercased()
            let paraL = law.paragraph.lowercased()
            let titleL = law.title.lowercased()
            let fullL = law.codeFullName.lowercased()
            let kwsL = law.keywords.map { $0.lowercased() }
            // Single concatenation, used by the all-tokens-match filter.
            let haystack = codeL + " " + paraL + " " + titleL + " " + fullL + " " + kwsL.joined(separator: " ")
            return Indexed(
                law: law,
                codeL: codeL,
                paragraphL: paraL,
                titleL: titleL,
                fullL: fullL,
                keywordsL: kwsL,
                haystack: haystack,
                isSeed: Self.seedIDs.contains(law.id)
            )
        }

        // Precompute the empty-query view too.
        let seed = index.filter { $0.isSeed }.map(\.law)
        let others = index.filter { !$0.isSeed }
            .sorted { $0.titleL < $1.titleL }
            .prefix(60)
            .map(\.law)
        emptyQueryResult = seed + others
    }

    // MARK: - Search

    /// Returns up to `limit` results. The keyword pass is the same fast
    /// `contains` filter as before; on top, we ask `EmbeddingIndex` for laws
    /// that are conceptually related to the query and either boost matching
    /// keyword hits or append semantic-only hits below.
    func search(_ rawQuery: String, limit: Int = 80) -> [Law] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return emptyQueryResult }

        let tokens = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let primary = tokens.first ?? query

        // Semantic results (empty array if embeddings aren't ready yet).
        let semanticHits = EmbeddingIndex.shared.similar(to: query, top: 40)
        var semanticByID: [String: Double] = [:]
        semanticByID.reserveCapacity(semanticHits.count)
        for hit in semanticHits { semanticByID[hit.id] = hit.similarity }

        var scored: [(law: Law, score: Double, titleL: String)] = []
        scored.reserveCapacity(min(index.count, 1024))
        var keywordHitIDs: Set<String> = []

        // Keyword pass
        for item in index {
            var ok = true
            for token in tokens where !item.haystack.contains(token) {
                ok = false; break
            }
            guard ok else { continue }

            var score = 0
            if item.codeL == query             { score += 100 }
            if item.codeL == primary           { score += 30  }
            if item.paragraphL.contains(query) { score += 60  }
            if item.titleL.contains(query)     { score += 25  }
            if item.titleL.hasPrefix(query)    { score += 20  }
            if item.fullL.contains(query)      { score += 10  }
            if item.isSeed                     { score += 15  }
            let semBoost = (semanticByID[item.law.id] ?? 0) * 50
            scored.append((item.law, Double(score) + semBoost, item.titleL))
            keywordHitIDs.insert(item.law.id)
        }

        // Semantic-only hits — these never satisfied the keyword AND filter,
        // but their embedding is close enough to surface them anyway.
        // Multiplier is small on purpose: a confident keyword match should
        // always outrank a semantic-only hit.
        for hit in semanticHits where !keywordHitIDs.contains(hit.id) {
            guard let law = lookupByID[hit.id] else { continue }
            scored.append((law, hit.similarity * 30, law.title.lowercased()))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.titleL < rhs.titleL
        }
        if scored.count > limit { scored.removeLast(scored.count - limit) }
        return scored.map { $0.law }
    }

    // MARK: - Cache (Application Support / Noxtua / catalog.json)

    private static func cacheURL(named name: String) -> URL? {
        let fm = FileManager.default
        guard let base = try? fm.url(for: .applicationSupportDirectory,
                                     in: .userDomainMask,
                                     appropriateFor: nil,
                                     create: true) else { return nil }
        let dir = base.appendingPathComponent("Noxtua", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }

    private static func readCache(named name: String) -> [Law]? {
        guard let url = cacheURL(named: name),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode([Law].self, from: data)
    }

    private static func writeCache(_ laws: [Law], named name: String) {
        guard let url = cacheURL(named: name) else { return }
        if let data = try? JSONEncoder().encode(laws) {
            try? data.write(to: url, options: .atomic)
        }
    }
}

// MARK: - Seed dataset

extension LawStore {
    nonisolated static let seed: [Law] = [
        // MARK: Grundgesetz
        Law(
            code: "GG",
            codeFullName: "Grundgesetz für die Bundesrepublik Deutschland",
            paragraph: "Art. 1",
            title: "Menschenwürde, Menschenrechte, Rechtsverbindlichkeit der Grundrechte",
            text: """
            (1) Die Würde des Menschen ist unantastbar. Sie zu achten und zu schützen ist Verpflichtung aller staatlichen Gewalt.

            (2) Das Deutsche Volk bekennt sich darum zu unverletzlichen und unveräußerlichen Menschenrechten als Grundlage jeder menschlichen Gemeinschaft, des Friedens und der Gerechtigkeit in der Welt.

            (3) Die nachfolgenden Grundrechte binden Gesetzgebung, vollziehende Gewalt und Rechtsprechung als unmittelbar geltendes Recht.
            """,
            keywords: ["würde", "menschenwürde", "menschenrechte", "grundrechte"]
        ),
        Law(
            code: "GG",
            codeFullName: "Grundgesetz für die Bundesrepublik Deutschland",
            paragraph: "Art. 2",
            title: "Persönliche Freiheitsrechte",
            text: """
            (1) Jeder hat das Recht auf die freie Entfaltung seiner Persönlichkeit, soweit er nicht die Rechte anderer verletzt und nicht gegen die verfassungsmäßige Ordnung oder das Sittengesetz verstößt.

            (2) Jeder hat das Recht auf Leben und körperliche Unversehrtheit. Die Freiheit der Person ist unverletzlich. In diese Rechte darf nur auf Grund eines Gesetzes eingegriffen werden.
            """,
            keywords: ["freiheit", "persönlichkeit", "leben", "körperliche unversehrtheit"]
        ),
        Law(
            code: "GG",
            codeFullName: "Grundgesetz für die Bundesrepublik Deutschland",
            paragraph: "Art. 3",
            title: "Gleichheit vor dem Gesetz",
            text: """
            (1) Alle Menschen sind vor dem Gesetz gleich.

            (2) Männer und Frauen sind gleichberechtigt. Der Staat fördert die tatsächliche Durchsetzung der Gleichberechtigung von Frauen und Männern und wirkt auf die Beseitigung bestehender Nachteile hin.

            (3) Niemand darf wegen seines Geschlechtes, seiner Abstammung, seiner Rasse, seiner Sprache, seiner Heimat und Herkunft, seines Glaubens, seiner religiösen oder politischen Anschauungen benachteiligt oder bevorzugt werden. Niemand darf wegen seiner Behinderung benachteiligt werden.
            """,
            keywords: ["gleichheit", "gleichberechtigung", "diskriminierung"]
        ),
        Law(
            code: "GG",
            codeFullName: "Grundgesetz für die Bundesrepublik Deutschland",
            paragraph: "Art. 5",
            title: "Meinungs-, Informations-, Pressefreiheit; Kunst und Wissenschaft",
            text: """
            (1) Jeder hat das Recht, seine Meinung in Wort, Schrift und Bild frei zu äußern und zu verbreiten und sich aus allgemein zugänglichen Quellen ungehindert zu unterrichten. Die Pressefreiheit und die Freiheit der Berichterstattung durch Rundfunk und Film werden gewährleistet. Eine Zensur findet nicht statt.

            (2) Diese Rechte finden ihre Schranken in den Vorschriften der allgemeinen Gesetze, den gesetzlichen Bestimmungen zum Schutze der Jugend und in dem Recht der persönlichen Ehre.

            (3) Kunst und Wissenschaft, Forschung und Lehre sind frei. Die Freiheit der Lehre entbindet nicht von der Treue zur Verfassung.
            """,
            keywords: ["meinungsfreiheit", "pressefreiheit", "zensur", "kunstfreiheit"]
        ),
        Law(
            code: "GG",
            codeFullName: "Grundgesetz für die Bundesrepublik Deutschland",
            paragraph: "Art. 14",
            title: "Eigentum, Erbrecht und Enteignung",
            text: """
            (1) Das Eigentum und das Erbrecht werden gewährleistet. Inhalt und Schranken werden durch die Gesetze bestimmt.

            (2) Eigentum verpflichtet. Sein Gebrauch soll zugleich dem Wohle der Allgemeinheit dienen.

            (3) Eine Enteignung ist nur zum Wohle der Allgemeinheit zulässig. Sie darf nur durch Gesetz oder auf Grund eines Gesetzes erfolgen, das Art und Ausmaß der Entschädigung regelt. Die Entschädigung ist unter gerechter Abwägung der Interessen der Allgemeinheit und der Beteiligten zu bestimmen. Wegen der Höhe der Entschädigung steht im Streitfalle der Rechtsweg vor den ordentlichen Gerichten offen.
            """,
            keywords: ["eigentum", "erbrecht", "enteignung"]
        ),
        Law(
            code: "GG",
            codeFullName: "Grundgesetz für die Bundesrepublik Deutschland",
            paragraph: "Art. 20",
            title: "Verfassungsgrundsätze; Widerstandsrecht",
            text: """
            (1) Die Bundesrepublik Deutschland ist ein demokratischer und sozialer Bundesstaat.

            (2) Alle Staatsgewalt geht vom Volke aus. Sie wird vom Volke in Wahlen und Abstimmungen und durch besondere Organe der Gesetzgebung, der vollziehenden Gewalt und der Rechtsprechung ausgeübt.

            (3) Die Gesetzgebung ist an die verfassungsmäßige Ordnung, die vollziehende Gewalt und die Rechtsprechung sind an Gesetz und Recht gebunden.

            (4) Gegen jeden, der es unternimmt, diese Ordnung zu beseitigen, haben alle Deutschen das Recht zum Widerstand, wenn andere Abhilfe nicht möglich ist.
            """,
            keywords: ["demokratie", "rechtsstaat", "gewaltenteilung", "widerstand"]
        ),

        // MARK: BGB
        Law(
            code: "BGB",
            codeFullName: "Bürgerliches Gesetzbuch",
            paragraph: "§ 1",
            title: "Beginn der Rechtsfähigkeit",
            text: "Die Rechtsfähigkeit des Menschen beginnt mit der Vollendung der Geburt.",
            keywords: ["rechtsfähigkeit", "geburt", "person"]
        ),
        Law(
            code: "BGB",
            codeFullName: "Bürgerliches Gesetzbuch",
            paragraph: "§ 104",
            title: "Geschäftsunfähigkeit",
            text: """
            Geschäftsunfähig ist:
            1. wer nicht das siebente Lebensjahr vollendet hat,
            2. wer sich in einem die freie Willensbestimmung ausschließenden Zustand krankhafter Störung der Geistestätigkeit befindet, sofern nicht der Zustand seiner Natur nach ein vorübergehender ist.
            """,
            keywords: ["geschäftsunfähig", "minderjährig", "willensbestimmung"]
        ),
        Law(
            code: "BGB",
            codeFullName: "Bürgerliches Gesetzbuch",
            paragraph: "§ 433",
            title: "Vertragstypische Pflichten beim Kaufvertrag",
            text: """
            (1) Durch den Kaufvertrag wird der Verkäufer einer Sache verpflichtet, dem Käufer die Sache zu übergeben und das Eigentum an der Sache zu verschaffen. Der Verkäufer hat dem Käufer die Sache frei von Sach- und Rechtsmängeln zu verschaffen.

            (2) Der Käufer ist verpflichtet, dem Verkäufer den vereinbarten Kaufpreis zu zahlen und die gekaufte Sache abzunehmen.
            """,
            keywords: ["kauf", "kaufvertrag", "kaufpreis", "verkäufer", "käufer"]
        ),
        Law(
            code: "BGB",
            codeFullName: "Bürgerliches Gesetzbuch",
            paragraph: "§ 535",
            title: "Inhalt und Hauptpflichten des Mietvertrags",
            text: """
            (1) Durch den Mietvertrag wird der Vermieter verpflichtet, dem Mieter den Gebrauch der Mietsache während der Mietzeit zu gewähren. Der Vermieter hat die Mietsache dem Mieter in einem zum vertragsgemäßen Gebrauch geeigneten Zustand zu überlassen und sie während der Mietzeit in diesem Zustand zu erhalten. Er hat die auf der Mietsache ruhenden Lasten zu tragen.

            (2) Der Mieter ist verpflichtet, dem Vermieter die vereinbarte Miete zu entrichten.
            """,
            keywords: ["miete", "mietvertrag", "vermieter", "mieter", "wohnung"]
        ),
        Law(
            code: "BGB",
            codeFullName: "Bürgerliches Gesetzbuch",
            paragraph: "§ 823",
            title: "Schadensersatzpflicht",
            text: """
            (1) Wer vorsätzlich oder fahrlässig das Leben, den Körper, die Gesundheit, die Freiheit, das Eigentum oder ein sonstiges Recht eines anderen widerrechtlich verletzt, ist dem anderen zum Ersatz des daraus entstehenden Schadens verpflichtet.

            (2) Die gleiche Verpflichtung trifft denjenigen, welcher gegen ein den Schutz eines anderen bezweckendes Gesetz verstößt. Ist nach dem Inhalt des Gesetzes ein Verstoß gegen dieses auch ohne Verschulden möglich, so tritt die Ersatzpflicht nur im Falle des Verschuldens ein.
            """,
            keywords: ["schadensersatz", "deliktsrecht", "haftung", "verletzung"]
        ),

        // MARK: StGB
        Law(
            code: "StGB",
            codeFullName: "Strafgesetzbuch",
            paragraph: "§ 1",
            title: "Keine Strafe ohne Gesetz",
            text: "Eine Tat kann nur bestraft werden, wenn die Strafbarkeit gesetzlich bestimmt war, bevor die Tat begangen wurde.",
            keywords: ["nulla poena", "rückwirkungsverbot", "gesetzlichkeit"]
        ),
        Law(
            code: "StGB",
            codeFullName: "Strafgesetzbuch",
            paragraph: "§ 211",
            title: "Mord",
            text: """
            (1) Der Mörder wird mit lebenslanger Freiheitsstrafe bestraft.

            (2) Mörder ist, wer aus Mordlust, zur Befriedigung des Geschlechtstriebs, aus Habgier oder sonst aus niedrigen Beweggründen, heimtückisch oder grausam oder mit gemeingefährlichen Mitteln oder um eine andere Straftat zu ermöglichen oder zu verdecken, einen Menschen tötet.
            """,
            keywords: ["mord", "tötung", "heimtücke", "mordmerkmal"]
        ),
        Law(
            code: "StGB",
            codeFullName: "Strafgesetzbuch",
            paragraph: "§ 212",
            title: "Totschlag",
            text: """
            (1) Wer einen Menschen tötet, ohne Mörder zu sein, wird als Totschläger mit Freiheitsstrafe nicht unter fünf Jahren bestraft.

            (2) In besonders schweren Fällen ist auf lebenslange Freiheitsstrafe zu erkennen.
            """,
            keywords: ["totschlag", "tötung"]
        ),
        Law(
            code: "StGB",
            codeFullName: "Strafgesetzbuch",
            paragraph: "§ 223",
            title: "Körperverletzung",
            text: """
            (1) Wer eine andere Person körperlich misshandelt oder an der Gesundheit schädigt, wird mit Freiheitsstrafe bis zu fünf Jahren oder mit Geldstrafe bestraft.

            (2) Der Versuch ist strafbar.
            """,
            keywords: ["körperverletzung", "misshandlung", "gesundheit"]
        ),
        Law(
            code: "StGB",
            codeFullName: "Strafgesetzbuch",
            paragraph: "§ 242",
            title: "Diebstahl",
            text: """
            (1) Wer eine fremde bewegliche Sache einem anderen in der Absicht wegnimmt, die Sache sich oder einem Dritten rechtswidrig zuzueignen, wird mit Freiheitsstrafe bis zu fünf Jahren oder mit Geldstrafe bestraft.

            (2) Der Versuch ist strafbar.
            """,
            keywords: ["diebstahl", "wegnahme", "eigentum"]
        ),
        Law(
            code: "StGB",
            codeFullName: "Strafgesetzbuch",
            paragraph: "§ 263",
            title: "Betrug",
            text: """
            (1) Wer in der Absicht, sich oder einem Dritten einen rechtswidrigen Vermögensvorteil zu verschaffen, das Vermögen eines anderen dadurch beschädigt, dass er durch Vorspiegelung falscher oder durch Entstellung oder Unterdrückung wahrer Tatsachen einen Irrtum erregt oder unterhält, wird mit Freiheitsstrafe bis zu fünf Jahren oder mit Geldstrafe bestraft.

            (2) Der Versuch ist strafbar.
            """,
            keywords: ["betrug", "täuschung", "irrtum", "vermögen"]
        ),

        // MARK: StVO
        Law(
            code: "StVO",
            codeFullName: "Straßenverkehrs-Ordnung",
            paragraph: "§ 1",
            title: "Grundregeln",
            text: """
            (1) Die Teilnahme am Straßenverkehr erfordert ständige Vorsicht und gegenseitige Rücksicht.

            (2) Wer am Verkehr teilnimmt, hat sich so zu verhalten, dass kein Anderer geschädigt, gefährdet oder mehr, als nach den Umständen unvermeidbar, behindert oder belästigt wird.
            """,
            keywords: ["straßenverkehr", "vorsicht", "rücksichtnahme"]
        ),
        Law(
            code: "StVO",
            codeFullName: "Straßenverkehrs-Ordnung",
            paragraph: "§ 3",
            title: "Geschwindigkeit",
            text: """
            (1) Wer ein Fahrzeug führt, darf nur so schnell fahren, dass das Fahrzeug ständig beherrscht wird. Die Geschwindigkeit ist insbesondere den Straßen-, Verkehrs-, Sicht- und Wetterverhältnissen sowie den persönlichen Fähigkeiten und den Eigenschaften von Fahrzeug und Ladung anzupassen.

            (3) Die zulässige Höchstgeschwindigkeit beträgt auch unter günstigsten Umständen
            1. innerhalb geschlossener Ortschaften für alle Kraftfahrzeuge 50 km/h,
            2. außerhalb geschlossener Ortschaften für Personenkraftwagen 100 km/h.
            """,
            keywords: ["geschwindigkeit", "tempo", "höchstgeschwindigkeit", "blitzer"]
        ),

        // MARK: ArbZG
        Law(
            code: "ArbZG",
            codeFullName: "Arbeitszeitgesetz",
            paragraph: "§ 3",
            title: "Arbeitszeit der Arbeitnehmer",
            text: """
            Die werktägliche Arbeitszeit der Arbeitnehmer darf acht Stunden nicht überschreiten. Sie kann auf bis zu zehn Stunden nur verlängert werden, wenn innerhalb von sechs Kalendermonaten oder innerhalb von 24 Wochen im Durchschnitt acht Stunden werktäglich nicht überschritten werden.
            """,
            keywords: ["arbeitszeit", "überstunden", "arbeit", "arbeitnehmer"]
        ),
        Law(
            code: "ArbZG",
            codeFullName: "Arbeitszeitgesetz",
            paragraph: "§ 4",
            title: "Ruhepausen",
            text: """
            Die Arbeit ist durch im voraus feststehende Ruhepausen von mindestens 30 Minuten bei einer Arbeitszeit von mehr als sechs bis zu neun Stunden und 45 Minuten bei einer Arbeitszeit von mehr als neun Stunden insgesamt zu unterbrechen.
            """,
            keywords: ["pause", "ruhepause", "arbeitszeit"]
        ),

        // MARK: HGB
        Law(
            code: "HGB",
            codeFullName: "Handelsgesetzbuch",
            paragraph: "§ 1",
            title: "Istkaufmann",
            text: """
            (1) Kaufmann im Sinne dieses Gesetzbuchs ist, wer ein Handelsgewerbe betreibt.

            (2) Handelsgewerbe ist jeder Gewerbebetrieb, es sei denn, dass das Unternehmen nach Art oder Umfang einen in kaufmännischer Weise eingerichteten Geschäftsbetrieb nicht erfordert.
            """,
            keywords: ["kaufmann", "handelsgewerbe", "gewerbe"]
        ),

        // MARK: GmbHG
        Law(
            code: "GmbHG",
            codeFullName: "Gesetz betreffend die Gesellschaften mit beschränkter Haftung",
            paragraph: "§ 5",
            title: "Stammkapital; Stammeinlage",
            text: """
            (1) Das Stammkapital der Gesellschaft muss mindestens fünfundzwanzigtausend Euro betragen.

            (2) Der Nennbetrag jedes Geschäftsanteils muss auf volle Euro lauten. Ein Gesellschafter kann bei Errichtung der Gesellschaft mehrere Geschäftsanteile übernehmen.
            """,
            keywords: ["gmbh", "stammkapital", "gesellschaft"]
        )
    ]
}
