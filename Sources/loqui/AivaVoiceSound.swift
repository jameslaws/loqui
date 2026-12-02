import Accelerate
import AudioToolbox
import Foundation

// MARK: - One sentence, decoded and made louder

/// One sentence of her voice as it plays: decoded, then made louder by
/// `AivaVoiceChain`. Samples at the sentence's own rate, one array per channel.
struct AivaVoiceSound: Sendable {
    let rate: Double
    let channels: [[Float]]

    var frames: Int { channels.first?.count ?? 0 }

    init(rate: Double, channels: [[Float]]) {
        self.rate = rate
        self.channels = channels
    }

    /// Decodes the sentence and makes it louder; nil when it can't be read.
    init?(audio: Data, format: String) {
        guard let decoded = AivaAudioDecoder.decode(audio, format: format) else { return nil }
        self.init(rate: decoded.rate, channels: AivaVoiceChain.louder(decoded.channels, rate: decoded.rate))
    }
}

/// How her voice is made louder than the server sends it: makeup gain lifts
/// the whole sentence, and a limiter that looks ahead turns down each loud
/// word just enough to keep every peak, between the samples too, under the
/// ceiling. Her soft words come up the full amount; her loud ones as far as
/// the ceiling allows. No sample clips at the speakers.
enum AivaVoiceChain {
    /// Added to the whole sentence, in decibels.
    static let makeup = 9.0
    /// The highest she may reach, in dB true peak (between samples too).
    static let ceiling = -1.0
    /// The limiter starts turning down this long before a peak...
    static let lookahead: TimeInterval = 0.005
    /// ...and lets go over about this long after it.
    static let release: TimeInterval = 0.04

    /// The sentence, louder. Every channel gets the same gain, so her voice
    /// stays where it was between the speakers.
    static func louder(_ input: [[Float]], rate: Double) -> [[Float]] {
        guard let first = input.first, !first.isEmpty, rate > 0 else { return input }
        let gain = Float(pow(10, makeup / 20))
        return limit(input.map { vDSP.multiply(gain, $0) }, rate: rate)
    }

    // MARK: True-peak limiter

    private static func limit(_ input: [[Float]], rate: Double) -> [[Float]] {
        let count = input[0].count
        let most = Float(pow(10, ceiling / 20))
        // The most each sample may be turned up and stay under the ceiling,
        // judged on the peaks between it and its neighbours.
        let peaks = truePeaks(input)
        var allowed = [Float](repeating: 1, count: count)
        for n in 0..<count {
            let here = min(1, most / max(peaks[n], 1e-9))
            let before = n > 0 ? min(1, most / max(peaks[n - 1], 1e-9)) : 1
            allowed[n] = min(here, before)
        }
        // Look ahead: the lowest gain in each window, then a smooth ramp to
        // it. The ramp never rises above what any sample in reach allows.
        // Past the end there's silence, which allows full gain.
        let reach = max(1, Int(lookahead * rate))
        let lowest = slidingMinimum(allowed + [Float](repeating: 1, count: reach), window: reach)
        var sums = [Double](repeating: 0, count: lowest.count + 1)
        for n in lowest.indices { sums[n + 1] = sums[n] + Double(lowest[n]) }
        let r = exp(-1 / (release * rate))
        var gains = [Float](repeating: 1, count: count)
        var previous = 1.0
        for n in 0..<count {
            let ramp = (sums[n + reach] - sums[n]) / Double(reach)
            let gain = ramp < previous ? ramp : previous + (ramp - previous) * (1 - r)
            gains[n] = Float(gain)
            previous = gain
        }
        var output = input.map { vDSP.multiply($0, gains) }
        // A last check: the ramp keeps her under the ceiling, but if rounding
        // ever left a peak above it, turn the whole sentence down to fit.
        let top = truePeaks(output).max() ?? 0
        if top > most {
            let scale = most / top * 0.999
            output = output.map { vDSP.multiply(scale, $0) }
        }
        return output
    }

    /// For each sample, the highest the sound reaches from it to the next
    /// sample, read four times between samples, across every channel.
    static func truePeaks(_ channels: [[Float]]) -> [Float] {
        let count = channels.first?.count ?? 0
        var peaks = loudest(channels)
        guard count > 0 else { return peaks }
        for channel in channels {
            let padded = [Float](repeating: 0, count: Interpolator.before) + channel
                + [Float](repeating: 0, count: Interpolator.after)
            for phase in Interpolator.phases {
                var between = [Float](repeating: 0, count: count)
                vDSP_conv(padded, 1, phase, 1, &between, 1, vDSP_Length(count), vDSP_Length(phase.count))
                vDSP.absolute(between, result: &between)
                peaks = vDSP.maximum(peaks, between)
            }
        }
        return peaks
    }

    /// The loudest channel at each sample, as a positive number.
    private static func loudest(_ channels: [[Float]]) -> [Float] {
        var peak = vDSP.absolute(channels[0])
        for channel in channels.dropFirst() { peak = vDSP.maximum(peak, vDSP.absolute(channel)) }
        return peak
    }

    /// The smallest value in each window of `window` samples ending at that sample.
    private static func slidingMinimum(_ values: [Float], window: Int) -> [Float] {
        var result = [Float](repeating: 0, count: values.count)
        var kept: [Int] = []           // indexes whose values rise from front to back
        var front = 0
        for n in values.indices {
            while kept.count > front, values[kept[kept.count - 1]] >= values[n] { kept.removeLast() }
            kept.append(n)
            if kept[front] <= n - window { front += 1 }
            result[n] = values[kept[front]]
        }
        return result
    }

    /// Reads the sound a quarter, half and three quarters of the way to the
    /// next sample: a windowed sinc 16 samples long.
    private enum Interpolator {
        static let before = 7, after = 8
        static let phases: [[Float]] = [0.25, 0.5, 0.75].map { fraction in
            (0..<(before + after + 1)).map { tap in
                let t = fraction - Double(tap - before)
                let sinc = sin(Double.pi * t) / (Double.pi * t)
                let window = 0.5 * (1 + cos(Double.pi * t / Double(after)))
                return Float(sinc * window)
            }
        }
    }
}

// MARK: - Decoding

/// Decodes the server's audio (ADTS AAC, MP3 or WAV) in memory to float samples.
enum AivaAudioDecoder {
    struct Decoded: Sendable {
        let rate: Double
        let channels: [[Float]]
    }

    static func decode(_ audio: Data, format: String) -> Decoded? {
        let hint: AudioFileTypeID = switch format {
        case "aac": kAudioFileAAC_ADTSType
        case "mp3": kAudioFileMP3Type
        case "wav": kAudioFileWAVEType
        default: 0
        }
        let source = Unmanaged.passRetained(AudioBytes(audio))
        defer { source.release() }
        var file: AudioFileID?
        guard AudioFileOpenWithCallbacks(source.toOpaque(), { client, position, size, buffer, actual in
            let bytes = Unmanaged<AudioBytes>.fromOpaque(client).takeUnretainedValue().data
            let start = Int(position), count = max(0, min(Int(size), bytes.count - start))
            if count > 0 {
                let from = bytes.index(bytes.startIndex, offsetBy: start)
                bytes.copyBytes(to: buffer.assumingMemoryBound(to: UInt8.self), from: from..<(from + count))
            }
            actual.pointee = UInt32(count)
            return noErr
        }, nil, { client in
            Int64(Unmanaged<AudioBytes>.fromOpaque(client).takeUnretainedValue().data.count)
        }, nil, hint, &file) == noErr, let file else { return nil }
        defer { AudioFileClose(file) }
        var ext: ExtAudioFileRef?
        guard ExtAudioFileWrapAudioFileID(file, false, &ext) == noErr, let ext else { return nil }
        defer { ExtAudioFileDispose(ext) }

        var given = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        guard ExtAudioFileGetProperty(ext, kExtAudioFileProperty_FileDataFormat, &size, &given) == noErr,
              given.mSampleRate > 0, given.mChannelsPerFrame > 0 else { return nil }
        let width = Int(given.mChannelsPerFrame)
        var client = AudioStreamBasicDescription(
            mSampleRate: given.mSampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: UInt32(4 * width), mFramesPerPacket: 1, mBytesPerFrame: UInt32(4 * width),
            mChannelsPerFrame: UInt32(width), mBitsPerChannel: 32, mReserved: 0)
        guard ExtAudioFileSetProperty(ext, kExtAudioFileProperty_ClientDataFormat,
                                      UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &client) == noErr
        else { return nil }

        var channels = [[Float]](repeating: [], count: width)
        var samples = [Float](repeating: 0, count: 4096 * width)
        while true {
            var frames = UInt32(4096)
            let status = samples.withUnsafeMutableBytes { raw -> OSStatus in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(width), mDataByteSize: UInt32(raw.count), mData: raw.baseAddress))
                return ExtAudioFileRead(ext, &frames, &list)
            }
            guard status == noErr, !Task.isCancelled else { return nil }
            if frames == 0 { break }
            for c in 0..<width {
                channels[c] += stride(from: c, to: Int(frames) * width, by: width).map { samples[$0] }
            }
        }
        return Decoded(rate: given.mSampleRate, channels: channels)
    }

    private final class AudioBytes {
        let data: Data
        init(_ data: Data) { self.data = data }
    }
}
