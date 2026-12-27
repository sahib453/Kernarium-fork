// SPDX-License-Identifier: GPL-2.0-or-later

import AndariumCore
import CoreLocation
import Foundation

/// What the system says about Andarium's use of the device's location, and the
/// one call that can ask. The device application and the Simulator preview
/// read iOS (`SystemLocationAccess`); a test gives its own.
@MainActor
protocol LocationAccessSource: AnyObject {
    /// The access now. Reading it never shows a prompt.
    var state: LocationAuthorization { get }
    /// Asks the person, which iOS does only while they have not answered
    /// before. The answer arrives through `changed`.
    func request()
    /// Runs when iOS changes the access: the person answered the question,
    /// changed Andarium's Location setting or the device's Location Services,
    /// or Precise Location.
    var changed: (@MainActor () -> Void)? { get set }
}

/// The Location setting's conversation with the system, for the device
/// application and the Simulator preview alike: turning it on asks iOS at
/// once, the first time; an answer, or access the person gave or took away in
/// Settings, goes to the model, which keeps the switch; and the guest hears a
/// position only while the switch shows on and iOS allows it
/// (`LocationSession`).
@MainActor
final class LocationController {
    private weak var model: AppModel?
    private let source: any LocationAccessSource
    private let applied: @MainActor () -> Void

    /// `applied` runs after every change of the switch or of the access, so
    /// the one who runs the guest can set its session to match.
    init(model: AppModel, source: any LocationAccessSource, applied: @escaping @MainActor () -> Void) {
        self.model = model
        self.source = source
        self.applied = applied
        model.locationAuthorization = source.state
        source.changed = { [weak self] in self?.refresh() }
    }

    /// The person chose this device, which the model has stored, and iOS has
    /// not been asked yet.
    func askAndApply() {
        let access = source.state
        model?.locationAccessChanged(access)
        if access == .notDetermined { source.request() }
        applied()
    }

    /// Looks at the permission again and applies the choice: after a choice
    /// that asks nothing, at launch, and whenever Andarium becomes active,
    /// since the person may have changed the permission in Settings.
    func refresh() {
        model?.locationAccessChanged(source.state)
        applied()
    }
}

/// The words of the Location setting: its choices, the row's line and the alerts.
/// They are one place so the text can change without touching the logic.
enum LocationWords {
    static let title = String(localized: "Location")
    static let off = String(
        localized: "location.off", defaultValue: "Off",
        comment: "Choice of the Location setting: Android is given no location. The others are \u{201C}This device\u{201D} and \u{201C}Chosen place\u{201D}.")
    static let device = String(
        localized: "location.device", defaultValue: "This device",
        comment: "Choice of the Location setting: Android is given the location of this iPhone or iPad.")
    static let place = String(
        localized: "location.place", defaultValue: "Chosen place",
        comment: "Choice of the Location setting: Android is given a place the person picks on a map. Also the title of that page.")
    static let changePlace = String(
        localized: "Change Place\u{2026}",
        comment: "Item of the Location menu that opens the map to pick another place.")
    static let denied = String(localized: "Not allowed in Settings")
    static let restricted = String(localized: "Restricted on this device")
    static let servicesOff = String(localized: "Location Services are off")
    static let approximate = String(localized: "Approximate location")

    static func name(_ choice: LocationChoice) -> String {
        switch choice {
        case .off: off
        case .device: device
        case .place: place
        }
    }

    /// What iOS makes of this device's location: why it cannot be used, or that
    /// it is approximate; nil where there is nothing to say.
    static func note(for access: LocationAuthorization) -> String? {
        switch access {
        case .denied: denied
        case .restricted: restricted
        case .servicesOff: servicesOff
        case .approximate: approximate
        case .precise, .notDetermined: nil
        }
    }

    /// The line under Location: the choice in force and what there is to say
    /// about it: the coordinates of the place, that this device's location is
    /// approximate, or why Off is all iOS leaves of it.
    static func line(for source: LocationSource, access: LocationAuthorization, language: String = MixedDirectionText.appLanguage) -> String {
        let parts: [String?] =
            switch source {
            case .off: [off, access.refuses ? note(for: access) : nil]
            case .device: [device, note(for: access)]
            case .place(let chosen): [place, coordinates(chosen)]
            }
        return MixedDirectionText.line(parts.compactMap { $0 }, language: language)
    }

    /// "48.85837, 2.29448": five decimals, about a meter. The fields of the
    /// page hold every digit.
    static func coordinates(_ place: ChosenPlace) -> String {
        [place.latitude, place.longitude].map {
            $0.formatted(
                .number.precision(.fractionLength(0...5)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
        }.joined(separator: ", ")
    }

    /// An alert about the location: its title and message, and whether
    /// Settings has the way out.
    struct Alert: Equatable {
        var title: String
        var message: String
        var offersSettings: Bool
    }

    /// The alert for turning Location on while iOS refuses it, or for the
    /// tap on Approximate; nil for any other access.
    static func alert(for access: LocationAuthorization) -> Alert? {
        switch access {
        case .denied:
            Alert(
                title: String(localized: "Allow location access"),
                message: String(localized: "Turn on Location for Andarium in Settings."),
                offersSettings: true)
        case .servicesOff:
            Alert(
                title: String(localized: "Location Services are off"),
                message: String(localized: "Turn them on in Settings, under Privacy & Security."),
                offersSettings: true)
        case .restricted:
            Alert(
                title: String(localized: "Location is restricted"),
                message: String(localized: "Screen Time or a profile on this device doesn\u{2019}t allow it."),
                offersSettings: false)
        case .approximate:
            Alert(
                title: String(localized: "Approximate location"),
                message: String(localized: "Precise Location is off, so Android sees only your area. Turn it on for Andarium in Settings."),
                offersSettings: true)
        case .precise, .notDetermined:
            nil
        }
    }
}

extension LocationAuthorization {
    /// What Core Location's three answers make of the access: Location
    /// Services off for the whole device dominates what the app was given
    /// (restricted excepted, which is the same wherever it is read), and a
    /// reduced accuracy makes allowed access approximate.
    init(status: CLAuthorizationStatus, accuracy: CLAccuracyAuthorization, servicesEnabled: Bool) {
        if status == .restricted {
            self = .restricted
        } else if !servicesEnabled {
            self = .servicesOff
        } else {
            switch status {
            case .notDetermined: self = .notDetermined
            case .authorizedAlways, .authorizedWhenInUse: self = accuracy == .reducedAccuracy ? .approximate : .precise
            default: self = .denied
            }
        }
    }
}
