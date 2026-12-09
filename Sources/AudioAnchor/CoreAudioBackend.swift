import AudioAnchorCore
import CoreAudio
import Foundation

final class CoreAudioBackend {
    var onDevicesChanged: (() -> Void)?
    var onDefaultOutputChanged: (() -> Void)?
    var onDefaultInputChanged: (() -> Void)?

    private let listenerQueue = DispatchQueue(label: "com.intothederk.audioanchor.coreaudio")
    private var devicesBlock: AudioObjectPropertyListenerBlock?
    private var defaultOutBlock: AudioObjectPropertyListenerBlock?
    private var defaultInBlock: AudioObjectPropertyListenerBlock?
    private var isStarted = false

    private var switchAttemptHistory: [String: [Date]] = [:]
    private let logLock = NSLock()
    private let logFileURL: URL

    init() {
        let logsDir = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs", isDirectory: true)
        self.logFileURL = logsDir.appendingPathComponent("AudioAnchor.log", isDirectory: false)
    }

    deinit {
        stop()
    }

    func log(_ message: String) {
        let timestamp = ISO8601DateFormatter().string(from: Date())
        let line = "[\(timestamp)] \(message)\n"
        logLock.lock()
        defer { logLock.unlock() }
        guard let data = line.data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: logFileURL.path),
           let handle = try? FileHandle(forWritingTo: logFileURL) {
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
            try? handle.close()
        } else {
            try? FileManager.default.createDirectory(
                at: logFileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try? data.write(to: logFileURL, options: .atomic)
        }
    }

    func start() {
        guard !isStarted else { return }
        isStarted = true

        let systemID = AudioObjectID(kAudioObjectSystemObject)

        var devicesAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let devBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onDevicesChanged?()
        }
        devicesBlock = devBlock
        AudioObjectAddPropertyListenerBlock(systemID, &devicesAddr, listenerQueue, devBlock)

        var outAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let outBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onDefaultOutputChanged?()
        }
        defaultOutBlock = outBlock
        AudioObjectAddPropertyListenerBlock(systemID, &outAddr, listenerQueue, outBlock)

        var inAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let inBlock: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            self?.onDefaultInputChanged?()
        }
        defaultInBlock = inBlock
        AudioObjectAddPropertyListenerBlock(systemID, &inAddr, listenerQueue, inBlock)
    }

    func stop() {
        guard isStarted else { return }
        isStarted = false
        let systemID = AudioObjectID(kAudioObjectSystemObject)

        if let devicesBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDevices,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemID, &addr, listenerQueue, devicesBlock)
            self.devicesBlock = nil
        }

        if let defaultOutBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemID, &addr, listenerQueue, defaultOutBlock)
            self.defaultOutBlock = nil
        }

        if let defaultInBlock {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultInputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            AudioObjectRemovePropertyListenerBlock(systemID, &addr, listenerQueue, defaultInBlock)
            self.defaultInBlock = nil
        }
    }

    // MARK: - Device Enumeration

    func listDevices(for direction: AudioDirection) -> [AudioDeviceInfo] {
        let scope: AudioObjectPropertyScope = direction == .output
            ? kAudioDevicePropertyScopeOutput
            : kAudioDevicePropertyScopeInput

        var result: [AudioDeviceInfo] = []
        for deviceID in allAudioDeviceIDs() {
            guard hasStreams(deviceID: deviceID, scope: scope),
                  let uid = deviceUID(deviceID: deviceID),
                  let name = deviceName(deviceID: deviceID) else {
                continue
            }
            let transport = deviceTransport(deviceID: deviceID)
            let canMute = direction == .output ? canMuteOutput(deviceID: deviceID) : false
            result.append(
                AudioDeviceInfo(
                    uid: uid,
                    name: name,
                    transport: transport,
                    direction: direction,
                    canMute: canMute
                )
            )
        }
        return result
    }

    func defaultDeviceUID(for direction: AudioDirection) -> String? {
        guard let deviceID = defaultDeviceID(for: direction) else { return nil }
        return deviceUID(deviceID: deviceID)
    }

    @discardableResult
    func setDefaultDevice(uid: String, direction: AudioDirection, syncSystemAlert: Bool) -> Bool {
        let attemptKey = "\(direction.rawValue):\(uid)"
        let now = Date()
        let recent = (switchAttemptHistory[attemptKey] ?? []).filter { now.timeIntervalSince($0) <= 3.0 }
        if recent.count >= 3 {
            log("Switch loop guard tripped for \(attemptKey); skipping rapid retry")
            return false
        }
        switchAttemptHistory[attemptKey] = recent + [now]

        guard let targetID = findDeviceID(forUID: uid) else {
            log("Failed to find CoreAudio device for UID \(uid)")
            return false
        }

        let selector: AudioObjectPropertySelector = direction == .output
            ? kAudioHardwarePropertyDefaultOutputDevice
            : kAudioHardwarePropertyDefaultInputDevice

        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var mutableID = targetID
        let err = AudioObjectSetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &addr,
            0,
            nil,
            UInt32(MemoryLayout<AudioDeviceID>.size),
            &mutableID
        )
        if err != noErr {
            log("CoreAudio error \(err) setting default \(direction.rawValue) to \(uid)")
            return false
        }

        if direction == .output && syncSystemAlert {
            var sysAddr = AudioObjectPropertyAddress(
                mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
                mScope: kAudioObjectPropertyScopeGlobal,
                mElement: kAudioObjectPropertyElementMain
            )
            var sysID = targetID
            let sysErr = AudioObjectSetPropertyData(
                AudioObjectID(kAudioObjectSystemObject),
                &sysAddr,
                0,
                nil,
                UInt32(MemoryLayout<AudioDeviceID>.size),
                &sysID
            )
            if sysErr != noErr {
                log("CoreAudio warning \(sysErr) syncing system alert output to \(uid)")
            }
        }

        return true
    }

    // MARK: - Output Mute Control

    func isOutputMuted(uid: String) -> Bool {
        guard let deviceID = findDeviceID(forUID: uid) else { return false }
        return isOutputMuted(deviceID: deviceID)
    }

    @discardableResult
    func setOutputMuted(_ muted: Bool, uid: String) -> Bool {
        guard let deviceID = findDeviceID(forUID: uid) else { return false }
        return setOutputMuted(muted, deviceID: deviceID)
    }

    func canMuteOutput(deviceID: AudioDeviceID) -> Bool {
        for element in [kAudioObjectPropertyElementMain, 1, 2] {
            if isPropertySettable(deviceID: deviceID, selector: kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput, element: element) {
                return true
            }
        }
        for element in [kAudioObjectPropertyElementMain, 1, 2] {
            if isPropertySettable(deviceID: deviceID, selector: kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput, element: element) {
                return true
            }
        }
        return false
    }

    private func isOutputMuted(deviceID: AudioDeviceID) -> Bool {
        for element in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyMute,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &addr) {
                var val: UInt32 = 0
                var size = UInt32(MemoryLayout<UInt32>.size)
                if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &val) == noErr {
                    return val != 0
                }
            }
        }

        for element in [kAudioObjectPropertyElementMain, 1, 2] {
            var addr = AudioObjectPropertyAddress(
                mSelector: kAudioDevicePropertyVolumeScalar,
                mScope: kAudioDevicePropertyScopeOutput,
                mElement: element
            )
            if AudioObjectHasProperty(deviceID, &addr) {
                var vol: Float32 = 1.0
                var size = UInt32(MemoryLayout<Float32>.size)
                if AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &vol) == noErr {
                    return vol <= 0.001
                }
            }
        }

        return false
    }

    private func setOutputMuted(_ muted: Bool, deviceID: AudioDeviceID) -> Bool {
        var didSetMute = false
        for element in [kAudioObjectPropertyElementMain, 1, 2] {
            if isPropertySettable(deviceID: deviceID, selector: kAudioDevicePropertyMute, scope: kAudioDevicePropertyScopeOutput, element: element) {
                var addr = AudioObjectPropertyAddress(
                    mSelector: kAudioDevicePropertyMute,
                    mScope: kAudioDevicePropertyScopeOutput,
                    mElement: element
                )
                var val: UInt32 = muted ? 1 : 0
                let err = AudioObjectSetPropertyData(
                    deviceID,
                    &addr,
                    0,
                    nil,
                    UInt32(MemoryLayout<UInt32>.size),
                    &val
                )
                if err == noErr {
                    didSetMute = true
                    if element == kAudioObjectPropertyElementMain {
                        return true
                    }
                }
            }
        }
        if didSetMute {
            return true
        }

        // Fallback to zeroing output volume if device lacks a settable Mute property.
        if muted {
            var didZeroVol = false
            for element in [kAudioObjectPropertyElementMain, 1, 2] {
                if isPropertySettable(deviceID: deviceID, selector: kAudioDevicePropertyVolumeScalar, scope: kAudioDevicePropertyScopeOutput, element: element) {
                    var addr = AudioObjectPropertyAddress(
                        mSelector: kAudioDevicePropertyVolumeScalar,
                        mScope: kAudioDevicePropertyScopeOutput,
                        mElement: element
                    )
                    var vol: Float32 = 0.0
                    if AudioObjectSetPropertyData(deviceID, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &vol) == noErr {
                        didZeroVol = true
                    }
                }
            }
            return didZeroVol
        }

        return false
    }

    // MARK: - Low-level CoreAudio Helpers

    private func allAudioDeviceIDs() -> [AudioDeviceID] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr,
              size > 0 else {
            return []
        }
        let count = Int(size) / MemoryLayout<AudioDeviceID>.size
        var devices = [AudioDeviceID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &devices) == noErr else {
            return []
        }
        return devices
    }

    private func defaultDeviceID(for direction: AudioDirection) -> AudioDeviceID? {
        let selector: AudioObjectPropertySelector = direction == .output
            ? kAudioHardwarePropertyDefaultOutputDevice
            : kAudioHardwarePropertyDefaultInputDevice
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let err = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &deviceID)
        guard err == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private func findDeviceID(forUID uid: String) -> AudioDeviceID? {
        allAudioDeviceIDs().first { deviceUID(deviceID: $0) == uid }
    }

    private func hasStreams(deviceID: AudioDeviceID, scope: AudioObjectPropertyScope) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreams,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(deviceID, &addr, 0, nil, &size) == noErr else {
            return false
        }
        return size > 0
    }

    private func deviceName(deviceID: AudioDeviceID) -> String? {
        getCFStringProperty(deviceID: deviceID, selector: kAudioObjectPropertyName)
    }

    private func deviceUID(deviceID: AudioDeviceID) -> String? {
        getCFStringProperty(deviceID: deviceID, selector: kAudioDevicePropertyDeviceUID)
    }

    private func getCFStringProperty(deviceID: AudioDeviceID, selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var cfStr: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        let err = AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &cfStr)
        guard err == noErr, let value = cfStr?.takeRetainedValue() else { return nil }
        return value as String
    }

    private func deviceTransport(deviceID: AudioDeviceID) -> DeviceTransport {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyTransportType,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var val: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(deviceID, &addr, 0, nil, &size, &val) == noErr else {
            return .unknown
        }

        switch val {
        case fourCC("blue"), fourCC("blea"):
            return .bluetooth
        case fourCC("usb "):
            return .usb
        case fourCC("bltn"):
            return .builtIn
        case fourCC("hdmi"):
            return .hdmi
        case fourCC("dprt"):
            return .displayPort
        case fourCC("virt"), fourCC("aggr"):
            return .virtual
        case fourCC("ccwd"), fourCC("ccwl"):
            return .continuity
        default:
            return .unknown
        }
    }

    private func isPropertySettable(
        deviceID: AudioDeviceID,
        selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope,
        element: AudioObjectPropertyElement
    ) -> Bool {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: element)
        guard AudioObjectHasProperty(deviceID, &addr) else { return false }
        var settable: DarwinBoolean = false
        let err = AudioObjectIsPropertySettable(deviceID, &addr, &settable)
        return err == noErr && settable.boolValue
    }

    private func fourCC(_ s: String) -> UInt32 {
        var result: UInt32 = 0
        for byte in s.utf8.prefix(4) {
            result = (result << 8) | UInt32(byte)
        }
        return result
    }
}
