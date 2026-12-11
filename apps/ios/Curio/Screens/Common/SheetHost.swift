import SwiftUI

/// Routes `Router.Sheet` to its view. Used by both presentation layers (Shelf root and Player).
struct SheetHost: View {
    @Environment(AppModel.self) private var app
    let sheet: Router.Sheet

    var body: some View {
        Group {
            switch sheet {
            case .workbench(let prefill):
                WorkbenchView(prefill: prefill)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.hidden)
                    // Swiping away mid-build is fine (it keeps going; the shelf shows it), but not
                    // during the moment it hands over to the Player.
                    .interactiveDismissDisabled(app.jobs.state?.kind == .make && app.jobs.state?.stage == .done)
            case .change(let id, let prefill, let autoSend):
                ChangeSheet(curioID: id, prefill: prefill, autoSend: autoSend)
                    // Swiping up grows the sheet to large before the takes scroll.
                    .presentationDetents([.medium, .large])
                    .presentationContentInteraction(.resizes)
            case .paywall(let reason):
                PaywallView(reason: reason)
                    .presentationDetents([.large])
                    .presentationDragIndicator(.hidden)
            case .settings:
                SettingsView()
            }
        }
        .presentationBackground(Theme.paper)
        .preferredColorScheme(app.settings.appearance.colorScheme)
        .toastHost(app.toasts)
    }
}
