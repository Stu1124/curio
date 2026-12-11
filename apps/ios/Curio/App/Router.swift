import SwiftUI

/// Why the paywall is shown. Tailors the one line above the headline.
enum PaywallReason: String, Identifiable {
    case makeLimit, changeLimit, shareLink, settings
    var id: String { rawValue }
}

/// Navigation for the whole app. Screens call these; they never present things directly.
///
/// Presentation layers: the Shelf is the root; the Player is a full-screen cover over it.
/// `sheet` is shown by whichever layer is on top (`Scope`), so a Change sheet opened from the
/// Player appears over the game and one opened from the Shelf's context menu appears over the Shelf.
@Observable
@MainActor
final class Router {
    enum Sheet: Identifiable, Equatable {
        /// Workbench (create). `prefill` drops an idea into the editor. Shows the Build screen
        /// instead while a make is in flight.
        case workbench(prefill: String?)
        /// Change sheet with the Takes list. `prefill` for "Fix it" / chips; `autoSend` sends it
        /// as soon as the sheet opens (the one-tap Fix-it path).
        case change(curioID: UUID, prefill: String?, autoSend: Bool)
        case paywall(PaywallReason)
        case settings

        var id: String {
            switch self {
            case .workbench: "workbench"
            case .change(let id, _, _): "change-\(id)"
            case .paywall(let r): "paywall-\(r.rawValue)"
            case .settings: "settings"
            }
        }
    }

    enum Scope { case root, player }

    /// The curio being played (drives the full-screen Player).
    var playing: UUID?
    var sheet: Sheet?
    /// Rename alert target.
    var renaming: UUID?
    /// Delete confirmation target.
    var confirmingDelete: UUID?
    /// File or link to hand to the share sheet (Export HTML, Share link).
    var exportURL: URL?
    /// Opened once the current sheet has finished dismissing (Build → Player). Presenting the
    /// full-screen Player in the same tick a sheet starts dismissing is not reliable.
    var playAfterSheet: UUID?

    var activeScope: Scope { playing == nil ? .root : .player }

    // MARK: Entry points

    func play(_ id: UUID) {
        sheet = nil
        playing = id
    }

    /// Dismisses the sheet, then plays `id` (zooming from its shelf cover).
    func dismissSheetThenPlay(_ id: UUID) {
        guard sheet != nil else { return play(id) }
        playAfterSheet = id
        sheet = nil
    }

    /// Called by the presenting layer's `onDismiss`.
    func sheetDidDismiss() {
        guard let id = playAfterSheet else { return }
        playAfterSheet = nil
        playing = id
    }

    func closePlayer() { playing = nil }

    func presentWorkbench(prefill: String? = nil) { sheet = .workbench(prefill: prefill) }

    func presentChange(for id: UUID, prefill: String? = nil, autoSend: Bool = false) {
        sheet = .change(curioID: id, prefill: prefill, autoSend: autoSend)
    }

    func presentPaywall(reason: PaywallReason) { sheet = .paywall(reason) }

    func presentSettings() { sheet = .settings }

    func dismissSheet() { sheet = nil }

    /// Binding for `.sheet(item:)` that only presents in the given layer.
    func sheetBinding(for scope: Scope) -> Binding<Sheet?> {
        Binding(
            get: { self.activeScope == scope ? self.sheet : nil },
            set: { newValue in if self.activeScope == scope { self.sheet = newValue } }
        )
    }
}
