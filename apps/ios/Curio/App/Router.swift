import SwiftUI

/// Why the paywall is shown (Phase 2 tailors copy to it).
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
        /// PHASE2: Workbench (create). `prefill` drops an idea into the editor.
        case workbench(prefill: String?)
        /// PHASE2: Change sheet with Takes list. `prefill` for "Fix it" / chips.
        case change(curioID: UUID, prefill: String?)
        /// PHASE2: Paywall.
        case paywall(PaywallReason)
        case settings

        var id: String {
            switch self {
            case .workbench: "workbench"
            case .change(let id, _): "change-\(id)"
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
    /// File to hand to the share sheet (Export HTML).
    var exportURL: URL?

    var activeScope: Scope { playing == nil ? .root : .player }

    // MARK: Entry points

    func play(_ id: UUID) {
        sheet = nil
        playing = id
    }

    func closePlayer() { playing = nil }

    /// PHASE2 entry point: opens the Workbench (create).
    func presentWorkbench(prefill: String? = nil) { sheet = .workbench(prefill: prefill) }

    /// PHASE2 entry point: opens the Change sheet for a curio.
    func presentChange(for id: UUID, prefill: String? = nil) { sheet = .change(curioID: id, prefill: prefill) }

    /// PHASE2 entry point: opens the Paywall.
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
