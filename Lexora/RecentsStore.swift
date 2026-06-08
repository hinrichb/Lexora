//
//  RecentsStore.swift
//  Lexora
//
//  Tracks the laws / decisions the user has recently opened. Persisted to
//  UserDefaults as a list of stable Law IDs so it survives relaunches.
//

import SwiftUI

@Observable
@MainActor
final class RecentsStore {
    static let shared = RecentsStore()

    @ObservationIgnored private static let defaultsKey = "noxtua.recentIDs"
    @ObservationIgnored static let limit = 8

    /// Most-recently-opened first.
    private(set) var ids: [String] = []

    init() {
        if let stored = UserDefaults.standard.array(forKey: Self.defaultsKey) as? [String] {
            ids = stored
        }
    }

    /// Move-to-front insert; caps at `limit`; persists.
    func record(_ law: Law) {
        var next = ids.filter { $0 != law.id }
        next.insert(law.id, at: 0)
        if next.count > Self.limit { next = Array(next.prefix(Self.limit)) }
        ids = next
        UserDefaults.standard.set(next, forKey: Self.defaultsKey)
    }

    func clear() {
        ids = []
        UserDefaults.standard.removeObject(forKey: Self.defaultsKey)
    }
}
