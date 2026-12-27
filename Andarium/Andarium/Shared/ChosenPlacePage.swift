// SPDX-License-Identifier: GPL-2.0-or-later

import AndariumCore
import MapKit
import SwiftUI

/// The words of the page that chooses a place.
enum ChosenPlaceWords {
    static let title = LocationWords.place
    static let footer = String(
        localized: "Android gets this place instead of this device\u{2019}s location.",
        comment: "Note on the page where the person picks the place Android is told it is at.")
    static let search = String(
        localized: "Search for a place", comment: "The search field above the map on the Chosen place page.")
    static let noResults = String(
        localized: "No places found.", comment: "Shown when a search on the Chosen place page finds nothing.")
    static let searchFailed = String(
        localized: "The search didn\u{2019}t work. Check the internet connection, or enter the coordinates.",
        comment: "Shown when a search for a place on the map fails, on the Chosen place page.")
    static let map = String(localized: "Map", comment: "What VoiceOver calls the map on the Chosen place page.")
    static let mapFooter = String(
        localized: "Tap the map to drop a pin, or search for a place.",
        comment: "Note under the map on the Chosen place page.")
    static let coordinates = String(
        localized: "Coordinates", comment: "Heading of the latitude and longitude fields on the Chosen place page.")
    static let paste = String(
        localized: "Coordinates from another app",
        comment:
            "Row on the Chosen place page beside the system\u{2019}s Paste button, which fills in copied coordinates.")
    static let pasteFailed = String(
        localized: "The copied text has no coordinates Andarium can read.",
        comment:
            "Shown after the Paste button on the Chosen place page when the copied text is not a latitude and a longitude."
    )
    static let details = String(
        localized: "Details", comment: "Heading of the optional altitude and accuracy fields on the Chosen place page.")
    static let optional = String(
        localized: "Optional", comment: "Placeholder of the altitude field on the Chosen place page: it can stay empty."
    )
    static let comma = String(
        localized: "Enter this number without a comma.",
        comment: "Under the altitude or accuracy field when the number typed, such as 1,500, can be read in two ways.")
    static let forget = String(
        localized: "Forget This Place",
        comment:
            "Button that removes the stored place from the virtual machine\u{2019}s settings, on the Chosen place page."
    )

    static func name(_ field: PlaceDraft.Field) -> String {
        switch field {
        case .latitude: String(localized: "Latitude", comment: "Name of a field on the Chosen place page.")
        case .longitude: String(localized: "Longitude", comment: "Name of a field on the Chosen place page.")
        case .altitude: String(localized: "Altitude in meters", comment: "Name of a field on the Chosen place page.")
        case .accuracy:
            String(
                localized: "Accuracy in meters",
                comment: "Name of a field on the Chosen place page: how far off the place may be, as Android is told.")
        }
    }

    static func problem(_ problem: PlaceDraft.Problem) -> String {
        switch problem {
        case .comma: comma
        case .range(let range):
            String(
                localized:
                    "Enter a number from \(PlaceText.text(for: range.lowerBound)) to \(PlaceText.text(for: range.upperBound)).",
                comment: "Under a field of the Chosen place page: the smallest and the largest number it takes.")
        }
    }
}

/// The page as Home shows it, in a sheet of its own.
struct ChosenPlaceSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var pending = false

    var body: some View {
        NavigationStack {
            ChosenPlacePage(pending: $pending)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
        }
        // A swipe does not throw away what was entered: Cancel does.
        .interactiveDismissDisabled(pending)
        .presentationSizing(FixedSheetSizing(width: 540, height: 900))
    }
}

/// Where the person chooses the place Android is told: a map with a search and
/// a pin, and the coordinates in fields. Home shows it in a sheet and the
/// session's Settings pushes it. Nothing here reads this device's location or
/// needs iOS's permission for it: the map does not show where the device is.
struct ChosenPlacePage: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// The page holds something that is not saved.
    @Binding var pending: Bool

    @State private var draft = PlaceDraft(nil)
    @State private var opened = PlaceDraft(nil)
    @State private var camera = MapCameraPosition.automatic
    @State private var search = PlaceSearch()
    @State private var pasteFailed = false
    @FocusState private var focus: PlaceDraft.Field?

    var body: some View {
        Form {
            mapSection
            coordinatesSection
            detailsSection
            if model.guest?.chosenPlace != nil {
                Section {
                    Button(ChosenPlaceWords.forget, role: .destructive) {
                        model.forgetChosenPlace()
                        leave()
                    }
                    .accessibilityIdentifier("place-forget")
                }
            }
        }
        .navigationTitle(ChosenPlaceWords.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    guard let place = draft.place else { return }
                    model.setChosenPlace(place)
                    leave()
                }
                .disabled(draft.place == nil)
                .accessibilityIdentifier("place-save")
            }
        }
        .onAppear {
            draft = PlaceDraft(model.guest?.chosenPlace)
            opened = draft
            showPin()
        }
        .onChange(of: draft) { pending = draft != opened }
        .onChange(of: focus) { before, _ in
            guard let before else { return }
            draft.leave(before)
            if before == .latitude || before == .longitude { showPin() }
        }
        .onDisappear {
            pending = false
            search.stop()
        }
    }

    private func leave() {
        pending = false
        dismiss()
    }

    /// Brings the pin into view, if there is one.
    private func showPin() {
        guard let pin = draft.pin else { return }
        camera = .region(
            MKCoordinateRegion(center: pin.coordinate, latitudinalMeters: 2_000, longitudinalMeters: 2_000))
    }

    // MARK: Map

    private var mapSection: some View {
        Section {
            TextField(ChosenPlaceWords.search, text: $search.text)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit { search.run() }
                .accessibilityIdentifier("place-search")
            switch search.state {
            case .idle: EmptyView()
            case .searching: ProgressView().frame(maxWidth: .infinity)
            case .none: Text(ChosenPlaceWords.noResults).foregroundStyle(.secondary)
            case .failed: Text(ChosenPlaceWords.searchFailed).foregroundStyle(.secondary)
            case .found(let results):
                ForEach(results) { result in
                    Button {
                        draft.pick(latitude: result.latitude, longitude: result.longitude)
                        search.stop()
                        showPin()
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: result.name).foregroundStyle(Color.primary)
                            if let address = result.address {
                                Text(verbatim: address).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            MapReader { proxy in
                Map(position: $camera) {
                    if let pin = draft.pin {
                        Marker(ChosenPlaceWords.title, coordinate: pin.coordinate)
                    }
                }
                .onTapGesture { point in
                    guard let coordinate = proxy.convert(point, from: .local) else { return }
                    focus = nil
                    draft.pick(latitude: coordinate.latitude, longitude: coordinate.longitude)
                }
            }
            .frame(height: 260)
            .listRowInsets(EdgeInsets())
            .accessibilityLabel(ChosenPlaceWords.map)
            .accessibilityIdentifier("place-map")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text(ChosenPlaceWords.mapFooter)
                Text(ChosenPlaceWords.footer)
            }
        }
    }

    // MARK: Fields

    private var coordinatesSection: some View {
        Section(ChosenPlaceWords.coordinates) {
            field(.latitude, prompt: "48.85837")
            field(.longitude, prompt: "2.29448")
            VStack(alignment: .leading, spacing: 4) {
                // Not LabeledContent, which VoiceOver reads as one button that does not say Paste.
                HStack {
                    Text(ChosenPlaceWords.paste)
                    Spacer(minLength: 8)
                    // The system's own button: iOS lets it read what was copied without asking.
                    PasteButton(payloadType: String.self) { texts in
                        Task { @MainActor in paste(texts.first ?? "") }
                    }
                    .labelStyle(.titleAndIcon)
                    .buttonBorderShape(.capsule)
                    .accessibilityIdentifier("place-paste")
                }
                if pasteFailed {
                    PortForwardIssueLabel(text: ChosenPlaceWords.pasteFailed)
                        .font(.caption)
                        .accessibilityIdentifier("place-paste-problem")
                }
            }
        }
    }

    private var detailsSection: some View {
        Section(ChosenPlaceWords.details) {
            field(.altitude, prompt: ChosenPlaceWords.optional)
            field(.accuracy, prompt: PlaceText.text(for: ChosenPlace.defaultAccuracy))
        }
    }

    private func paste(_ text: String) {
        focus = nil
        pasteFailed = !draft.read(text)
        if pasteFailed {
            UIAccessibility.post(notification: .announcement, argument: ChosenPlaceWords.pasteFailed)
        } else {
            showPin()
        }
    }

    private func field(_ field: PlaceDraft.Field, prompt: String) -> some View {
        let name = ChosenPlaceWords.name(field)
        return VStack(alignment: .leading, spacing: 4) {
            LabeledContent(name) {
                TextField(
                    name,
                    text: Binding(
                        get: { draft[field] },
                        set: {
                            draft[field] = $0
                            pasteFailed = false
                        }),
                    prompt: Text(verbatim: prompt)
                )
                .labelsHidden()
                // A number pad has no minus.
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
                .multilineTextAlignment(.trailing)
                .focused($focus, equals: field)
                .accessibilityIdentifier("place-\(field)")
            }
            if let problem = draft.problem(field) {
                PortForwardIssueLabel(text: ChosenPlaceWords.problem(problem))
                    .font(.caption)
                    .accessibilityIdentifier("place-\(field)-problem")
            }
        }
    }
}

extension ChosenPlace {
    fileprivate var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

/// The search over the map. What is typed goes to Apple's map service when the
/// person asks for the search, and at no other time.
@MainActor
@Observable
final class PlaceSearch {
    struct Result: Identifiable {
        let id = UUID()
        let name: String
        let address: String?
        let latitude: Double
        let longitude: Double
    }

    enum State {
        case idle, searching, none, failed
        case found([Result])
    }

    var text = ""
    private(set) var state = State.idle
    @ObservationIgnored private var task: Task<Void, Never>?
    private static let most = 5

    func run() {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        task?.cancel()
        guard !query.isEmpty else {
            state = .idle
            return
        }
        state = .searching
        task = Task {
            let request = MKLocalSearch.Request()
            request.naturalLanguageQuery = query
            do {
                let items = try await MKLocalSearch(request: request).start().mapItems
                guard !Task.isCancelled else { return }
                let results = items.prefix(Self.most).map { item in
                    Result(
                        name: item.name ?? query, address: item.address?.shortAddress ?? item.address?.fullAddress,
                        latitude: item.location.coordinate.latitude, longitude: item.location.coordinate.longitude)
                }
                state = results.isEmpty ? .none : .found(results)
            } catch {
                guard !Task.isCancelled else { return }
                state = (error as? MKError)?.code == .placemarkNotFound ? .none : .failed
            }
        }
    }

    /// Puts the results away.
    func stop() {
        task?.cancel()
        state = .idle
    }
}

/// A line in red with its icon: a reason a forward does not work, or why a request was not
/// applied. VoiceOver reads the sentence as one element and skips the icon.
struct PortForwardIssueLabel: View {
    let text: String
    var symbol = "exclamationmark.circle.fill"

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(text)
        }
        .foregroundStyle(.red)
        .accessibilityElement(children: .combine)
    }
}
