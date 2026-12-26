import PencilKit
import UIKit

/// Circled ink as a picture a model can read.
enum SolveInk {
    static func pictures(of pieces: [PKDrawing]) async -> [Data] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { continuation.resume(returning: pieces.compactMap(png)) }
        }
    }

    /// Every pen's ink in black on white, so that pale colours read too. The highlighter is left out unless it is all there is.
    static func png(of drawing: PKDrawing) -> Data? {
        let pens = drawing.strokes.filter { $0.ink.inkType != .marker }
        let strokes = (pens.isEmpty ? drawing.strokes : pens).map {
            PKStroke(ink: PKInk(.pen, color: .black), path: $0.path, transform: $0.transform, mask: $0.mask)
        }
        let dark = PKDrawing(strokes: strokes), bounds = dark.bounds
        guard !strokes.isEmpty, !bounds.isNull, bounds.width > 0 || bounds.height > 0 else { return nil }
        let frame = bounds.insetBy(dx: -24, dy: -24)
        // Small writing needs at least a pixel to a point, however much was circled.
        let side = max(frame.width, frame.height), scale = min(max(1600 / side, 1), 3, 4096 / side)
        var ink: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent { ink = dark.image(from: frame, scale: scale) }
        guard let ink else { return nil }
        let format = UIGraphicsImageRendererFormat(scale: scale, opaque: true)
        return UIGraphicsImageRenderer(size: frame.size, format: format).pngData { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: frame.size))
            ink.draw(in: CGRect(origin: .zero, size: frame.size))
        }
    }
}
