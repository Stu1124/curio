import SwiftUI

/// A printed card: procedurally drawn poster + grain + inner hairline + contact shadow + title.
struct CoverView: View {
    let spec: CoverSpec
    var title: String
    var showsTitle = true
    var showsShadow = true
    /// Draw progress 0…1 for the Build screen's "printing" reveal (PHASE2 uses it).
    var reveal: Double = 1

    var body: some View {
        let prepared = CoverEngine.shared.drawing(for: spec)
        GeometryReader { geo in
            let w = geo.size.width
            let scale = w / prepared.size.width
            let radius = min(Radius.cover, w * 0.095)
            ZStack(alignment: .bottomLeading) {
                CoverArt(prepared: prepared, reveal: reveal)
                Image(uiImage: Grain.tile)
                    .resizable(resizingMode: .tile)
                    .opacity(0.28)
                    .allowsHitTesting(false)
                if showsTitle && !title.isEmpty {
                    CoverTitle(title: title, color: prepared.titleColor, scale: scale)
                        .opacity(reveal >= 1 ? 1 : 0)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Theme.ink.opacity(0.08), lineWidth: 1)
            }
            .background {
                if showsShadow {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .fill(prepared.background)
                        .shadow(color: .black.opacity(0.10), radius: 0.5, y: 0.5)
                        .shadow(color: .black.opacity(0.16), radius: 10, x: 0, y: 7)
                }
            }
        }
        .aspectRatio(3.0 / 4.0, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
    }
}

/// Title set in Bricolage ExtraBold, condensed, tight leading, in the calm bottom-left area.
struct CoverTitle: View {
    let title: String
    let color: Color
    let scale: CGFloat

    var body: some View {
        let size = 42 * scale
        Text(title)
            .font(DisplayFont.font(size: size, weight: 800, width: 78))
            .tracking(-0.015 * size)
            .lineSpacing(-0.16 * size)
            .foregroundStyle(color)
            .lineLimit(3)
            .minimumScaleFactor(0.55)
            .multilineTextAlignment(.leading)
            .padding(.leading, 20 * scale)
            .padding(.trailing, 56 * scale)
            .padding(.bottom, 18 * scale)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }
}

/// The poster itself: cover.js primitives drawn in a Canvas scaled from 300×400.
struct CoverArt: View {
    let prepared: PreparedCover
    var reveal: Double = 1

    var body: some View {
        Canvas { ctx, size in
            let s = size.width / prepared.size.width
            ctx.scaleBy(x: s, y: s)
            ctx.fill(Path(CGRect(origin: .zero, size: prepared.size)), with: .color(prepared.background))
            let total = prepared.layers.reduce(0) { $0 + $1.items.count }
            var budget = reveal >= 1 ? Int.max : Int((Double(total) * reveal).rounded(.down))
            for layer in prepared.layers {
                guard budget > 0 else { break }
                var lctx = ctx
                if let clip = layer.clip { lctx.clip(to: clip) }
                lctx.blendMode = layer.multiply ? .multiply : .normal
                lctx.translateBy(x: layer.offset.width, y: layer.offset.height)
                for item in layer.items {
                    guard budget > 0 else { break }
                    budget -= 1
                    let shading = GraphicsContext.Shading.color(item.color ?? layer.color)
                    if let stroke = item.stroke {
                        lctx.stroke(item.path, with: shading, style: stroke)
                    } else {
                        lctx.fill(item.path, with: shading, style: FillStyle(eoFill: item.evenOdd))
                    }
                }
            }
        }
    }
}

/// Dashed outline used where a cover will go ("Your first one goes here").
struct EmptyCover: View {
    var text: String
    var body: some View {
        RoundedRectangle(cornerRadius: Radius.cover, style: .continuous)
            .strokeBorder(Theme.ink.opacity(0.28), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
            .background(Theme.card.opacity(0.5), in: RoundedRectangle(cornerRadius: Radius.cover, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                Text(text)
                    .display(22, weight: 700, width: 80, relativeTo: .title3)
                    .foregroundStyle(Theme.ink3)
                    .padding(Space.l)
            }
            .aspectRatio(3.0 / 4.0, contentMode: .fit)
    }
}
