//
//  ChatView.swift
//  Lexora
//
//  Tab-activated chat with Apple's on-device Foundation Model. If opened from
//  a law's detail view, that law is preloaded into the system prompt so the
//  user can immediately ask questions about it. While composing, typing `@`
//  pops a small Liquid Glass picker for adding additional laws as context.
//

import FoundationModels
import SwiftUI

// MARK: - Models

struct ChatMessage: Identifiable, Equatable {
    enum Role: String { case user, assistant }
    let id = UUID()
    let role: Role
    var text: String
    var mentions: [Law] = []
}

private struct MentionState: Equatable {
    /// Byte offset of the triggering "@" in `input` (we use UTF-16 offsets
    /// because `String.Index` doesn't survive when `input` is reassigned).
    var atOffset: Int
    var query: String
    var candidates: [Law]
    var selectedID: Law.ID?
}

// MARK: - ChatView

struct ChatView: View {
    @Bindable var state: LauncherState
    @ObservedObject var store: LawStore
    let contextLaw: Law?

    @State private var messages: [ChatMessage] = []
    @State private var input: String = ""
    @State private var streamingText: String = ""
    @State private var isStreaming: Bool = false
    @State private var session: LanguageModelSession?
    @State private var unavailable: String?
    @State private var mentionedLaws: [Law] = []
    @State private var mention: MentionState?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            header
            transcript
            inputBar
        }
        .overlay(alignment: .bottomLeading) {
            if let mention {
                MentionPicker(state: mention, onSelect: insertMention(_:))
                    .padding(.horizontal, 18)
                    .padding(.bottom, mentionPickerOffset)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
                    .allowsHitTesting(true)
            }
        }
        .animation(.easeOut(duration: 0.12), value: mention != nil)
        .onAppear {
            initializeSession()
            requestFocus()
        }
        .onChange(of: state.presentationToken) { _, _ in requestFocus() }
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                state.chatActive = false
                state.chatLaw = nil
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 1) {
                Text(contextLaw == nil ? "Frage an Noxtua" : "Frage zum Gesetz")
                    .font(.system(size: 13, weight: .semibold))
                Text(headerSubtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var headerSubtitle: String {
        if let law = contextLaw {
            let head = [law.code, law.paragraph].filter { !$0.isEmpty }.joined(separator: " ")
            return "\(head) — \(law.title)"
        }
        return "Apple Foundation Model · auf diesem Mac"
    }

    // MARK: - Transcript

    private var transcript: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if let unavailable {
                        unavailableNotice(unavailable)
                    }
                    if messages.isEmpty && !isStreaming && unavailable == nil {
                        emptyHint
                    }
                    ForEach(messages) { msg in
                        MessageBubble(role: msg.role, text: msg.text, mentions: msg.mentions)
                            .id(msg.id)
                    }
                    if isStreaming {
                        if streamingText.isEmpty {
                            HStack {
                                TypingIndicator()
                                Spacer()
                            }
                            .id("streaming")
                        } else {
                            MessageBubble(
                                role: .assistant,
                                text: streamingText,
                                mentions: []
                            )
                            .id("streaming")
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
            }
            .onChange(of: messages.count) { _, _ in
                guard let last = messages.last else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo(last.id, anchor: .bottom)
                }
            }
            .onChange(of: streamingText) { _, _ in
                proxy.scrollTo("streaming", anchor: .bottom)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var emptyHint: some View {
        VStack(spacing: 10) {
            Text(contextLaw == nil ? "Frage stellen" : "Frage zum Gesetz")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.primary)
            Text(contextLaw == nil
                 ? "Stelle eine Frage zum deutschen Recht — oder tippe @ für einen Bezug."
                 : "Noxtua hat dieses Gesetz bereits geladen. Frag, was du wissen möchtest.")
                .font(.system(size: 13))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 24)
        .padding(.vertical, 60)
    }

    private func unavailableNotice(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("Apple Intelligence ist nicht verfügbar")
                    .font(.system(size: 12, weight: .semibold))
                Text(message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
    }

    // MARK: - Input bar

    private var inputBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !mentionedLaws.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(mentionedLaws) { law in
                            MentionChip(law: law) {
                                mentionedLaws.removeAll { $0.id == law.id }
                            }
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .frame(height: 24)
            }

            HStack(alignment: .center, spacing: 10) {
                addButton
                composerField
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 14)
            .padding(.top, mentionedLaws.isEmpty ? 10 : 0)
        }
    }

    private var addButton: some View {
        Button {
            if !input.hasSuffix("@") { input += "@" }
            updateMentionState(for: input)
            focused = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 34, height: 34)
                .glassEffect(.regular, in: .circle)
                .overlay(
                    Circle().strokeBorder(.white.opacity(0.10), lineWidth: 0.5)
                )
        }
        .buttonStyle(.plain)
    }

    private var composerField: some View {
        TextField(inputPlaceholder, text: $input, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.system(size: 14))
            .lineLimit(1...4)
            .focused($focused)
            .tint(Color.accentColor)
            .padding(.horizontal, 18)
            .padding(.vertical, 9)
            .glassEffect(.regular, in: .capsule)
            .overlay(
                Capsule(style: .continuous)
                    .strokeBorder(.white.opacity(0.10), lineWidth: 0.5)
            )
            .onChange(of: input) { _, new in updateMentionState(for: new) }
            .onKeyPress(.return) {
                if mention != nil { confirmMention(); return .handled }
                send()
                return .handled
            }
            .onKeyPress(.downArrow) {
                if mention != nil { moveMention(by: 1); return .handled }
                return .ignored
            }
            .onKeyPress(.upArrow) {
                if mention != nil { moveMention(by: -1); return .handled }
                return .ignored
            }
            .onKeyPress(.escape) {
                if mention != nil { mention = nil; return .handled }
                return .ignored
            }
    }

    private var inputPlaceholder: String {
        if contextLaw != nil { return "Frage zu diesem Gesetz…" }
        if !mentionedLaws.isEmpty { return "Frage stellen…" }
        return "Frage stellen, @ für ein Gesetz…"
    }

    private var canSend: Bool {
        !isStreaming && unavailable == nil && !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var mentionPickerOffset: CGFloat {
        mentionedLaws.isEmpty ? 70 : 96
    }

    // MARK: - Session / streaming

    private func initializeSession() {
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            break
        case .unavailable(let reason):
            unavailable = describe(reason)
            return
        @unknown default:
            unavailable = "Unbekannter Modellstatus."
            return
        }

        let baseInstructions = """
        Du bist Noxtua, ein freundlicher Assistent für deutsches Recht.
        Antworte präzise, juristisch sorgfältig und auf Deutsch.
        Erkläre Begriffe verständlich, nenne einschlägige Paragraphen, und
        kennzeichne klar, wenn etwas eine Einschätzung ohne Gewähr ist
        (keine Rechtsberatung).
        """
        let lawContext = contextLaw.map { "\n\nAktueller Bezug:\n\(formatLawForPrompt($0))" } ?? ""
        let instructions = baseInstructions + lawContext

        do {
            session = try LanguageModelSession(instructions: instructions)
        } catch {
            unavailable = error.localizedDescription
        }
    }

    private func describe(_ reason: SystemLanguageModel.Availability.UnavailableReason) -> String {
        switch reason {
        case .deviceNotEligible:
            return "Dieses Gerät unterstützt Apple Intelligence nicht."
        case .appleIntelligenceNotEnabled:
            return "Aktiviere Apple Intelligence in den Systemeinstellungen."
        case .modelNotReady:
            return "Das Modell wird noch geladen. Versuche es gleich erneut."
        @unknown default:
            return "Apple Intelligence ist derzeit nicht erreichbar."
        }
    }

    private func send() {
        let userText = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canSend, !userText.isEmpty else { return }

        var prompt = userText
        if !mentionedLaws.isEmpty {
            let block = mentionedLaws.map(formatLawForPrompt).joined(separator: "\n\n")
            prompt = "Weitere Bezugsgesetze:\n\(block)\n\nFrage: \(userText)"
        }

        let attached = mentionedLaws
        messages.append(ChatMessage(role: .user, text: userText, mentions: attached))
        input = ""
        mention = nil
        mentionedLaws = []

        Task { await stream(prompt: prompt) }
    }

    @MainActor
    private func stream(prompt: String) async {
        guard let session else {
            messages.append(ChatMessage(role: .assistant, text: "Kein Modell verfügbar."))
            return
        }
        isStreaming = true
        streamingText = ""
        defer {
            isStreaming = false
            streamingText = ""
        }
        do {
            let stream = session.streamResponse(to: prompt)
            for try await partial in stream {
                streamingText = Self.extractText(from: partial)
            }
            let final = streamingText
            messages.append(ChatMessage(role: .assistant, text: final))
        } catch {
            messages.append(ChatMessage(role: .assistant,
                                        text: "Fehler: \(error.localizedDescription)"))
        }
    }

    /// FoundationModels' stream emits a wrapper struct (a `Snapshot` of the
    /// in-progress answer), not a `String`. We walk the value with `Mirror`
    /// and pull out the first non-empty String field — robust to whichever
    /// property name (`content`, `answer`, …) Apple's API uses.
    private static func extractText(from value: Any) -> String {
        if let s = value as? String { return s }
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .optional {
            guard let child = mirror.children.first else { return "" }
            return extractText(from: child.value)
        }
        // First pass: direct string children.
        for child in mirror.children {
            if let s = child.value as? String, !s.isEmpty { return s }
        }
        // Second pass: recurse one level into composite children.
        for child in mirror.children {
            let nested = extractText(from: child.value)
            if !nested.isEmpty { return nested }
        }
        return ""
    }

    private func formatLawForPrompt(_ law: Law) -> String {
        var lines: [String] = []
        let head = [law.code, law.paragraph, "—", law.title]
            .filter { !$0.isEmpty }.joined(separator: " ")
        lines.append(head)
        if !law.codeFullName.isEmpty { lines.append(law.codeFullName) }
        if let text = law.text, !text.isEmpty {
            lines.append("")
            lines.append(text)
        } else if let url = law.url {
            lines.append("Quelle: \(url.absoluteString)")
        }
        return lines.joined(separator: "\n")
    }

    private func requestFocus() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 30_000_000)
            focused = true
        }
    }

    // MARK: - Mention picker

    private func updateMentionState(for text: String) {
        // Find the last `@` and validate it forms a fresh mention token
        // (no whitespace between it and the cursor end).
        guard let lastAt = text.lastIndex(of: "@") else { mention = nil; return }
        let after = text[text.index(after: lastAt)...]
        if after.contains(where: { $0.isWhitespace }) { mention = nil; return }

        let query = String(after)
        let candidates = candidates(for: query)
        let offset = text.utf16.distance(from: text.utf16.startIndex,
                                         to: lastAt.samePosition(in: text.utf16)!)

        if var current = mention, current.atOffset == offset {
            current.query = query
            current.candidates = candidates
            if let id = current.selectedID,
               !candidates.contains(where: { $0.id == id }) {
                current.selectedID = candidates.first?.id
            }
            if current.selectedID == nil { current.selectedID = candidates.first?.id }
            mention = current
        } else {
            mention = MentionState(
                atOffset: offset,
                query: query,
                candidates: candidates,
                selectedID: candidates.first?.id
            )
        }
    }

    private func candidates(for query: String) -> [Law] {
        let pool: [Law]
        if query.isEmpty {
            pool = Array(store.allLaws.prefix(200))
        } else {
            pool = store.search(query, limit: 30)
        }
        // Hide laws already added to the chat context.
        let already = Set(mentionedLaws.map(\.id))
        return Array(pool.filter { !already.contains($0.id) }.prefix(6))
    }

    private func moveMention(by delta: Int) {
        guard var m = mention, !m.candidates.isEmpty else { return }
        let idx = m.candidates.firstIndex(where: { $0.id == m.selectedID }) ?? -1
        let next = max(0, min(m.candidates.count - 1, idx + delta))
        m.selectedID = m.candidates[next].id
        mention = m
    }

    private func confirmMention() {
        guard let m = mention,
              let id = m.selectedID,
              let law = m.candidates.first(where: { $0.id == id }) else { return }
        insertMention(law)
    }

    private func insertMention(_ law: Law) {
        if !mentionedLaws.contains(where: { $0.id == law.id }) {
            mentionedLaws.append(law)
        }
        if let m = mention {
            // Strip the @query the user was typing.
            let utf16 = input.utf16
            if let start = utf16.index(utf16.startIndex, offsetBy: m.atOffset, limitedBy: utf16.endIndex),
               let strStart = String.Index(start, within: input) {
                input.removeSubrange(strStart..<input.endIndex)
            }
        }
        mention = nil
    }
}

// MARK: - Message bubble

private struct MessageBubble: View {
    let role: ChatMessage.Role
    let text: String
    let mentions: [Law]

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            if role == .user { Spacer(minLength: 48) }
            VStack(alignment: role == .user ? .trailing : .leading, spacing: 5) {
                if !mentions.isEmpty {
                    HStack(spacing: 4) {
                        ForEach(mentions) { law in
                            LawTag(law: law)
                        }
                    }
                }
                content
            }
            if role == .assistant { Spacer(minLength: 48) }
        }
    }

    @ViewBuilder
    private var content: some View {
        // User messages get a soft accent pill. Assistant answers stay as
        // plain prose so the chat reads like a document, à la Raycast.
        if role == .user {
            Text(renderedText)
                .font(.system(size: 13))
                .lineSpacing(3)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.14))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        } else {
            Text(renderedText)
                .font(.system(size: 13))
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Parse the message body as inline markdown so `**bold**`, `*italic*`,
    /// `` `code` `` and `[link](url)` render, while newlines are preserved.
    private var renderedText: AttributedString {
        var options = AttributedString.MarkdownParsingOptions()
        options.interpretedSyntax = .inlineOnlyPreservingWhitespace
        if let parsed = try? AttributedString(markdown: text, options: options) {
            return parsed
        }
        return AttributedString(text)
    }
}

/// Three pulsing dots, used while we're waiting for the model's first token.
private struct TypingIndicator: View {
    @State private var animate = false

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { i in
                Circle()
                    .fill(.secondary)
                    .frame(width: 6, height: 6)
                    .opacity(animate ? 1.0 : 0.3)
                    .scaleEffect(animate ? 1.0 : 0.7)
                    .animation(
                        .easeInOut(duration: 0.6)
                            .repeatForever()
                            .delay(Double(i) * 0.18),
                        value: animate
                    )
            }
        }
        .padding(.vertical, 4)
        .onAppear { animate = true }
    }
}

/// Read-only chip used in the transcript to show which laws were attached to
/// a user message. Distinct from the editable `MentionChip` in the composer.
private struct LawTag: View {
    let law: Law

    var body: some View {
        HStack(spacing: 4) {
            Text(law.code)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(law.accent)
            if !law.paragraph.isEmpty {
                Text(law.paragraph)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule(style: .continuous).fill(law.accent.opacity(0.12)))
    }
}

// MARK: - Mention chip & picker

private struct MentionChip: View {
    let law: Law
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Text(law.code)
                .font(.system(size: 10, weight: .semibold, design: .rounded))
                .foregroundStyle(law.accent)
            if !law.paragraph.isEmpty {
                Text(law.paragraph)
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.tertiary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous).fill(law.accent.opacity(0.12))
        )
    }
}

private struct MentionPicker: View {
    let state: MentionState
    let onSelect: (Law) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if state.candidates.isEmpty {
                Text("Keine Treffer für „@\(state.query)\u{201C}")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
            } else {
                ForEach(state.candidates) { law in
                    pickerRow(law: law, selected: law.id == state.selectedID)
                        .onTapGesture { onSelect(law) }
                }
            }
        }
        .padding(6)
        .frame(maxWidth: 380, alignment: .leading)
        .glassEffect(.regular, in: .rect(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(.white.opacity(0.10), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.25), radius: 18, y: 6)
    }

    private func pickerRow(law: Law, selected: Bool) -> some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(law.accent.opacity(0.14))
                .frame(width: 26, height: 26)
                .overlay(
                    Text(law.code)
                        .font(.system(size: 9, weight: .semibold, design: .rounded))
                        .foregroundStyle(law.accent)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 2)
                )
            VStack(alignment: .leading, spacing: 1) {
                Text(law.title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Text(law.codeFullName)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(selected ? Color.primary.opacity(0.08) : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}
