//
//  LawDetailView.swift
//  Lexora
//

import AppKit
import SwiftUI

struct LawDetailView: View {
    let law: Law
    let onBack: () -> Void
    let onOpenChat: () -> Void

    @FocusState private var focused: Bool
    @State private var copyMonitor: Any?
    @State private var showCopied: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.4)
            content

            Divider().opacity(0.4)
            footer
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .overlay(alignment: .top) {
            if showCopied {
                CopiedToast()
                    .padding(.top, 12)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: showCopied)
        .onAppear {
            focused = true
            installCopyMonitor()
        }
        .onDisappear { removeCopyMonitor() }
        .onKeyPress(.return) { onBack(); return .handled }
        .onKeyPress(.leftArrow) { onBack(); return .handled }
        .onKeyPress(.tab) { onOpenChat(); return .handled }
    }

    // MARK: - Copy on ⌘C

    private func installCopyMonitor() {
        // Local monitor sees key events before the responder chain. We use it
        // to upgrade ⌘C: if the user has highlighted text inside the law body,
        // let AppKit's default copy run; otherwise copy the whole law.
        copyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let isCommand = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask) == .command
            guard isCommand, event.charactersIgnoringModifiers == "c" else {
                return event
            }
            if hasActiveTextSelection() {
                return event  // let the system copy the user's selection
            }
            copyFullLaw()
            return nil
        }
    }

    /// Walks the responder chain from the key window's first responder looking
    /// for an `NSTextView` with a non-empty selection — covers SwiftUI's
    /// `.textSelection(.enabled)` (which is backed by an `NSTextView`).
    private func hasActiveTextSelection() -> Bool {
        guard let window = NSApp.keyWindow else { return false }
        var responder: NSResponder? = window.firstResponder
        while let r = responder {
            if let textView = r as? NSTextView,
               textView.selectedRange().length > 0 {
                return true
            }
            responder = r.nextResponder
        }
        return false
    }

    private func removeCopyMonitor() {
        if let m = copyMonitor {
            NSEvent.removeMonitor(m)
            copyMonitor = nil
        }
    }

    private func copyFullLaw() {
        let payload = formattedLawForClipboard()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(payload, forType: .string)
        showCopied = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_400_000_000)
            showCopied = false
        }
    }

    private func formattedLawForClipboard() -> String {
        var lines: [String] = []
        let head = [law.code, law.paragraph]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        lines.append(head.isEmpty ? law.title : "\(head) — \(law.title)")
        if !law.codeFullName.isEmpty { lines.append(law.codeFullName) }
        if let text = law.text, !text.isEmpty {
            lines.append("")
            lines.append(text)
        } else if let url = law.url {
            lines.append("")
            lines.append("Quelle: \(url.absoluteString)")
        }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private var content: some View {
        Group {
            if let text = law.text, !text.isEmpty {
                inlineText(text)
            } else if let url = law.url {
                WebView(url: url)
            } else {
                ContentUnavailableView(
                    "Kein Inhalt verfügbar",
                    systemImage: "doc.text",
                    description: Text("Für diesen Eintrag liegt weder eine Quelle noch ein Volltext vor.")
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func inlineText(_ text: String) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(law.codeFullName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .tracking(0.6)

                Text(text)
                    .font(.system(size: 14, weight: .regular))
                    .lineSpacing(4)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !law.keywords.isEmpty {
                    keywordCloud
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 18)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Button(action: onBack) {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.left")
                    Text("Zurück")
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)

            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(law.accent.opacity(0.14))
                .frame(width: 42, height: 42)
                .overlay(
                    Text(law.code)
                        .font(.system(size: 12, weight: .semibold, design: .rounded))
                        .foregroundStyle(law.accent)
                        .padding(.horizontal, 4)
                        .minimumScaleFactor(0.7)
                )

            VStack(alignment: .leading, spacing: 2) {
                Text(headerCaption)
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                Text(law.title)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(2)
            }
            Spacer()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    private var keywordCloud: some View {
        FlowLayout(spacing: 6) {
            ForEach(law.keywords, id: \.self) { keyword in
                Text(keyword)
                    .font(.system(size: 11, weight: .medium))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(.white.opacity(0.06))
                    )
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.top, 6)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            Text(law.codeFullName)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
            Spacer()
            if let url = law.url {
                Button {
                    NSWorkspace.shared.open(url)
                } label: {
                    HStack(spacing: 4) {
                        Text("Quelle")
                            .font(.system(size: 11))
                        Image(systemName: "arrow.up.right.square")
                            .font(.system(size: 11))
                    }
                    .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            HotkeyHint(label: "Kopieren", keys: ["⌘", "C"])
            HotkeyHint(label: "Chat", keys: ["⇥"])
            HotkeyHint(label: "Zurück", keys: ["esc"])
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    private var headerCaption: String {
        let parts = [law.paragraph, law.code].filter { !$0.isEmpty }
        return parts.joined(separator: " · ")
    }
}

/// Brief "Kopiert" pill that fades in over the detail view after ⌘C.
private struct CopiedToast: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "checkmark")
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(.tint)
            Text("Kopiert")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .glassEffect(.regular, in: .capsule)
        .overlay(
            Capsule(style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.18), radius: 12, y: 4)
    }
}
