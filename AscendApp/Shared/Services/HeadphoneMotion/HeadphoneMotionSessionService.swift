@preconcurrency import CoreMotion
import Foundation
import Observation

enum HeadphoneMotionSessionStatus: Equatable {
    case idle
    case waitingForMotion
    case recording
    case paused
    case stopping
    case finished
    case failed(String)

    var isRecording: Bool {
        switch self {
        case .waitingForMotion, .recording:
            return true
        case .idle, .paused, .stopping, .finished, .failed:
            return false
        }
    }

    var isPaused: Bool {
        self == .paused
    }
}

enum HeadphoneMotionSessionError: LocalizedError, Sendable {
    case motionUnavailable
    case alreadyRecording
    case notRecording
    case missingStartDate

    var errorDescription: String? {
        switch self {
        case .motionUnavailable:
            return "Compatible headphone motion is not available."
        case .alreadyRecording:
            return "A headphone motion session is already recording."
        case .notRecording:
            return "No headphone motion session is recording."
        case .missingStartDate:
            return "The headphone motion session did not start correctly."
        }
    }
}

struct HeadphoneMotionSessionUpdate: Sendable {
    let stepCount: Int
    let sampleCount: Int
    let acceleration: HeadphoneMotionVector
    let didDetectStep: Bool
    let shouldPublish: Bool
}

@MainActor
@Observable
final class HeadphoneMotionSessionService {
    private var durationTimer: Timer?
    private var targetStepCount: Int?
    private var runner: HeadphoneMotionSessionRunner?
    private var recordingStartedAt: Date?
    private var originalRecordingStartedAt: Date?
    private var resumedBaseDuration: TimeInterval = 0
    private var resumedBaseSampleCount = 0
    private var rawCaptureResumeBase: HeadphoneMotionRawCaptureResumeBase?
    private var accumulatedPausedDuration: TimeInterval = 0
    private var pauseStartedAt: Date?
    private var lastMotionUpdateAt: Date?
    private var lastMotionRecoveryAttemptAt: Date?
    private var trackingUnavailableStartedAt: Date?
    private var accumulatedTrackingUnavailableDuration: TimeInterval = 0
    private var longestTrackingUnavailableDuration: TimeInterval = 0
    private var trackingInterruptionCount = 0
    private var rawStepCount = 0
    private var stepCorrectionOffset = 0
    private var stepCorrections: [HeadphoneMotionStepCorrection] = []
    private var diagnostics = HeadphoneMotionSessionDiagnostics()

    private(set) var isDeviceMotionAvailable = false
    private(set) var isConnected = false
    private(set) var status: HeadphoneMotionSessionStatus = .idle
    private(set) var stepCount = 0
    private(set) var sampleCount = 0
    private(set) var duration: TimeInterval = 0
    private(set) var currentAcceleration: HeadphoneMotionVector = .zero
    private(set) var targetReached = false
    private(set) var trackingIntegrity: HeadphoneMotionTrackingIntegrity = .verified
    /// Motion & Fitness is off, so the stream is refused rather than interrupted.
    ///
    /// The session keeps its place instead of failing: it resumes the moment the climber turns
    /// access back on, and the climber is told to go to Settings rather than to reconnect
    /// headphones that were never the problem.
    private(set) var isMotionAccessDenied = false
    private(set) var lastResolvedTrackingGap: HeadphoneMotionResolvedTrackingGap?
    private var onStepSample: ((LiveClimbStepSample) -> Void)?

    var stepCorrectionsSnapshot: [HeadphoneMotionStepCorrection] {
        stepCorrections
    }

    private let motionAccess: @Sendable () -> HeadphoneMotionAuthorizationState

    /// How long the stream may stay silent before the session calls it a dropout.
    static let motionStallInterval: TimeInterval = 4

    init(
        motionManager: any HeadphoneMotionManaging = CMHeadphoneMotionManager(),
        motionAccess: @escaping @Sendable () -> HeadphoneMotionAuthorizationState = {
            HeadphoneMotionAuthorizationState.current()
        }
    ) {
        self.motionAccess = motionAccess
        self.runner = HeadphoneMotionSessionRunner(
            motionManager: motionManager,
            onConnectionChange: { [weak self] connected in
                Task { @MainActor in
                    self?.handleConnectionChange(connected)
                }
            },
            onHeadphoneConnectionEvent: { [weak self] connected in
                Task { @MainActor in
                    self?.handleHeadphoneConnectionEvent(connected)
                }
            },
            onUpdate: { [weak self] update in
                Task { @MainActor in
                    self?.handleSessionUpdate(update)
                }
            },
            onError: { [weak self] message in
                Task { @MainActor in
                    self?.handleSessionError(message)
                }
            },
            onMotionAccessDenied: { [weak self] in
                Task { @MainActor in
                    self?.handleMotionAccessDenied()
                }
            },
            onStreamError: { [weak self] name in
                Task { @MainActor in
                    self?.diagnostics.recordStreamError(name)
                }
            },
            motionAccess: motionAccess
        )
        refreshAvailability()
    }

#if DEBUG || STAGING
    /// Test seam: primes the resume-inclusive session clock so consumers that
    /// derive timeline positions from `duration` can be exercised without a
    /// live CoreMotion feed. Never compiled into Release - nothing outside a
    /// test may rewrite a live session's clock.
    func primeDurationForTesting(_ duration: TimeInterval) {
        self.duration = max(duration, 0)
    }
#endif

    func refreshAvailability() {
        isDeviceMotionAvailable = runner?.isDeviceMotionAvailable ?? false
    }

    func setStepSampleHandler(_ handler: ((LiveClimbStepSample) -> Void)?) {
        onStepSample = handler
    }

    func startRecording(
        targetStepCount: Int? = nil,
        resumeState: HeadphoneMotionSessionResumeState? = nil
    ) throws {
        guard !status.isRecording, !status.isPaused else {
            throw HeadphoneMotionSessionError.alreadyRecording
        }

        refreshAvailability()
        guard isDeviceMotionAvailable else {
            status = .failed(HeadphoneMotionSessionError.motionUnavailable.localizedDescription)
            throw HeadphoneMotionSessionError.motionUnavailable
        }

        self.targetStepCount = targetStepCount
        let initialSteps = resumeState?.steps ?? 0
        let initialDuration = resumeState?.duration ?? 0
        let initialSampleCount = resumeState?.sampleCount ?? 0
        status = .waitingForMotion
        rawStepCount = 0
        stepCorrectionOffset = initialSteps
        stepCorrections = resumeState?.stepCorrections ?? []
        stepCount = initialSteps
        sampleCount = initialSampleCount
        duration = initialDuration
        currentAcceleration = .zero
        targetReached = targetStepCount.map { initialSteps >= $0 } ?? false
        lastResolvedTrackingGap = nil
        isMotionAccessDenied = false

        let startedAt = Date()
        recordingStartedAt = startedAt
        originalRecordingStartedAt = resumeState?.startedAt ?? startedAt
        resumedBaseDuration = initialDuration
        resumedBaseSampleCount = initialSampleCount
        rawCaptureResumeBase = resumeState.map {
            HeadphoneMotionRawCaptureResumeBase(steps: $0.steps, sampleCount: $0.sampleCount)
        }
        accumulatedPausedDuration = 0
        pauseStartedAt = nil
        lastMotionUpdateAt = nil
        lastMotionRecoveryAttemptAt = nil
        diagnostics = HeadphoneMotionSessionDiagnostics(
            motionAccessAtStart: motionAccess(),
            deviceHardware: DeviceHardwareIdentifier.current,
            osVersion: DeviceHardwareIdentifier.osVersion
        )
        if let trackingIntegrity = resumeState?.trackingIntegrity {
            restoreTrackingIntegrity(trackingIntegrity)
        } else {
            resetTrackingIntegrity()
        }
        runner?.startRecording(startedAt: startedAt)

        startDurationTimer()
    }

    func pauseRecording() throws {
        guard status.isRecording else {
            if status.isPaused { return }
            throw HeadphoneMotionSessionError.notRecording
        }

        let pausedAt = Date()
        duration = activeDuration(at: pausedAt)
        pauseStartedAt = pausedAt
        markTrackingAvailable(at: pausedAt)
        status = .paused
        durationTimer?.invalidate()
        durationTimer = nil
        runner?.pauseRecording(pausedAt: pausedAt)
    }

    func resumeRecording() throws {
        guard status.isPaused else {
            if status.isRecording { return }
            throw HeadphoneMotionSessionError.notRecording
        }

        let resumedAt = Date()
        if let pauseStartedAt {
            accumulatedPausedDuration += resumedAt.timeIntervalSince(pauseStartedAt)
        }
        pauseStartedAt = nil
        lastMotionUpdateAt = nil
        lastMotionRecoveryAttemptAt = nil
        status = isConnected ? .recording : .waitingForMotion
        if status == .waitingForMotion {
            markTrackingUnavailable(at: resumedAt)
        }
        runner?.resumeRecording(resumedAt: resumedAt)
        startDurationTimer()
    }

    func stopRecording(
        reason: HeadphoneMotionSessionStopReason = .userStopped
    ) async throws -> HeadphoneMotionSessionResult {
        guard status.isRecording || status.isPaused else {
            throw HeadphoneMotionSessionError.notRecording
        }

        let stoppedAt = Date()
        refreshTrackingIntegrity(at: stoppedAt)
        let finalTrackingIntegrity = trackingIntegrity
        var finalDiagnostics = diagnostics
        finalDiagnostics.motionAccessAtStop = motionAccess()
        let lastSamplingAt = pauseStartedAt ?? stoppedAt
        finalDiagnostics.wasReceivingMotionAtStop = isConnected && lastMotionUpdateAt.map {
            lastSamplingAt.timeIntervalSince($0) < Self.motionStallInterval
        } ?? false

        status = .stopping
        durationTimer?.invalidate()
        durationTimer = nil

        do {
            guard let runner else {
                throw HeadphoneMotionSessionError.notRecording
            }

            let sessionResult = try await withCheckedThrowingContinuation { continuation in
                runner.stopRecording(reason: reason) { result in
                    switch result {
                    case .success(let sessionResult):
                        continuation.resume(returning: sessionResult)
                    case .failure(let error):
                        continuation.resume(throwing: error)
                    }
                }
            }
            let finalSteps = correctedStepCount(rawSteps: sessionResult.steps)
            let finalSampleCount = resumedBaseSampleCount + sessionResult.sampleCount
            let result = HeadphoneMotionSessionResult(
                startedAt: originalRecordingStartedAt ?? sessionResult.startedAt,
                endedAt: stoppedAt,
                duration: activeDuration(at: stoppedAt),
                steps: finalSteps,
                sampleCount: finalSampleCount,
                stopReason: sessionResult.stopReason,
                trackingIntegrity: finalTrackingIntegrity,
                stepCorrections: stepCorrections,
                rawCapture: sessionResult.rawCapture?.resumed(from: rawCaptureResumeBase),
                diagnostics: finalDiagnostics
            )
            stepCount = result.steps
            sampleCount = result.sampleCount
            duration = result.duration
            rawStepCount = 0
            stepCorrectionOffset = 0
            stepCorrections = []
            recordingStartedAt = nil
            originalRecordingStartedAt = nil
            resumedBaseDuration = 0
            resumedBaseSampleCount = 0
            rawCaptureResumeBase = nil
            accumulatedPausedDuration = 0
            pauseStartedAt = nil
            lastMotionUpdateAt = nil
            lastMotionRecoveryAttemptAt = nil
            trackingUnavailableStartedAt = nil
            lastResolvedTrackingGap = nil
            isMotionAccessDenied = false
            status = .finished
            return result
        } catch {
            status = .failed(error.localizedDescription)
            throw error
        }
    }

    func applyStepCorrection(
        correctedSteps: Int,
        trackingGapDuration: TimeInterval? = nil
    ) -> HeadphoneMotionStepCorrection? {
        guard status.isRecording else { return nil }

        let now = Date()
        refreshTrackingIntegrity(at: now)

        let normalizedCorrectedSteps = max(correctedSteps, 0)
        let detectedSteps = stepCount
        let deltaSteps = normalizedCorrectedSteps - detectedSteps
        stepCorrectionOffset = normalizedCorrectedSteps - rawStepCount
        stepCount = normalizedCorrectedSteps

        let correction = HeadphoneMotionStepCorrection(
            elapsedSeconds: Int(activeDuration(at: now).rounded(.down)),
            detectedSteps: detectedSteps,
            correctedSteps: normalizedCorrectedSteps,
            deltaSteps: deltaSteps,
            trackingGapDurationSeconds: trackingGapDuration ??
                lastResolvedTrackingGap?.duration ??
                trackingIntegrity.currentUnavailableDuration,
            totalUnavailableDurationSeconds: trackingIntegrity.totalUnavailableDuration,
            interruptionCount: trackingIntegrity.interruptionCount
        )
        stepCorrections.append(correction)

        if let targetStepCount,
           stepCount >= targetStepCount {
            targetReached = true
        }

        return correction
    }

    /// CoreMotion's own connect and disconnect callbacks, counted for the climb's diagnostics.
    func handleHeadphoneConnectionEvent(_ connected: Bool) {
        if connected {
            diagnostics.headphoneConnectEvents += 1
        } else {
            diagnostics.headphoneDisconnectEvents += 1
        }
        handleConnectionChange(connected)
    }

    private func handleConnectionChange(_ connected: Bool) {
        isConnected = connected
        if connected, status == .waitingForMotion {
            status = .recording
            lastMotionUpdateAt = nil
            lastMotionRecoveryAttemptAt = nil
        } else if !connected, status == .recording {
            status = .waitingForMotion
            lastMotionUpdateAt = nil
            markTrackingUnavailable(at: Date())
        }
    }

    private func handleSessionUpdate(_ update: HeadphoneMotionSessionUpdate) {
        guard !status.isPaused else { return }

        let now = Date()
        isConnected = true
        isMotionAccessDenied = false
        if status == .waitingForMotion {
            status = .recording
        }
        markTrackingAvailable(at: now)

        lastMotionUpdateAt = now
        if diagnostics.firstMotionAfterSeconds == nil, let recordingStartedAt {
            diagnostics.firstMotionAfterSeconds =
                (max(now.timeIntervalSince(recordingStartedAt), 0) * 100).rounded() / 100
        }
        rawStepCount = update.stepCount
        let correctedSteps = correctedStepCount(rawSteps: update.stepCount)
        stepCount = correctedSteps
        sampleCount = resumedBaseSampleCount + update.sampleCount
        currentAcceleration = update.acceleration
        if update.didDetectStep {
            onStepSample?(
                LiveClimbStepSample(
                    elapsedSeconds: Int(activeDuration().rounded(.down)),
                    cumulativeSteps: correctedSteps,
                    source: .headphoneMotion
                )
            )
        }

        if let targetStepCount,
           correctedSteps >= targetStepCount {
            targetReached = true
        }
    }

    /// A stream error the disposition called fatal. The session is parked in `.failed`, which
    /// freezes the clock and stops checkpoints - so it is recorded loudly, because it used to be
    /// invisible even on the device (`docs/headphone-session-recovery.md`). Only the entitlement
    /// errors reach here now; everything that could clear on its own retries on the stall clock.
    private func handleSessionError(_ message: String) {
        status = .failed(message)
        isConnected = false
        markTrackingUnavailable(at: Date())
        AppDiagnosticsRecorder.shared.record(
            "headphone_motion_session_failed",
            level: .error,
            details: [
                "error": message,
                "steps": String(stepCount),
                "duration_seconds": String(Int(duration.rounded(.down)))
            ]
        )
    }

    func handleMotionAccessDenied(at now: Date = Date()) {
        guard status.isRecording else { return }

        isMotionAccessDenied = true
        isConnected = false
        if status == .recording {
            status = .waitingForMotion
        }
        lastMotionUpdateAt = nil
        markTrackingUnavailable(at: now)
    }

    private func startDurationTimer() {
        durationTimer?.invalidate()
        durationTimer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.handleRecordingTick(at: Date())
            }
        }
    }

    /// One pass of the recording clock. Driven by the duration timer; internal so the recovery
    /// paths can be stepped deterministically.
    func handleRecordingTick(at now: Date) {
        guard status.isRecording else { return }
        duration = activeDuration(at: now)
        refreshTrackingIntegrity(at: now)
        restartStalledMotionIfNeeded(at: now)
    }

    private func restartStalledMotionIfNeeded(at now: Date) {
        guard status.isRecording,
              !status.isPaused,
              let recordingStartedAt else {
            return
        }

        if isMotionAccessDenied {
            // Restarting a refused stream only earns the same refusal, so wait for the answer to
            // change - then restart at once rather than on the stall clock.
            guard !motionAccess().blocksStepCounting else { return }
            isMotionAccessDenied = false
            lastMotionRecoveryAttemptAt = now
            diagnostics.streamRestarts += 1
            runner?.restartDeviceMotionUpdatesIfNeeded()
            return
        }

        let lastUpdateAt = lastMotionUpdateAt ?? recordingStartedAt
        guard now.timeIntervalSince(lastUpdateAt) >= Self.motionStallInterval else { return }

        if status == .waitingForMotion {
            markTrackingUnavailable(at: now)
        } else if status == .recording {
            status = .waitingForMotion
            isConnected = false
            markTrackingUnavailable(at: now)
        }

        if let lastMotionRecoveryAttemptAt,
           now.timeIntervalSince(lastMotionRecoveryAttemptAt) < 5 {
            return
        }

        lastMotionRecoveryAttemptAt = now
        diagnostics.streamRestarts += 1
        runner?.restartDeviceMotionUpdatesIfNeeded()
    }

    private func activeDuration(at date: Date = Date()) -> TimeInterval {
        guard let recordingStartedAt else {
            return duration
        }

        let currentPauseDuration = pauseStartedAt.map { date.timeIntervalSince($0) } ?? 0
        return max(
            0,
            resumedBaseDuration + date.timeIntervalSince(recordingStartedAt) - accumulatedPausedDuration - currentPauseDuration
        )
    }

    private func correctedStepCount(rawSteps: Int) -> Int {
        max(rawSteps + stepCorrectionOffset, 0)
    }

    private func resetTrackingIntegrity() {
        trackingUnavailableStartedAt = nil
        accumulatedTrackingUnavailableDuration = 0
        longestTrackingUnavailableDuration = 0
        trackingInterruptionCount = 0
        trackingIntegrity = .verified
        lastResolvedTrackingGap = nil
    }

    private func restoreTrackingIntegrity(_ integrity: HeadphoneMotionTrackingIntegrity) {
        if integrity.isCurrentlyUnavailable {
            trackingUnavailableStartedAt = Date().addingTimeInterval(-integrity.currentUnavailableDuration)
            accumulatedTrackingUnavailableDuration = max(
                integrity.totalUnavailableDuration - integrity.currentUnavailableDuration,
                0
            )
        } else {
            trackingUnavailableStartedAt = nil
            accumulatedTrackingUnavailableDuration = integrity.totalUnavailableDuration
        }
        longestTrackingUnavailableDuration = integrity.longestUnavailableDuration
        trackingInterruptionCount = integrity.interruptionCount
        trackingIntegrity = integrity
    }

    private func markTrackingUnavailable(at date: Date) {
        if trackingUnavailableStartedAt == nil {
            trackingUnavailableStartedAt = date
            trackingInterruptionCount += 1
        }

        refreshTrackingIntegrity(at: date)
    }

    private func markTrackingAvailable(at date: Date) {
        if let trackingUnavailableStartedAt {
            let unavailableDuration = max(date.timeIntervalSince(trackingUnavailableStartedAt), 0)
            accumulatedTrackingUnavailableDuration += unavailableDuration
            longestTrackingUnavailableDuration = max(
                longestTrackingUnavailableDuration,
                unavailableDuration
            )
            lastResolvedTrackingGap = HeadphoneMotionResolvedTrackingGap(
                duration: unavailableDuration,
                interruptionCount: trackingInterruptionCount
            )
            self.trackingUnavailableStartedAt = nil
        }

        refreshTrackingIntegrity(at: date)
    }

    private func refreshTrackingIntegrity(at date: Date) {
        let currentUnavailableDuration = trackingUnavailableStartedAt.map {
            max(date.timeIntervalSince($0), 0)
        } ?? 0
        let totalUnavailableDuration = accumulatedTrackingUnavailableDuration + currentUnavailableDuration
        let longestUnavailableDuration = max(
            longestTrackingUnavailableDuration,
            currentUnavailableDuration
        )

        let updatedIntegrity = HeadphoneMotionTrackingIntegrity(
            currentUnavailableDuration: currentUnavailableDuration,
            totalUnavailableDuration: totalUnavailableDuration,
            longestUnavailableDuration: longestUnavailableDuration,
            interruptionCount: trackingInterruptionCount
        )

        if trackingIntegrity != updatedIntegrity {
            trackingIntegrity = updatedIntegrity
        }
    }
}

private final class HeadphoneMotionSessionRunner: @unchecked Sendable {
    private let motionManager: any HeadphoneMotionManaging
    private let motionQueue: OperationQueue
    private let processor = HeadphoneMotionSessionProcessor()
    private var motionDelegate: HeadphoneMotionConnectionDelegate?

    private let onConnectionChange: (Bool) -> Void
    private let onUpdate: (HeadphoneMotionSessionUpdate) -> Void
    private let onError: (String) -> Void
    private let onMotionAccessDenied: () -> Void
    private let onStreamError: (String) -> Void
    private let motionAccess: @Sendable () -> HeadphoneMotionAuthorizationState
    private var isRecording = false
    private var isPausedByUser = false
    private var restartWorkItem: DispatchWorkItem?
    private var lastRestartAttemptAt: Date?

    var isDeviceMotionAvailable: Bool {
        motionManager.isDeviceMotionAvailable
    }

    init(
        motionManager: any HeadphoneMotionManaging,
        onConnectionChange: @escaping (Bool) -> Void,
        onHeadphoneConnectionEvent: @escaping (Bool) -> Void,
        onUpdate: @escaping (HeadphoneMotionSessionUpdate) -> Void,
        onError: @escaping (String) -> Void,
        onMotionAccessDenied: @escaping () -> Void,
        onStreamError: @escaping (String) -> Void,
        motionAccess: @escaping @Sendable () -> HeadphoneMotionAuthorizationState
    ) {
        self.motionManager = motionManager
        self.motionQueue = OperationQueue()
        self.motionQueue.name = "com.ascend.headphone-motion"
        self.motionQueue.maxConcurrentOperationCount = 1
        self.motionQueue.qualityOfService = .userInteractive
        self.onConnectionChange = onConnectionChange
        self.onUpdate = onUpdate
        self.onError = onError
        self.onMotionAccessDenied = onMotionAccessDenied
        self.onStreamError = onStreamError
        self.motionAccess = motionAccess

        let delegate = HeadphoneMotionConnectionDelegate(onConnectionChange: onHeadphoneConnectionEvent)
        self.motionDelegate = delegate
        self.motionManager.delegate = delegate
    }

    deinit {
        restartWorkItem?.cancel()
        motionManager.stopDeviceMotionUpdates()
        motionManager.stopConnectionStatusUpdates()
        motionQueue.cancelAllOperations()
    }

    func startRecording(startedAt: Date) {
        isRecording = true
        isPausedByUser = false
        startConnectionStatusUpdatesIfNeeded()

        motionQueue.addOperation { [processor] in
            processor.start(startedAt: startedAt)
        }

        if !motionManager.isDeviceMotionActive {
            startDeviceMotionUpdates()
        }
    }

    func pauseRecording(pausedAt: Date) {
        isPausedByUser = true
        restartWorkItem?.cancel()
        motionManager.stopDeviceMotionUpdates()

        motionQueue.addOperation { [processor] in
            processor.pause(pausedAt: pausedAt)
        }
    }

    func resumeRecording(resumedAt: Date) {
        isPausedByUser = false

        motionQueue.addOperation { [processor] in
            processor.resume(resumedAt: resumedAt)
        }

        if !motionManager.isDeviceMotionActive {
            startDeviceMotionUpdates()
        }
    }

    func stopRecording(
        reason: HeadphoneMotionSessionStopReason,
        completion: @escaping @Sendable (Result<HeadphoneMotionSessionResult, HeadphoneMotionSessionError>) -> Void
    ) {
        isRecording = false
        isPausedByUser = false
        restartWorkItem?.cancel()
        motionManager.stopDeviceMotionUpdates()
        motionManager.stopConnectionStatusUpdates()

        motionQueue.addOperation { [processor] in
            completion(processor.finish(endedAt: Date(), reason: reason))
        }
    }

    func restartDeviceMotionUpdatesIfNeeded() {
        guard isRecording,
              !isPausedByUser else {
            return
        }

        scheduleDeviceMotionRestart(delay: 0.25)
    }

    private func startConnectionStatusUpdatesIfNeeded() {
        guard !motionManager.isConnectionStatusActive else { return }

        motionManager.startConnectionStatusUpdates()
    }

    private func startDeviceMotionUpdates() {
        guard isRecording,
              !isPausedByUser,
              !motionManager.isDeviceMotionActive else {
            return
        }

        motionManager.startDeviceMotionUpdates(to: motionQueue) { [weak self, processor] motion, error in
            guard let self else { return }

            if let error {
                self.handleDeviceMotionError(error)
                return
            }

            guard let motion else { return }
            let update = processor.process(motion: motion, receivedAt: Date())
            guard update.shouldPublish else { return }

            self.onUpdate(update)
        }
    }

    private func handleDeviceMotionError(_ error: Error) {
        onStreamError(HeadphoneMotionStreamError.name(for: error))
        switch HeadphoneMotionErrorDisposition(error: error, motionAccess: motionAccess()) {
        case .fatal:
            onError(error.localizedDescription)
        case .awaitMotionAccess:
            // The session restarts updates itself once access comes back; restarting now would
            // only collect the same refusal.
            onMotionAccessDenied()
        case .restart:
            onConnectionChange(false)
            scheduleDeviceMotionRestart(delay: 0.75)
        }
    }

    private func scheduleDeviceMotionRestart(delay: TimeInterval) {
        let now = Date()
        if let lastRestartAttemptAt,
           now.timeIntervalSince(lastRestartAttemptAt) < 1 {
            return
        }

        lastRestartAttemptAt = now
        restartWorkItem?.cancel()
        motionManager.stopDeviceMotionUpdates()

        let workItem = DispatchWorkItem { [weak self] in
            self?.motionQueue.addOperation { [weak self] in
                self?.startDeviceMotionUpdates()
            }
        }
        restartWorkItem = workItem
        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + delay,
            execute: workItem
        )
    }
}

/// What a motion-stream error means for the session that received it.
enum HeadphoneMotionErrorDisposition: Equatable {
    /// A transient interruption: restart the stream.
    case restart
    /// Motion & Fitness is off. Hold the session and resume once the climber turns it back on.
    case awaitMotionAccess
    /// This device or build can never deliver headphone motion.
    case fatal

    /// A refused-authorization error is only as final as the answer behind it.
    ///
    /// The error once ended the whole attempt, so a refusal that could still change - an alert not
    /// yet answered, or access turned back on in Settings mid-climb - left the climb counting
    /// nothing behind a "reconnect your headphones" banner. So the error is read against the
    /// current answer: a real refusal waits for the climber, anything else is retried.
    init(error: Error, motionAccess: HeadphoneMotionAuthorizationState) {
        let nsError = error as NSError
        guard nsError.domain == CMErrorDomain else {
            self = .restart
            return
        }

        switch CMError(rawValue: UInt32(nsError.code)) {
        case CMErrorNotAuthorized,
             CMErrorMotionActivityNotAuthorized:
            self = motionAccess.blocksStepCounting ? .awaitMotionAccess : .restart
        case CMErrorNotEntitled,
             CMErrorMotionActivityNotEntitled:
            self = .fatal
        case CMErrorNotAvailable,
             CMErrorMotionActivityNotAvailable:
            // "Not available" is a report about this moment - the headphones dropped, the stream
            // was pre-empted - not about the device. Treating it as terminal parked a session in
            // `.failed` with a frozen clock and no banner; a dropout retries on the stall clock.
            self = .restart
        default:
            self = .restart
        }
    }
}

/// Mutable detector state is confined to `HeadphoneMotionSessionRunner.motionQueue`.
private final class HeadphoneMotionSessionProcessor: @unchecked Sendable {
    private let detector = HeadphoneMotionStepDetector()
    private var startedAt: Date?
    private var pausedAt: Date?
    private var accumulatedPausedDuration: TimeInterval = 0
    private var sampleCount = 0
    /// Buffered on the same confined queue every sample and detection is already produced on,
    /// so no additional synchronization is needed to keep it in sync with `detector`.
    private var rawCaptureBuffer = HeadphoneMotionRawCaptureBuffer()

    func start(startedAt: Date) {
        detector.reset()
        self.startedAt = startedAt
        pausedAt = nil
        accumulatedPausedDuration = 0
        sampleCount = 0
        rawCaptureBuffer.reset()
    }

    func pause(pausedAt: Date) {
        guard startedAt != nil, self.pausedAt == nil else { return }
        self.pausedAt = pausedAt
    }

    func resume(resumedAt: Date) {
        guard let pausedAt else { return }
        accumulatedPausedDuration += resumedAt.timeIntervalSince(pausedAt)
        self.pausedAt = nil
    }

    func process(motion: CMDeviceMotion, receivedAt: Date) -> HeadphoneMotionSessionUpdate {
        guard let startedAt else {
            return HeadphoneMotionSessionUpdate(
                stepCount: 0,
                sampleCount: sampleCount,
                acceleration: .zero,
                didDetectStep: false,
                shouldPublish: false
            )
        }

        guard pausedAt == nil else {
            return HeadphoneMotionSessionUpdate(
                stepCount: detector.stepCount,
                sampleCount: sampleCount,
                acceleration: .zero,
                didDetectStep: false,
                shouldPublish: false
            )
        }

        sampleCount += 1
        let sample = HeadphoneMotionSample(
            timestamp: max(0, receivedAt.timeIntervalSince(startedAt) - accumulatedPausedDuration),
            motion: motion
        )
        let detection = detector.process(sample)
        rawCaptureBuffer.recordSample(sample)
        if let detection {
            rawCaptureBuffer.recordDetection(detection)
        }

        return HeadphoneMotionSessionUpdate(
            stepCount: detector.stepCount,
            sampleCount: sampleCount,
            acceleration: sample.userAcceleration,
            didDetectStep: detection != nil,
            shouldPublish: detection != nil || sampleCount.isMultiple(of: 5)
        )
    }

    func finish(
        endedAt: Date,
        reason: HeadphoneMotionSessionStopReason
    ) -> Result<HeadphoneMotionSessionResult, HeadphoneMotionSessionError> {
        guard let startedAt else {
            return .failure(.missingStartDate)
        }

        let activePausedDuration = pausedAt.map { endedAt.timeIntervalSince($0) } ?? 0
        let result = HeadphoneMotionSessionResult(
            startedAt: startedAt,
            endedAt: endedAt,
            duration: max(0, endedAt.timeIntervalSince(startedAt) - accumulatedPausedDuration - activePausedDuration),
            steps: detector.stepCount,
            sampleCount: sampleCount,
            stopReason: reason,
            rawCapture: rawCaptureBuffer.snapshot()
        )

        self.startedAt = nil
        pausedAt = nil
        accumulatedPausedDuration = 0
        sampleCount = 0
        detector.reset()
        rawCaptureBuffer.reset()

        return .success(result)
    }
}

private final class HeadphoneMotionConnectionDelegate: NSObject, CMHeadphoneMotionManagerDelegate {
    private let onConnectionChange: (Bool) -> Void

    init(onConnectionChange: @escaping (Bool) -> Void) {
        self.onConnectionChange = onConnectionChange
    }

    func headphoneMotionManagerDidConnect(_ manager: CMHeadphoneMotionManager) {
        onConnectionChange(true)
    }

    func headphoneMotionManagerDidDisconnect(_ manager: CMHeadphoneMotionManager) {
        onConnectionChange(false)
    }
}

extension HeadphoneMotionSessionService: LiveClimbStepSampleProducing {}
