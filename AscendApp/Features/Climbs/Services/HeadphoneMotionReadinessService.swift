import CoreMotion
import Foundation
import Observation

/// Whether this device can run headphone motion at all.
///
/// It says nothing about whether headphones are connected: `CMHeadphoneMotionManager`'s
/// `isDeviceMotionAvailable` is true on every iPhone, headphones or not. Whether a pair is actually
/// connected is answered before each countdown by `HeadphoneMotionPresenceProbe`.
enum HeadphoneMotionReadiness: Equatable {
    case supported
    case unsupported

    var isSupportedOnThisDevice: Bool {
        self == .supported
    }
}

@MainActor
@Observable
final class HeadphoneMotionReadinessService {
    static let shared = HeadphoneMotionReadinessService()

    private let motionManager = CMHeadphoneMotionManager()

    private(set) var readiness: HeadphoneMotionReadiness = .unsupported

    private init() {
        refresh()
    }

    func refresh() {
        readiness = motionManager.isDeviceMotionAvailable ? .supported : .unsupported
    }
}
