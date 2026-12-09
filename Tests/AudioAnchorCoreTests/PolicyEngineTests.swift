import Foundation
import XCTest
@testable import AudioAnchorCore

final class PolicyEngineTests: XCTestCase {
    private let headphones = AudioDeviceInfo(
        uid: "bt-headphones:output",
        name: "Studio Headphones",
        transport: .bluetooth,
        direction: .output
    )
    private let speakers = AudioDeviceInfo(
        uid: "BuiltInSpeakerDevice",
        name: "Mac Speakers",
        transport: .builtIn,
        direction: .output
    )
    private let monitorDP = AudioDeviceInfo(
        uid: "monitor-dp",
        name: "Desk Monitor",
        transport: .displayPort,
        direction: .output
    )
    private let monitorHDMI = AudioDeviceInfo(
        uid: "monitor-hdmi",
        name: "Desk Monitor",
        transport: .hdmi,
        direction: .output
    )
    private let unknownDac = AudioDeviceInfo(
        uid: "usb-dac-new",
        name: "Guest USB DAC",
        transport: .usb,
        direction: .output
    )

    private let deskMic = AudioDeviceInfo(
        uid: "virtual-noise-canceling-mic",
        name: "Clean Mic",
        transport: .virtual,
        direction: .input
    )
    private let usbMic = AudioDeviceInfo(
        uid: "usb-mic-1",
        name: "Desk USB Mic",
        transport: .usb,
        direction: .input
    )
    private let webcamMic = AudioDeviceInfo(
        uid: "usb-webcam-mic",
        name: "Webcam Mic",
        transport: .usb,
        direction: .input
    )

    private func makeConfig(
        outputPriority: [PriorityEntry]? = nil,
        inputPriority: [PriorityEntry]? = nil
    ) -> AppConfig {
        AppConfig(
            outputPriority: outputPriority ?? [
                .device(uid: headphones.uid, cachedName: headphones.name, transport: headphones.transport),
                .device(uid: speakers.uid, cachedName: speakers.name, transport: speakers.transport),
                .device(uid: monitorDP.uid, cachedName: monitorDP.name, transport: monitorDP.transport),
                .device(uid: monitorHDMI.uid, cachedName: monitorHDMI.name, transport: monitorHDMI.transport),
                .unknownDevicesPlaceholder
            ],
            inputPriority: inputPriority ?? [
                .device(uid: deskMic.uid, cachedName: deskMic.name, transport: deskMic.transport),
                .device(uid: usbMic.uid, cachedName: usbMic.name, transport: usbMic.transport),
                .unknownDevicesPlaceholder
            ]
        )
    }

    // 1. Priority ordering + duplicate names differentiated by UID
    func testPriorityOrderingAndDuplicateNames() {
        let config = makeConfig()
        let engine = PolicyEngine(config: config)

        let actions = engine.syncInitialState(
            outputs: [monitorHDMI, monitorDP, speakers],
            inputs: [usbMic, deskMic],
            currentOutputUID: monitorHDMI.uid,
            currentInputUID: usbMic.uid,
            now: Date(timeIntervalSince1970: 1000)
        )

        XCTAssertEqual(actions, [
            .setDefaultDevice(direction: .output, device: speakers),
            .setDefaultDevice(direction: .input, device: deskMic)
        ])

        // Verify DP beats HDMI when speakers are unavailable
        let configWithoutSpeakers = makeConfig(outputPriority: [
            .device(uid: monitorDP.uid, cachedName: monitorDP.name, transport: monitorDP.transport),
            .device(uid: monitorHDMI.uid, cachedName: monitorHDMI.name, transport: monitorHDMI.transport),
            .unknownDevicesPlaceholder
        ])
        let engine2 = PolicyEngine(config: configWithoutSpeakers)
        let actions2 = engine2.syncInitialState(
            outputs: [monitorHDMI, monitorDP],
            inputs: [],
            currentOutputUID: monitorHDMI.uid,
            currentInputUID: nil,
            now: Date(timeIntervalSince1970: 1000)
        )
        XCTAssertEqual(actions2, [.setDefaultDevice(direction: .output, device: monitorDP)])
    }

    // 2. Unknown devices placeholder placement (bottom, middle, top)
    func testUnknownDevicesPlaceholderPlacement() {
        let t0 = Date(timeIntervalSince1970: 1000)

        // Bottom: unknown device does not hijack speakers
        let bottomEngine = PolicyEngine(config: makeConfig())
        _ = bottomEngine.syncInitialState(
            outputs: [speakers],
            inputs: [deskMic],
            currentOutputUID: speakers.uid,
            currentInputUID: deskMic.uid,
            now: t0
        )
        let bottomActions = bottomEngine.handleDevicesChanged(
            direction: .output,
            devices: [speakers, unknownDac],
            currentDefaultUID: unknownDac.uid,
            now: t0.addingTimeInterval(5)
        )
        XCTAssertEqual(bottomActions, [.setDefaultDevice(direction: .output, device: speakers)])

        // Middle: unknown beats speakers, loses to headphones
        let middleConfig = makeConfig(outputPriority: [
            .device(uid: headphones.uid, cachedName: headphones.name, transport: headphones.transport),
            .unknownDevicesPlaceholder,
            .device(uid: speakers.uid, cachedName: speakers.name, transport: speakers.transport)
        ])
        let middleEngine = PolicyEngine(config: middleConfig)
        _ = middleEngine.syncInitialState(
            outputs: [speakers],
            inputs: [],
            currentOutputUID: speakers.uid,
            currentInputUID: nil,
            now: t0
        )
        let midActions = middleEngine.handleDevicesChanged(
            direction: .output,
            devices: [speakers, unknownDac],
            currentDefaultUID: speakers.uid,
            now: t0.addingTimeInterval(5)
        )
        XCTAssertEqual(midActions, [.setDefaultDevice(direction: .output, device: unknownDac)])

        let midWithHeadphones = middleEngine.handleDevicesChanged(
            direction: .output,
            devices: [speakers, unknownDac, headphones],
            currentDefaultUID: unknownDac.uid,
            now: t0.addingTimeInterval(10)
        )
        XCTAssertEqual(midWithHeadphones, [.setDefaultDevice(direction: .output, device: headphones)])

        // Top: unknown beats everything
        let topConfig = makeConfig(outputPriority: [
            .unknownDevicesPlaceholder,
            .device(uid: headphones.uid, cachedName: headphones.name, transport: headphones.transport)
        ])
        let topEngine = PolicyEngine(config: topConfig)
        let topActions = topEngine.syncInitialState(
            outputs: [headphones, unknownDac],
            inputs: [],
            currentOutputUID: headphones.uid,
            currentInputUID: nil,
            now: t0
        )
        XCTAssertEqual(topActions, [.setDefaultDevice(direction: .output, device: unknownDac)])
    }

    // 3 & 4. Topology grace window suppresses false manual-change prompt
    func testTopologyChangeSilentlySnapsBackWithoutPrompt() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let engine = PolicyEngine(config: makeConfig())

        _ = engine.syncInitialState(
            outputs: [headphones, speakers],
            inputs: [deskMic],
            currentOutputUID: headphones.uid,
            currentInputUID: deskMic.uid,
            now: t0
        )

        // Webcam connects (OS hasn't switched yet)
        let devActions = engine.handleDevicesChanged(
            direction: .input,
            devices: [deskMic, webcamMic],
            currentDefaultUID: deskMic.uid,
            now: t0.addingTimeInterval(10)
        )
        XCTAssertEqual(devActions, [])

        // 0.4s later OS auto-switches default input to webcam
        let defActions = engine.handleDefaultChanged(
            direction: .input,
            newDefaultUID: webcamMic.uid,
            connected: [deskMic, webcamMic],
            now: t0.addingTimeInterval(10.4)
        )
        XCTAssertEqual(defActions, [.setDefaultDevice(direction: .input, device: deskMic)])
        XCTAssertTrue(engine.pendingPrompts.isEmpty)
    }

    // 5 & 6. Genuine manual change shows prompt & auto-reverts on timeout
    func testGenuineManualChangePromptsAndAutoRevertsOnTimeout() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let engine = PolicyEngine(config: makeConfig())

        _ = engine.syncInitialState(
            outputs: [headphones, speakers],
            inputs: [deskMic],
            currentOutputUID: headphones.uid,
            currentInputUID: deskMic.uid,
            now: t0
        )

        // User manually switches to speakers well outside any topology change
        let tChange = t0.addingTimeInterval(20)
        let actions = engine.handleDefaultChanged(
            direction: .output,
            newDefaultUID: speakers.uid,
            connected: [headphones, speakers],
            now: tChange
        )

        let expectedPrompt = PendingManualChange(
            direction: .output,
            newDevice: speakers,
            expectedPreferred: headphones,
            detectedAt: tChange,
            autoRevertAt: tChange.addingTimeInterval(15)
        )
        XCTAssertEqual(actions, [.showManualChangePrompt(expectedPrompt)])
        XCTAssertEqual(engine.pendingPrompts[.output], expectedPrompt)

        // Before expiry: nothing happens
        let beforeExpiry = engine.handleTick(
            now: tChange.addingTimeInterval(14),
            currentOutputUID: speakers.uid,
            currentInputUID: deskMic.uid
        )
        XCTAssertEqual(beforeExpiry, [])

        // At expiry: dismiss prompt and revert to headphones
        let atExpiry = engine.handleTick(
            now: tChange.addingTimeInterval(15),
            currentOutputUID: speakers.uid,
            currentInputUID: deskMic.uid
        )
        XCTAssertEqual(atExpiry, [
            .dismissManualChangePrompt(direction: .output),
            .setDefaultDevice(direction: .output, device: headphones)
        ])
        XCTAssertTrue(engine.pendingPrompts.isEmpty)
    }

    // 7. Timed override (15m / 30m / 1h) holds device until expiry, then reverts
    func testTimedOverrideHoldsAndExpires() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let engine = PolicyEngine(config: makeConfig())

        _ = engine.syncInitialState(
            outputs: [headphones, speakers],
            inputs: [deskMic],
            currentOutputUID: headphones.uid,
            currentInputUID: deskMic.uid,
            now: t0
        )

        let tChange = t0.addingTimeInterval(10)
        _ = engine.handleDefaultChanged(
            direction: .output,
            newDefaultUID: speakers.uid,
            connected: [headphones, speakers],
            now: tChange
        )

        let applyActions = engine.applyOverride(
            direction: .output,
            targetDevice: speakers,
            duration: .minutes(30),
            currentDefaultUID: speakers.uid,
            now: tChange.addingTimeInterval(2)
        )
        XCTAssertEqual(applyActions, [.dismissManualChangePrompt(direction: .output)])
        XCTAssertEqual(engine.activeOverrides[.output]?.targetUID, speakers.uid)

        // 29 minutes later: still overridden
        let midTick = engine.handleTick(
            now: tChange.addingTimeInterval(2 + 29 * 60),
            currentOutputUID: speakers.uid,
            currentInputUID: deskMic.uid
        )
        XCTAssertEqual(midTick, [])

        // 30 minutes later: expires and reverts
        let expireTick = engine.handleTick(
            now: tChange.addingTimeInterval(2 + 30 * 60),
            currentOutputUID: speakers.uid,
            currentInputUID: deskMic.uid
        )
        XCTAssertEqual(expireTick, [.setDefaultDevice(direction: .output, device: headphones)])
        XCTAssertNil(engine.activeOverrides[.output])
    }

    // 8. Until-changed-back override persists and clears when user switches back or device disconnects
    func testUntilChangedBackOverrideLifecycle() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let engine = PolicyEngine(config: makeConfig())

        _ = engine.syncInitialState(
            outputs: [headphones, speakers],
            inputs: [deskMic],
            currentOutputUID: headphones.uid,
            currentInputUID: deskMic.uid,
            now: t0
        )

        _ = engine.applyOverride(
            direction: .output,
            targetDevice: speakers,
            duration: .untilChangedBack,
            currentDefaultUID: headphones.uid,
            now: t0.addingTimeInterval(5)
        )
        XCTAssertEqual(engine.activeOverrides[.output]?.targetUID, speakers.uid)

        // Hours pass: still holds speakers
        let longTick = engine.handleTick(
            now: t0.addingTimeInterval(5 + 10_000),
            currentOutputUID: speakers.uid,
            currentInputUID: deskMic.uid
        )
        XCTAssertEqual(longTick, [])
        XCTAssertNotNil(engine.activeOverrides[.output])

        // User switches back to headphones manually -> clears override silently
        let backActions = engine.handleDefaultChanged(
            direction: .output,
            newDefaultUID: headphones.uid,
            connected: [headphones, speakers],
            now: t0.addingTimeInterval(5 + 10_005)
        )
        XCTAssertEqual(backActions, [])
        XCTAssertNil(engine.activeOverrides[.output])
    }

    // 9. Reconnect re-assertion vs already-connected override respect
    func testReconnectReassertionVsAlreadyConnectedRespect() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let engine = PolicyEngine(config: makeConfig())

        // Start with only speakers connected, user sets override to monitorDP? Actually start with speakers + monitorDP
        _ = engine.syncInitialState(
            outputs: [speakers, monitorDP],
            inputs: [deskMic],
            currentOutputUID: speakers.uid,
            currentInputUID: deskMic.uid,
            now: t0
        )

        // User overrides to monitorDP while speakers IS already connected -> speakers must NOT hijack
        _ = engine.applyOverride(
            direction: .output,
            targetDevice: monitorDP,
            duration: .minutes(30),
            currentDefaultUID: monitorDP.uid,
            now: t0.addingTimeInterval(5)
        )
        XCTAssertEqual(engine.activeOverrides[.output]?.targetUID, monitorDP.uid)

        // An unrelated lower device connects -> still respects monitorDP
        let unrelatedActions = engine.handleDevicesChanged(
            direction: .output,
            devices: [speakers, monitorDP, monitorHDMI],
            currentDefaultUID: monitorDP.uid,
            now: t0.addingTimeInterval(10)
        )
        XCTAssertEqual(unrelatedActions, [])
        XCTAssertEqual(engine.activeOverrides[.output]?.targetUID, monitorDP.uid)

        // Now headphones (NOT connected when override started, higher priority than monitorDP) connects -> clears override & switches!
        let reconnectActions = engine.handleDevicesChanged(
            direction: .output,
            devices: [speakers, monitorDP, monitorHDMI, headphones],
            currentDefaultUID: monitorDP.uid,
            now: t0.addingTimeInterval(15)
        )
        XCTAssertEqual(reconnectActions, [.setDefaultDevice(direction: .output, device: headphones)])
        XCTAssertNil(engine.activeOverrides[.output])
    }

    // 10. Auto-mute on headphone disconnect (both callback orderings)
    func testAutoMuteOnHeadphoneDisconnectBothCallbackOrderings() {
        let t0 = Date(timeIntervalSince1970: 1000)

        // Ordering A: DevicesChanged arrives first while macOS temporarily picked monitorHDMI
        let engineA = PolicyEngine(config: makeConfig())
        _ = engineA.syncInitialState(
            outputs: [headphones, speakers, monitorHDMI],
            inputs: [deskMic],
            currentOutputUID: headphones.uid,
            currentInputUID: deskMic.uid,
            now: t0
        )
        let actionsA = engineA.handleDevicesChanged(
            direction: .output,
            devices: [speakers, monitorHDMI],
            currentDefaultUID: monitorHDMI.uid,
            now: t0.addingTimeInterval(30)
        )
        XCTAssertEqual(actionsA, [
            .setDefaultDevice(direction: .output, device: speakers),
            .muteOutputDevice(device: speakers, disconnectedName: headphones.name)
        ])
        XCTAssertTrue(engineA.pendingPrompts.isEmpty)

        // Ordering B: DefaultChanged arrives first (saying speakers is now default, headphones gone)
        let engineB = PolicyEngine(config: makeConfig())
        _ = engineB.syncInitialState(
            outputs: [headphones, speakers, monitorHDMI],
            inputs: [deskMic],
            currentOutputUID: headphones.uid,
            currentInputUID: deskMic.uid,
            now: t0
        )
        let actionsB1 = engineB.handleDefaultChanged(
            direction: .output,
            newDefaultUID: monitorHDMI.uid,
            connected: [speakers, monitorHDMI],
            now: t0.addingTimeInterval(30)
        )
        XCTAssertEqual(actionsB1, [
            .setDefaultDevice(direction: .output, device: speakers),
            .muteOutputDevice(device: speakers, disconnectedName: headphones.name)
        ])
        // Follow-up DevicesChanged for the same disconnect must NOT double-mute
        let actionsB2 = engineB.handleDevicesChanged(
            direction: .output,
            devices: [speakers, monitorHDMI],
            currentDefaultUID: speakers.uid,
            now: t0.addingTimeInterval(30.1)
        )
        XCTAssertEqual(actionsB2, [])
        XCTAssertTrue(engineB.pendingPrompts.isEmpty)
    }

    // 11. Self-initiated switch echo suppression
    func testSelfInitiatedEchoIsSuppressed() {
        let t0 = Date(timeIntervalSince1970: 1000)
        let engine = PolicyEngine(config: makeConfig())

        let initActions = engine.syncInitialState(
            outputs: [headphones, speakers],
            inputs: [deskMic],
            currentOutputUID: speakers.uid,
            currentInputUID: deskMic.uid,
            now: t0
        )
        XCTAssertEqual(initActions, [.setDefaultDevice(direction: .output, device: headphones)])

        // CoreAudio echoes back the default change to headphones 0.1s later
        let echoActions = engine.handleDefaultChanged(
            direction: .output,
            newDefaultUID: headphones.uid,
            connected: [headphones, speakers],
            now: t0.addingTimeInterval(0.1)
        )
        XCTAssertEqual(echoActions, [])
        XCTAssertTrue(engine.pendingPrompts.isEmpty)
    }

    // 12. ConfigStore round-trip and normalization
    func testConfigStoreRoundTripAndNormalization() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AudioAnchorTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let configURL = tempDir.appendingPathComponent("config.json")
        let store = ConfigStore(fileURL: configURL)

        let rawConfig = AppConfig(
            outputPriority: [
                .device(uid: headphones.uid, cachedName: headphones.name, transport: .bluetooth),
                .device(uid: headphones.uid, cachedName: headphones.name, transport: .bluetooth) // duplicate
            ],
            inputPriority: []
        )

        try store.save(rawConfig)
        let loaded = try XCTUnwrap(store.load())

        // Duplicate removed and unknownDevicesPlaceholder guaranteed present
        XCTAssertEqual(loaded.outputPriority, [
            .device(uid: headphones.uid, cachedName: headphones.name, transport: .bluetooth),
            .unknownDevicesPlaceholder
        ])
        XCTAssertEqual(loaded.inputPriority, [.unknownDevicesPlaceholder])
    }
}
