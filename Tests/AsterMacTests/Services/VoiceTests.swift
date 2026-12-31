import Foundation
import Testing
@testable import AsterMac

@Suite struct DictationMachineTests {
    /// Feeds pieces of 0.1 s and returns the first decision that is not `go`, with its moment.
    private func run(_ machine: inout DictationMachine, voice: Bool, seconds: Double) -> (DictationMachine.Decision, Double)? {
        for step in 0..<Int((seconds * 10).rounded()) {
            let decision = machine.heard(voice: voice, seconds: 0.1)
            if decision != .go { return (decision, Double(step + 1) / 10) }
        }
        return nil
    }
    @Test func endsAfterAPause() throws {
        var machine = DictationMachine(mode: .handsFree)
        #expect(run(&machine, voice: true, seconds: 2) == nil)
        #expect(machine.recognized("hola") && !machine.recognized(" hola ") && !machine.recognized(""))
        #expect(run(&machine, voice: true, seconds: 1) == nil)
        let (decision, moment) = try #require(run(&machine, voice: false, seconds: 5))
        #expect(decision == .finish && moment <= 1.3)
    }
    @Test func aShortPauseDoesNotCutTheSentence() {
        var machine = DictationMachine(mode: .handsFree)
        _ = machine.recognized("uno")
        #expect(run(&machine, voice: false, seconds: 1) == nil)
        _ = machine.recognized("uno dos")
        #expect(run(&machine, voice: false, seconds: 1) == nil)
    }
    @Test func constantNoiseDoesNotKeepItOpen() {
        var machine = DictationMachine(mode: .handsFree)
        _ = machine.recognized("uno")
        #expect(run(&machine, voice: true, seconds: 10)?.0 == .finish)
    }
    @Test func nobodySpeaking() {
        var machine = DictationMachine(mode: .handsFree)
        #expect(run(&machine, voice: false, seconds: 20)?.0 == .abandon)
    }
    @Test func holdingLastsUntilReleasedOrTheLimit() {
        var machine = DictationMachine(mode: .holding)
        _ = machine.recognized("uno")
        #expect(run(&machine, voice: false, seconds: 290) == nil)
        #expect(run(&machine, voice: false, seconds: 20)?.0 == .finish)
    }
}

@Suite struct VoiceActivityTests {
    private func heard(_ level: Float, times: Int = 1, _ activity: inout VoiceActivity) -> Bool { (0..<times).map { _ in activity.isVoice(level: level) }.last ?? false }
    @Test func learnsTheNoiseOfTheRoom() {
        var activity = VoiceActivity()
        let fan = heard(-38, times: 400, &activity), voice = heard(-18, &activity), softer = heard(-28, &activity), after = heard(-38, times: 5, &activity)
        #expect(!fan && voice && !after)
        #expect(softer, "Once speaking, a softer syllable still counts")
    }
    @Test func silenceIsNeverAVoice() {
        var activity = VoiceActivity()
        let quiet = heard(-90, times: 100, &activity), breath = heard(-65, &activity)
        #expect(!quiet && !breath)
    }
    @Test func theMeterStaysInRange() { #expect(VoiceActivity.meter(-90) == 0 && VoiceActivity.meter(0) == 1 && VoiceActivity.meter(-30) > 0.4) }
}

@Suite struct RestartingTranscriptTests {
    @Test func keepsWhatTheRecogniserForgets() {
        var transcript = RestartingTranscript()
        #expect(transcript.update("Mañana tengo") == "Mañana tengo")
        #expect(transcript.update("Mañana tengo una reunión") == "Mañana tengo una reunión")
        #expect(transcript.update("Avisa") == "Mañana tengo una reunión Avisa")
        #expect(transcript.update("Avisa a Ana") == "Mañana tengo una reunión Avisa a Ana")
    }
    @Test func correctionsAreNotRestarts() {
        var transcript = RestartingTranscript()
        _ = transcript.update("Compra pan y leche")
        #expect(transcript.update("Compra pan") == "Compra pan")
        #expect(transcript.update("Compro pan y leche fresca") == "Compro pan y leche fresca")
        #expect(transcript.update("") == "")
    }
}

@Suite struct SentenceQueueTests {
    private func all(_ text: String, step: Int) -> [String] {
        var queue = SentenceQueue(), result: [String] = [], rest = Substring(text)
        while !rest.isEmpty { result += queue.add(String(rest.prefix(step))); rest = rest.dropFirst(step) }
        return result + queue.finish()
    }
    @Test(arguments: [1, 3, 1000]) func doesNotDependOnHowTheTextArrives(_ step: Int) {
        let text = "# Resumen\nHola, **Ana**. El Sr. Pérez llega a las 3.30 p. ej. mañana. ¿Vienes?\n\n1. Uno\n2. Dos: tres\n```swift\nlet x = 1. \n```\n| a | b |\n|---|---|\nMira [esto](https://x.example/a) o https://www.example.com/largo?x=1 🎉\nfin"
        #expect(all(text, step: step) == ["Resumen", "Hola, Ana.", "El Sr. Pérez llega a las 3.30 p. ej. mañana.", "¿Vienes?", "Uno", "Dos:", "tres", "Mira esto o example.com", "fin"])
    }
    @Test func speaksAsSoonAsASentenceEnds() {
        var queue = SentenceQueue()
        #expect(queue.add("Hola a todos.").isEmpty, "It may still be 3.5 or a domain")
        #expect(queue.add(" Empe") == ["Hola a todos."])
    }
    @Test func anOpenFenceIsNeverRead() { #expect(all("```\nrm x\ny", step: 2).isEmpty) }
    @Test func inlineCodeAtTheStartIsRead() { #expect(all("`x` vale dos. Y ya", step: 1) == ["x vale dos.", "Y ya"]) }
}

@Suite struct HoldDetectorTests {
    @Test func aPress() {
        var keys = HoldDetector()
        #expect(keys.down() == .pressed && keys.down() == nil)
        #expect(keys.up() == .released(wasHeld: false) && keys.up() == nil)
        #expect(keys.waited(for: 1) == nil)
    }
    @Test func aHold() {
        var keys = HoldDetector()
        _ = keys.down()
        #expect(keys.waited(for: keys.press) == .held && keys.waited(for: keys.press) == nil)
        #expect(keys.up() == .released(wasHeld: true))
    }
    @Test func theTimerOfAnEarlierPressDoesNothing() {
        var keys = HoldDetector()
        _ = keys.down(); let first = keys.press; _ = keys.up(); _ = keys.down()
        #expect(keys.waited(for: first) == nil && keys.waited(for: keys.press) == .held)
    }
}
