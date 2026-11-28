import SwiftUI

/// SwiftUI rendering of the Meterly mark, sized by its frame.
struct BrandMark: View {
    var ink: Color = Theme.tPrimary
    var accent: Color = Color(nsColor: BrandMarkGeometry.accent)

    var body: some View {
        Canvas { context, size in
            let (transform, scale) = BrandMarkGeometry.fit(into: CGRect(origin: .zero, size: size))
            context.stroke(Path(BrandMarkGeometry.letter).applying(transform), with: .color(ink),
                           style: StrokeStyle(lineWidth: BrandMarkGeometry.strokeWidth * scale,
                                              lineCap: .round, lineJoin: .round))
            context.stroke(Path(BrandMarkGeometry.needles).applying(transform), with: .color(accent),
                           style: StrokeStyle(lineWidth: BrandMarkGeometry.needleWidth * scale, lineCap: .round))
            for pivot in BrandMarkGeometry.pivots {
                let center = pivot.applying(transform)
                let radius = BrandMarkGeometry.pivotRadius * scale
                context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                                    width: radius * 2, height: radius * 2)),
                             with: .color(accent))
            }
        }
        .aspectRatio(BrandMarkGeometry.bounds.width / BrandMarkGeometry.bounds.height, contentMode: .fit)
        .accessibilityHidden(true)
    }
}
