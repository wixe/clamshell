import XCTest
@testable import ClamshellCore

final class ClamshellTests: XCTestCase {
    func testDefaultConfigValues() {
        let cfg = ClamshellConfig.default
        XCTAssertEqual(cfg.mode, .indefinite)
        XCTAssertTrue(cfg.clamshellBlackoutEnabled)
        XCTAssertEqual(cfg.idleDimSeconds, 300)
        XCTAssertEqual(cfg.savedBrightness, 0.65, accuracy: 0.001)
        XCTAssertEqual(cfg.batteryFloorPercent, 20)
    }

    func testVersionComparison() {
        XCTAssertTrue(UpdateChecker.isVersion("0.2.0", newerThan: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isVersion("0.1.0", newerThan: "0.1.0"))
        XCTAssertFalse(UpdateChecker.isVersion("0.0.9", newerThan: "0.1.0"))
    }

    func testHardwareTelemetryRead() {
        let monitor = HardwareMonitor()
        let tel = monitor.readTelemetry()
        XCTAssertGreaterThanOrEqual(tel.currentBrightness, 0.0)
        XCTAssertLessThanOrEqual(tel.currentBrightness, 1.0)
        XCTAssertGreaterThanOrEqual(tel.batteryPercent, 0)
        XCTAssertLessThanOrEqual(tel.batteryPercent, 100)
    }

    func testLayoutPathsAreLowercaseForCommandsAndDaemon() {
        XCTAssertEqual(ClamshellLayout.cliBinary, "/usr/local/bin/clamshell")
        XCTAssertEqual(ClamshellLayout.supportDirectory, "/Library/Application Support/clamshell")
        XCTAssertEqual(ClamshellLayout.daemonBinary, "/Library/Application Support/clamshell/clamshelld")
        XCTAssertEqual(ClamshellLayout.appBundle, "/Applications/Clamshell.app")
    }

    func testFunctionalPolicyTimedExpirationAndSafetyFloor() {
        let now = 1_795_000_000.0
        let expiredCfg = ClamshellConfig(
            mode: .timed,
            timedDurationMinutes: 60,
            timedExpiresAtEpoch: now - 30.0
        )
        let openTel = HardwareTelemetry(
            isClamshellClosed: false,
            currentBrightness: 0.75,
            displayOnline: true,
            displayResolution: "1680×1050",
            builtInSpeakersMuted: false,
            audioOutputDeviceName: "MacBook Pro Speakers",
            hidIdleSeconds: 2.0,
            isACConnected: true,
            isCharging: false,
            batteryPercent: 80,
            wattageW: 0.0,
            sleepDisabledKernel: true,
            screenLocked: false,
            thermalState: "Nominal"
        )

        let expiredStep = ClamshellPolicy.evaluate(
            config: expiredCfg,
            state: .initial,
            tracker: .initial,
            telemetry: openTel,
            brightnessReadable: true,
            nowEpoch: now
        )
        XCTAssertEqual(expiredStep.config.mode, .off)
        XCTAssertNil(expiredStep.config.timedExpiresAtEpoch)
        XCTAssertFalse(expiredStep.state.isAwakeAsserted)
        XCTAssertTrue(expiredStep.effects.contains {
            if case .saveConfig = $0 { return true }
            return false
        })
        XCTAssertEqual(
            ClamshellPolicy.menuBarTitle(isClamshellClosed: false, currentBrightness: 0.75, config: expiredCfg, nowEpoch: now),
            "🌙 Off"
        )

        // Battery safety floor pauses keep-awake when on battery at or below floor
        let lowBattTel = HardwareTelemetry(
            isClamshellClosed: false,
            currentBrightness: 0.5,
            displayOnline: true,
            displayResolution: "1680×1050",
            hidIdleSeconds: 0,
            isACConnected: false,
            isCharging: false,
            batteryPercent: 18,
            wattageW: -8.5,
            sleepDisabledKernel: true,
            screenLocked: false,
            thermalState: "Nominal"
        )
        let floorStep = ClamshellPolicy.evaluate(
            config: .default,
            state: .initial,
            tracker: .initial,
            telemetry: lowBattTel,
            brightnessReadable: true,
            nowEpoch: now
        )
        XCTAssertFalse(floorStep.state.isAwakeAsserted)
        XCTAssertTrue(floorStep.effects.contains(.setAwakeAssertions(systemAwake: false, displayAwake: false)))
    }

    func testFunctionalPolicyClosedLidNoSpamAndOpenRestore() {
        let now = 1_795_000_000.0
        let closedUnreadableTel = HardwareTelemetry(
            isClamshellClosed: true,
            currentBrightness: 0.0,
            displayOnline: false,
            displayResolution: "Headless/Virtual",
            builtInSpeakersMuted: false,
            hidIdleSeconds: 0,
            isACConnected: true,
            isCharging: false,
            batteryPercent: 55,
            wattageW: 0,
            sleepDisabledKernel: true,
            screenLocked: false,
            thermalState: "Nominal"
        )

        // First closed-lid tick drives 0% brightness and mutes speakers once
        let firstClosed = ClamshellPolicy.evaluate(
            config: .default,
            state: .initial,
            tracker: .initial,
            telemetry: closedUnreadableTel,
            brightnessReadable: false,
            nowEpoch: now
        )
        XCTAssertTrue(firstClosed.effects.contains(.setBrightness(0.0)))
        XCTAssertTrue(firstClosed.effects.contains(.setSpeakersMuted(true)))

        // Steady-state closed-lid tick with speakers already muted and unreadable display does NOT spam brightness or mute
        let steadyTel = HardwareTelemetry(
            isClamshellClosed: true,
            currentBrightness: 0.0,
            displayOnline: false,
            displayResolution: "Headless/Virtual",
            builtInSpeakersMuted: true,
            hidIdleSeconds: 0,
            isACConnected: true,
            isCharging: false,
            batteryPercent: 55,
            wattageW: 0,
            sleepDisabledKernel: true,
            screenLocked: false,
            thermalState: "Nominal"
        )
        let secondClosed = ClamshellPolicy.evaluate(
            config: firstClosed.config,
            state: firstClosed.state,
            tracker: firstClosed.tracker,
            telemetry: steadyTel,
            brightnessReadable: false,
            nowEpoch: now + 10
        )
        XCTAssertFalse(secondClosed.effects.contains {
            if case .setBrightness = $0 { return true }
            if case .setSpeakersMuted = $0 { return true }
            return false
        })

        // Opening lid restores saved brightness (0.65) and unmutes speakers
        let openedTel = HardwareTelemetry(
            isClamshellClosed: false,
            currentBrightness: 0.0,
            displayOnline: true,
            displayResolution: "1680×1050",
            builtInSpeakersMuted: true,
            hidIdleSeconds: 0,
            isACConnected: true,
            isCharging: false,
            batteryPercent: 55,
            wattageW: 0,
            sleepDisabledKernel: true,
            screenLocked: false,
            thermalState: "Nominal"
        )
        let openedStep = ClamshellPolicy.evaluate(
            config: secondClosed.config,
            state: secondClosed.state,
            tracker: secondClosed.tracker,
            telemetry: openedTel,
            brightnessReadable: true,
            nowEpoch: now + 12
        )
        XCTAssertTrue(openedStep.effects.contains(.setBrightness(0.65)))
        XCTAssertTrue(openedStep.effects.contains(.setSpeakersMuted(false)))
        XCTAssertFalse(openedStep.state.isSpeakerMutedByClamshell)
    }

    func testSocketIPCRoundTripAndMissingSocket() {
        let missingPath = "/tmp/cs-missing-\(UUID().uuidString.prefix(8)).sock"
        XCTAssertFalse(UnixSocketClient.isSocketPresent(missingPath))
        XCTAssertNil(UnixSocketClient.send("STATUS", socketPath: missingPath))

        let sockPath = "/tmp/cs-ipc-\(UUID().uuidString.prefix(8)).sock"
        let gov = ClamshellGovernor(config: .default)
        let server = UnixSocketServer(socketPath: sockPath, governor: gov)
        server.start()
        defer { server.stop() }
        Thread.sleep(forTimeInterval: 0.05)

        XCTAssertTrue(UnixSocketClient.isSocketPresent(sockPath))
        let statusResp = UnixSocketClient.send("STATUS", socketPath: sockPath)
        XCTAssertTrue(statusResp?.contains("\"governor\"") == true)
        XCTAssertFalse(UnixSocketClient.isSuccess(UnixSocketClient.send("FLOOR 99", socketPath: sockPath)))
        XCTAssertFalse(UnixSocketClient.isSuccess(UnixSocketClient.send("IDLE -5", socketPath: sockPath)))
    }

    func testExternalDisplayAwakeAssertionFiltering() {
        let ownPID: Int32 = 100
        // Only own PID or another Clamshell process holding display assertion -> false
        let onlyClamshell: [Int32: [[String: Any]]] = [
            ownPID: [["AssertType": "PreventUserIdleDisplaySleep", "AssertName": "Video", "AssertLevel": 255]],
            200: [["AssertType": "PreventUserIdleDisplaySleep", "AssertName": "Clamshell Keep-Awake Engine (WindowServer Online)", "AssertLevel": 255]],
            300: [["AssertType": "PreventUserIdleSystemSleep", "AssertName": "Background Sync", "AssertLevel": 255]],
            400: [["AssertType": "PreventUserIdleDisplaySleep", "AssertName": "Paused Video", "AssertLevel": 0]]
        ]
        XCTAssertFalse(HardwareMonitor.hasExternalDisplayAwakeAssertion(in: onlyClamshell, ownPID: ownPID))

        // Browser / video player holding PreventUserIdleDisplaySleep -> true
        var withVideo = onlyClamshell
        withVideo[500] = [["AssertType": "PreventUserIdleDisplaySleep", "AssertName": "Video Wake Lock", "AssertLevel": 255]]
        XCTAssertTrue(HardwareMonitor.hasExternalDisplayAwakeAssertion(in: withVideo, ownPID: ownPID))

        // Legacy NoDisplaySleepAssertion -> true
        let withLegacy: [Int32: [[String: Any]]] = [
            600: [["AssertType": "NoDisplaySleepAssertion", "AssertName": "VLC media playback", "AssertLevel": 1]]
        ]
        XCTAssertTrue(HardwareMonitor.hasExternalDisplayAwakeAssertion(in: withLegacy, ownPID: ownPID))
    }

    func testFunctionalPolicyDefersIdleDimDuringVideoPlayback() {
        let now = 1_795_000_000.0
        let cfg = ClamshellConfig(idleDimSeconds: 300, savedBrightness: 0.70)

        // 1. Open lid, idle > 300s, video playing -> does NOT dim
        let videoTel = HardwareTelemetry(
            isClamshellClosed: false,
            currentBrightness: 0.70,
            displayOnline: true,
            displayResolution: "1680×1050",
            hidIdleSeconds: 450.0,
            externalDisplayAwakeAsserted: true,
            isACConnected: true,
            isCharging: false,
            batteryPercent: 80,
            wattageW: 0,
            sleepDisabledKernel: true,
            screenLocked: false,
            thermalState: "Nominal"
        )
        let deferredStep = ClamshellPolicy.evaluate(
            config: cfg,
            state: .initial,
            tracker: ClamshellTracker(wasClamshellClosed: false),
            telemetry: videoTel,
            brightnessReadable: true,
            nowEpoch: now
        )
        XCTAssertFalse(deferredStep.state.isBacklightBlackedOut)
        XCTAssertEqual(deferredStep.state.blackoutReason, "Active (Video / App Awake)")
        XCTAssertFalse(deferredStep.effects.contains {
            if case .setBrightness = $0 { return true }
            return false
        })

        // 2. Video stops while still idle -> dims to 0%
        let stoppedTel = HardwareTelemetry(
            isClamshellClosed: false,
            currentBrightness: 0.70,
            displayOnline: true,
            displayResolution: "1680×1050",
            hidIdleSeconds: 460.0,
            externalDisplayAwakeAsserted: false,
            isACConnected: true,
            isCharging: false,
            batteryPercent: 80,
            wattageW: 0,
            sleepDisabledKernel: true,
            screenLocked: false,
            thermalState: "Nominal"
        )
        let dimmedStep = ClamshellPolicy.evaluate(
            config: deferredStep.config,
            state: deferredStep.state,
            tracker: deferredStep.tracker,
            telemetry: stoppedTel,
            brightnessReadable: true,
            nowEpoch: now + 10
        )
        XCTAssertTrue(dimmedStep.state.isBacklightBlackedOut)
        XCTAssertTrue(dimmedStep.effects.contains(.setBrightness(0.0)))

        // 3. Video resumes while idle-dimmed -> restores brightness
        let resumedTel = HardwareTelemetry(
            isClamshellClosed: false,
            currentBrightness: 0.0,
            displayOnline: true,
            displayResolution: "1680×1050",
            hidIdleSeconds: 470.0,
            externalDisplayAwakeAsserted: true,
            isACConnected: true,
            isCharging: false,
            batteryPercent: 80,
            wattageW: 0,
            sleepDisabledKernel: true,
            screenLocked: false,
            thermalState: "Nominal"
        )
        let restoredStep = ClamshellPolicy.evaluate(
            config: dimmedStep.config,
            state: dimmedStep.state,
            tracker: dimmedStep.tracker,
            telemetry: resumedTel,
            brightnessReadable: true,
            nowEpoch: now + 20
        )
        XCTAssertFalse(restoredStep.state.isBacklightBlackedOut)
        XCTAssertTrue(restoredStep.effects.contains(.setBrightness(0.70)))

        // 4. Closing lid STILL blacks out even when a video is playing
        let closedVideoTel = HardwareTelemetry(
            isClamshellClosed: true,
            currentBrightness: 0.70,
            displayOnline: true,
            displayResolution: "1680×1050",
            hidIdleSeconds: 0.0,
            externalDisplayAwakeAsserted: true,
            isACConnected: true,
            isCharging: false,
            batteryPercent: 80,
            wattageW: 0,
            sleepDisabledKernel: true,
            screenLocked: false,
            thermalState: "Nominal"
        )
        let closedStep = ClamshellPolicy.evaluate(
            config: restoredStep.config,
            state: restoredStep.state,
            tracker: restoredStep.tracker,
            telemetry: closedVideoTel,
            brightnessReadable: true,
            nowEpoch: now + 30
        )
        XCTAssertTrue(closedStep.state.isBacklightBlackedOut)
        XCTAssertTrue(closedStep.effects.contains(.setBrightness(0.0)))
    }
}
