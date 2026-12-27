// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// The person's choice of what the guest's GNSS receiver is given: the one
/// Location setting of a guest. It is what `Guest` stores; whether iOS allows
/// it is not part of it.
public enum LocationChoice: String, Codable, Hashable, Sendable, CaseIterable {
    /// No position.
    case off
    /// This device's own position, read from iOS.
    case device
    /// The place the person chose (`ChosenPlace`). iOS is not read and not
    /// asked.
    case place
}

/// Where the location session takes a position from now. There is no invalid
/// place to pass: a guest whose place is missing takes `off`
/// (`Guest.locationSource`).
public enum LocationSource: Equatable, Sendable {
    case off
    case device
    case place(ChosenPlace)
}

/// A place the person chose for the guest. Every value of the type is in
/// range: neither the initializer nor a stored record makes another.
public struct ChosenPlace: Equatable, Sendable {
    /// WGS 84, in degrees.
    public let latitude: Double
    public let longitude: Double
    /// Meters, when the person gave one.
    public let altitude: Double?
    /// The horizontal accuracy the guest is told, in meters.
    public let accuracy: Double

    public static let defaultAccuracy = 5.0
    public static let latitudeRange = -90.0...90.0
    public static let longitudeRange = -180.0...180.0
    public static let altitudeRange = -500.0...9_000.0
    public static let accuracyRange = 1.0...10_000.0

    /// nil when a value is out of its range or not a number.
    public init?(latitude: Double, longitude: Double, altitude: Double? = nil, accuracy: Double = defaultAccuracy) {
        // A range contains no NaN and no infinity.
        guard Self.latitudeRange.contains(latitude), Self.longitudeRange.contains(longitude),
            Self.accuracyRange.contains(accuracy), altitude.map(Self.altitudeRange.contains) ?? true
        else { return nil }
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.accuracy = accuracy
    }

    /// The fix the guest is given at `utcNanoseconds`: precise, with no speed
    /// and no course. The altitude goes in both terms, above the sea and above
    /// the ellipsoid: the guest's receiver takes an altitude only with the
    /// separation of the two, and Android's apps show the ellipsoidal one, so
    /// a separation of zero gives them the number the person typed.
    public func fix(at utcNanoseconds: Int64) -> LocationFix {
        LocationFix(
            utcNanoseconds: utcNanoseconds, latitude: latitude, longitude: longitude, approximate: false,
            altitude: altitude, ellipsoidalAltitude: altitude, horizontalAccuracy: accuracy,
            verticalAccuracy: altitude == nil ? nil : accuracy)
    }
}

extension ChosenPlace: Codable {
    private enum CodingKeys: String, CodingKey { case latitude, longitude, altitude, accuracy }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        guard
            let place = ChosenPlace(
                latitude: try values.decode(Double.self, forKey: .latitude),
                longitude: try values.decode(Double.self, forKey: .longitude),
                altitude: try values.decodeIfPresent(Double.self, forKey: .altitude),
                accuracy: try values.decode(Double.self, forKey: .accuracy))
        else {
            throw DecodingError.dataCorrupted(
                .init(codingPath: decoder.codingPath, debugDescription: "a value of the place is out of range"))
        }
        self = place
    }
}

/// Calls back every period while it runs: what keeps a chosen place fresh in
/// the guest's receiver. A test drives its own.
@MainActor
public protocol LocationTicker: AnyObject {
    /// Starts calling `tick` every `period`, the first time after one period.
    /// Starting again replaces the earlier `tick`.
    func start(every period: Duration, _ tick: @escaping @MainActor () -> Void)
    /// No further call.
    func stop()
}

/// The application's ticker: a task on the main actor that sleeps a period
/// between calls.
@MainActor
public final class TaskLocationTicker: LocationTicker {
    private var task: Task<Void, Never>?

    public init() {}

    public func start(every period: Duration, _ tick: @escaping @MainActor () -> Void) {
        task?.cancel()
        // The loop ends with the ticker: a ticker that is gone calls no one.
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: period)
                guard !Task.isCancelled, self != nil else { return }
                tick()
            }
        }
    }

    public func stop() {
        task?.cancel()
        task = nil
    }
}
