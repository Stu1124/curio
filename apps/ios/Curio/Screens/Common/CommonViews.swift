import SwiftUI
import UIKit

/// "Can't reach Curio right now." — a small unplugged card with a retry.
struct UnreachableView: View {
    var detail = "Check your connection and try again."
    var compact = false
    let retry: () async -> Void
    @State private var isRetrying = false

    var body: some View {
        HStack(alignment: .top, spacing: Space.l) {
            UnpluggedMark()
                .frame(width: compact ? 44 : 56, height: compact ? 58 : 74)
            VStack(alignment: .leading, spacing: Space.xs) {
                Text("Can't reach Curio right now")
                    .display(compact ? 18 : 21, weight: 750, width: 85, relativeTo: .headline)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
                Button {
                    Task {
                        isRetrying = true
                        await retry()
                        isRetrying = false
                    }
                } label: {
                    HStack(spacing: 6) {
                        if isRetrying { ProgressView().controlSize(.mini) }
                        Text("Try again").font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, Space.m + 2)
                    .frame(height: 32)
                    .overlay(Capsule().strokeBorder(Theme.ink.opacity(0.8), lineWidth: 1.25))
                }
                .buttonStyle(PressStyle())
                .padding(.top, Space.s)
                .disabled(isRetrying)
                .accessibilityIdentifier("unreachable.retry")
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
    }
}

/// A tiny dashed "missing cover" with a broken ring — the unplugged state's mark.
private struct UnpluggedMark: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(Theme.ink.opacity(0.3), style: StrokeStyle(lineWidth: 1.25, dash: [4, 3]))
            Circle()
                .trim(from: 0.08, to: 0.86)
                .stroke(Theme.ink.opacity(0.85), style: StrokeStyle(lineWidth: 5, lineCap: .butt))
                .rotationEffect(.degrees(-20))
                .frame(width: 24, height: 24)
            Circle()
                .fill(Theme.signal)
                .frame(width: 8, height: 8)
                .offset(x: 15, y: -9)
        }
        .accessibilityHidden(true)
    }
}

/// UIActivityViewController for Export HTML.
struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

/// Card container used by Settings and sheets.
struct PaperCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.card, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// Small mono caption above a card.
struct CardCaption: View {
    let text: String
    var body: some View {
        MonoLabel(text: text)
            .padding(.leading, Space.xs)
            .padding(.bottom, Space.s)
            .padding(.top, Space.xl)
            .accessibilityAddTraits(.isHeader)
    }
}

/// A tappable settings row with a trailing glyph.
struct SettingsRow: View {
    let title: String
    var detail: String? = nil
    var systemImage = "chevron.right"
    var role: ButtonRole? = nil
    let action: () -> Void

    var body: some View {
        Button(role: role, action: action) {
            HStack {
                Text(title)
                    .font(.body)
                    .foregroundStyle(role == .destructive ? Theme.signal : Theme.ink)
                Spacer()
                if let detail { Text(detail).font(.subheadline).foregroundStyle(Theme.ink2) }
                Image(systemName: systemImage)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.ink3)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Hairline divider inside cards.
struct Hairline: View {
    var body: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }
}

/// Paper segmented control (Auto / Light / Dark).
struct PaperSegmented<T: Hashable & Identifiable>: View {
    let options: [T]
    @Binding var selection: T
    let label: (T) -> String

    var body: some View {
        HStack(spacing: 4) {
            ForEach(options) { option in
                let on = option == selection
                Button {
                    Haptics.tap()
                    withAnimation(Motion.snappy) { selection = option }
                } label: {
                    Text(label(option))
                        .font(.subheadline.weight(on ? .semibold : .regular))
                        .foregroundStyle(on ? Theme.paper : Theme.ink)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background {
                            if on { Capsule().fill(Theme.ink) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Theme.well, in: Capsule())
    }
}
