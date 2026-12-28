// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation
import Testing

@testable import AndariumCore

/// The ticker the test fires by hand.
@MainActor
private final class ManualTicker: LocationTicker {
    private var tick: (@MainActor () -> Void)?
    private(set) var starts = 0
    private(set) var period: Duration?
    var ticking: Bool { tick != nil }

    func start(every period: Duration, _ tick: @escaping @MainActor () -> Void) {
        starts += 1
        self.period = period
        self.tick = tick
    }
    func stop() { tick = nil }
    func fire() { tick?() }
}

/// The position source and the receiver as a test plays them.
@MainActor
private final class PlaceRig: LocationUpdates, LocationSink {
    enum Event: Equatable {
        case start, stop, discard, clear
        case report(LocationFix)
    }

    private(set) var events: [Event] = []
    private(set) var stream: LocationStream?
    let ticker = ManualTicker()

    func start(_ stream: LocationStream) {
        events.append(.start)
        self.stream = stream
    }
    func stop() { events.append(.stop) }
    func discard() { events.append(.discard) }
    func report(_ fix: LocationFix) { events.append(.report(fix)) }
    func clear() { events.append(.clear) }

    var starts: Int { events.filter { $0 == .start }.count }
    var reports: [LocationFix] { events.compactMap { if case .report(let fix) = $0 { fix } else { nil } } }
    func forget() { events.removeAll() }
}

private let everyAccess: [LocationAuthorization] = [
    .notDetermined, .denied, .restricted, .servicesOff, .approximate, .precise,
]

@MainActor
struct ChosenPlaceSessionTests {
    private final class Clocks {
        var wall: Int64 = 1_800_001_000 * 1_000_000_000
        var monotonic: Int64 = 5_000_000_000_000
        func pass(_ seconds: Double) {
            wall += Int64(seconds * 1e9)
            monotonic += Int64(seconds * 1e9)
        }
        /// The wall clock is set an hour ahead.
        func step() { wall += 3_600 * 1_000_000_000 }
    }

    private let clocks = Clocks()
    private let place: ChosenPlace
    private let elsewhere: ChosenPlace

    init() throws {
        place = try #require(ChosenPlace(latitude: 48.85837, longitude: 2.29448, altitude: 35, accuracy: 4))
        elsewhere = try #require(ChosenPlace(latitude: -33.85678, longitude: 151.2153))
    }

    private func rig() -> (LocationSession, PlaceRig) {
        let rig = PlaceRig()
        let clocks = clocks
        let session = LocationSession(
            updates: rig, sink: rig,
            clocks: LocationClocks(wall: { clocks.wall }, monotonic: { clocks.monotonic }), ticker: rig.ticker)
        return (session, rig)
    }

    /// A session in a run with the receiver powered.
    private func reading(
        _ source: LocationSource, _ authorization: LocationAuthorization = .denied
    ) -> (LocationSession, PlaceRig) {
        let (session, rig) = rig()
        session.update(source: source, authorization: authorization, foreground: true, running: true)
        session.receiverPower(true)
        return (session, rig)
    }

    @Test(arguments: everyAccess)
    func aPlaceNeedsNoAccessAndNeverReadsThisDevice(_ access: LocationAuthorization) {
        let (session, rig) = reading(.place(place), access)
        #expect(session.isLocating && rig.starts == 0)
        #expect(rig.reports == [place.fix(at: clocks.wall)])
    }

    @Test(arguments: everyAccess)
    func offReportsNothingWhateverIOSAllows(_ access: LocationAuthorization) {
        let (session, rig) = reading(.off, access)
        #expect(!session.isLocating && rig.starts == 0 && rig.reports.isEmpty && !rig.ticker.ticking)
    }

    @Test func thePlaceIsReportedAgainEveryPeriodDatedThen() throws {
        let (session, rig) = reading(.place(place))
        // Well inside the 10 seconds after which the receiver widens a fix, and off its one-second beat.
        let period = try #require(rig.ticker.period)
        #expect(period == LocationSession.placePeriod)
        #expect(period > .seconds(2) && period < .seconds(10))
        #expect(period.components.attoseconds == 500_000_000_000_000_000)
        rig.forget()
        var expected: [LocationFix] = []
        for _ in 0..<3 {
            clocks.pass(4.5)
            rig.ticker.fire()
            expected.append(place.fix(at: clocks.wall))
        }
        #expect(rig.reports == expected && session.isLocating)
        #expect(rig.ticker.starts == 1)
    }

    @Test func nothingIsReportedUntilTheGuestPowersItsReceiver() {
        let (session, rig) = rig()
        session.update(source: .place(place), authorization: .precise, foreground: true, running: true)
        #expect(rig.reports.isEmpty && !rig.ticker.ticking && !session.isLocating)
        session.receiverPower(true)
        #expect(rig.reports.count == 1)
        session.receiverPower(false)
        #expect(!rig.ticker.ticking && !session.isLocating && rig.events.last == .clear)
    }

    @Test(arguments: 0..<3)
    func theChoiceTheFrontAndTheRunEachStopIt(_ change: Int) {
        let (session, rig) = reading(.place(place))
        rig.forget()
        session.update(
            source: change == 0 ? .off : .place(place), authorization: .denied, foreground: change != 1,
            running: change != 2)
        #expect(!session.isLocating && !rig.ticker.ticking)
        #expect(rig.events.contains(.clear) && rig.reports.isEmpty)
    }

    @Test func movingThePlaceWithdrawsTheOldOneAndReportsTheNewAtOnce() {
        let (session, rig) = reading(.place(place))
        rig.forget()
        session.update(source: .place(elsewhere), authorization: .denied, foreground: true, running: true)
        #expect(rig.events.first == .clear)
        #expect(rig.reports == [elsewhere.fix(at: clocks.wall)])
        rig.forget()
        clocks.pass(4.5)
        rig.ticker.fire()
        #expect(rig.reports == [elsewhere.fix(at: clocks.wall)])
    }

    @Test func thisDeviceAfterAPlaceNeedsIOS() {
        let (session, rig) = reading(.place(place))
        rig.forget()
        session.update(source: .device, authorization: .denied, foreground: true, running: true)
        #expect(!session.isLocating && !rig.ticker.ticking)
        #expect(rig.events.contains(.clear) && rig.starts == 0 && rig.reports.isEmpty)
        session.update(source: .device, authorization: .precise, foreground: true, running: true)
        #expect(session.isLocating && rig.starts == 1)
    }

    @Test func aPositionOfThisDeviceNeverArrivesAfterThePlaceIsChosen() {
        let (session, rig) = reading(.device, .precise)
        let stream = rig.stream
        session.update(source: .place(place), authorization: .precise, foreground: true, running: true)
        #expect(rig.events.contains(.discard))
        rig.forget()
        clocks.pass(1)
        stream?.deliver(
            LocationFix(
                utcNanoseconds: clocks.wall, latitude: 1, longitude: 1, approximate: false, horizontalAccuracy: 5))
        stream?.failed(.denied)
        #expect(rig.reports.isEmpty && session.failure == nil && session.isLocating)
    }

    @Test func iOSsAnswerDoesNotTouchAPlace() {
        let (session, rig) = reading(.place(place), .notDetermined)
        rig.forget()
        for access in [LocationAuthorization.precise, .denied, .approximate, .notDetermined] {
            session.update(source: .place(place), authorization: access, foreground: true, running: true)
        }
        #expect(rig.events.isEmpty && session.isLocating && rig.ticker.starts == 1)
    }

    // MARK: A wall clock that is set

    @Test func aStepOfTheWallClockBeginsANewReadingThatReportsItself() {
        let (session, rig) = reading(.place(place))
        rig.forget()
        clocks.step()
        rig.ticker.fire()
        #expect(rig.events.first == .clear)
        #expect(rig.reports == [place.fix(at: clocks.wall)])
        #expect(session.isLocating && rig.ticker.ticking && rig.ticker.starts == 2)
    }

    @Test(arguments: 0..<4)
    func aStepThatComesWithAChangeNeverReportsThePlaceThatWasLeft(_ change: Int) {
        let (session, rig) = reading(.place(place))
        rig.forget()
        clocks.step()
        switch change {
        case 0: session.update(source: .off, authorization: .denied, foreground: true, running: true)
        case 1: session.update(source: .device, authorization: .denied, foreground: true, running: true)
        case 2: session.update(source: .place(place), authorization: .denied, foreground: false, running: true)
        default: session.receiverPower(false)
        }
        #expect(rig.reports.isEmpty && rig.events.contains(.clear) && !session.isLocating)
    }

    @Test func aStepThatComesWithANewPlaceReportsTheNewOneAlone() {
        let (_, rig) = reading(.place(place))
        rig.forget()
        let (session, second) = reading(.place(place))
        second.forget()
        clocks.step()
        session.update(source: .place(elsewhere), authorization: .denied, foreground: true, running: true)
        #expect(second.reports == [elsewhere.fix(at: clocks.wall)])
    }

    @Test func aSessionThatIsGoneIsNotKeptAliveByItsTicker() {
        var (session, rig): (LocationSession?, PlaceRig) = reading(.place(place))
        weak let gone = session
        session = nil
        #expect(gone == nil)
        rig.forget()
        rig.ticker.fire()
        #expect(rig.reports.isEmpty)
    }
}

struct ChosenPlaceTests {
    @Test func aPlaceIsMadeOnlyOfValuesInRange() {
        #expect(ChosenPlace(latitude: 90, longitude: -180) != nil)
        #expect(ChosenPlace(latitude: 0, longitude: 0, altitude: -400) != nil)
        #expect(ChosenPlace(latitude: 90.0001, longitude: 0) == nil)
        #expect(ChosenPlace(latitude: 0, longitude: 180.5) == nil)
        #expect(ChosenPlace(latitude: .nan, longitude: 0) == nil)
        #expect(ChosenPlace(latitude: 0, longitude: .infinity) == nil)
        #expect(ChosenPlace(latitude: 0, longitude: 0, accuracy: 0.5) == nil)
        #expect(ChosenPlace(latitude: 0, longitude: 0, accuracy: 20_000) == nil)
        #expect(ChosenPlace(latitude: 0, longitude: 0, altitude: 12_000) == nil)
        #expect(ChosenPlace(latitude: 0, longitude: 0, altitude: .nan) == nil)
    }

    @Test func theLimitsOfAltitudeAndAccuracyAreInRangeAndTheNextNumbersAreNot() {
        func altitude(_ value: Double) -> Bool { ChosenPlace(latitude: 0, longitude: 0, altitude: value) != nil }
        #expect(altitude(-500) && altitude(9_000))
        #expect(!altitude((-500.0).nextDown) && !altitude(9_000.0.nextUp))
        func accuracy(_ value: Double) -> Bool { ChosenPlace(latitude: 0, longitude: 0, accuracy: value) != nil }
        #expect(accuracy(1) && accuracy(10_000))
        #expect(!accuracy(1.0.nextDown) && !accuracy(10_000.0.nextUp))
    }

    /// The receiver gives Android an altitude only with the geoid separation,
    /// the difference of the two.
    @Test func anAltitudeIsGivenInBothTermsAndNoneInNeither() throws {
        let high = try #require(ChosenPlace(latitude: 1, longitude: 2, altitude: 1_500, accuracy: 7)).fix(at: 3)
        #expect(high.altitude == 1_500 && high.ellipsoidalAltitude == 1_500 && high.verticalAccuracy == 7)
        let flat = try #require(ChosenPlace(latitude: 1, longitude: 2)).fix(at: 3)
        #expect(flat.altitude == nil && flat.ellipsoidalAltitude == nil && flat.verticalAccuracy == nil)
        #expect(flat.horizontalAccuracy == ChosenPlace.defaultAccuracy && flat.utcNanoseconds == 3)
        #expect(!flat.approximate && flat.speed == nil && flat.course == nil)
    }
}

struct PlaceTextTests {
    @Test(arguments: [
        ("37.3349", 37.3349), (" 37.3349\n", 37.3349), ("\u{00A0}12\u{00A0}", 12), ("+12", 12), (".5", 0.5),
        ("-122,009", -122.009), ("\u{2212}122.009", -122.009), ("\u{2013}5", -5), ("\u{0663}\u{066B}\u{0665}", 3.5),
        ("\u{200E}-7", -7),
    ])
    func degreesAreRead(_ text: String, _ value: Double) {
        #expect(PlaceText.degrees(from: text) == value)
    }

    @Test(arguments: ["", " ", "north", "inf", "nan", "0x10", "1e3", "1.2.3", "1,2,3", "1 2", "--1", "-"])
    func whatIsNoNumberIsNotRead(_ text: String) {
        #expect(PlaceText.degrees(from: text) == nil && PlaceText.meters(from: text) == nil)
    }

    @Test func aCommaThatCouldMarkThousandsIsNotRead() {
        for text in ["1,500", "-1,500", "1,500.5", "0,125"] { #expect(PlaceText.meters(from: text) == nil, "\(text)") }
        #expect(PlaceText.meters(from: "1500") == 1_500)
        #expect(PlaceText.meters(from: "12,5") == 12.5)
    }

    @Test(arguments: [
        "37.3349, -122.009", "37.3349,-122.009", "37.3349 -122.009", "37.3349\n-122.009",
        "37.3349,\u{00A0}\u{2212}122.009",
        "(37.3349, -122.009)", "37.3349; -122.009", "37,3349; -122,009", "37,3349, -122,009", "37,3349 -122,009",
        "37.33490\u{00B0} N, 122.00900\u{00B0} W", "37.3349\u{00B0}N 122.009\u{00B0}W", "37.3349N122.009W",
        "N 37.3349, W 122.009", "122.009\u{00B0} W, 37.3349\u{00B0} N", "37.3349\u{FF0C}-122.009",
        "\u{200E}37.3349\u{060C} -122.009", "  37.3349,   -122.009\n",
    ])
    func aPairIsReadInEveryCopiedForm(_ text: String) throws {
        let pair = try #require(PlaceText.pair(from: text))
        #expect(pair.latitude == 37.3349 && pair.longitude == -122.009)
    }

    @Test(arguments: [
        "37\u{00B0}20'05.6\"N 122\u{00B0}00'32.4\"W",
        "37\u{00B0} 20\u{2032} 5.6\u{2033} N, 122\u{00B0} 0\u{2032} 32.4\u{2033} W",
        "37\u{00B0}20\u{2019}05.6\u{201D}N, 122\u{00B0}00\u{2019}32.4\u{201D}W",
    ])
    func degreesMinutesAndSecondsAreRead(_ text: String) throws {
        let pair = try #require(PlaceText.pair(from: text))
        #expect(abs(pair.latitude - 37.334889) < 1e-6 && abs(pair.longitude + 122.009) < 1e-6)
    }

    @Test func wholeNumbersAreAPairOnlyWhereTheCommaIsPlain() throws {
        #expect(PlaceText.pair(from: "48,15") == nil)
        #expect(PlaceText.pair(from: "48.5,15") == nil)
        #expect(try #require(PlaceText.pair(from: "48, 15")) == (48, 15))
        #expect(try #require(PlaceText.pair(from: "48,-15")) == (48, -15))
    }

    @Test(arguments: [
        "", "Paris", "91, 0", "0, 181", "1, 2, 3", "1", "37.3 N, 12.1 N", "-37.3 S, 12.1 E",
        "37\u{00B0}75'0\"N 1\u{00B0}0'0\"E",
        "37.5\u{00B0}20'N, 1\u{00B0}E", "1;2;3",
    ])
    func whatIsNoPairIsNotRead(_ text: String) {
        #expect(PlaceText.pair(from: text) == nil)
    }

    @Test func aLongTextIsRefusedBeforeItIsTakenApart() {
        #expect(PlaceText.pair(from: "1, 2" + String(repeating: " ", count: PlaceText.longest)) == nil)
        #expect(PlaceText.pair(from: String(repeating: "1,", count: 5_000_000)) == nil)
        #expect(PlaceText.degrees(from: String(repeating: "1", count: PlaceText.longest + 1)) == nil)
    }

    @Test(arguments: [31.673380434774316, 74.87783874969327, -0.00001, 5, 0, -122.009, 1e-7])
    func theTextOfAValueGivesItBack(_ value: Double) {
        let text = PlaceText.text(for: value)
        #expect(!text.lowercased().contains("e") && !text.hasSuffix(".0"))
        #expect(PlaceText.degrees(from: text) == value)
    }
}

/// What is stored of the choice, and that nothing unreadable ever turns into
/// this device's position.
struct GuestLocationChoiceTests {
    private let paris = #"{"latitude":48.85837,"longitude":2.29448,"accuracy":5}"#

    private func guest(_ fields: String) throws -> Guest {
        try JSONDecoder().decode(
            Guest.self,
            from: Data(
                #"{"cores":2,"memoryMiB":1024,"capacityGiB":8,"microphone":false,"includeInBackups":false\#(fields)}"#
                    .utf8))
    }

    private func object(_ guest: Guest) throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(guest)) as? [String: Any])
    }

    @Test func aGuestStoredBeforeThereWasAPlaceKeepsItsSwitch() throws {
        #expect(try guest(#","location":true"#).location == .device)
        #expect(try guest(#","location":false"#).location == .off)
        #expect(try guest("").location == .off)
        #expect(Guest(cores: 2, memoryMiB: 1024, capacityGiB: 8).location == .off)
    }

    @Test(arguments: LocationChoice.allCases)
    func theChoiceAndThePlaceAreKept(_ choice: LocationChoice) throws {
        let place = try #require(
            ChosenPlace(latitude: 31.673380434774316, longitude: 74.87783874969327, altitude: 40, accuracy: 3))
        let kept = Guest(cores: 2, memoryMiB: 1024, capacityGiB: 8, location: choice, chosenPlace: place)
        for stored in [kept, kept.erased] {
            let read = try JSONDecoder().decode(Guest.self, from: JSONEncoder().encode(stored))
            #expect(read.location == choice && read.chosenPlace == place)
        }
    }

    /// An application from before there was a place reads `location` alone.
    @Test func anOlderApplicationSeesLocationOnForThisDeviceAlone() throws {
        let place = try #require(ChosenPlace(latitude: 1, longitude: 2))
        for choice in LocationChoice.allCases {
            let stored = try object(
                Guest(cores: 2, memoryMiB: 1024, capacityGiB: 8, location: choice, chosenPlace: place))
            #expect(stored["location"] as? Bool == (choice == .device), "\(choice)")
        }
    }

    @Test(arguments: [
        #""locationChoice":"place""#,
        #""locationChoice":"place","chosenPlace":{"latitude":95,"longitude":0,"accuracy":5}"#,
        #""locationChoice":"place","chosenPlace":{"latitude":1,"longitude":2,"accuracy":0}"#,
        #""locationChoice":"place","chosenPlace":{"latitude":1,"longitude":2,"altitude":99999,"accuracy":5}"#,
        #""locationChoice":"place","chosenPlace":{"latitude":1}"#,
        #""locationChoice":"place","chosenPlace":"Paris""#,
        #""locationChoice":"satellite","chosenPlace":{"latitude":1,"longitude":2,"accuracy":5}"#,
        #""locationChoice":7"#, #""locationChoice":null"#,
    ])
    func aChoiceOrAPlaceThatCannotBeReadIsOff(_ fields: String) throws {
        // `location` on beside it is no way back to this device's position.
        let read = try guest(#","location":true,\#(fields)"#)
        #expect(read.location == .off && read.locationSource == .off)
        #expect(read.cores == 2 && read.capacityGiB == 8)
    }

    @Test func aGuestSetToAPlaceItDoesNotHaveIsGivenNone() throws {
        var guest = Guest(cores: 2, memoryMiB: 1024, capacityGiB: 8, location: .place)
        #expect(guest.locationSource == .off)
        let place = try #require(ChosenPlace(latitude: 1, longitude: 2))
        guest.chosenPlace = place
        #expect(guest.locationSource == .place(place))
        guest.location = .device
        #expect(guest.locationSource == .device)
    }

    /// `encode(to:)` is written out: a stored value it left out would be lost.
    @Test func everyStoredValueIsWritten() throws {
        var guest = Guest(
            cores: 2, memoryMiB: 1024, capacityGiB: 8, pendingCapacityGiB: 16, microphone: true, includeInBackups: true,
            location: .place, haptics: false, camera: true, background: .pause, clipboard: true, faceID: true,
            portForwardingOn: false, chosenPlace: ChosenPlace(latitude: 1, longitude: 2))
        guest.keepAdbOverNetwork = true
        guest.localDiscovery = true
        guest.usedBytes = 9
        var read = try JSONDecoder().decode(Guest.self, from: JSONEncoder().encode(guest))
        #expect(read.usedBytes == 0)
        read.usedBytes = 9
        #expect(read == guest)
        // Every property but the measured one has a key; `location` has two.
        let properties = Mirror(reflecting: guest).children.compactMap(\.label)
        #expect(Set(try object(guest).keys) == Set(properties).subtracting(["usedBytes"]).union(["locationChoice"]))
    }
}

struct PlaceDraftTests {
    private func filled(_ latitude: String, _ longitude: String, altitude: String = "", accuracy: String = "")
        -> PlaceDraft
    {
        var draft = PlaceDraft(nil)
        draft[.latitude] = latitude
        draft[.longitude] = longitude
        draft[.altitude] = altitude
        draft[.accuracy] = accuracy
        return draft
    }

    @Test func aStoredPlaceComesBackWithEveryDigit() throws {
        let place = try #require(
            ChosenPlace(latitude: 31.673380434774316, longitude: 74.87783874969327, altitude: 12.25, accuracy: 3))
        #expect(PlaceDraft(place).place == place)
        #expect(PlaceDraft(nil).place == nil)
    }

    @Test func altitudeAndAccuracyMayStayEmpty() {
        let draft = filled("1", "2")
        #expect(draft.place == ChosenPlace(latitude: 1, longitude: 2))
        #expect(
            filled("1", "2", altitude: "3", accuracy: "4").place
                == ChosenPlace(latitude: 1, longitude: 2, altitude: 3, accuracy: 4))
    }

    @Test func aFieldIsJudgedOnlyOnceItWasLeftAndByItsOwnRange() {
        var draft = filled("95", "")
        for field in PlaceDraft.Field.allCases { #expect(draft.problem(field) == nil) }
        draft.leave(.latitude)
        #expect(draft.problem(.latitude) == .range(-90...90) && draft.problem(.longitude) == nil)
        draft.leave(.longitude)
        #expect(draft.problem(.longitude) == .range(-180...180))
        draft[.latitude] = "5"
        #expect(draft.problem(.latitude) == nil)
        for field in [PlaceDraft.Field.altitude, .accuracy] {
            draft.leave(field)
            #expect(draft.problem(field) == nil, "it may be empty")
            draft[field] = "99999999"
            #expect(draft.problem(field) == .range(field.range))
        }
        #expect(draft.place == nil)
    }

    @Test func aNumberThatReadsTwoWaysIsNoPlaceAndSaysSo() {
        var draft = filled("1", "2", altitude: "1,500")
        #expect(draft.place == nil && draft.pin != nil)
        draft.leave(.altitude)
        #expect(draft.problem(.altitude) == .comma)
        draft[.altitude] = "1500"
        #expect(draft.problem(.altitude) == nil && draft.place?.altitude == 1_500)
    }

    @Test(arguments: ["1,500", "1,500.5", "-1,500", "1,234,567", "1.500,5", "1\u{FF0C}500"])
    func aCommaInTheWayIsNamedWhateverElseTheNumberHas(_ text: String) {
        for field in [PlaceDraft.Field.altitude, .accuracy] {
            var draft = filled("1", "2")
            draft[field] = text
            draft.leave(field)
            #expect(draft.problem(field) == .comma && draft.place == nil)
        }
    }

    @Test(arguments: ["99999", "99999,5", "high", "1,2,x", ","])
    func whatNoCommaExplainsIsOutOfRange(_ text: String) {
        var draft = filled("1", "2", altitude: text)
        draft.leave(.altitude)
        #expect(draft.problem(.altitude) == .range(-500...9_000))
    }

    @Test func theLimitsOfAFieldAreInItsRange() {
        for (altitude, accuracy) in [("-500", "1"), ("9000", "10000")] {
            #expect(filled("1", "2", altitude: altitude, accuracy: accuracy).place != nil)
        }
        for (altitude, accuracy) in [("-500.001", "1"), ("9000.001", "1"), ("0", "0.999"), ("0", "10000.001")] {
            #expect(filled("1", "2", altitude: altitude, accuracy: accuracy).place == nil, "\(altitude) \(accuracy)")
        }
    }

    @Test func onlyTheTextsMakeADraftDiffer() throws {
        for opened in [PlaceDraft(nil), PlaceDraft(try #require(ChosenPlace(latitude: 1, longitude: 2)))] {
            var draft = opened
            for field in PlaceDraft.Field.allCases { draft.leave(field) }
            #expect(!draft.differs(from: opened), "the person only went through the fields")
            for field in PlaceDraft.Field.allCases {
                let text = draft[field]
                draft[field] = text + "7"
                #expect(draft.differs(from: opened), "\(field)")
                draft[field] = text
                #expect(!draft.differs(from: opened), "\(field) is as it was")
            }
        }
    }

    @Test func aPairInOneFieldFillsBoth() {
        for field in [PlaceDraft.Field.latitude, .longitude] {
            var draft = PlaceDraft(nil)
            draft[field] = "37.33490\u{00B0} N, 122.00900\u{00B0} W"
            draft.leave(field)
            #expect(draft.place == ChosenPlace(latitude: 37.3349, longitude: -122.009))
        }
    }

    @Test func whatHasNoPairLeavesTheFieldsAlone() {
        var draft = filled("1", "2")
        let before = draft
        #expect(!draft.read("Paris") && draft == before)
        #expect(draft.read("3, 4") && draft.place == ChosenPlace(latitude: 3, longitude: 4))
    }

    @Test func aPointOfTheMapIsRoundedAndOneOffItIgnored() {
        var draft = PlaceDraft(nil)
        draft.pick(latitude: 48.858370123456, longitude: 2.2944812345)
        #expect(draft[.latitude] == "48.85837" && draft[.longitude] == "2.294481")
        draft.pick(latitude: 91, longitude: 0)
        #expect(draft[.latitude] == "48.85837")
    }

    @Test(arguments: [
        (181.5, "-178.5"), (-181.5, "178.5"), (180, "180"), (-180, "-180"), (360, "0"), (362.25, "2.25"),
        (-722.25, "-2.25"),
        (540.5, "-179.5"),
    ])
    func aPointAcrossTheDateLineIsTheSamePlaceAroundTheGlobe(_ longitude: Double, _ text: String) {
        var draft = PlaceDraft(nil)
        draft.pick(latitude: 10, longitude: longitude)
        #expect(draft[.latitude] == "10" && draft[.longitude] == text)
        #expect(draft.place != nil)
    }

    @Test func aPointThatIsNoNumberIsIgnored() {
        var draft = PlaceDraft(nil)
        for longitude in [Double.nan, .infinity] { draft.pick(latitude: 10, longitude: longitude) }
        #expect(!draft.differs(from: PlaceDraft(nil)))
    }
}

/// The application's ticker, with periods a test can wait for.
@MainActor
@Suite(.aheadOfTheBurst)
struct TaskLocationTickerTests {
    private final class Count { var value = 0 }
    private let period = Duration.milliseconds(5)

    private func eventually(_ condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(60)
        while !condition(), ContinuousClock.now < deadline { try? await Task.sleep(for: .milliseconds(2)) }
        return condition()
    }

    /// Many periods, in which a ticker that still ran would call.
    private func manyPeriods() async { try? await Task.sleep(for: .milliseconds(100)) }

    @Test func itCallsEveryPeriodAndNotAtOnce() async {
        let ticker = TaskLocationTicker()
        let count = Count()
        ticker.start(every: period) { count.value += 1 }
        #expect(count.value == 0, "the first call comes after a period")
        #expect(await eventually { count.value >= 3 })
        ticker.stop()
    }

    @Test func itWaitsThePeriodOut() async {
        let ticker = TaskLocationTicker()
        let count = Count()
        ticker.start(every: .seconds(600)) { count.value += 1 }
        await manyPeriods()
        #expect(count.value == 0)
        ticker.stop()
    }

    @Test func nothingIsCalledAfterStop() async {
        let ticker = TaskLocationTicker()
        let count = Count()
        ticker.start(every: period) { count.value += 1 }
        #expect(await eventually { count.value >= 1 })
        ticker.stop()
        let last = count.value
        await manyPeriods()
        #expect(count.value == last)
    }

    @Test func aStopInsideACallIsTheLastCall() async {
        let ticker = TaskLocationTicker()
        let count = Count()
        ticker.start(every: period) {
            count.value += 1
            ticker.stop()
        }
        #expect(await eventually { count.value == 1 })
        await manyPeriods()
        #expect(count.value == 1)
    }

    @Test func startingAgainReplacesWhatIsCalled() async {
        let ticker = TaskLocationTicker()
        let (first, second) = (Count(), Count())
        ticker.start(every: period) { first.value += 1 }
        #expect(await eventually { first.value >= 1 })
        ticker.start(every: period) { second.value += 1 }
        let last = first.value
        #expect(await eventually { second.value >= 3 })
        #expect(first.value == last)
        ticker.stop()
    }

    @Test func aTickerThatIsGoneCallsNoOne() async {
        var ticker: TaskLocationTicker? = TaskLocationTicker()
        let count = Count()
        ticker?.start(every: period) { count.value += 1 }
        weak let gone = ticker
        ticker = nil
        #expect(gone == nil, "its task does not keep it")
        await manyPeriods()
        #expect(count.value == 0)
    }
}
