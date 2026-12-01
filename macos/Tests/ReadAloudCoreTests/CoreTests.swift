import Carbon.HIToolbox
import XCTest
@testable import ReadAloud
@testable import ReadAloudCore

final class CoreTests: XCTestCase {
    /// Tokens must match shared/kokoro/kokoro_reference.json exactly (same rule as the Windows app).
    func testKokoroParity() throws {
        let paths = try ModelLocator.find()
        let refURL = URL(fileURLWithPath: paths.vocab).deletingLastPathComponent().appendingPathComponent("kokoro_reference.json")
        let ref = try JSONSerialization.jsonObject(with: Data(contentsOf: refURL)) as! [[String: Any]]
        let k = try ModelLocator.createEngine(.kokoro, paths: paths) as! KokoroEngine
        for item in ref {
            let ph = k.phonemize(item["text"] as! String)
            XCTAssertEqual(ph, item["phonemes"] as? String)
            XCTAssertEqual(k.tokenize(ph), (item["tokens"] as! [Int]).map(Int64.init))
        }
    }

    func testSynthesizesAudio() throws {
        for kind in VoiceKind.allCases {
            let e = try ModelLocator.createEngine(kind)
            let audio = try e.synthesize("Hello there.")
            XCTAssertGreaterThan(Double(audio.count) / Double(e.sampleRate), 0.5, "\(kind)")
        }
    }

    func testSentenceSplitting() {
        XCTAssertEqual(TextSplitter.sentences("Dr. Smith came. He sat down!  Then\n\nNew para."),
                       ["Dr. Smith came.", "He sat down!", "Then", "New para."])
        let s = TextSplitter.forStreaming("Modern speech synthesis runs entirely on your own computer, so nothing you read is sent to the cloud.")
        XCTAssertEqual(s.first, "Modern speech synthesis runs entirely on your own computer,")
        XCTAssertTrue(TextSplitter.endsSentence("Done."))
        XCTAssertFalse(TextSplitter.endsSentence("and so,"))
    }

    func testSplitPhonemesRespectsLimit() {
        let long = Array(repeating: "ðə kwɪk bɹaʊn fɑks,", count: 60).joined(separator: " ")
        for part in KokoroEngine.splitPhonemes(long, max: 510) { XCTAssertLessThanOrEqual(part.unicodeScalars.count, 510) }
    }

    func testHotkeyRules() {
        func worst(_ c: KeyCombo) -> HotkeyConflicts.Severity {
            HotkeyConflicts.check(c, current: c).map(\.severity).max() ?? .ok
        }
        XCTAssertEqual(worst(KeyCombo(keyCode: UInt32(kVK_ANSI_R), modifiers: 0)), .error)
        XCTAssertEqual(worst(KeyCombo(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(shiftKey))), .error)
        XCTAssertEqual(worst(KeyCombo(keyCode: UInt32(kVK_Tab), modifiers: UInt32(cmdKey))), .error)
        XCTAssertEqual(worst(KeyCombo(keyCode: UInt32(kVK_ANSI_C), modifiers: UInt32(cmdKey))), .warning)
        XCTAssertEqual(worst(.default), .ok)
        XCTAssertEqual(KeyCombo.default.display, "⌃⌥R")
    }

    func testSettingsRoundTrip() throws {
        var s = Settings()
        s.voice = .piper
        s.speed = 1.25
        let d = try JSONEncoder().encode(s)
        XCTAssertEqual(try JSONDecoder().decode(Settings.self, from: d), s)
    }
}
