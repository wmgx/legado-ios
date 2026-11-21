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

    func testCleansVoiceServiceName() {
        let engine = HttpTTS(id: 1, name: "🌈 Home TTS（云希 / 晓晓） ")
        XCTAssertEqual(engine.voiceServiceDisplayName, "Home TTS")
        let numbered = HttpTTS(id: 3, name: " 2．阿里云语音")
        XCTAssertEqual(numbered.voiceServiceDisplayName, "阿里云语音")
        XCTAssertEqual(numbered.name, " 2．阿里云语音")
        XCTAssertEqual(HttpTTS(id: 4, name: "1.百度").voiceServiceDisplayName, "百度")
        XCTAssertEqual(HttpTTS(id: 2, name: String(repeating: "名", count: 30)).voiceServiceDisplayName.count, 28)
    }

    func testBookVoiceConfigRoundTripsAndReadsOldJSON() throws {
        var config = try JSONDecoder().decode(BookReadConfig.self, from: Data(#"{"ttsEngine":"123"}"#.utf8))
        XCTAssertNil(config.ttsVoice)
        XCTAssertEqual(config.ttsEngine, "123")
        config.ttsVoice = "zh-CN-XiaoxiaoNeural"
        let encoded = try JSONEncoder().encode(config)
        XCTAssertEqual(try JSONDecoder().decode(BookReadConfig.self, from: encoded), config)
    }
}
