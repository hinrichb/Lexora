//
//  SearchSection.swift
//  Lexora
//
//  The search column of the launcher. Owns the result list, selection and
//  focus state. Kept in its own View so that typing — which mutates
//  `state.query` — only invalidates this subtree, leaving the surrounding
//  Liquid Glass chrome cached frame-to-frame.
//

import SwiftUI

struct SearchSection: View {
    @Bindable var state: LauncherState
    @ObservedObject var store: LawStore
    let onOpen: (Law) -> Void

    @State private var recents: [Law] = []
    @State private var results: [Law] = []
    @State private var selectedID: Law.ID?
    @State private var animateNextScroll = false
    @FocusState private var focused: Bool

    /// Flat list used by arrow-key navigation: recents come first, then results.
    private var navigationItems: [Law] { recents + results }

    var body: some View {
        VStack(spacing: 0) {
            searchField
            Divider().opacity(0.4)
            resultsList
            Divider().opacity(0.4)
            footer
        }
        .onAppear {
            recompute(for: state.query)
            requestFocus()
        }
        .task(id: state.query) {
            recompute(for: state.query)
        }
        .onChange(of: store.allLaws.count) { _, _ in
            recompute(for: state.query)
        }
        // Re-run the active search once the semantic index finishes warming up
        // — otherwise queries you typed pre-ready never get semantic hits.
        .onChange(of: EmbeddingIndex.shared.isReady) { _, ready in
            if ready { recompute(for: state.query) }
        }
        .onChange(of: state.presentationToken) { _, _ in
            requestFocus()
        }
    }

    // MARK: - Field

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.secondary)

            TextField("Gesetz, Paragraph oder Stichwort suchen…", text: $state.query)
                .textFieldStyle(.plain)
                .font(.system(size: 18, weight: .regular))
                .focused($focused)
                .tint(Color.accentColor)
                .onSubmit(openSelected)
                .onKeyPress(.downArrow) {
                    moveSelection(by: 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(by: -1)
                    return .handled
                }
                .onKeyPress(.tab) {
                    state.chatLaw = nil
                    state.chatActive = true
                    return .handled
                }

            if !state.query.isEmpty {
                Button {
                    state.query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    // MARK: - List

    private var resultsList: some View {
        Group {
            if recents.isEmpty && results.isEmpty {
                emptyState
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            if !recents.isEmpty {
                                SectionHeader(title: "Zuletzt geöffnet")
                                ForEach(recents) { law in
                                    row(for: law)
                                }
                                if !results.isEmpty {
                                    SectionHeader(title: "Alle Einträge")
                                }
                            }
                            ForEach(results) { law in
                                row(for: law)
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: selectedID) { _, new in
                        guard let new else { return }
                        if animateNextScroll {
                            animateNextScroll = false
                            withAnimation(.smooth(duration: 0.18)) {
                                proxy.scrollTo(new)
                            }
                        } else {
                            proxy.scrollTo(new)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func row(for law: Law) -> some View {
        ResultRow(law: law, isSelected: law.id == selectedID)
            .id(law.id)
            .contentShape(Rectangle())
            .onTapGesture { openLaw(law) }
            .onHover { hovering in
                if hovering { selectedID = law.id }
            }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "text.magnifyingglass")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(.tertiary)
            Text("Keine Treffer")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(.secondary)
            Text("Versuche „BGB 433\u{201C}, „Mord\u{201C} oder „Mietvertrag\u{201C}.")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Image(systemName: "scale.3d")
                    .foregroundStyle(.tint)
                Text("Noxtua")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.secondary)
            }

            statusBadge

            Spacer()
            HotkeyHint(label: "Öffnen", keys: ["↩"])
            HotkeyHint(label: "Chat", keys: ["⇥"])
            HotkeyHint(label: "Schließen", keys: ["esc"])
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private var statusBadge: some View {
        HStack(spacing: 8) {
            switch store.status {
            case .loading(let message):
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini)
                    Text(message)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            case .ready:
                Text("\(store.allLaws.count.formatted()) Einträge")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            case .failed(let why):
                Text(why)
                    .font(.system(size: 11))
                    .foregroundStyle(.red.opacity(0.8))
            case .idle:
                EmptyView()
            }
            semanticBadge
        }
    }

    @ViewBuilder
    private var semanticBadge: some View {
        let index = EmbeddingIndex.shared
        if index.isReady {
            HStack(spacing: 3) {
                Image(systemName: "sparkles")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.tint)
                Text("\(index.vectorCount.formatted())")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        } else {
            HStack(spacing: 3) {
                ProgressView().controlSize(.mini).scaleEffect(0.6)
                Text("Semantik…")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - Actions

    /// Recompute results AND always reset the selection to the top.
    /// Arrow-key navigation moves the selection inside the current result set;
    /// the next typed character resets to the top result again.
    private func recompute(for query: String) {
        if query.isEmpty {
            let r = store.resolve(ids: RecentsStore.shared.ids)
            let main = store.search("")
            let recentSet = Set(r.map(\.id))
            recents = r
            results = main.filter { !recentSet.contains($0.id) }
        } else {
            recents = []
            results = store.search(query)
        }
        let newID = navigationItems.first?.id
        if selectedID != newID { selectedID = newID }
        animateNextScroll = false
    }

    private func moveSelection(by delta: Int) {
        let items = navigationItems
        guard !items.isEmpty else { return }
        let current = items.firstIndex(where: { $0.id == selectedID }) ?? -1
        let next = max(0, min(items.count - 1, current + delta))
        let newID = items[next].id
        guard newID != selectedID else { return }
        animateNextScroll = true
        withAnimation(.snappy(duration: 0.18, extraBounce: 0)) {
            selectedID = newID
        }
    }

    private func openSelected() {
        guard let id = selectedID,
              let law = navigationItems.first(where: { $0.id == id }) else { return }
        openLaw(law)
    }

    private func openLaw(_ law: Law) {
        RecentsStore.shared.record(law)
        onOpen(law)
    }

    private func requestFocus() {
        // Defer one tick so the panel has finished becoming key and the
        // TextField is mounted before we ask it to take first responder.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 20_000_000)
            focused = true
        }
    }
}
