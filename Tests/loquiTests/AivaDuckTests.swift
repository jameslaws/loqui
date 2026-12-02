import CoreAudio
import Foundation
import Testing
@testable import loqui

/// The rest of the Mac goes quieter while she speaks.
@MainActor
struct AivaDuckTests {
    @Test("DUCK-01: Another app's sound fades 15 dB down under her, then smoothly back")
    func otherAppsFadeDownAndBack() {
        // A stand-in app playing a steady 1 kHz test tone, stereo, as the
        // tap hands it over: 512 frames at a time at 48 kHz.
        let rate = 48_000.0, cycle = 512
        var mix = AivaDuckMix(rate: rate)
        var phase = 0.0
        func play(seconds: Double, ducked: Bool) -> [(in: Float, out: Float, level: Double)] {
            var heard: [(in: Float, out: Float, level: Double)] = []
            for _ in 0..<Int(seconds * rate) / cycle {
                var tone = [Float](repeating: 0, count: cycle * 2)
                for f in 0..<cycle {
                    let v = Float(0.5 * sin(phase)); phase += 2 * .pi * 1_000 / rate
                    tone[2 * f] = v; tone[2 * f + 1] = v
                }
                let out = render(&mix, tone, frames: cycle, ducked: ducked)
                heard.append((rms(tone), rms(out), mix.level))
            }
            return heard
        }
        func db(_ cycle: (in: Float, out: Float, level: Double)) -> Double { 20 * log10(Double(cycle.out / cycle.in)) }

        // She starts: down over a quarter second, then held 15 dB down.
        let under = play(seconds: 1, ducked: true)
        #expect(db(under[0]) > -1)
        let tenth = under[Int(0.1 * rate) / cycle]
        #expect(db(tenth) < -3 && db(tenth) > -12)
        for held in under[(Int(0.3 * rate) / cycle)...] { #expect(abs(db(held) - AivaDuckMix.depth) < 0.05) }
        // Smooth: no jump bigger than the fade's own pace in one cycle.
        let pace = 15 * Double(cycle) / (AivaDuckMix.fadeDown * rate) + 0.01
        for (a, b) in zip(under, under.dropFirst()) { #expect(abs(b.level - a.level) <= pace) }

        // She finishes: back up over half a second, then untouched.
        let after = play(seconds: 1, ducked: false)
        #expect(db(after[Int(0.25 * rate) / cycle]) < -3)
        for (a, b) in zip(after, after.dropFirst()) { #expect(b.level >= a.level) }
        #expect(mix.settled)
        for back in after[(Int(0.55 * rate) / cycle)...] { #expect(back.out == back.in) }
    }

    @Test("DUCK-02: The others go down as her first sentence plays and up once she has finished")
    func duckAroundEachReply() async {
        let output = FakeVoiceOutput()
        let ducker = FakeDucker()
        let speaker = AivaSpeaker()
        speaker.output = output
        speaker.ducker = ducker
        let audio = wav((0..<4_800).map { Int16(16_000 * sin(Double($0) * 0.1)) }, rate: 24_000)
        func sentence(_ id: String, _ index: Int, last: Bool) -> AivaSpeech {
            AivaSpeech(id: id, index: index, last: last, text: "Hi.", format: "wav", audio: audio)
        }
        speaker.enqueue(sentence("a", 0, last: false))
        speaker.enqueue(sentence("a", 1, last: true))
        #expect(ducker.calls.isEmpty)
        await speaker.starting?.value
        #expect(ducker.calls == ["duck"])
        output.finish()
        await speaker.starting?.value
        #expect(ducker.calls == ["duck", "duck"])      // still down between her sentences
        output.finish()
        #expect(ducker.calls == ["duck", "duck", "release"])

        // Stopped mid-reply: back up at once.
        speaker.enqueue(sentence("b", 0, last: true))
        await speaker.starting?.value
        speaker.stop(id: "b")
        #expect(ducker.calls.suffix(2) == ["duck", "release"])

        // Her voice can't play: the others are never turned down.
        output.refuses = true
        let before = ducker.calls.filter { $0 == "duck" }.count
        speaker.enqueue(sentence("c", 0, last: true))
        await speaker.starting?.value
        #expect(ducker.calls.filter { $0 == "duck" }.count == before)
    }
}

extension AivaDuckTests {
    @Test("DUCK-03: With a headset, the others' sound plays back, never its microphone; unsure, it doesn't duck")
    func headsetMicrophoneIsNeverPlayed() {
        // A USB headset: the aggregate hands over its microphone first, then the tap.
        #expect(AivaDuckMix.tapBuffer(aggregateInputStreams: 2, deviceInputStreams: 1) == 1)
        #expect(AivaDuckMix.tapBuffer(aggregateInputStreams: 1, deviceInputStreams: 0) == 0)
        // A layout it can't be sure of: no duck at all, so the music plays as it is.
        #expect(AivaDuckMix.tapBuffer(aggregateInputStreams: 2, deviceInputStreams: nil) == nil)
        #expect(AivaDuckMix.tapBuffer(aggregateInputStreams: nil, deviceInputStreams: 1) == nil)
        #expect(AivaDuckMix.tapBuffer(aggregateInputStreams: 1, deviceInputStreams: 1) == nil)
        #expect(AivaDuckMix.tapBuffer(aggregateInputStreams: 3, deviceInputStreams: 1) == nil)

        // The same layout through the mix: the tap's tone comes out, the mic's buzz doesn't.
        let frames = 256
        var microphone = [Float](repeating: 0.9, count: frames)
        var tone = (0..<frames * 2).map { Float(0.25 * sin(Double($0 / 2) * 0.3)) }
        var output = [Float](repeating: 0, count: frames * 2)
        var mix = AivaDuckMix(rate: 48_000)
        microphone.withUnsafeMutableBytes { mic in
            tone.withUnsafeMutableBytes { tap in
                output.withUnsafeMutableBytes { out in
                    let inputs = AudioBufferList.allocate(maximumBuffers: 2)
                    let to = AudioBufferList.allocate(maximumBuffers: 1)
                    defer { free(inputs.unsafeMutablePointer); free(to.unsafeMutablePointer) }
                    inputs[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(mic.count), mData: mic.baseAddress)
                    inputs[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(tap.count), mData: tap.baseAddress)
                    to[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(out.count), mData: out.baseAddress)
                    let pick = AivaDuckMix.tapBuffer(aggregateInputStreams: inputs.count, deviceInputStreams: 1).map { inputs[$0] }
                    mix.render(tap: pick, into: to, frames: frames, ducked: false)
                }
            }
        }
        #expect(output == tone)
    }
}

@MainActor
final class FakeDucker: AivaDucking {
    var calls: [String] = []
    func duck() { calls.append("duck") }
    func release() { calls.append("release") }
}

/// Runs one interleaved stereo cycle through the mix, as the audio thread does.
private func render(_ mix: inout AivaDuckMix, _ input: [Float], frames: Int, ducked: Bool) -> [Float] {
    var input = input
    var output = [Float](repeating: 0, count: frames * 2)
    input.withUnsafeMutableBytes { inBytes in
        output.withUnsafeMutableBytes { outBytes in
            let to = AudioBufferList.allocate(maximumBuffers: 1)
            defer { free(to.unsafeMutablePointer) }
            to[0] = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(outBytes.count), mData: outBytes.baseAddress)
            let tap = AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(inBytes.count), mData: inBytes.baseAddress)
            mix.render(tap: tap, into: to, frames: frames, ducked: ducked)
        }
    }
    return output
}

private func rms(_ samples: [Float]) -> Float {
    (samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)).squareRoot()
}
