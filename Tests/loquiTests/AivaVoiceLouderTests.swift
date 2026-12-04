import AVFoundation
import Foundation
import Testing
@testable import loqui

/// Her voice, louder: what you hear from the speakers, and that every reply
/// still answers `done`.
@MainActor
struct AivaVoiceLouderTests {
    @Test("VOICE-01: A hot sentence never goes over 0 dBFS at the speakers, between samples too")
    func hotClipStaysUnderFullScale() throws {
        // As hot as a sentence can come: a full-scale 6 kHz tone whose peaks
        // fall between samples, then full-scale buzzy speech-like sound.
        let rate = 24_000
        let scale: Double = 0.999 / sin(Double.pi / 4)
        let between = (0..<rate / 2).map { i -> Float in
            let phase: Double = Double(i) * Double.pi / 2 + Double.pi / 4
            return Float(sin(phase) * scale)
        }
        let buzz = (0..<rate / 2).map { i -> Float in
            let t: Double = Double(i) / Double(rate)
            var wave = 0.0
            for h in 1...12 {
                let k = Double(h)
                wave += sin(2 * Double.pi * 140 * k * t) / k
            }
            return Float(max(-1, min(1, wave)))
        }
        let samples: [Int16] = between.map(pcm16) + buzz.map(pcm16)
        let sound = try #require(AivaVoiceSound(audio: wav(samples, rate: rate), format: "wav"))
        // Through her whole chain, as the speakers get it: 48 kHz stereo.
        let heard = try renderThroughEngine(sound, rate: 48_000)
        #expect(heard.allSatisfy { channel in channel.allSatisfy { abs($0) < 1 } })
        let peak = try truePeak(heard, rate: 48_000)
        #expect(peak < 1, "true peak \(20 * log10(peak)) dBFS")
        #expect(20 * log10(peak) > -2, "and it isn't simply turned down")
    }

    @Test("VOICE-02: A quiet sentence comes out the full makeup gain louder")
    func makeupGain() throws {
        let rate = 24_000
        let soft = (0..<rate).map { pcm16(Float(0.03 * sin(Double($0) * 2 * .pi * 220 / Double(rate)))) }   // about -30 dBFS
        let raw = try #require(AivaAudioDecoder.decode(wav(soft, rate: rate), format: "wav"))
        let louder = try #require(AivaVoiceSound(audio: wav(soft, rate: rate), format: "wav"))
        let lift = 20 * log10(rms(louder.channels[0]) / rms(raw.channels[0]))
        #expect(abs(lift - AivaVoiceChain.makeup) < 0.1, "lifted \(lift) dB")
        #expect(AivaVoiceChain.makeup >= 8 && AivaVoiceChain.makeup <= 10)
    }

    @Test("VOICE-03: Her light reads the louder sound you hear, not the server's")
    func lightReadsLouderSound() async throws {
        // A loud half second, then one 24 dB quieter. As sent, the quiet
        // part is at the bottom of her range; louder, it is well up it.
        let rate = 24_000
        let samples = (0..<rate).map { i -> Int16 in
            let amp = i < rate / 2 ? 0.9 : 0.9 * pow(10, -24.0 / 20)
            return pcm16(Float(amp * sin(Double(i) * 2 * .pi * 220 / Double(rate))))
        }
        let audio = wav(samples, rate: rate)
        let sent = try #require(AivaAudioDecoder.decode(audio, format: "wav"))
        #expect(AivaVoiceLevels(rate: sent.rate, channels: sent.channels).level(at: 0.75) < 0.05)

        let output = FakeVoiceOutput()
        let speaker = AivaSpeaker()
        speaker.output = output
        speaker.wantsLevel = { true }
        speaker.enqueue(AivaSpeech(id: "r", index: 0, last: true, text: "Hi.", format: "wav", audio: audio))
        await speaker.starting?.value
        #expect(speaker.measuringSentence)
        output.heard = 0.75
        let quietPart = speaker.level()
        #expect(quietPart > 0.25, "level \(quietPart)")
        #expect(abs(quietPart - AivaVoiceLevels(output.played[0]).level(at: 0.75)) < 1e-9)
        output.heard = 0.25
        #expect(speaker.level() > 0.95)
        output.heard = nil
        #expect(speaker.level() == 0)
        speaker.interrupt()
    }

    @Test("VOICE-04: Finish, stop and failures still answer done, and the speakers are let go")
    func everyReplyAnswersDone() async throws {
        let tone = wav((0..<4_800).map { pcm16(Float(0.5 * sin(Double($0) * 0.1))) }, rate: 24_000)
        func sentence(_ id: String, _ index: Int, last: Bool) -> AivaSpeech {
            AivaSpeech(id: id, index: index, last: last, text: "Hi.", format: "wav", audio: tone)
        }
        let output = FakeVoiceOutput()
        let speaker = AivaSpeaker()
        speaker.output = output
        var done: [String] = []
        var quiet = 0
        speaker.onDone = { id, ok, error in done.append("\(id) \(ok) \(error ?? "-")") }
        speaker.onQuiet = { quiet += 1 }

        // Two sentences in order, each held as her light asks; done after the last.
        var holds: [Int] = []
        speaker.onSentence = { holds.append($0.index); return $0.index == 0 ? 0.3 : 0 }
        speaker.enqueue(sentence("a", 0, last: false))
        speaker.enqueue(sentence("a", 1, last: true))
        await speaker.starting?.value
        #expect(output.holds == [0.3])
        output.finish()
        await speaker.starting?.value
        #expect(holds == [0, 1] && output.holds == [0.3, 0])
        #expect(done.isEmpty && output.closes == 0)
        output.finish()
        #expect(done == ["a true -"])
        #expect(quiet == 1 && output.closes == 1)

        // The server's stop: silenced at once, done, speakers let go.
        speaker.enqueue(sentence("b", 0, last: true))
        await speaker.starting?.value
        speaker.stop(id: "b")
        #expect(done.last == "b false stopped")
        #expect(output.ended == nil && output.closes == 2)

        // Audio that can't be read, and speakers that won't play.
        speaker.enqueue(AivaSpeech(id: "c", index: 0, last: true, text: "Hi.", format: "aac", audio: Data([1, 2, 3])))
        await speaker.starting?.value
        #expect(done.last == "c false couldn't read the audio")
        output.refuses = true
        speaker.enqueue(sentence("d", 0, last: true))
        await speaker.starting?.value
        #expect(done.last == "d false couldn't play the audio")
        #expect(speaker.measuringSentence == false)
        #expect(output.closes == 4)
    }
}

/// Stands in for the speakers: records what plays, and finishes it on cue.
@MainActor
final class FakeVoiceOutput: AivaVoiceOutput {
    var played: [AivaVoiceSound] = []
    var holds: [TimeInterval] = []
    var ended: ((Bool) -> Void)?
    var heard: TimeInterval?
    var refuses = false
    var closes = 0
    /// Her speaker and volume, as last handed over.
    var setting: AivaVoiceSetting?

    func play(_ sound: AivaVoiceSound, after hold: TimeInterval,
              ended: @escaping @MainActor (Bool) -> Void) -> Bool {
        guard !refuses else { return false }
        played.append(sound)
        holds.append(hold)
        self.ended = ended
        return true
    }

    func stop() { ended = nil; heard = nil }
    func close() { stop(); closes += 1 }
    func use(_ setting: AivaVoiceSetting) { self.setting = setting }

    /// The sentence has been heard to the end.
    func finish() {
        let done = ended
        ended = nil
        done?(true)
    }
}

/// Renders a sentence through her engine graph offline, as the speakers get
/// it, at her volume `gain`.
@MainActor
func renderThroughEngine(_ sound: AivaVoiceSound, rate: Double, gain: Float = 1) throws -> [[Float]] {
    let engine = AVAudioEngine(), player = AVAudioPlayerNode()
    let out = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2))
    try engine.enableManualRenderingMode(.offline, format: out, maximumFrameCount: 4096)
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: sound.rate,
                                            channels: AVAudioChannelCount(sound.channels.count)))
    AivaVoiceEngine.connect(player, in: engine, format: format, gain: gain)
    try engine.start()
    defer { engine.stop() }
    player.scheduleBuffer(try #require(AivaVoiceEngine.buffer(sound)))
    player.play()
    let total = Int(Double(sound.frames) / sound.rate * rate) + 4_096
    let chunk = try #require(AVAudioPCMBuffer(pcmFormat: out, frameCapacity: 4_096))
    var result: [[Float]] = [[], []]
    while result[0].count < total {
        _ = try engine.renderOffline(4_096, to: chunk)
        for c in 0..<2 {
            result[c] += UnsafeBufferPointer(start: chunk.floatChannelData![c], count: Int(chunk.frameLength))
        }
    }
    return result
}

/// The highest the sound reaches between samples: upsampled four times by
/// Apple's converter, not by the code under test.
private func truePeak(_ channels: [[Float]], rate: Double) throws -> Float {
    let from = try #require(AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels.count)))
    let to = try #require(AVAudioFormat(standardFormatWithSampleRate: rate * 4, channels: from.channelCount))
    let converter = try #require(AVAudioConverter(from: from, to: to))
    converter.sampleRateConverterQuality = AVAudioQuality.max.rawValue
    let input = try #require(AVAudioPCMBuffer(pcmFormat: from, frameCapacity: AVAudioFrameCount(channels[0].count)))
    input.frameLength = input.frameCapacity
    for (c, channel) in channels.enumerated() { input.floatChannelData![c].update(from: channel, count: channel.count) }
    let output = try #require(AVAudioPCMBuffer(pcmFormat: to, frameCapacity: input.frameLength * 4 + 1_024))
    var given = false
    var error: NSError?
    _ = converter.convert(to: output, error: &error) { _, status in
        if given { status.pointee = .endOfStream; return nil }
        given = true
        status.pointee = .haveData
        return input
    }
    if let error { throw error }
    var peak: Float = 0
    for c in 0..<Int(to.channelCount) {
        for i in 0..<Int(output.frameLength) { peak = max(peak, abs(output.floatChannelData![c][i])) }
    }
    return peak
}

private func rms(_ samples: [Float]) -> Double {
    (samples.reduce(0.0) { $0 + Double($1 * $1) } / Double(samples.count)).squareRoot()
}

func pcm16(_ value: Float) -> Int16 { Int16(max(-1, min(1, value)) * 32_767) }

/// A mono 16-bit WAV file of these samples.
func wav(_ samples: [Int16], rate: Int) -> Data {
    var data = Data()
    func put<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    let bytes = samples.count * 2
    data.append(contentsOf: Array("RIFF".utf8)); put(UInt32(36 + bytes)); data.append(contentsOf: Array("WAVEfmt ".utf8))
    put(UInt32(16)); put(UInt16(1)); put(UInt16(1)); put(UInt32(rate)); put(UInt32(rate * 2)); put(UInt16(2)); put(UInt16(16))
    data.append(contentsOf: Array("data".utf8)); put(UInt32(bytes))
    for sample in samples { put(sample) }
    return data
}
