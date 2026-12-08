import Foundation

/// A face box in one coordinate space (normalized or pixels), top-left origin.
nonisolated struct LensFaceBox: Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double

    init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var isEmpty: Bool { width <= 0 || height <= 0 }

    func scaled(x sx: Double, y sy: Double) -> LensFaceBox {
        LensFaceBox(x: x * sx, y: y * sy, width: width * sx, height: height * sy)
    }

    func intersection(_ other: LensFaceBox) -> LensFaceBox? {
        let left = max(x, other.x), top = max(y, other.y)
        let right = min(maxX, other.maxX), bottom = min(maxY, other.maxY)
        guard right > left, bottom > top else { return nil }
        return LensFaceBox(x: left, y: top, width: right - left, height: bottom - top)
    }
}

/// Which face the Lens capture follows, and which faces are background.
///
/// - The MAIN face is the largest box (widest; ties go to the larger area, then the first).
/// - Another face narrower than 50% of the main face is far away: IGNORED
///   (doesn't block the capture; it is painted over in the photo sent to Lens).
/// - A face of comparable size (>= 50% of the main width) is a second person
///   in front of the camera: it still blocks ("Only one person in the frame").
nonisolated enum LensFaceChoice {
    static let ignoreBelowWidthRatio = 0.5
    /// Ignored boxes grow by this fraction (total, centred) before masking: hair and ears.
    static let maskInflate = 0.25
    /// Flat neutral gray painted over ignored faces (0...1, RGB).
    static let maskGray = 0.5

    struct Choice: Equatable, Sendable {
        /// Index of the main face in the input, nil when there are no faces.
        var main: Int?
        /// Comparable-size other faces (block the capture).
        var blocking: [Int] = []
        /// Small, far faces (ignored; masked in the crop).
        var ignored: [Int] = []

        /// People in front of the camera: the main face plus comparable ones.
        var peopleCount: Int { main == nil ? 0 : 1 + blocking.count }
    }

    static func choose(_ boxes: [LensFaceBox]) -> Choice {
        var choice = Choice()
        var best: Int?
        for (i, box) in boxes.enumerated() where !box.isEmpty {
            guard let current = best else { best = i; continue }
            let b = boxes[current]
            if box.width > b.width || (box.width == b.width && box.width * box.height > b.width * b.height) {
                best = i
            }
        }
        guard let main = best else { return choice }
        choice.main = main
        let mainWidth = boxes[main].width
        for (i, box) in boxes.enumerated() where i != main && !box.isEmpty {
            if box.width < mainWidth * ignoreBelowWidthRatio {
                choice.ignored.append(i)
            } else {
                choice.blocking.append(i)
            }
        }
        return choice
    }

    /// The box grown by `maskInflate` in total, about its centre.
    static func inflated(_ box: LensFaceBox, by fraction: Double = maskInflate) -> LensFaceBox {
        let dw = box.width * fraction / 2, dh = box.height * fraction / 2
        return LensFaceBox(x: box.x - dw, y: box.y - dh, width: box.width + 2 * dw, height: box.height + 2 * dh)
    }

    /// Rectangles to paint gray in the crop, in crop-local pixels (top-left
    /// origin): each ignored face box (image pixels) inflated, clipped to the
    /// crop; faces outside the crop are dropped.
    static func maskRects(ignored: [LensFaceBox], crop: LensFaceBox) -> [LensFaceBox] {
        ignored.compactMap { face in
            guard !face.isEmpty, let clipped = inflated(face).intersection(crop) else { return nil }
            return LensFaceBox(x: clipped.x - crop.x, y: clipped.y - crop.y, width: clipped.width, height: clipped.height)
        }
    }
}
