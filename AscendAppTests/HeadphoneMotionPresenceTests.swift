@preconcurrency import CoreMotion
import Foundation
import os
import Testing

@testable import AscendApp

/// A climber with no headphones connected started a Monserrate Live Climb in production on
/// 2026-12-06 and climbed 144 seconds that counted nothing: 0 motion samples, no headphone audio
/// output at start or at save. "Headphones required" never appeared, because the check behind it
/// read `CMHeadphoneMotionManager.isDeviceMotionAvailable` - whether the iPhone supports headphone
/// motion, true on every iPhone - so the same workout recorded a motion-capable headphone as
/// connected. These pin the replacement: a start is allowed only once a motion sample proves
/// headphones are there, and a session that still gets none says why in its own record.
@MainActor
@Suite("Headphones are proven by motion, not by device support")
struct HeadphoneMotionPresenceTests {
    // MARK: - The pre-countdown probe

    @Test("No headphones connected stops the start at Headphones required")
    func noHeadphonesStopsTheStart() async {
        let manager = FakeHeadphoneMotionManager()
        #expect(manager.isDeviceMotionAvailable, "the signal the old gate read says yes with nothing connected")
        var polls = 0
        let probe = HeadphoneMotionPresenceProbe(
            makeManager: { manager },
            sleep: { _ in polls += 1 }
        )

        let result = await probe.probe()

        #expect(result.presence == .noMotion)
        #expect(result.firstMotionAfterSeconds == nil)
        #expect(polls == Int(HeadphoneMotionPresenceProbe.timeout / HeadphoneMotionPresenceProbe.pollInterval))
        #expect(manager.startDeviceMotionCallCount == 1)
        #expect(!manager.isDeviceMotionActive, "the probe's stream never outlives the probe")
        #expect(
            HeadphoneSessionStartRequirement(motionAccess: .authorized, headphones: result.presence, gate: .block)
                == .headphonesRequired
        )
    }

    @Test("Connected headphones pass as soon as their first sample lands")
    func connectedHeadphonesPass() async {
        let manager = FakeHeadphoneMotionManager()
        let clock = OSAllocatedUnfairLock(initialState: Date(timeIntervalSince1970: 1_796_000_000))
        var polls = 0
        let probe = HeadphoneMotionPresenceProbe(
            makeManager: { manager },
            sleep: { interval in
                polls += 1
                clock.withLock { $0 = $0.addingTimeInterval(TimeInterval(interval.components.attoseconds) / 1e18) }
                if polls == 3 {
                    manager.deliverMotion()
                }
            },
            now: { clock.withLock { $0 } }
        )

        let result = await probe.probe()

        #expect(result.presence == .receivingMotion)
        #expect(result.firstMotionAfterSeconds == 0.3)
        #expect(polls == 3, "no waiting past the first sample")
        #expect(!manager.isDeviceMotionActive)
        #expect(
            HeadphoneSessionStartRequirement(motionAccess: .authorized, headphones: result.presence, gate: .block) == .ready
        )
    }

    @Test("A stream that only errors reads as no motion and keeps the error's name")
    func streamErrorIsKept() async {
        let manager = FakeHeadphoneMotionManager()
        var polls = 0
        let probe = HeadphoneMotionPresenceProbe(
            makeManager: { manager },
            sleep: { _ in
                polls += 1
                if polls == 1 {
                    manager.deliver(error: CMErrorNotAvailable)
                }
            }
        )

        let result = await probe.probe()

        #expect(result.presence == .noMotion)
        #expect(result.streamError == "not_available")
    }

    // MARK: - What a session records

    @Test("A session with no headphones records why nothing arrived")
    func silentSessionRecordsItsDiagnostics() async throws {
        let manager = FakeHeadphoneMotionManager()
        let session = HeadphoneMotionSessionService(motionManager: manager, motionAccess: { .authorized })
        try session.startRecording()

        manager.deliver(error: CMErrorNotAvailable)
        try await Self.waitUntil { manager.startDeviceMotionCallCount == 2 }
        let result = try await session.stopRecording()

        let diagnostics = try #require(result.diagnostics)
        #expect(result.sampleCount == 0)
        #expect(diagnostics.motionAccessAtStart == .authorized)
        #expect(diagnostics.motionAccessAtStop == .authorized)
        #expect(diagnostics.firstMotionAfterSeconds == nil)
        #expect(diagnostics.streamErrors == ["not_available": 1])
        #expect(diagnostics.headphoneConnectEvents == 0)
        #expect(!diagnostics.wasReceivingMotionAtStop)
        #expect(diagnostics.deviceHardware?.isEmpty == false)
        #expect(diagnostics.osVersion?.isEmpty == false)
    }

    @Test("A session with headphones records when motion started and that it was flowing at stop")
    func flowingSessionRecordsItsDiagnostics() async throws {
        let manager = FakeHeadphoneMotionManager()
        let session = HeadphoneMotionSessionService(motionManager: manager, motionAccess: { .authorized })
        try session.startRecording()

        manager.reportConnection(true)
        // A session publishes every fifth sample.
        for _ in 0..<5 {
            manager.deliverMotion()
        }
        try await Self.waitUntil { session.sampleCount == 5 }
        let result = try await session.stopRecording()

        let diagnostics = try #require(result.diagnostics)
        #expect(result.sampleCount == 5)
        #expect(diagnostics.headphoneConnectEvents == 1)
        #expect(diagnostics.firstMotionAfterSeconds != nil)
        #expect(diagnostics.wasReceivingMotionAtStop)
        #expect(diagnostics.streamErrors == nil)
    }

    @Test("A routine ended while paused still records that motion was flowing before the pause")
    func pausedThenStoppedSessionKeepsItsMotion() async throws {
        let manager = FakeHeadphoneMotionManager()
        let session = HeadphoneMotionSessionService(motionManager: manager, motionAccess: { .authorized })
        try session.startRecording()
        manager.reportConnection(true)
        for _ in 0..<5 {
            manager.deliverMotion()
        }
        try await Self.waitUntil { session.sampleCount == 5 }

        try session.pauseRecording()
        let result = try await session.stopRecording()

        let diagnostics = try #require(result.diagnostics)
        #expect(diagnostics.wasReceivingMotionAtStop)
    }

    @Test("Headphones that disconnect during a pause are not recorded as flowing at stop")
    func disconnectDuringPauseIsNotFlowing() async throws {
        let manager = FakeHeadphoneMotionManager()
        let session = HeadphoneMotionSessionService(motionManager: manager, motionAccess: { .authorized })
        try session.startRecording()
        manager.reportConnection(true)
        for _ in 0..<5 {
            manager.deliverMotion()
        }
        try await Self.waitUntil { session.sampleCount == 5 }

        try session.pauseRecording()
        manager.reportConnection(false)
        try await Self.waitUntil { !session.isConnected }
        let result = try await session.stopRecording()

        let diagnostics = try #require(result.diagnostics)
        #expect(!diagnostics.wasReceivingMotionAtStop)
        #expect(diagnostics.headphoneDisconnectEvents == 1)
    }

    @Test("A saved routine keeps its headphone family and drops the headphone's name")
    func savedRoutineStoresNoHeadphoneName() async throws {
        let container = try RetainedModelContainer.inMemory(
            for: ActiveHeadphoneWorkoutDraft.self, Workout.self, WorkoutSourceLink.self,
            WorkoutParticipation.self, ClimbAttempt.self, BestEffortCacheEntry.self,
            BestEffortCacheMetadata.self
        )
        let suiteName = "HeadphoneMotionPresenceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let motion = FakeHeadphoneMotionSession()
        var diagnostics = Self.diagnostics()
        diagnostics.wasReceivingMotionAtStop = true
        let startedAt = Date(timeIntervalSince1970: 1_796_000_000)
        motion.stopResult = HeadphoneMotionSessionResult(
            startedAt: startedAt,
            endedAt: startedAt.addingTimeInterval(60),
            duration: 60,
            steps: 80,
            sampleCount: 3_000,
            stopReason: .userStopped,
            diagnostics: diagnostics
        )
        let viewModel = ActiveRoutineViewModel(
            routine: Routine(
                id: UUID(uuidString: "77777777-7777-7777-7777-777777777777")!,
                name: "Named Headphones Routine",
                source: .builtin,
                intervals: [RoutineInterval(duration: 60, intensityValue: 8, order: 0)],
                templateId: "named_headphones_routine"
            ),
            leaderboardService: StubLiveReplayLeaderboardService(),
            motionSession: motion,
            backgroundSessionService: FakeLiveClimbBackgroundSession(),
            draftStore: ActiveHeadphoneWorkoutDraftStore(userDefaults: defaults),
            audioRoute: { Self.namedAirPods }
        )

        viewModel.startSession(modelContext: container.mainContext, skipsCountdown: true)
        viewModel.stopTimer()
        try #require(motion.startRecordingCallCount == 1)
        motion.status = .recording
        let workout = try await viewModel.saveRecordedWorkout(modelContext: container.mainContext)

        let metadata = try #require(HeadphoneMotionWorkoutMetadata.decode(from: workout.sourceMetadata))
        let routeAtStart = try #require(metadata.headphoneRouteAtStart)
        let routeAtSave = try #require(metadata.headphoneRouteAtSave)
        for route in [routeAtStart, routeAtSave] {
            #expect(route.rawPortName == nil)
            #expect(route.family == .airPodsPro)
            #expect(route.isHeadphoneClassOutputConnected)
        }
        #expect(metadata.isMotionCapableHeadphoneConnectedAtSave == true)
        #expect(workout.sourceMetadata?.contains(Self.namedAirPods.rawPortName ?? "-") == false)
    }

    // MARK: - Why a session got no motion

    @Test(
        "A session that got no motion names the most certain reason",
        arguments: [
            (HeadphoneMotionPresenceTests.diagnostics(access: .denied), HeadphoneMotionPresenceTests.noOutput, HeadphoneMotionAbsenceReason.motionAccessOff),
            (HeadphoneMotionPresenceTests.diagnostics(access: .notDetermined), HeadphoneMotionPresenceTests.noOutput, .motionAccessUndetermined),
            (HeadphoneMotionPresenceTests.diagnostics(connects: 1), HeadphoneMotionPresenceTests.noOutput, .connectedWithoutMotion),
            (HeadphoneMotionPresenceTests.diagnostics(), HeadphoneMotionPresenceTests.thirdPartyBuds, .headphonesWithoutMotion),
            (HeadphoneMotionPresenceTests.diagnostics(), HeadphoneMotionPresenceTests.noOutput, .noHeadphoneOutput)
        ]
    )
    func absenceReason(
        diagnostics: HeadphoneMotionSessionDiagnostics,
        route: HeadphoneAudioRouteSnapshot,
        expected: HeadphoneMotionAbsenceReason
    ) {
        #expect(
            HeadphoneMotionAbsenceReason.classify(
                sampleCount: 0,
                diagnostics: diagnostics,
                routeAtStart: route,
                routeAtSave: route
            ) == expected
        )
    }

    @Test("A session that got motion has no absence reason")
    func motionMeansNoAbsenceReason() {
        #expect(
            HeadphoneMotionAbsenceReason.classify(
                sampleCount: 1,
                diagnostics: Self.diagnostics(),
                routeAtStart: Self.noOutput,
                routeAtSave: Self.noOutput
            ) == nil
        )
    }

    @Test("The production climb's record now says no headphones were connected")
    func productionShapedClimbExplainsItself() throws {
        let diagnostics = Self.diagnostics()
        let metadata = HeadphoneMotionWorkoutMetadata(
            sampleCount: 0,
            climbId: "monserrate",
            targetStepCount: 1_605,
            stopReason: .userStopped,
            headphoneRouteAtStart: Self.noOutput,
            headphoneRouteAtSave: Self.noOutput,
            isMotionCapableHeadphoneConnectedAtStart: diagnostics.wasReceivingMotionAtStart,
            isMotionCapableHeadphoneConnectedAtSave: diagnostics.wasReceivingMotionAtStop,
            didHeadphoneMotionDataFlow: false,
            motionDiagnostics: diagnostics
        )

        let json = try #require(metadata.jsonString)
        #expect(json.contains("\"noMotionReason\":\"no_headphone_output\""))
        #expect(json.contains("\"isMotionCapableHeadphoneConnectedAtStart\":false"))
        #expect(json.contains("\"motionAccessAtStart\":\"authorized\""))
        #expect(json.contains("\"presence\":\"no_motion\""))

        let decoded = try #require(HeadphoneMotionWorkoutMetadata.decode(from: json))
        #expect(decoded == metadata)
    }

    @Test("Diagnostics survive the source metadata size cap in the worst case")
    func diagnosticsFitTheCap() throws {
        var diagnostics = Self.diagnostics(connects: 99)
        diagnostics.presenceGateMode = .block
        for name in ["not_available", "not_authorized", "not_entitled", "cm_102", "cm_103", "other"] {
            for _ in 0..<999 { diagnostics.recordStreamError(name) }
        }
        let longName = String(repeating: "A", count: 248)
        let route = HeadphoneAudioRouteSnapshot(
            rawPortName: longName,
            rawPortType: "BluetoothA2DPOutput",
            family: .other,
            isHeadphoneClassOutputConnected: true
        )
        let corrections = (0..<20).map {
            HeadphoneMotionStepCorrection(
                elapsedSeconds: 100_000 + $0,
                detectedSteps: 99_999,
                correctedSteps: 99_998,
                deltaSteps: -1,
                trackingGapDurationSeconds: 12_345.67,
                totalUnavailableDurationSeconds: 23_456.78,
                interruptionCount: 999
            )
        }
        let metadata = HeadphoneMotionWorkoutMetadata(
            sampleCount: 0,
            climbId: String(repeating: "c", count: 64),
            targetStepCount: 99_999,
            stopReason: .userStopped,
            splitCurve: LiveReplaySplitCurve(intervalSeconds: 10, steps: Array(repeating: 99_999, count: 40)),
            stepCorrections: corrections,
            headphoneRouteAtStart: route,
            headphoneRouteAtSave: route,
            didHeadphoneMotionDataFlow: false,
            motionDiagnostics: diagnostics
        )

        let json = try #require(metadata.jsonString)
        #expect(json.utf8.count <= WorkoutRemoteSyncLimits.maximumSourceMetadataLength)
        let decoded = try #require(HeadphoneMotionWorkoutMetadata.decode(from: json))
        #expect(decoded.motionDiagnostics == diagnostics, "the diagnostics are kept; old corrections go first")
        #expect(decoded.noMotionReason == .connectedWithoutMotion)
    }

    // MARK: - The heartbeat of a session that is never saved

    @Test("A heartbeat carries the motion sample count only when it has one")
    func heartbeatCarriesMotionSampleCount() {
        let silent = AttemptHeartbeat(
            sessionID: "s1", mode: .liveClimb, steps: 0, durationSeconds: 312,
            startedAt: Date(timeIntervalSince1970: 1_796_000_000), climbId: "charminar",
            state: .ended, outcome: .discarded, motionSampleCount: 0
        )
        let silentDocument = FirestoreAttemptHeartbeatRepository.document(for: silent, appVersion: "1.3.1")
        #expect(silentDocument["motionSampleCount"] as? Int == 0)

        let older = AttemptHeartbeat(
            sessionID: "s2", mode: .routine, steps: 0, durationSeconds: 33,
            startedAt: Date(timeIntervalSince1970: 1_796_000_000), climbId: nil,
            state: .open, outcome: nil
        )
        #expect(FirestoreAttemptHeartbeatRepository.document(for: older, appVersion: "1.3.1")["motionSampleCount"] == nil)
    }

    // MARK: - Helpers

    /// The production climber's route at start and save: no headphone-class output at all.
    nonisolated static let noOutput = HeadphoneAudioRouteSnapshot.none

    nonisolated static let namedAirPods = HeadphoneAudioRouteSnapshot(
        rawPortName: "Sam's AirPods Pro",
        rawPortType: "BluetoothA2DPOutput",
        family: .airPodsPro,
        isHeadphoneClassOutputConnected: true
    )

    nonisolated static let thirdPartyBuds = HeadphoneAudioRouteSnapshot(
        rawPortName: "Buds",
        rawPortType: "BluetoothA2DPOutput",
        family: .other,
        isHeadphoneClassOutputConnected: true
    )

    nonisolated static func diagnostics(
        access: HeadphoneMotionAuthorizationState = .authorized,
        connects: Int = 0
    ) -> HeadphoneMotionSessionDiagnostics {
        HeadphoneMotionSessionDiagnostics(
            motionAccessAtStart: access,
            motionAccessAtStop: access,
            presenceProbe: HeadphoneMotionPresenceProbeResult(
                presence: .noMotion,
                firstMotionAfterSeconds: nil,
                streamError: nil
            ),
            headphoneConnectEvents: connects,
            deviceHardware: "iPhone17,1",
            osVersion: "26.1.0"
        )
    }

    /// A ceiling, not a delay: it returns the moment the condition holds.
    private static func waitUntil(
        timeout: Duration = .seconds(15),
        _ condition: @MainActor () -> Bool
    ) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            guard clock.now < deadline else {
                Issue.record("condition did not hold within \(timeout)")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
