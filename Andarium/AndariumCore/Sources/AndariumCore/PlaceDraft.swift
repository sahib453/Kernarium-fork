// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// The four fields of the page that chooses a place, as the person fills them,
/// and what is wrong with each. A field is judged only once the person has
/// left it.
public struct PlaceDraft: Equatable, Sendable {
    public enum Field: Hashable, Sendable, CaseIterable {
        case latitude, longitude, altitude, accuracy

        public var range: ClosedRange<Double> {
            switch self {
            case .latitude: ChosenPlace.latitudeRange
            case .longitude: ChosenPlace.longitudeRange
            case .altitude: ChosenPlace.altitudeRange
            case .accuracy: ChosenPlace.accuracyRange
            }
        }

        /// An empty altitude is none, and an empty accuracy the usual one.
        fileprivate var mayBeEmpty: Bool { self == .altitude || self == .accuracy }
    }

    public enum Problem: Equatable, Sendable {
        /// Not a number, or not one of the field's range.
        case range(ClosedRange<Double>)
        /// A comma that could mark thousands or a fraction.
        case comma
    }

    private var texts: [Field: String] = [:]
    private var left: Set<Field> = []

    /// The fields hold every digit of `place`: saving it untouched changes
    /// nothing.
    public init(_ place: ChosenPlace?) {
        guard let place else { return }
        texts[.latitude] = PlaceText.text(for: place.latitude)
        texts[.longitude] = PlaceText.text(for: place.longitude)
        texts[.altitude] = place.altitude.map(PlaceText.text) ?? ""
        texts[.accuracy] = PlaceText.text(for: place.accuracy)
    }

    public subscript(field: Field) -> String {
        get { texts[field] ?? "" }
        set { texts[field] = newValue }
    }

    /// Whether a field holds other text than `other`'s. Having been in a field
    /// is no difference.
    public func differs(from other: PlaceDraft) -> Bool {
        Field.allCases.contains { self[$0] != other[$0] }
    }

    /// The place the fields give; nil until every one is right.
    public var place: ChosenPlace? {
        guard let latitude = value(.latitude), let longitude = value(.longitude), problemNow(.altitude) == nil,
            problemNow(.accuracy) == nil
        else { return nil }
        return ChosenPlace(
            latitude: latitude, longitude: longitude, altitude: value(.altitude),
            accuracy: value(.accuracy) ?? ChosenPlace.defaultAccuracy)
    }

    /// The pin: the place without regard to altitude and accuracy.
    public var pin: ChosenPlace? {
        guard let latitude = value(.latitude), let longitude = value(.longitude) else { return nil }
        return ChosenPlace(latitude: latitude, longitude: longitude)
    }

    /// What to say under `field`; nil while the person has not left it yet.
    public func problem(_ field: Field) -> Problem? { left.contains(field) ? problemNow(field) : nil }

    /// The person left `field`. A pair pasted into one of the two coordinates
    /// fills both.
    public mutating func leave(_ field: Field) {
        if field == .latitude || field == .longitude, value(field) == nil, read(self[field]) { return }
        left.insert(field)
    }

    /// Fills both coordinates from text with a pair in it, and says whether
    /// there was one.
    public mutating func read(_ text: String) -> Bool {
        guard let pair = PlaceText.pair(from: text) else { return false }
        self[.latitude] = PlaceText.text(for: pair.latitude)
        self[.longitude] = PlaceText.text(for: pair.longitude)
        return true
    }

    /// A point of the map, to a millionth of a degree: a finger is no finer. A
    /// map that was moved across the date line goes on counting, so a longitude
    /// past 180 degrees is the one a turn of the globe away.
    public mutating func pick(latitude: Double, longitude: Double) {
        func rounded(_ value: Double) -> Double { (value * 1e6).rounded() / 1e6 }
        let turned = ChosenPlace.longitudeRange.contains(longitude) ? longitude : longitude.remainder(dividingBy: 360)
        guard let point = ChosenPlace(latitude: rounded(latitude), longitude: rounded(turned)) else { return }
        self[.latitude] = PlaceText.text(for: point.latitude)
        self[.longitude] = PlaceText.text(for: point.longitude)
    }

    private func isEmpty(_ field: Field) -> Bool { self[field].allSatisfy(\.isWhitespace) }

    private func value(_ field: Field) -> Double? {
        let read = field.mayBeEmpty ? PlaceText.meters(from: self[field]) : PlaceText.degrees(from: self[field])
        return read.flatMap { field.range.contains($0) ? $0 : nil }
    }

    private func problemNow(_ field: Field) -> Problem? {
        if field.mayBeEmpty, isEmpty(field) { return nil }
        if value(field) != nil { return nil }
        return field.mayBeEmpty && commasAreInTheWay(field) ? .comma : .range(field.range)
    }

    /// `field` is no number as it stands, and is one without its commas:
    /// "1,500", "1,500.5".
    private func commasAreInTheWay(_ field: Field) -> Bool {
        let bare = self[field].filter { !",\u{FF0C}\u{060C}".contains($0) }
        return bare != self[field] && PlaceText.meters(from: self[field]) == nil && PlaceText.meters(from: bare) != nil
    }
}
