import AppKit

/// The menu bar item: the latest Image History image and the BarCut mark on a faint pill.
/// It draws in the menu bar's own text colour, so it sits with the icons around it.
enum StatusItemIcon {
    private static let height: CGFloat = 21
    private static let coverSize: CGFloat = 15
    private static let markSize: CGFloat = 15
    /// Equal to the space above and below the cover, so its circle follows the pill's end.
    private static let coverInset = (height - coverSize) / 2
    private static let gap: CGFloat = 7
    private static let markInset: CGFloat = 8

    static func image(latest: CGImage?) -> NSImage {
        let markX = latest == nil ? markInset : coverInset + coverSize + gap
        let size = NSSize(width: markX + markSize + markInset, height: height)
        // AppKit runs this block each time it draws the item, with the appearance of the menu bar
        // it is drawing into. The bar turns light or dark with the wallpaper behind it, and can
        // differ between displays, so the colour is chosen here and not when the image is made.
        let image = NSImage(size: size, flipped: true) { bounds in
            let onDarkBar = NSAppearance.currentDrawing().bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let ink: NSColor = onDarkBar ? .white : NSColor.black.withAlphaComponent(0.85)
            // Black needs less opacity than white to look equally faint.
            ink.withAlphaComponent(onDarkBar ? 0.16 : 0.09).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: height / 2, yRadius: height / 2).fill()
            if let latest {
                drawCover(latest, in: NSRect(x: coverInset, y: coverInset, width: coverSize, height: coverSize), ink: ink)
            }
            drawMark(in: NSRect(x: markX, y: (height - markSize) / 2, width: markSize, height: markSize), ink: ink)
            return true
        }
        image.isTemplate = false
        image.accessibilityDescription = "BarCut"
        return image
    }

    /// Fills the circle with the middle of the image, the way an album cover is cropped.
    private static func drawCover(_ cover: CGImage, in rect: NSRect, ink: NSColor) {
        let side = CGFloat(min(cover.width, cover.height))
        let middle = NSRect(
            x: (CGFloat(cover.width) - side) / 2,
            y: (CGFloat(cover.height) - side) / 2,
            width: side,
            height: side
        )
        let circle = NSBezierPath(ovalIn: rect)
        NSGraphicsContext.saveGraphicsState()
        circle.addClip()
        NSGraphicsContext.current?.imageInterpolation = .high
        NSImage(cgImage: cover, size: NSSize(width: cover.width, height: cover.height))
            .draw(in: rect, from: middle, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()

        // An image close to the menu bar's own tone would otherwise have no edge.
        ink.withAlphaComponent(0.25).setStroke()
        circle.lineWidth = 0.5
        circle.stroke()
    }

    /// The app icon's corner brackets and tilted square, drawn on the icon's 640-unit grid.
    private static func drawMark(in rect: NSRect, ink: NSColor) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.minY)
        context.scaleBy(x: rect.width / 640, y: rect.height / 640)
        context.setStrokeColor(ink.cgColor)
        context.setFillColor(ink.cgColor)

        context.setLineWidth(47)
        context.setLineCap(.round)
        for (cornerX, cornerY) in [(47.0, 47.0), (593.0, 47.0), (47.0, 593.0), (593.0, 593.0)] {
            let inwardX: CGFloat = cornerX < 320 ? 1 : -1
            let inwardY: CGFloat = cornerY < 320 ? 1 : -1
            context.move(to: CGPoint(x: cornerX + 128 * inwardX, y: cornerY))
            context.addArc(
                tangent1End: CGPoint(x: cornerX, y: cornerY),
                tangent2End: CGPoint(x: cornerX, y: cornerY + 128 * inwardY),
                radius: 50
            )
            context.addLine(to: CGPoint(x: cornerX, y: cornerY + 128 * inwardY))
        }
        context.strokePath()

        context.translateBy(x: 320, y: 320)
        context.rotate(by: -8 * .pi / 180)
        context.addPath(CGPath(
            roundedRect: CGRect(x: -131, y: -131, width: 262, height: 262),
            cornerWidth: 58,
            cornerHeight: 58,
            transform: nil
        ))
        context.fillPath()
        context.restoreGState()
    }
}
