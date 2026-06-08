//
//  LauncherState.swift
//  Lexora
//

import SwiftUI

@Observable
@MainActor
final class LauncherState {
    /// Current search query — bound directly to the TextField.
    var query: String = ""

    /// When non-nil the detail view is shown for this law.
    var detailLaw: Law?

    /// When `true` the chat view is shown. Takes precedence over the detail
    /// view, so Tab from detail opens chat while the underlying law stays
    /// available to drop back to when chat is dismissed.
    var chatActive: Bool = false

    /// Optional law injected into the chat's system prompt as context.
    var chatLaw: Law?

    /// Incremented every time AppDelegate brings the panel back to key, so
    /// SwiftUI can observe and re-take focus on the search field.
    var presentationToken: Int = 0

    func reset() {
        query = ""
        detailLaw = nil
        chatActive = false
        chatLaw = nil
    }
}
