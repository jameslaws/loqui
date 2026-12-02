import Foundation
import Testing
@testable import loqui

struct AivaSpeechEndTests {
    private func sentence(_ index: Int, last: Bool = false, audio: Data = Data([1])) -> AivaSpeech {
        AivaSpeech(id: "reply", index: index, last: last, text: "Hello", format: "aac", audio: audio)
    }

    @Test("An empty closing frame waits for all earlier sentences and completes once")
    func closingFrame() {
        var queue = AivaSpeechQueue()
        #expect(queue.enqueue(sentence(0)) == [.play(sentence(0))])
        #expect(queue.enqueue(sentence(1)) == [])
        #expect(queue.enqueue(sentence(2, last: true, audio: Data())) == [])
        #expect(queue.finished(ok: true) == [.play(sentence(1))])
        #expect(queue.finished(ok: true) == [.done(id: "reply", ok: true, error: nil)])
        #expect(queue.playing == nil)
        #expect(queue.enqueue(sentence(2, last: true, audio: Data())) == [])
        #expect(queue.finished(ok: true) == [])
    }

    @Test("An empty closing frame after playback already ended completes immediately")
    func closingAfterPlayback() {
        var queue = AivaSpeechQueue()
        _ = queue.enqueue(sentence(0))
        #expect(queue.finished(ok: true) == [])
        #expect(queue.enqueue(sentence(1, last: true, audio: Data())) == [.done(id: "reply", ok: true, error: nil)])
    }

    @Test("A last frame carrying audio plays before completion")
    func lastAudio() {
        var queue = AivaSpeechQueue()
        _ = queue.enqueue(sentence(0))
        #expect(queue.enqueue(sentence(1, last: true)) == [])
        #expect(queue.finished(ok: true) == [.play(sentence(1, last: true))])
        #expect(queue.finished(ok: true) == [.done(id: "reply", ok: true, error: nil)])
    }

    @Test("Unreadable audio still fails the reply and drops its closing frame")
    func badAudio() {
        var queue = AivaSpeechQueue()
        _ = queue.enqueue(sentence(0))
        _ = queue.enqueue(sentence(1, last: true, audio: Data()))
        #expect(queue.finished(ok: false, error: "couldn't read the audio") == [
            .done(id: "reply", ok: false, error: "couldn't read the audio"),
        ])
        #expect(queue.playing == nil)
        #expect(queue.enqueue(sentence(1, last: true, audio: Data())) == [])
    }
    @Test("Interrupting between sentences rejects the rest of the reply once")
    func interruptBetweenSentences() {
        var queue = AivaSpeechQueue()
        _ = queue.enqueue(sentence(0))
        #expect(queue.finished(ok: true) == [])
        #expect(queue.interrupt() == [.done(id: "reply", ok: false, error: "interrupted")])
        #expect(queue.enqueue(sentence(1)) == [])
        #expect(queue.enqueue(sentence(2, last: true, audio: Data())) == [])
        #expect(queue.interrupt() == [])
    }

    @Test("Stopping or interrupting with an end marker queued fails once", arguments: [false, true])
    func cancelWithClosingFrame(interrupt: Bool) {
        var queue = AivaSpeechQueue()
        _ = queue.enqueue(sentence(0))
        _ = queue.enqueue(sentence(1, last: true, audio: Data()))
        let effects = interrupt ? queue.interrupt() : queue.stop(id: "reply")
        #expect(effects == [.halt, .done(id: "reply", ok: false, error: interrupt ? "interrupted" : "stopped")])
        #expect(queue.finished(ok: true) == [])
        #expect(queue.enqueue(sentence(1, last: true, audio: Data())) == [])
    }

}
