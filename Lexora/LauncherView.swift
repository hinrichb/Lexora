//
//  LauncherView.swift
//  Lexora
//
//  Outer chrome of the launcher: Liquid Glass background, clipping, and the
//  switch between SearchSection and LawDetailView. Per-keystroke text input
//  flows through SearchSection so the glass material isn't re-rendered on
//  every character.
//

import SwiftUI

struct LauncherView: View {
    @Bindable var state: LauncherState
    let onDismiss: () -> Void

    @ObservedObject private var store = LawStore.shared

    var body: some View {
        ZStack {
            if state.chatActive {
                ChatView(state: state, store: store, contextLaw: state.chatLaw)
                    .transition(.opacity)
            } else if let law = state.detailLaw {
                LawDetailView(
                    law: law,
                    onBack: { state.detailLaw = nil },
                    onOpenChat: {
                        state.chatLaw = law
                        state.chatActive = true
                    }
                )
                .transition(.opacity)
            } else {
                SearchSection(state: state, store: store) { law in
                    state.detailLaw = law
                }
                .transition(.opacity)
            }
        }
        .frame(width: 740, height: 480)
        .glassEffect(.regular, in: .rect(cornerRadius: 28))
        .overlay(
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(.white.opacity(0.10), lineWidth: 0.5)
        )
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .animation(.easeInOut(duration: 0.12), value: state.detailLaw)
        .animation(.easeInOut(duration: 0.12), value: state.chatActive)
    }
}
