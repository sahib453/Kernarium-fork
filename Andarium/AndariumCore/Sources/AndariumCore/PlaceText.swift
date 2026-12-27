// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// Reads the numbers of a place as a person types them and as map
/// applications copy them. Text that can be read two ways is not read: the
/// person is told, and no guess reaches the guest.
public enum PlaceText {
    /// The longest text looked at. A position in any form is far shorter, and
    /// what is on a pasteboard can be of any size.
    public static let longest = 200

    // MARK: One number

    /// A latitude or a longitude. A lone comma is its decimal separator: no
    /// coordinate has thousands.
    public static func degrees(from text: String) -> Double? {
        guard let text = normalized(text) else { return nil }
        return number(text.replacing(",", with: "."))
    }

    /// An altitude or an accuracy. "1,500" is fifteen hundred to one person
    /// and one and a half to another, so a comma in front of three digits is
    /// not read; any other lone comma is the decimal separator.
    public static func meters(from text: String) -> Double? {
        guard let text = normalized(text) else { return nil }
        if let comma = text.firstIndex(of: ","), text[text.index(after: comma)...].count == 3 { return nil }
        return number(text.replacing(",", with: "."))
    }

    /// The text of a field that holds `value`: every digit of it, and no
    /// exponent, so that reading it gives `value` again.
    public static func text(for value: Double) -> String {
        let text = "\(value)"
        if text.contains("e") {
            return value.formatted(
                .number.precision(.fractionLength(0...20)).grouping(.never).locale(Locale(identifier: "en_US_POSIX")))
        }
        return text.hasSuffix(".0") ? String(text.dropLast(2)) : text
    }

    // MARK: A pair

    /// Latitude and longitude, in that order unless compass letters say the
    /// other: "37.3349, -122.009", "37,3349; -122,009", "37.33490° N,
    /// 122.00900° W", "37°20'05.6"N 122°00'32.4"W". nil when either is missing
    /// or out of range, and when a comma could be a decimal separator as well
    /// as the one between the two ("48,15").
    public static func pair(from text: String) -> (latitude: Double, longitude: Double)? {
        guard var text = normalized(text) else { return nil }
        if text.hasPrefix("("), text.hasSuffix(")") { text = String(text.dropFirst().dropLast()) }
        guard let (first, second) = halves(of: text), let one = coordinate(first), let two = coordinate(second) else {
            return nil
        }
        let pair: (latitude: Double, longitude: Double)
        switch (one.axis, two.axis) {
        case (nil, nil), (.latitude, .longitude): pair = (one.degrees, two.degrees)
        case (.longitude, .latitude): pair = (two.degrees, one.degrees)
        default: return nil
        }
        guard ChosenPlace(latitude: pair.latitude, longitude: pair.longitude) != nil else { return nil }
        return pair
    }

    private enum Axis { case latitude, longitude }

    private static func halves(of text: String) -> (String, String)? {
        func two(_ parts: [Substring]) -> (String, String)? {
            let parts = parts.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            return parts.count == 2 ? (parts[0], parts[1]) : nil
        }
        if text.contains(";") { return two(text.split(separator: ";")) }
        // A comma with a space after it separates; one inside a number does not.
        let spaced = text.split(separator: /\s*,\s+/)
        if spaced.count > 1 { return two(spaced) }
        // A comma with none separates only where it cannot be a decimal one.
        let tight = text.split(separator: ",", omittingEmptySubsequences: false)
        if tight.count == 2, let after = tight[1].first {
            let marked = tight.allSatisfy { $0.contains(/[.°NSEW]/) }
            if marked || "+-".contains(after) { return two(tight) }
        }
        // Compass letters after each number, then plain spaces.
        if let match = text.wholeMatch(of: /([^NSEW]*[NSEW])\s*([^NSEW]*[NSEW])/) {
            return (String(match.1), String(match.2))
        }
        return two(text.split(separator: /\s+/))
    }

    private static func coordinate(_ text: String) -> (degrees: Double, axis: Axis?)? {
        var text = Substring(text)
        var letter: Character?
        if let last = text.last, "NSEW".contains(last) {
            letter = last
            text = text.dropLast()
        } else if let first = text.first, "NSEW".contains(first) {
            letter = first
            text = text.dropFirst()
        }
        let number = text.trimmingCharacters(in: .whitespaces).replacing(",", with: ".")
        let sexagesimal =
            /([+-]?)(\d{1,3}(?:\.\d+)?)\s*(?:°\s*(?:(\d{1,2}(?:\.\d+)?)\s*'\s*(?:(\d{1,2}(?:\.\d+)?)\s*"\s*)?)?)?/
        guard let match = number.wholeMatch(of: sexagesimal), let whole = Double(match.2) else { return nil }
        let minutes = match.3.flatMap { Double($0) }
        let seconds = match.4.flatMap { Double($0) }
        // A part of a degree is written once: a fraction ends the number.
        if minutes != nil, match.2.contains(".") { return nil }
        if seconds != nil, match.3?.contains(".") == true { return nil }
        guard (minutes ?? 0) < 60, (seconds ?? 0) < 60 else { return nil }
        // A letter gives the side: a sign beside it could be meant or not.
        if letter != nil, !match.1.isEmpty { return nil }
        let size = whole + (minutes ?? 0) / 60 + (seconds ?? 0) / 3600
        let negative = match.1 == "-" || letter == "S" || letter == "W"
        let axis: Axis? = letter.map { "NS".contains($0) ? .latitude : .longitude }
        return (negative ? -size : size, axis)
    }

    // MARK: Characters

    private static func number(_ text: String) -> Double? {
        guard text.wholeMatch(of: /[+-]?(\d+(\.\d*)?|\.\d+)/) != nil, let value = Double(text) else { return nil }
        return value
    }

    /// The text with every form of a sign, a digit, a space, a comma and a
    /// degree mark brought to one, or nil when it is empty or too long to be a
    /// position.
    private static func normalized(_ text: String) -> String? {
        guard text.utf8.count <= longest * 4, text.count <= longest else { return nil }
        var result = ""
        for character in text {
            switch character {
            case "\u{2212}", "\u{2010}", "\u{2011}", "\u{2012}", "\u{2013}", "\u{FF0D}", "\u{FE63}": result.append("-")
            case "\u{FF0B}": result.append("+")
            case "\u{066B}", "\u{FF0E}": result.append(".")
            // These are never decimal separators, so each stands for a comma with its space.
            case "\u{060C}", "\u{FF0C}", "\u{3001}": result.append(", ")
            case "\u{FF1B}", "\u{061B}": result.append(";")
            case "\u{00BA}", "\u{02DA}": result.append("°")
            case "\u{2032}", "\u{2019}", "\u{02B9}": result.append("'")
            case "\u{2033}", "\u{201D}", "\u{02BA}": result.append("\"")
            // Marks that direct mixed text and show as nothing.
            case "\u{200E}", "\u{200F}", "\u{061C}", "\u{FEFF}", "\u{200B}", "\u{2066}", "\u{2067}", "\u{2068}",
                "\u{2069}", "\u{202A}", "\u{202B}", "\u{202C}", "\u{202D}", "\u{202E}":
                break
            case _ where character.isWhitespace: result.append(" ")
            case _ where !character.isASCII && character.isWholeNumber:
                guard let digit = character.wholeNumberValue, digit < 10 else { return nil }
                result.append(String(digit))
            default: result.append(contentsOf: character.uppercased())
            }
        }
        result = result.trimmingCharacters(in: .whitespaces)
        return result.isEmpty ? nil : result
    }
}
