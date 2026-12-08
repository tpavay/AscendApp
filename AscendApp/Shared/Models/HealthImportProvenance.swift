import Foundation

/// How an imported climb's numbers got there, kept with the climb in `Workout.sourceMetadata` so a
/// count that looks wrong can be traced.
///
/// For diagnosis only: nothing a climber sees reads it, no board ranks on it and no analytics event
/// carries it. It travels with the climb through the private cloud backup.
struct HealthImportProvenance: Codable, Equatable, Sendable {
    /// What a recalculation replaced, so it can be put back.
    struct Recalculation: Codable, Equatable, Sendable {
        let previousSteps: Int
        let previousFloors: Double
        let recalculatedAt: Date
    }

    static let maximumBundleLength = 120
    static let maximumNameLength = 64

    /// The bundle of the app that wrote the workout to Health.
    var writerBundleID: String?
    /// That app's name. Never kept for a watch or a phone writing under its own name, because a
    /// device's name carries its owner's.
    var writerName: String?
    /// `HealthStepRead.rawValue`, or nil for a climb whose steps did not come from a read made
    /// with the clipped rule. A raw string so a value from a later build still decodes.
    var stepRead: String?
    var recalculation: Recalculation?

    init(
        writerBundleID: String? = nil,
        writerName: String? = nil,
        stepRead: HealthStepRead? = nil,
        recalculation: Recalculation? = nil
    ) {
        self.writerBundleID = writerBundleID
        self.writerName = writerName
        self.stepRead = stepRead?.rawValue
        self.recalculation = recalculation
    }

    /// The provenance of a climb made from this read.
    init(snapshot: HealthWorkoutSnapshot) {
        let bundle = Self.appBundleIdentifier(snapshot.sourceBundleIdentifier)
        let isDevice = bundle == Self.appleDeviceBundle
        self.init(
            writerBundleID: bundle.map { String($0.prefix(Self.maximumBundleLength)) },
            writerName: bundle == nil || isDevice
                ? nil
                : snapshot.sourceName.map { String($0.prefix(Self.maximumNameLength)) },
            stepRead: snapshot.stepRead
        )
    }

    private static let appleDeviceBundle = "com.apple.health"

    /// The app that wrote a workout, as a value that names an app and never a device.
    ///
    /// An Apple Watch writes under `com.apple.health.<a UUID of that watch>`.
    static func appBundleIdentifier(_ identifier: String?) -> String? {
        guard let identifier, !identifier.isEmpty else { return nil }
        return identifier.hasPrefix(appleDeviceBundle + ".") ? appleDeviceBundle : identifier
    }

    // MARK: - Storage

    private struct Envelope: Codable {
        let healthImport: HealthImportProvenance
    }

    static func decode(from sourceMetadata: String?) -> HealthImportProvenance? {
        guard let data = sourceMetadata?.data(using: .utf8) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(Envelope.self, from: data).healthImport
    }

    var sourceMetadata: String? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = .sortedKeys
        guard let data = try? encoder.encode(Envelope(healthImport: self)) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
