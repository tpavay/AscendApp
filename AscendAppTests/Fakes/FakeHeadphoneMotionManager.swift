@preconcurrency import CoreMotion
import Foundation
import os
@testable import AscendApp

/// Stands in for `CMHeadphoneMotionManager`, which reports no headphone motion on a simulator.
///
/// CoreMotion drives its real counterpart from background queues, so every field sits behind a lock.
final class FakeHeadphoneMotionManager: HeadphoneMotionManaging, @unchecked Sendable {
    private let lock = NSLock()
    private var _isDeviceMotionActive = false
    private var _isConnectionStatusActive = false
    private var _startDeviceMotionCallCount = 0
    private var _stopDeviceMotionCallCount = 0
    private var handler: CMHeadphoneMotionManager.DeviceMotionHandler?
    private var queue: OperationQueue?

    weak var delegate: (any CMHeadphoneMotionManagerDelegate)?
    let isDeviceMotionAvailable = true

    var isDeviceMotionActive: Bool {
        lock.withLock { _isDeviceMotionActive }
    }

    var isConnectionStatusActive: Bool {
        lock.withLock { _isConnectionStatusActive }
    }

    var startDeviceMotionCallCount: Int {
        lock.withLock { _startDeviceMotionCallCount }
    }

    var stopDeviceMotionCallCount: Int {
        lock.withLock { _stopDeviceMotionCallCount }
    }

    func startDeviceMotionUpdates(
        to queue: OperationQueue,
        withHandler handler: @escaping CMHeadphoneMotionManager.DeviceMotionHandler
    ) {
        lock.withLock {
            _isDeviceMotionActive = true
            _startDeviceMotionCallCount += 1
            self.handler = handler
            self.queue = queue
        }
    }

    func stopDeviceMotionUpdates() {
        lock.withLock {
            _isDeviceMotionActive = false
            _stopDeviceMotionCallCount += 1
        }
    }

    func startConnectionStatusUpdates() {
        lock.withLock { _isConnectionStatusActive = true }
    }

    func stopConnectionStatusUpdates() {
        lock.withLock { _isConnectionStatusActive = false }
    }

    /// Delivers a stream error the way CoreMotion does, through the latest update handler.
    func deliver(error: CMError) {
        let handler = lock.withLock { self.handler }
        handler?(nil, NSError(domain: CMErrorDomain, code: Int(error.rawValue)))
    }

    /// Delivers one motion sample, as connected headphones do: on the queue the stream was
    /// started with, like CoreMotion. Returns once the handler has run.
    func deliverMotion() {
        let (storedHandler, queue) = lock.withLock { (self.handler, self.queue) }
        guard let storedHandler, let queue else { return }
        // CoreMotion's handler type is not `Sendable`, yet CoreMotion itself calls it on this queue.
        nonisolated(unsafe) let handler = storedHandler
        queue.addOperations([BlockOperation { handler(FakeDeviceMotion(), nil) }], waitUntilFinished: true)
    }

    /// Reports headphones connecting or disconnecting the way CoreMotion's delegate does.
    func reportConnection(_ connected: Bool) {
        let manager = CMHeadphoneMotionManager()
        if connected {
            delegate?.headphoneMotionManagerDidConnect?(manager)
        } else {
            delegate?.headphoneMotionManagerDidDisconnect?(manager)
        }
    }
}

/// A still head. A bare `CMDeviceMotion()` has no backing sample and crashes on its first read, so
/// every property the session reads is answered here.
final class FakeDeviceMotion: CMDeviceMotion, @unchecked Sendable {
    override var userAcceleration: CMAcceleration { CMAcceleration(x: 0, y: 0, z: 0) }
    override var rotationRate: CMRotationRate { CMRotationRate(x: 0, y: 0, z: 0) }
    override var gravity: CMAcceleration { CMAcceleration(x: 0, y: -1, z: 0) }
    override var attitude: CMAttitude { FakeAttitude() }
}

final class FakeAttitude: CMAttitude, @unchecked Sendable {
    override var pitch: Double { 0 }
    override var roll: Double { 0 }
    override var yaw: Double { 0 }
}

/// A thread-safe, settable Motion & Fitness answer.
final class FakeMotionAuthorization: @unchecked Sendable {
    private let lock: OSAllocatedUnfairLock<HeadphoneMotionAuthorizationState>

    init(_ state: HeadphoneMotionAuthorizationState) {
        lock = OSAllocatedUnfairLock(initialState: state)
    }

    var state: HeadphoneMotionAuthorizationState {
        get { lock.withLock { $0 } }
        set { lock.withLock { $0 = newValue } }
    }
}
