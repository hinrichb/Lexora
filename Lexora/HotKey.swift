//
//  HotKey.swift
//  Lexora
//
//  Thin Swift wrapper around Carbon's RegisterEventHotKey so we can listen for
//  a global keyboard shortcut even while running inside the macOS app sandbox.
//

import AppKit
import Carbon.HIToolbox

final class HotKey {
    private static let signature: OSType = 0x4C455841 // 'LEXA'
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private static var eventHandler: EventHandlerRef?

    private let id: UInt32
    private var ref: EventHotKeyRef?

    init(keyCode: UInt32, modifiers: UInt32, handler: @escaping () -> Void) {
        Self.installEventHandlerIfNeeded()
        self.id = Self.nextID
        Self.nextID += 1
        Self.handlers[id] = handler

        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &ref
        )
        if status == noErr {
            self.ref = ref
        }
    }

    deinit {
        if let ref { UnregisterEventHotKey(ref) }
        Self.handlers.removeValue(forKey: id)
    }

    private static func installEventHandlerIfNeeded() {
        guard eventHandler == nil else { return }
        var spec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, eventRef, _ -> OSStatus in
                var hotKeyID = EventHotKeyID()
                let err = GetEventParameter(
                    eventRef,
                    EventParamName(kEventParamDirectObject),
                    EventParamType(typeEventHotKeyID),
                    nil,
                    MemoryLayout<EventHotKeyID>.size,
                    nil,
                    &hotKeyID
                )
                guard err == noErr, let handler = HotKey.handlers[hotKeyID.id] else {
                    return noErr
                }
                DispatchQueue.main.async { handler() }
                return noErr
            },
            1,
            &spec,
            nil,
            &eventHandler
        )
    }
}
