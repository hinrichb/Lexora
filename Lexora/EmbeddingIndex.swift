//
//  EmbeddingIndex.swift
//  Lexora
//
//  On-device semantic search for the law corpus.
//
//  We build one vector per Law by averaging the German word embeddings of its
//  searchable fields (title, full code name, keywords). At query time we embed
//  the query the same way and rank by cosine similarity.
//
//  Apple's `NaturalLanguage` framework ships the German word embedding with the
//  OS — no network, no model download, no API key. Quality is good enough to
//  surface conceptually related laws when the literal keywords don't match
//  (e.g. "haftung nach autounfall" → § 823 BGB, § 7 StVG, …).
//

import Foundation
import NaturalLanguage
import os

private let lexoraLog = Logger(subsystem: "com.HinrichB.Noxtua", category: "semantic")

@Observable
@MainActor
final class EmbeddingIndex {
    @ObservationIgnored static let shared = EmbeddingIndex()

    /// Flips `true` when `vectors` is populated. Observed by SearchSection so
    /// it can re-run the active query the moment the index is ready.
    private(set) var isReady = false

    /// Diagnostic counters surfaced in the launcher footer.
    private(set) var vectorCount = 0

    /// `lawID → normalized embedding vector`. Cleared while a build is in flight.
    @ObservationIgnored private var vectors: [String: [Double]] = [:]

    enum EmbeddingKind { case sentence, word, none }

    @ObservationIgnored private let embedding: NLEmbedding?
    @ObservationIgnored private let kind: EmbeddingKind
    @ObservationIgnored private var buildTask: Task<Void, Never>?

    init() {
        // Prefer sentence embedding — handles compound legal vocabulary
        // ("Schadensersatzpflicht", "Haftung", …) that the German word
        // embedding's small vocab misses entirely.
        if let s = NLEmbedding.sentenceEmbedding(for: .german) {
            embedding = s
            kind = .sentence
            lexoraLog.info("using sentenceEmbedding(.german) — dim \(s.dimension, privacy: .public)")
        } else if let w = NLEmbedding.wordEmbedding(for: .german) {
            embedding = w
            kind = .word
            lexoraLog.info("falling back to wordEmbedding(.german) — dim \(w.dimension, privacy: .public)")
        } else {
            embedding = nil
            kind = .none
            lexoraLog.error("No NLEmbedding available for German.")
        }
    }

    // MARK: - Build

    /// Rebuild the index for the given corpus. Cancels any in-flight build.
    /// The build runs on the MainActor but yields every 200 laws so the UI
    /// stays responsive while we crunch through ~10–11k entries.
    func build(from laws: [Law]) {
        buildTask?.cancel()
        guard let embedding else { return }
        let kindCapture = kind
        isReady = false

        // `sentenceEmbedding` performs real on-device inference per call —
        // running it over ~11k catalog entries takes minutes. For now we
        // restrict the semantic index to laws that ship inline text (the
        // hand-curated seed paragraphs). The keyword pass still searches the
        // entire catalog, and the seed gives semantic queries like
        // "haftung nach unfall" something meaningful to hit (e.g. § 823 BGB).
        let snapshot = laws.filter { $0.text != nil }

        buildTask = Task { [weak self] in
            let start = Date()
            var result: [String: [Double]] = [:]
            result.reserveCapacity(snapshot.count)
            for (i, law) in snapshot.enumerated() {
                if Task.isCancelled { return }
                let text = Self.embeddingText(for: law)
                if let v = Self.embed(text: text, using: embedding, kind: kindCapture) {
                    result[law.id] = v
                }
                if i % 25 == 24 { await Task.yield() }
            }
            if Task.isCancelled { return }
            guard let self else { return }
            let elapsed = Date().timeIntervalSince(start)
            lexoraLog.info("built embeddings: \(result.count, privacy: .public) / \(snapshot.count, privacy: .public) laws in \(String(format: "%.2f", elapsed), privacy: .public)s")
            self.vectors = result
            self.vectorCount = result.count
            self.isReady = true
        }
    }

    // MARK: - Query

    /// Returns up to `top` law IDs whose embeddings are most similar to the
    /// query, with cosine ≥ `threshold`. Empty result when the index isn't
    /// ready yet or none of the query's words are in the embedding vocabulary.
    func similar(
        to query: String,
        top: Int = 5,
        threshold: Double = 0.20
    ) -> [(id: String, similarity: Double)] {
        guard isReady, let embedding else {
            lexoraLog.debug("similar(\(query, privacy: .public)) skipped — isReady=\(self.isReady, privacy: .public)")
            return []
        }
        guard let q = Self.embed(text: query, using: embedding, kind: kind) else {
            lexoraLog.debug("similar(\(query, privacy: .public)) — no embeddable words")
            return []
        }
        // Compute every similarity first so we can log what's actually there
        // even when the threshold rejects them — invaluable for tuning.
        var all: [(String, Double)] = []
        all.reserveCapacity(vectors.count)
        for (id, v) in vectors {
            all.append((id, Self.cosine(q, v)))
        }
        all.sort { $0.1 > $1.1 }

        let topPreview = all.prefix(3)
            .map { "\($0.0)=\(String(format: "%.2f", $0.1))" }
            .joined(separator: ", ")
        lexoraLog.info("similar(\(query, privacy: .public)) raw top: \(topPreview, privacy: .public)")

        let filtered = all
            .prefix(while: { $0.1 >= threshold })
            .prefix(top)
            .map { (id: $0.0, similarity: $0.1) }
        return Array(filtered)
    }

    // MARK: - Helpers (nonisolated so the build task can call them)

    nonisolated private static func searchableText(for law: Law) -> String {
        var parts: [String] = [law.title]
        if !law.codeFullName.isEmpty { parts.append(law.codeFullName) }
        if !law.keywords.isEmpty { parts.append(law.keywords.joined(separator: " ")) }
        return parts.joined(separator: " ")
    }

    /// Richer text for embedding: includes a snippet of the actual statute body
    /// when available — sentence embeddings give much better signal with
    /// real prose than with sparse title+keyword tokens.
    nonisolated private static func embeddingText(for law: Law) -> String {
        var parts: [String] = [law.title]
        if !law.codeFullName.isEmpty { parts.append(law.codeFullName) }
        if !law.keywords.isEmpty { parts.append(law.keywords.joined(separator: ", ")) }
        if let body = law.text, !body.isEmpty {
            let trimmed = body.replacingOccurrences(of: "\n", with: " ")
            parts.append(String(trimmed.prefix(600)))
        }
        return parts.joined(separator: ". ")
    }

    /// Route to the right embed path based on which NLEmbedding flavour
    /// the OS gave us. Sentence embedding handles the full text in one shot
    /// (and covers compound German words); word embedding gets the legacy
    /// token-average fallback.
    nonisolated private static func embed(text: String, using embedding: NLEmbedding, kind: EmbeddingKind) -> [Double]? {
        switch kind {
        case .sentence:
            let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleaned.isEmpty,
                  let v = embedding.vector(for: cleaned), !v.isEmpty else { return nil }
            return normalize(v)
        case .word:
            return embedWordAverage(text: text, embedding: embedding)
        case .none:
            return nil
        }
    }

    nonisolated private static func embedWordAverage(text: String, embedding: NLEmbedding) -> [Double]? {
        let tokens = text
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count >= 3 && !stopwords.contains($0) }
        guard !tokens.isEmpty else { return nil }

        var sum: [Double] = []
        var count = 0
        for token in tokens {
            guard let v = embedding.vector(for: token), !v.isEmpty else { continue }
            if sum.isEmpty {
                sum = v
            } else {
                for i in 0..<sum.count { sum[i] += v[i] }
            }
            count += 1
        }
        guard count > 0, !sum.isEmpty else { return nil }
        return normalize(sum.map { $0 / Double(count) })
    }

    nonisolated private static func normalize(_ v: [Double]) -> [Double] {
        var mag = 0.0
        for x in v { mag += x * x }
        mag = mag.squareRoot()
        guard mag > 0 else { return v }
        return v.map { $0 / mag }
    }

    /// Both inputs are unit-length, so cosine reduces to dot product.
    nonisolated private static func cosine(_ a: [Double], _ b: [Double]) -> Double {
        var dot = 0.0
        let n = min(a.count, b.count)
        for i in 0..<n { dot += a[i] * b[i] }
        return dot
    }

    /// Very small German stopword list — these dilute the average otherwise.
    nonisolated private static let stopwords: Set<String> = [
        "der", "die", "das", "den", "dem", "des",
        "ein", "eine", "einer", "eines", "einem", "einen",
        "und", "oder", "aber", "doch", "denn", "weil",
        "bei", "auf", "für", "von", "vom", "zum", "zur",
        "nach", "vor", "ohne", "mit", "ist", "war", "sind", "wird", "werden",
        "ich", "du", "er", "sie", "es", "wir", "ihr", "man",
        "nicht", "auch", "nur", "schon", "noch", "sehr"
    ]
}
