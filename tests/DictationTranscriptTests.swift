import Foundation

/// Not Booking "Record" (MMS-279): Airix partial + segment events become the
/// field text; the last words without a final sentence are kept.
@main
struct DictationTranscriptTests {
    static func main() {
        var t = DictationTranscript()
        precondition(t.isEmpty)
        precondition(t.apply(["type": "partial", "speaker": "customer", "text": "Client site"]))
        precondition(t.text == "Client site")
        precondition(!t.apply(["type": "partial", "text": "Client site"]))
        precondition(t.apply(["type": "segment", "segment": ["id": "1", "text": "Client site-ku late-aa vandhaanga."]]))
        precondition(t.text == "Client site-ku late-aa vandhaanga.")
        t.apply(["type": "partial", "text": "Cab driver   rude"])
        precondition(t.text == "Client site-ku late-aa vandhaanga. Cab driver rude")
        precondition(!t.apply(["type": "agent", "state": "thinking"]))
        t.finish()
        precondition(t.text == "Client site-ku late-aa vandhaanga. Cab driver rude")

        precondition(DictationTranscript.appending("pickup venum", to: "") == "pickup venum")
        precondition(DictationTranscript.appending("pickup venum", to: "Cab late. ") == "Cab late. pickup venum")
        precondition(DictationTranscript.appending("  ", to: "Cab late") == "Cab late")
        precondition(DictationTranscript.appending("abcdef", to: "xyz", limit: 6) == "xyz ab")
        print("DictationTranscriptTests: all checks passed")
    }
}
