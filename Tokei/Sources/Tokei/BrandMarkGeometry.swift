import AppKit

/// The Meterly mark: a lowercase m whose two arches are half dials.
/// Coordinates are the units of design/app-icon.svg (y grows downwards) so the in-app mark,
/// the menu bar glyph and the app icon stay the same drawing.
enum BrandMarkGeometry {
    /// Glyph bounds on the 1024-unit icon artboard, round stroke caps included.
    static let bounds = CGRect(x: 236, y: 379, width: 552, height: 383)
    static let strokeWidth: CGFloat = 92
    static let needleWidth: CGFloat = 38
    static let pivotRadius: CGFloat = 28
    static let accent = NSColor(srgbRed: 0.910, green: 0.380, blue: 0.235, alpha: 1)

    static let letter: CGPath = {
        let path = CGMutablePath()
        for (stem, center) in [(CGFloat(282), CGFloat(397)), (512, 627)] {
            path.move(to: CGPoint(x: stem, y: 716))
            path.addLine(to: CGPoint(x: stem, y: 540))
            // Increasing angle from pi to 2pi runs over the top in y-down coordinates.
            path.addArc(center: CGPoint(x: center, y: 540), radius: 115,
                        startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
            path.addLine(to: CGPoint(x: center + 115, y: 716))
        }
        return path
    }()

    static let pivots = [CGPoint(x: 397, y: 566), CGPoint(x: 627, y: 566)]

    static let needles: CGPath = {
        let path = CGMutablePath()
        for (pivot, tip) in zip(pivots, [CGPoint(x: 430, y: 512), CGPoint(x: 666, y: 546)]) {
            path.move(to: pivot)
            path.addLine(to: tip)
        }
        return path
    }()

    /// Aspect-fits the glyph into `rect`, which must use y-down coordinates.
    static func fit(into rect: CGRect) -> (transform: CGAffineTransform, scale: CGFloat) {
        let scale = min(rect.width / bounds.width, rect.height / bounds.height)
        let transform = CGAffineTransform(translationX: rect.midX - bounds.midX * scale,
                                          y: rect.midY - bounds.midY * scale)
            .scaledBy(x: scale, y: scale)
        return (transform, scale)
    }

    /// Draws into a y-down Core Graphics context.
    static func draw(in rect: CGRect, context: CGContext, ink: CGColor, accent: CGColor) {
        let (transform, scale) = fit(into: rect)
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)

        var t = transform
        if let letterPath = letter.copy(using: &t) {
            context.setStrokeColor(ink)
            context.setLineWidth(strokeWidth * scale)
            context.addPath(letterPath)
            context.strokePath()
        }
        if let needlePath = needles.copy(using: &t) {
            context.setStrokeColor(accent)
            context.setLineWidth(needleWidth * scale)
            context.addPath(needlePath)
            context.strokePath()
        }
        context.setFillColor(accent)
        for pivot in pivots {
            let center = pivot.applying(transform)
            let radius = pivotRadius * scale
            context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                           width: radius * 2, height: radius * 2))
        }
        context.restoreGState()
    }
}
