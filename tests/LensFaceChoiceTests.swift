import Foundation

@main
struct LensFaceChoiceTests {
    static func main() {
        typealias C = LensFaceChoice
        var count = 0
        func check(_ condition: Bool, _ message: String) {
            precondition(condition, message)
            count += 1
        }
        func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) -> LensFaceBox {
            LensFaceBox(x: x, y: y, width: w, height: h)
        }

        // No faces.
        var c = C.choose([])
        check(c.main == nil && c.peopleCount == 0 && c.ignored.isEmpty && c.blocking.isEmpty, "no faces")

        // One face.
        c = C.choose([box(0.3, 0.2, 0.4, 0.5)])
        check(c.main == 0 && c.peopleCount == 1, "single face")

        // Main = largest box, whatever the order; a far background face is ignored.
        c = C.choose([box(0.05, 0.05, 0.08, 0.1), box(0.3, 0.2, 0.4, 0.5)])
        check(c.main == 1, "largest is main")
        check(c.ignored == [0] && c.blocking.isEmpty && c.peopleCount == 1, "small far face ignored")

        // Just under half the main width: ignored. Exactly half or more: blocks.
        c = C.choose([box(0.1, 0.1, 0.4, 0.5), box(0.6, 0.1, 0.199, 0.25)])
        check(c.ignored == [1] && c.peopleCount == 1, "49.75% ignored")
        c = C.choose([box(0.1, 0.1, 0.4, 0.5), box(0.6, 0.1, 0.2, 0.25)])
        check(c.blocking == [1] && c.peopleCount == 2, "50% blocks")
        c = C.choose([box(0.0, 0.1, 0.35, 0.4), box(0.5, 0.1, 0.4, 0.5)])
        check(c.main == 1 && c.blocking == [0] && c.peopleCount == 2, "comparable second person blocks")

        // Several: one comparable, two far.
        c = C.choose([box(0, 0, 0.1, 0.1), box(0.3, 0.3, 0.5, 0.6), box(0.8, 0, 0.3, 0.3), box(0.9, 0.9, 0.05, 0.05)])
        check(c.main == 1 && c.blocking == [2] && c.ignored == [0, 3] && c.peopleCount == 2, "mixed")

        // Equal widths: the larger area wins, then the first.
        c = C.choose([box(0, 0, 0.3, 0.3), box(0.5, 0, 0.3, 0.4)])
        check(c.main == 1 && c.blocking == [0], "tie by area")
        c = C.choose([box(0, 0, 0.3, 0.3), box(0.5, 0, 0.3, 0.3)])
        check(c.main == 0, "full tie keeps first")
        // Empty boxes never become main and are not counted.
        c = C.choose([box(0, 0, 0, 0), box(0.2, 0.2, 0.3, 0.3)])
        check(c.main == 1 && c.peopleCount == 1 && c.ignored.isEmpty, "empty box skipped")

        // Inflate 25% about the centre.
        let inflated = C.inflated(box(100, 100, 40, 80))
        check(inflated == box(95, 90, 50, 100), "inflate 25%")

        // Masks: crop-local, inflated, clipped; outside faces dropped.
        let crop = box(200, 100, 400, 500)
        let masks = C.maskRects(ignored: [
            box(250, 150, 40, 40),   // inside -> (245,145,50,50) -> local (45,45,50,50)
            box(580, 90, 40, 40),    // overlaps the right/top edge -> clipped
            box(10, 10, 30, 30),     // outside
            box(300, 300, 0, 0)      // empty
        ], crop: crop)
        check(masks.count == 2, "two masks")
        check(masks[0] == box(45, 45, 50, 50), "inside mask")
        // (575, 85, 50, 50) ∩ crop (200..600, 100..600) = (575,100,25,35) -> local (375,0,25,35)
        check(masks[1] == box(375, 0, 25, 35), "clipped mask")
        check(masks.allSatisfy { $0.x >= 0 && $0.y >= 0 && $0.maxX <= crop.width && $0.maxY <= crop.height }, "inside crop")
        check(C.maskRects(ignored: [], crop: crop).isEmpty, "no ignored, no masks")

        // Normalized -> pixel scaling.
        let scaled = box(0.5, 0.25, 0.1, 0.2).scaled(x: 1000, y: 2000)
        func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 1e-9 }
        check(near(scaled.x, 500) && near(scaled.y, 500) && near(scaled.width, 100) && near(scaled.height, 400), "scale")
        check(box(0, 0, 10, 10).intersection(box(20, 20, 5, 5)) == nil, "no intersection")
        check(C.maskGray > 0.3 && C.maskGray < 0.7, "neutral gray")

        // Upload outcome (8 Dec: all five angles mandatory, nothing optional).
        typealias O = LensUploadOutcome
        let all5 = ["straight", "slight_left", "more_left", "slight_right", "more_right"]
        var o = O.evaluate(sentPoses: all5, accepted: 5, failed: [])
        check(o.isSuccess && o.headline == "Enrolled", "all five accepted")
        // A refused side view is now a required refusal: partial, Record again.
        o = O.evaluate(sentPoses: all5, accepted: 4, needsRetake: false,
                       failed: [(pose: "more_left", reason: "No face found.")])
        check(!o.isSuccess && o.optionalRefused.isEmpty, "side view refused = partial")
        check(o.requiredRefused.map(\.title) == ["More left"], "side view listed as required")
        check(o.partialExplanation.contains("all five photos"), "needs all five")
        check(o.partialExplanation.contains("Tap Record again"), "says Record again restarts")
        // Required angles refused: guided order, plain headline.
        o = O.evaluate(sentPoses: all5, accepted: 3, needsRetake: false,
                       failed: [(pose: "slight_right", reason: "Too blurred."), (pose: "straight", reason: "Face too small.")])
        check(!o.isSuccess, "required refused = partial")
        check(o.requiredRefused.map(\.title) == ["Straight", "Slight right"], "required order")
        check(o.headline == "Only 3 of 5 photos were accepted", "headline")
        check(o.partialExplanation.contains("straight, slight right photos"), "names the refused angles")
        // Fewer than five accepted, nothing listed: partial.
        o = O.evaluate(sentPoses: all5, accepted: 4, failed: [])
        check(!o.isSuccess && o.requiredRefused.isEmpty, "too few accepted")
        // Only three sent (old required-only session): not enough.
        o = O.evaluate(sentPoses: ["straight", "slight_left", "slight_right"], accepted: 3, failed: [])
        check(!o.isSuccess, "three photos no longer enough")
        // Server needsRetake with no refusals: partial.
        o = O.evaluate(sentPoses: all5, accepted: 5, needsRetake: true, failed: [])
        check(!o.isSuccess, "needsRetake honoured")
        // Unknown pose refusal counts as required; blank reason gets a sentence.
        o = O.evaluate(sentPoses: all5, accepted: 4, failed: [(pose: nil, reason: "  ")])
        check(!o.isSuccess && o.requiredRefused.first?.title == "Photo" && !(o.requiredRefused.first?.reason.isEmpty ?? true), "unknown pose")
        check(O.optionalPoses.isEmpty && O.requiredPoses.count == 5 && O.minAccepted == 5, "all five mandatory")

        print("Lens face choice + upload outcome (\(count) checks): main face, ignored background faces, crop masks, partial vs optional: passed")
    }
}
