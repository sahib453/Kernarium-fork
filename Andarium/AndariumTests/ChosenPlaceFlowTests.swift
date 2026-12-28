// SPDX-License-Identifier: GPL-2.0-or-later
import AndariumCore
import AndariumCoreTestSupport
import Foundation
import Testing
@testable import Andarium

/// A chosen place neither asks iOS nor depends on its access, the guest gets
/// the place and never this device's position in its stead, and choosing this
/// device asks iOS. Nothing here reads a real location or waits for a clock.
@MainActor
struct ChosenPlaceFlowTests {
    /// The ticker of the session, which nothing fires here.
    private final class StillTicker: LocationTicker {
        private(set) var running = false
        func start(every period: Duration, _ tick: @escaping @MainActor () -> Void) { running = true }
        func stop() { running = false }
    }

    private struct Setup {
        let model: AppModel
        let driver: StubDriver
        let system: FakeLocationAccess
        let receiver: RecordingReceiver
        let session: LocationSession
        let ticker: StillTicker
    }

    private let host = HostDevice(
        name: "iPad", processorCount: 6, memory: MemoryPolicy(maximumsMiB: [4096]), freeStorageBytes: 40_000_000_000
    )
    private let place: ChosenPlace
    private let elsewhere: ChosenPlace

    init() throws {
        place = try #require(ChosenPlace(latitude: 51.50073, longitude: -0.12463))
        elsewhere = try #require(ChosenPlace(latitude: 40.68925, longitude: -74.0445, accuracy: 10))
    }

    /// The device's wiring, with the session set as `LiveRuntime.updateLocation`
    /// sets it, for a normal run in front with the receiver powered.
    private func setup(
        _ access: LocationAuthorization = .notDetermined, _ choice: LocationChoice = .off, stored: Bool = true
    ) -> Setup {
        let system = SystemInfo(
            version: "17", release: "r2", kernel: "Linux 6.18",
            architecture: "arm64, 4 KiB pages", appVersion: "1"
        )
        var guest = Guest.fresh(on: host)
        guest.location = choice
        guest.chosenPlace = stored ? place : nil
        let model = AppModel(guest: guest, host: host, system: system, capabilities: .device, createRequirementBytes: 1)
        let driver = StubDriver(plan: .normal)
        model.driver = driver
        model.openSettings = {}
        let fake = FakeLocationAccess(access)
        let receiver = RecordingReceiver()
        let ticker = StillTicker()
        let session = LocationSession(updates: receiver, sink: receiver, ticker: ticker)
        model.location = LocationController(model: model, source: fake) { [weak model] in
            guard let model else { return }
            session.update(
                source: model.locationSource, authorization: model.locationAuthorization, foreground: true,
                running: true)
        }
        model.location?.refresh()
        session.receiverPower(true)
        return Setup(model: model, driver: driver, system: fake, receiver: receiver, session: session, ticker: ticker)
    }

    private func isAt(_ s: Setup, _ place: ChosenPlace) -> Bool {
        guard let fix = s.receiver.reports.last else { return false }
        return s.session.isLocating && s.ticker.running && !s.receiver.reading && !fix.approximate
            && fix.latitude == place.latitude && fix.longitude == place.longitude
    }

    @Test(arguments: [LocationAuthorization.notDetermined, .denied, .restricted, .servicesOff, .approximate, .precise])
    func choosingAPlaceAsksNothingAndGivesIt(_ access: LocationAuthorization) {
        let s = setup(access, stored: false)
        s.model.chooseLocation(.place)
        #expect(s.model.locationShown == .off, "there is no place to choose yet")
        s.model.setChosenPlace(place)
        #expect(s.system.asked == 0 && s.model.permissionPrompt == nil)
        #expect(s.model.locationShown == .place && s.model.locationSource == .place(place))
        #expect(isAt(s, place))
        #expect(s.driver.savedGuest?.location == .place && s.driver.savedGuest?.chosenPlace == place)
    }

    @Test func iOSsAnswersLeaveAPlaceAlone() {
        let s = setup(.precise, .place)
        let reports = s.receiver.reports.count
        for access in [LocationAuthorization.denied, .notDetermined, .servicesOff, .restricted, .precise] {
            s.system.answer(access)
            #expect(s.model.locationShown == .place && isAt(s, place), "\(access)")
        }
        #expect(s.receiver.reports.count == reports)
    }

    @Test func aPlaceChosenInARunReplacesThisDevicesPosition() {
        let s = setup(.precise, .device, stored: false)
        #expect(s.receiver.reading)
        let clears = s.receiver.clears
        s.model.setChosenPlace(elsewhere)
        #expect(isAt(s, elsewhere) && s.receiver.clears > clears)
        s.model.setChosenPlace(place)
        #expect(isAt(s, place))
    }

    @Test func thisDeviceAfterAPlaceAsksIOSTheFirstTimeAndKeepsThePlace() {
        let s = setup(.notDetermined, .place)
        s.model.chooseLocation(.device)
        #expect(s.system.asked == 1 && s.model.locationShown == .device && !s.session.isLocating)
        s.system.answer(.precise)
        #expect(s.receiver.reading && s.model.guest?.chosenPlace == place)
        s.model.chooseLocation(.place)
        #expect(isAt(s, place) && s.system.asked == 1)
    }

    @Test func aRefusalOfThisDeviceIsOffAndNotThePlace() {
        let s = setup(.notDetermined, .place)
        s.model.chooseLocation(.device)
        s.system.answer(.denied)
        #expect(s.model.locationShown == .off && !s.session.isLocating)
    }

    @Test func thisDeviceWhereIOSRefusesExplainsAndLeavesThePlace() {
        let s = setup(.denied, .place)
        s.model.chooseLocation(.device)
        #expect(s.model.permissionPrompt == .location && s.system.asked == 0)
        #expect(s.model.locationShown == .place && isAt(s, place))
        // They allow it in Settings: the choice they tapped is made.
        s.model.openLocationSettings()
        s.system.answer(.precise)
        #expect(s.model.locationShown == .device && s.receiver.reading)
    }

    /// "Ask Next Time" is an answer too: the trip to Settings is over, and
    /// access that iOS gives later is no tap on This device.
    @Test func askNextTimeEndsTheTripToSettingsAndLaterAccessLeavesThePlace() {
        let s = setup(.denied, .place)
        s.model.chooseLocation(.device)
        s.model.openLocationSettings()
        #expect(s.model.locationAwaitsSettings)
        s.system.answer(.notDetermined)
        #expect(!s.model.locationAwaitsSettings)
        #expect(s.model.locationShown == .place && isAt(s, place))
        for access in [LocationAuthorization.precise, .approximate] {
            s.system.answer(access)
            #expect(s.model.guest?.location == .place && isAt(s, place) && !s.receiver.reading, "\(access)")
        }
        // The same from Off: nothing turns on by itself.
        let off = setup(.denied, .off)
        off.model.chooseLocation(.device)
        off.model.openLocationSettings()
        off.system.answer(.notDetermined)
        off.system.answer(.precise)
        #expect(off.model.guest?.location == .off && !off.session.isLocating)
    }

    @Test func aChoiceMadeSinceForgetsTheTripToSettings() {
        let s = setup(.denied, .place)
        s.model.chooseLocation(.device)
        s.model.openLocationSettings()
        s.model.setChosenPlace(elsewhere)
        s.system.answer(.precise)
        #expect(s.model.locationShown == .place && isAt(s, elsewhere))
    }

    @Test func forgettingThePlaceTakesItFromTheGuestAndItsSettings() {
        let s = setup(.precise, .place)
        s.model.forgetChosenPlace()
        #expect(s.model.locationShown == .off && !s.session.isLocating && !s.receiver.reading)
        #expect(s.driver.savedGuest?.chosenPlace == nil && s.driver.savedGuest?.location == .off)
        // This device's position goes on where it is the choice.
        let device = setup(.precise, .device)
        device.model.forgetChosenPlace()
        #expect(device.model.locationShown == .device && device.receiver.reading)
        #expect(device.driver.savedGuest?.chosenPlace == nil)
    }

    @Test func aGuestSetToAPlaceItDoesNotHaveIsGivenNothing() {
        let s = setup(.precise, .place, stored: false)
        #expect(s.model.locationShown == .off && s.model.locationSource == .off)
        #expect(!s.session.isLocating && !s.receiver.reading && s.receiver.reports.isEmpty)
    }

    // MARK: The notice

    @Test(arguments: [LocationAuthorization.notDetermined, .denied, .restricted, .servicesOff, .precise])
    func turnOnGivesThePlaceAndNeverThisDevice(_ access: LocationAuthorization) {
        let s = setup(access)
        #expect(s.model.locationNoticeCause == .off && s.model.locationNoticeGivesPlace)
        s.model.turnOnLocationFromNotice()
        #expect(s.system.asked == 0 && isAt(s, place) && !s.receiver.reading)
        #expect(s.model.locationNoticeCause == nil)
    }

    @Test func theNoticeSpeaksOfThisDeviceOnlyWhereTurnOnSharesIt() {
        #expect(setup(stored: false).model.locationNoticeGivesPlace == false)
        #expect(LocationNoticeWords.detail(.off).contains("this device"))
        #expect(LocationNoticeWords.hint(.off).contains("this device"))
        #expect(!LocationNoticeWords.detail(.off, place: true).contains("device"))
        #expect(!LocationNoticeWords.hint(.off, place: true).contains("device"))
        #expect(!LocationNoticeWords.announcement(.off, place: true).contains("device"))
    }

    // MARK: Words

    @Test func theLineSaysTheChoice() {
        func line(_ source: LocationSource, _ access: LocationAuthorization = .precise, _ language: String = "en")
            -> String
        {
            LocationWords.line(for: source, access: access, language: language)
        }
        #expect(line(.off) == "Off")
        #expect(line(.off, .denied) == "Off · Not allowed in Settings")
        #expect(line(.device) == "This device")
        #expect(line(.device, .approximate) == "This device · Approximate location")
        #expect(line(.place(place), .denied) == "Chosen place · 51.50073, -0.12463")
        // The sign and the comma keep their places in a line that reads right to left.
        #expect(line(.place(place), .precise, "ar").contains("\u{2068}51.50073, -0.12463\u{2069}"))
    }

    @Test func aProblemNamesTheFieldsOwnRange() {
        #expect(ChosenPlaceWords.problem(.range(PlaceDraft.Field.latitude.range)) == "Enter a number from -90 to 90.")
        #expect(ChosenPlaceWords.problem(.range(PlaceDraft.Field.accuracy.range)) == "Enter a number from 1 to 10000.")
    }

    /// The runtime's fix carries both altitudes, which the receiver needs to
    /// give Android one.
    @Test func aTypedAltitudeReachesTheRuntime() throws {
        let high = try #require(ChosenPlace(latitude: 1, longitude: 2, altitude: 1_500))
        let fix = RuntimeLocationSink.runtimeFix(high.fix(at: 1))
        let both =
            UInt32(KERNARIUM_RUNTIME_LOCATION_HAS_ALTITUDE)
            | UInt32(KERNARIUM_RUNTIME_LOCATION_HAS_ELLIPSOIDAL_ALTITUDE)
        #expect(fix.flags & both == both && fix.altitude == 1_500 && fix.ellipsoidal_altitude == 1_500)
    }
}
