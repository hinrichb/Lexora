//
//  AppDelegate.swift
//  Lexora
//

import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var panel: LauncherPanel?
    private var hotKey: HotKey?
    private let state = LauncherState()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        installPanel()
        installHotKey()
    }

    // MARK: - Panel

    private func installPanel() {
        let panel = LauncherPanel()
        let root = LauncherView(
            state: state,
            onDismiss: { [weak self] in self?.hidePanel() }
        )
        let hosting = NSHostingView(rootView: root)
        hosting.frame = NSRect(x: 0, y: 0, width: LauncherPanel.size.width, height: LauncherPanel.size.height)
        panel.contentView = hosting

        panel.onCancel = { [weak self] in self?.handleCancel() }

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(panelDidResignKey),
            name: NSWindow.didResignKeyNotification,
            object: panel
        )

        self.panel = panel
    }

    @objc private func panelDidResignKey() {
        hidePanel()
    }

    private func handleCancel() {
        if state.chatActive {
            // Esc out of chat first — keeps any active detail view underneath.
            state.chatActive = false
            state.chatLaw = nil
        } else if state.detailLaw != nil {
            state.detailLaw = nil
        } else if !state.query.isEmpty {
            state.query = ""
        } else {
            hidePanel()
        }
    }

    private func showPanel() {
        guard let panel else { return }
        centerPanel()
        state.presentationToken &+= 1
        panel.makeKeyAndOrderFront(nil)
    }

    private func hidePanel() {
        panel?.orderOut(nil)
        state.reset()
    }

    private func togglePanel() {
        guard let panel else { return }
        if panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    private func centerPanel() {
        guard let panel,
              let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let size = panel.frame.size
        let x = visible.midX - size.width / 2
        let y = visible.maxY - size.height - visible.height * 0.18
        panel.setFrameOrigin(NSPoint(x: x, y: y))
    }

    // MARK: - Hotkey

    private func installHotKey() {
        hotKey = HotKey(keyCode: UInt32(kVK_ANSI_U), modifiers: UInt32(cmdKey)) { [weak self] in
            self?.togglePanel()
        }
    }
}
