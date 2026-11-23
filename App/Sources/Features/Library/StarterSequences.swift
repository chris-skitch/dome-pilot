import Foundation
import DomeProtocol

/// Ready-made sequences offered when the person has none. None of them make the model travel.
enum StarterSequences {
    struct Starter: Identifiable {
        let id: String
        let name: String
        let blurb: String
        let make: () -> SavedSequence
    }

    static var all: [Starter] {
        [
            Starter(id: "greeting", name: String(localized: "Say hello"),
                    blurb: String(localized: "A friendly sound, a shake of the head and a flash on its display.")) {
                SavedSequence(name: String(localized: "Say hello"), steps: [
                    SequenceStep(kind: .sound, value: 9),
                    SequenceStep(kind: .mode, value: ActionMode.shakeHead.rawValue),
                    SequenceStep(kind: .mode, value: ActionMode.shortLCD.rawValue),
                ])
            },
            Starter(id: "lights", name: String(localized: "Light show"),
                    blurb: String(localized: "Front and back lights, then the long display, with happy chirps.")) {
                SavedSequence(name: String(localized: "Light show"), steps: [
                    SequenceStep(kind: .mode, value: ActionMode.frontLED.rawValue),
                    SequenceStep(kind: .mode, value: ActionMode.backLED.rawValue),
                    SequenceStep(kind: .mode, value: ActionMode.longLCD.rawValue),
                    SequenceStep(kind: .sound, value: 8),
                ])
            },
            Starter(id: "answer", name: String(localized: "Say yes"),
                    blurb: String(localized: "A cheerful “Yes!” while its head turns from side to side.")) {
                SavedSequence(name: String(localized: "Say yes"), steps: [
                    SequenceStep(kind: .sound, value: 7),
                    SequenceStep(kind: .mode, value: ActionMode.shakeHead.rawValue),
                ])
            },
        ]
    }
}
