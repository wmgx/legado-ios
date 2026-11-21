import Foundation
import XCTest
@testable import LegadoCore

final class SpeechVoiceDisplayNameTests: XCTestCase {
    func testUsesMatchingChineseVoiceName() throws {
        let voice = try JSONDecoder().decode(HttpTTSVoice.self, from: Data(#"{"name":"voice-1","displayName":"云希"}"#.utf8))
        let engine = HttpTTS(id: 1, name: "Home TTS")
        XCTAssertEqual(engine.voiceDisplayName(voice: voice.id, voices: [voice]), "云希 · Home TTS")
    }

    func testUsesServiceNameWhenVoiceHasNoChineseName() throws {
        let voice = try JSONDecoder().decode(HttpTTSVoice.self, from: Data(#"{"name":"voice-1","displayName":"Voice One"}"#.utf8))
        let engine = HttpTTS(id: 1, name: "Home TTS")
        XCTAssertEqual(engine.voiceDisplayName(voice: voice.id, voices: [voice]), "Home TTS")
    }
}
