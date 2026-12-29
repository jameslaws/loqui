import Foundation
import Synchronization
import Testing
@testable import loqui

/// A Claude Duet call stops hearing the microphone while you dictate. Nothing
/// here touches a real call: `FakeCall` stands in for Claude Duet.
struct CallMuteTests {
    private func muter(_ call: FakeCall, _ watcher: FakeWatcher = FakeWatcher()) -> CallMute {
        CallMute(call: call, watcher: watcher, pause: { _ in call.timePasses() })
    }

    /// Whether the call could hear the dictation.
    private func hold(_ mute: CallMute) async -> Bool {
        await withCheckedContinuation { done in mute.hold { done.resume(returning: $0) } }
    }

    /// Whether the call was left as it should be.
    private func release(_ mute: CallMute) async -> Bool {
        await withCheckedContinuation { done in mute.release { done.resume(returning: $0) } }
    }

    @Test("CALL-01: A live call is muted while you dictate and hears you again after")
    func muteAndBack() async {
        let call = FakeCall(.live), watcher = FakeWatcher(), mute = muter(call, watcher)
        #expect(await hold(mute) == false)
        #expect(call.now == .muted)
        #expect(watcher.log == ["begin"])
        #expect(await release(mute))
        #expect(call.now == .live)
        #expect(watcher.log == ["begin", "dismiss"])
    }

    @Test("CALL-02: With no call on, nothing is pressed")
    func noCall() async {
        let call = FakeCall(.noCall), mute = muter(call)
        #expect(await hold(mute) == false)
        #expect(await release(mute))
        #expect(call.presses == 0)
    }

    @Test("CALL-03: A call you muted yourself stays muted")
    func alreadyMuted() async {
        let call = FakeCall(.muted), mute = muter(call)
        #expect(await hold(mute) == false)
        #expect(await release(mute))
        #expect(call.now == .muted)
        #expect(call.presses == 0)
    }

    @Test("CALL-04: Unmuted by hand mid-dictation and muted again, it's yours and stays muted")
    func takenOverByHand() async {
        let call = FakeCall(.live), mute = muter(call)
        _ = await hold(mute)
        call.set(.live)
        mute.lookOutNow()
        call.set(.muted)
        #expect(await release(mute))
        #expect(call.now == .muted)
    }

    @Test("CALL-05: Quick taps, one after another, always end with the call hearing you")
    func quickTaps() async {
        let call = FakeCall(.live), mute = muter(call)
        for _ in 0..<20 {
            mute.hold { _ in }
            mute.release()
        }
        #expect(await release(mute))
        #expect(call.now == .live)
        #expect(call.presses == 40)
    }

    @Test("CALL-06: A mute that doesn't take is reported, and the call is left hearing you")
    func muteFails() async {
        let call = FakeCall(.live), mute = muter(call)
        call.ignoreNext = 1
        #expect(await hold(mute))
        #expect(await release(mute))
        #expect(call.now == .live)

        let blocked = FakeCall(.outOfReach), other = muter(blocked)
        #expect(await hold(other))
        #expect(await release(other))
        #expect(blocked.presses == 0)
    }

    @Test("CALL-07: A mute that lands late, after the dictation ended, is still undone")
    func lateMute() async {
        let call = FakeCall(.live), mute = muter(call)
        call.delay = Int(CallMute.patience / CallMute.step) + 20   // longer than hold waits
        #expect(await hold(mute))
        call.delay = 0
        #expect(await release(mute))
        #expect(call.now == .live)
    }

    @Test("CALL-08: An unmute the call ignores once is tried again; ignored for good, it's reported")
    func unmuteFails() async {
        let call = FakeCall(.live), mute = muter(call)
        _ = await hold(mute)
        call.ignoreNext = 1
        #expect(await release(mute))
        #expect(call.now == .live)

        _ = await hold(mute)
        call.ignoreNext = .max
        #expect(await release(mute) == false)
    }

    @Test("CALL-09: Quitting mid-dictation unmutes the call before Loqui goes")
    func quit() async {
        let call = FakeCall(.live), mute = muter(call)
        _ = await hold(mute)
        mute.releaseNow()
        #expect(call.now == .live)
    }

    @Test("CALL-10: If Loqui dies mid-dictation the call is unmuted; after a normal end it's left alone")
    func crash() throws {
        let died = Pipe(), call = FakeCall(.muted)
        try died.fileHandleForWriting.close()
        #expect(CallMuteGuard.standBy(died.fileHandleForReading, call: call, pause: { _ in }))
        #expect(call.now == .live)

        let ended = Pipe(), yours = FakeCall(.muted)
        try ended.fileHandleForWriting.write(contentsOf: Data([1]))
        try ended.fileHandleForWriting.close()
        #expect(CallMuteGuard.standBy(ended.fileHandleForReading, call: yours, pause: { _ in }) == false)
        #expect(yours.now == .muted)
    }

    @Test("CALL-11: The menu command says whether a call is on; an unknown name is never pressed")
    func readingTheMenu() {
        #expect(DuetCall.state(title: "Mute Microphone", enabled: true, recording: true) == .live)
        #expect(DuetCall.state(title: "Unmute Microphone", enabled: true, recording: true) == .muted)
        #expect(DuetCall.state(title: "Mute Microphone", enabled: false, recording: false) == .noCall)
        #expect(DuetCall.state(title: "Mute Microphone", enabled: false, recording: true) == .outOfReach)
        #expect(DuetCall.state(title: "Mikrofon stummschalten", enabled: true, recording: true) == .outOfReach)
        #expect(DuetCall.state(title: nil, enabled: false, recording: true) == .outOfReach)
        // Muted but not ours to unmute, or no answer: neither is "no call".
        #expect(DuetCall.state(title: "Unmute Microphone", enabled: false, recording: false) == .outOfReach)
        #expect(DuetCall.state(title: nil, enabled: false, recording: false) == .unreadable)
    }

    @Test("CALL-13: Claude Duet not answering for a moment doesn't make Loqui forget the call it muted")
    func busyForAMoment() async {
        let call = FakeCall(.live), mute = muter(call)
        _ = await hold(mute)
        call.busy = 30
        mute.lookOutNow()
        #expect(await release(mute))
        #expect(call.now == .live)
    }

    @Test("CALL-12: On until it's turned off in Settings")
    func setting() throws {
        let name = "loqui-call-mute-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        #expect(CallMute.isOn(defaults))
        defaults.set(false, forKey: CallMute.enabledKey)
        #expect(!CallMute.isOn(defaults))
    }
}

/// Claude Duet's mute, as a stand-in: it can be slow to act or ignore a press.
private final class FakeCall: CallSwitch, @unchecked Sendable {
    fileprivate struct Inside {
        var state: CallState
        var presses = 0, ignoreNext = 0, delay = 0
        var landing: Int?
        var busy = 0

        mutating func flip() { state = state == .live ? .muted : state == .muted ? .live : state }
    }
    private let inside: Mutex<Inside>

    init(_ state: CallState) { inside = Mutex(Inside(state: state)) }

    var now: CallState { inside.withLock { $0.state } }
    var presses: Int { inside.withLock { $0.presses } }
    var ignoreNext: Int {
        get { inside.withLock { $0.ignoreNext } }
        set { inside.withLock { $0.ignoreNext = newValue } }
    }
    /// How many waits a press takes to land; 0 is at once.
    var delay: Int {
        get { inside.withLock { $0.delay } }
        set { inside.withLock { $0.delay = newValue } }
    }

    func set(_ state: CallState) { inside.withLock { $0.state = state } }
    /// How many waits it goes without answering.
    var busy: Int {
        get { inside.withLock { $0.busy } }
        set { inside.withLock { $0.busy = newValue } }
    }
    func state() -> CallState { busy > 0 ? .unreadable : now }

    func press() {
        inside.withLock {
            $0.presses += 1
            if $0.ignoreNext > 0 { $0.ignoreNext -= 1; return }
            if $0.delay > 0 { $0.landing = $0.delay } else { $0.flip() }
        }
    }

    /// One wait between looks.
    func timePasses() {
        inside.withLock {
            $0.busy = max(0, $0.busy - 1)
            guard let left = $0.landing else { return }
            $0.landing = left > 1 ? left - 1 : nil
            if left == 1 { $0.flip() }
        }
    }
}

private final class FakeWatcher: CallMuteWatching, @unchecked Sendable {
    private let entries = Mutex<[String]>([])
    var log: [String] { entries.withLock { $0 } }
    func begin() { entries.withLock { $0.append("begin") } }
    func dismiss() { entries.withLock { $0.append("dismiss") } }
}
