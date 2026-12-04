import AppKit
import CoreAudio
import Foundation

// MARK: - Where she speaks, and how loud

/// Which speaker her voice plays on, as chosen in Settings → Aiva. Whatever
/// is chosen, the Mac's own sound output, its volume and whatever is playing
/// are left as they are.
enum AivaVoicePlace: Codable, Hashable, Sendable {
    /// The Mac's own speakers (the MacBook's, the iMac's), even while the Mac
    /// plays through something else. The default.
    case macSpeakers
    /// Wherever the Mac's sound goes now.
    case sameAsMac
    /// One output by its Core Audio id. The name is kept to show it while it
    /// isn't connected.
    case device(uid: String, name: String)

    static func == (a: Self, b: Self) -> Bool {
        switch (a, b) {
        case (.macSpeakers, .macSpeakers), (.sameAsMac, .sameAsMac): true
        case (.device(let x, _), .device(let y, _)): x == y
        default: false
        }
    }

    func hash(into hasher: inout Hasher) {
        switch self {
        case .macSpeakers: hasher.combine(0)
        case .sameAsMac: hasher.combine(1)
        case .device(let uid, _): hasher.combine(uid)
        }
    }
}

/// Her speaker and her own volume together.
struct AivaVoiceSetting: Equatable, Sendable {
    static let defaultVolume = 0.7

    var place: AivaVoicePlace = .macSpeakers
    /// 0…1, how loud she plays in her own chain, after she's made louder. It
    /// scales her sound itself; the Mac's volume is never changed.
    var volume: Double = defaultVolume

    /// What her sound is multiplied by.
    var gain: Float { Float(min(1, max(0, volume))) }
}

/// One of the Mac's sound outputs, as Core Audio lists it.
struct AivaOutputDevice: Equatable, Sendable {
    let id: AudioObjectID
    let uid: String
    let name: String
    let transport: UInt32
    /// What the device plays through now ('ispk' speakers, 'hdpn'
    /// headphones), on Macs whose speakers and headphone jack share one.
    var dataSource: UInt32?

    /// The Mac's own speakers: built in, and not the headphone jack.
    var isMacSpeakers: Bool {
        transport == kAudioDeviceTransportTypeBuiltIn
            && dataSource != Self.headphones
            && !uid.localizedCaseInsensitiveContains("headphone")
    }

    /// Loqui's own private devices (the one that turns the others down) are
    /// never offered as her speaker.
    var isLoquis: Bool { name.hasPrefix("Loqui ") }

    static let headphones: UInt32 = 0x6864_706E   // 'hdpn'
}

/// Where her voice goes for one stretch of speaking: a chosen device, or the
/// Mac's own output. `fellBack` says why the choice couldn't be used.
struct AivaVoiceRoute: Equatable {
    /// The device to play on; nil plays wherever the Mac's sound goes.
    let device: AivaOutputDevice?
    let fellBack: String?

    /// Her chosen place among the outputs there are now. When it's missing
    /// (the lid closed, so no built-in speakers; a speaker unplugged), she
    /// follows the Mac's output instead, so she's never silent.
    static func pick(_ place: AivaVoicePlace, from outputs: [AivaOutputDevice]) -> AivaVoiceRoute {
        switch place {
        case .sameAsMac:
            return AivaVoiceRoute(device: nil, fellBack: nil)
        case .macSpeakers:
            if let speakers = outputs.first(where: \.isMacSpeakers) { return AivaVoiceRoute(device: speakers, fellBack: nil) }
            return AivaVoiceRoute(device: nil, fellBack: "the Mac's speakers aren't available")
        case .device(let uid, let name):
            if let chosen = outputs.first(where: { $0.uid == uid }) { return AivaVoiceRoute(device: chosen, fellBack: nil) }
            return AivaVoiceRoute(device: nil, fellBack: "\(name) isn't connected")
        }
    }

    /// The outputs to offer in Settings, besides the Mac's speakers: every
    /// other output, without Loqui's own.
    static func others(_ outputs: [AivaOutputDevice]) -> [AivaOutputDevice] {
        outputs.filter { !$0.isMacSpeakers && !$0.isLoquis }
    }
}

// MARK: - Reading the outputs

extension AivaSystem {
    /// Every device that can play sound, as Core Audio lists it now.
    static func outputDevices() -> [AivaOutputDevice] {
        let system = AudioObjectID(kAudioObjectSystemObject)
        var addr = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &addr, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &addr, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { id in
            let out = kAudioDevicePropertyScopeOutput
            var streams = address(kAudioDevicePropertyStreams, out)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr, bytes > 0,
                  (read(id, address(kAudioDevicePropertyIsHidden), UInt32(0)) ?? 0) == 0,
                  let uid = uid(of: id) else { return nil }
            return AivaOutputDevice(
                id: id, uid: uid, name: name(of: id) ?? uid,
                transport: read(id, address(kAudioDevicePropertyTransportType), UInt32(0)) ?? 0,
                dataSource: read(id, address(kAudioDevicePropertyDataSource, out), UInt32(0)))
        }
    }

    static func name(of device: AudioObjectID) -> String? {
        var addr = address(kAudioObjectPropertyName)
        var name: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &name) == noErr, let name else { return nil }
        return name.takeRetainedValue() as String
    }

    /// Calls `changed` on the main thread whenever an output comes or goes,
    /// until the returned stop is called.
    @MainActor
    static func watchDevices(_ changed: @escaping @MainActor () -> Void) -> () -> Void {
        let block: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { changed() } }
        var addr = address(kAudioHardwarePropertyDevices)
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectAddPropertyListenerBlock(system, &addr, .main, block) == noErr else { return {} }
        return {
            var addr = address(kAudioHardwarePropertyDevices)
            AudioObjectRemovePropertyListenerBlock(system, &addr, .main, block)
        }
    }

    /// Calls `gone` on the main thread once a device stops working (unplugged,
    /// switched off), until the returned stop is called.
    @MainActor
    static func watchGone(_ device: AudioObjectID, _ gone: @escaping @MainActor () -> Void) -> () -> Void {
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated {
                if (read(device, address(kAudioDevicePropertyDeviceIsAlive), UInt32(1)) ?? 0) == 0 { gone() }
            }
        }
        var addr = address(kAudioDevicePropertyDeviceIsAlive)
        guard AudioObjectAddPropertyListenerBlock(device, &addr, .main, block) == noErr else { return {} }
        return {
            var addr = address(kAudioDevicePropertyDeviceIsAlive)
            AudioObjectRemovePropertyListenerBlock(device, &addr, .main, block)
        }
    }
}

// MARK: - Her speaker's own mute and volume

/// A speaker that isn't the Mac's current output keeps whatever mute and
/// volume it last had, which could leave her silent. While she speaks on one,
/// it's unmuted and set to a fixed level (her own volume applies on top), and
/// put back exactly as it was when she lets go of it, or when Loqui quits. The
/// Mac's current output is never touched: its volume is yours.
@MainActor
final class AivaSpeakerLevel {
    /// The speaker's own volume while she uses it.
    static let level: Float32 = 0.75

    /// A speaker's mute switch and volume, per channel element (0 is the main one).
    struct Hardware: Equatable {
        var muted: UInt32?
        var volumes: [UInt32: Float32] = [:]
    }

    var defaultOutput: () -> AudioObjectID? = AivaSystem.defaultOutputDevice
    var read: (AudioObjectID) -> Hardware = { AivaSystem.hardware(of: $0) }
    var write: (AudioObjectID, Hardware) -> Void = { AivaSystem.setHardware($0, $1) }
    private var held: (device: AudioObjectID, was: Hardware)?
    private var quitting: NSObjectProtocol?

    /// She's about to speak on `device` (nil: the Mac's own output).
    func hold(_ device: AudioObjectID?) {
        release()
        guard let device, device != defaultOutput() else { return }
        let was = read(device)
        held = (device, was)
        write(device, Hardware(muted: was.muted.map { _ in 0 }, volumes: was.volumes.mapValues { _ in Self.level }))
        quitting = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: nil
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.release() }
        }
    }

    /// She has let go of it: put it back as it was.
    func release() {
        if let quitting { NotificationCenter.default.removeObserver(quitting) }
        quitting = nil
        guard let held else { return }
        self.held = nil
        write(held.device, held.was)
    }
}

extension AivaSystem {
    /// A device's output mute and volume, only the ones that can be set.
    static func hardware(of device: AudioObjectID) -> AivaSpeakerLevel.Hardware {
        var result = AivaSpeakerLevel.Hardware()
        if settable(device, kAudioDevicePropertyMute, 0) {
            result.muted = read(device, element(kAudioDevicePropertyMute, 0), UInt32(0))
        }
        // The main volume, or else each of the first two channels.
        for e: UInt32 in [0, 1, 2] where settable(device, kAudioDevicePropertyVolumeScalar, e) {
            if e > 0, result.volumes[0] != nil { break }
            if let v = read(device, element(kAudioDevicePropertyVolumeScalar, e), Float32(0)) { result.volumes[e] = v }
        }
        return result
    }

    static func setHardware(_ device: AudioObjectID, _ hardware: AivaSpeakerLevel.Hardware) {
        if var muted = hardware.muted {
            var addr = element(kAudioDevicePropertyMute, 0)
            AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &muted)
        }
        for (e, volume) in hardware.volumes {
            var volume = volume
            var addr = element(kAudioDevicePropertyVolumeScalar, e)
            AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &volume)
        }
    }

    private static func element(_ selector: AudioObjectPropertySelector, _ e: UInt32) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput, mElement: e)
    }

    private static func settable(_ device: AudioObjectID, _ selector: AudioObjectPropertySelector, _ e: UInt32) -> Bool {
        var addr = element(selector, e)
        var can: DarwinBoolean = false
        return AudioObjectHasProperty(device, &addr)
            && AudioObjectIsPropertySettable(device, &addr, &can) == noErr && can.boolValue
    }
}
