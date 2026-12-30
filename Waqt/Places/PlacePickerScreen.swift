import SwiftUI
import SwiftData
import MapKit

/// A spot chosen on the map.
struct PickedSpot {
    var name: String
    var coordinate: CLLocationCoordinate2D
    var radius: Double
    /// Nil lets Waqt choose one from the name.
    var emoji: String? = nil
}

/// Full-screen map with a search bar on top, the way map apps work: type and
/// pick a suggestion, or tap the map. A card at the bottom names and saves it.
struct PlacePickerScreen: View {
    @Environment(\.dismiss) private var dismiss

    let start: PickedSpot?
    /// Saved places need a name; a one-off spot doesn't.
    let nameRequired: Bool
    /// Name to begin with when there is no spot yet, like "Home".
    let suggestedName: String
    let onSave: (PickedSpot) -> Void

    @StateObject private var search = PlaceSearch()
    @Query private var savedPlaces: [SavedPlace]
    @AppStorage("placeMapSatellite") private var satellite = false
    @State private var query = ""
    /// Text the app put in the search bar itself, which isn't typing.
    @State private var filledIn: String?
    @State private var results: [MKMapItem] = []
    @State private var message: String?
    @State private var isSearching = false
    /// Words of the search on screen and the area it covered, for "Search this area".
    @State private var lastSearch: String?
    @State private var searchedRegion: MKCoordinateRegion?

    @State private var pin: CLLocationCoordinate2D?
    @State private var name = ""
    /// The name the map gave, so picking another spot replaces it but never
    /// replaces a name the user typed.
    @State private var nameFromMap: String?
    @State private var address: String?
    @State private var radius: Double = 150
    @State private var emoji: String?
    @State private var showEmojis = false

    /// Without a position, iOS shows the saved places, or the user's country.
    @State private var camera: MapCameraPosition = .userLocation(fallback: .automatic)
    /// Where iOS last knew the phone to be when the map opened.
    @State private var openedAt: CLLocation?
    @State private var visibleRegion: MKCoordinateRegion?
    /// Last known position, for the distances in the results.
    @State private var here: CLLocation?
    @State private var mapHeight: CGFloat = 700
    @State private var cardHeight: CGFloat = 0
    /// Bumped on every pick or search, so a slow answer to an old one is ignored.
    @State private var request = 0

    @FocusState private var focus: Field?
    private enum Field { case search, name }

    private static let barHeight: CGFloat = 52
    private static let buttonHeight: CGFloat = 44

    init(
        start: PickedSpot? = nil, nameRequired: Bool, suggestedName: String = "",
        onSave: @escaping (PickedSpot) -> Void
    ) {
        self.start = start
        self.nameRequired = nameRequired
        self.suggestedName = suggestedName
        self.onSave = onSave
        // Set here, not when the screen appears: by then the map is already
        // following the user, and it would ignore the move to a saved place.
        if let start {
            _camera = State(initialValue: Self.position(around: start.coordinate, radius: start.radius))
        } else if let known = GeofenceManager.shared.lastKnownLocation {
            _camera = State(initialValue: Self.position(around: known))
            _openedAt = State(initialValue: known)
        }
    }

    var body: some View {
        ZStack(alignment: .top) {
            map
            // Beside the map, not inside it: only the card moves up with the keyboard.
            VStack(alignment: .trailing, spacing: 8) {
                if focus == nil { whereIAmButton }
                if showsCard {
                    bottomCard
                        .background(GeometryReader { card in
                            Color.clear.onChange(of: card.size.height, initial: true) { _, height in
                                if focus != .name { cardHeight = height }
                            }
                        })
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            VStack(spacing: 8) {
                // While naming a place, only the name and Save are left.
                if focus != .name {
                    searchBar
                    searchPanel
                }
                if focus == nil && results.isEmpty && message == nil { mapButtons }
                if canSearchArea { searchAreaButton }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
        }
        .onAppear(perform: loadStart)
        .task { await showWhereIAm() }
        .sheet(isPresented: $showEmojis) { emojiGrid }
        .onChange(of: query) { _, text in
            // Focus can still look active just after a pick; without this check
            // the pick would cancel its own search and seem to do nothing.
            guard focus == .search, text != filledIn else { return }
            filledIn = nil
            // Typing again starts a new search.
            request += 1
            lastSearch = nil
            isSearching = false
            results = []
            message = nil
            search.suggest(for: text, near: visibleRegion)
        }
    }

    // MARK: - Map

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                // Saved already, so the same place isn't added twice.
                ForEach(otherSavedPlaces) { place in
                    Annotation(place.name, coordinate: place.coordinate) {
                        PlaceIcon(icon: place.icon)
                            .font(.title3)
                            .frame(width: 40, height: 40)
                            .background(.regularMaterial, in: Circle())
                    }
                }
                ForEach(results, id: \.self) { item in
                    Marker(item.name ?? "Place", coordinate: item.placemark.coordinate)
                        .tint(.red)
                }
                if let pin {
                    Marker(name.isEmpty ? "Here" : name, coordinate: pin)
                        .tint(Color.tapBlue)
                    MapCircle(center: pin, radius: radius)
                        .foregroundStyle(Color.tapBlue.opacity(0.15))
                        .stroke(Color.tapBlue, lineWidth: 1.5)
                }
            }
            .mapStyle(satellite ? .hybrid : .standard)
            .mapControls {
                MapCompass()
            }
            .onMapCameraChange { visibleRegion = $0.region }
            .onTapGesture { point in tapMap(at: point, proxy) }
            .background(GeometryReader { geometry in
                Color.clear
                    .onAppear { mapHeight = geometry.size.height }
            })
            // Keeps the compass and the pin clear of the search bar and buttons.
            .safeAreaPadding(.top, Self.barHeight + Self.buttonHeight + 20)
            .safeAreaPadding(.bottom, showsCard ? cardHeight : 0)
            // Squeezed above the keyboard, the map would zoom far out.
            .ignoresSafeArea(.keyboard, edges: .bottom)
        }
    }

    private var showsCard: Bool { focus != .search && results.isEmpty }

    /// All saved places except the one being edited, which has its own pin.
    private var otherSavedPlaces: [SavedPlace] {
        savedPlaces.filter { place in
            guard let start else { return true }
            return place.latitude != start.coordinate.latitude || place.longitude != start.coordinate.longitude
        }
    }

    private func tapMap(at point: CGPoint, _ proxy: MapProxy) {
        // With the keyboard up, the first tap only closes it.
        if focus != nil {
            focus = nil
            return
        }
        // Tapping one of the red result pins picks it. The balloon sits above its spot.
        let tapped = results.first { item in
            guard let spot = proxy.convert(item.placemark.coordinate, to: .local) else { return false }
            return abs(spot.x - point.x) < 22 && point.y > spot.y - 44 && point.y < spot.y + 14
        }
        if let tapped {
            pick(tapped)
        } else if let coordinate = proxy.convert(point, from: .local) {
            drop(at: coordinate)
        }
    }

    // MARK: - Search bar

    private var searchBar: some View {
        HStack(spacing: 4) {
            Button {
                dismiss()
            } label: {
                Image(systemName: "chevron.backward")
                    .font(.body.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Cancel")

            TextField("Search here", text: $query)
                .focused($focus, equals: .search)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .onSubmit(searchTyped)
                .accessibilityIdentifier("placeSearchField")

            if isSearching {
                ProgressView().frame(width: 44, height: 44)
            } else if !query.isEmpty {
                Button(action: clearSearch) {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(Color.secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 4)
        .frame(height: Self.barHeight)
        .background(.regularMaterial, in: Capsule())
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    }

    // MARK: - Nearby and satellite

    private static let kinds: [(name: String, icon: String)] = [
        ("Mosque", "moon.stars.fill"),
        ("Cafe", "cup.and.saucer.fill"),
        ("Restaurant", "fork.knife"),
        ("Supermarket", "cart.fill"),
        ("Gas station", "fuelpump.fill"),
        ("Pharmacy", "pills.fill"),
        ("Hospital", "cross.case.fill"),
        ("Gym", "dumbbell.fill"),
        ("Mall", "bag.fill"),
        ("Bank", "building.columns.fill"),
        ("School", "graduationcap.fill"),
    ]

    private var mapButtons: some View {
        HStack {
            Menu {
                ForEach(Self.kinds, id: \.name) { kind in
                    Button { findNearby(kind.name) } label: { Label(kind.name, systemImage: kind.icon) }
                }
            } label: {
                pill("Find nearby", icon: "square.grid.2x2.fill")
            }
            .menuOrder(.fixed)
            Spacer()
            Button { satellite.toggle() } label: {
                // Says what a tap switches to.
                pill(satellite ? "Map" : "Satellite", icon: satellite ? "map.fill" : "globe.americas.fill")
            }
        }
        .buttonStyle(.plain)
    }

    private func pill(_ title: String, icon: String) -> some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 14)
            .frame(height: Self.buttonHeight)
            .background(.regularMaterial, in: Capsule())
            .contentShape(Capsule())
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    }

    /// Around the middle of the map.
    private func findNearby(_ kind: String) {
        var region = visibleRegion
        // Zoomed far out, "nearby" would mean the whole country.
        if let span = region?.span {
            region?.span = MKCoordinateSpan(
                latitudeDelta: min(span.latitudeDelta, 0.2), longitudeDelta: min(span.longitudeDelta, 0.2)
            )
        }
        fillIn(kind)
        run(kind) {
            let found = await PlaceSearch.places(matching: kind, near: region)
            return nearestFirst(found, orFrom: region?.center)
        }
    }

    /// By the distance shown in the list, which is from the phone; from the
    /// middle of the map when that isn't known.
    private func nearestFirst(_ found: [MKMapItem], orFrom center: CLLocationCoordinate2D?) -> [MKMapItem] {
        guard let start = here ?? center.map({ CLLocation(latitude: $0.latitude, longitude: $0.longitude) })
        else { return found }
        func distance(_ item: MKMapItem) -> Double {
            let c = item.placemark.coordinate
            return start.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
        }
        return found.sorted { distance($0) < distance($1) }
    }

    // MARK: - Search this area

    /// A search is on screen and the map has moved away from where it looked.
    private var canSearchArea: Bool {
        guard lastSearch != nil, focus == nil, !isSearching, !results.isEmpty || message != nil,
              let old = searchedRegion, let now = visibleRegion else { return false }
        return abs(now.center.latitude - old.center.latitude) > now.span.latitudeDelta * 0.25
            || abs(now.center.longitude - old.center.longitude) > now.span.longitudeDelta * 0.25
            || now.span.latitudeDelta > old.span.latitudeDelta * 2.5
    }

    private var searchAreaButton: some View {
        Button(action: searchArea) {
            pill("Search this area", icon: "magnifyingglass")
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("searchAreaButton")
    }

    /// The same words again, only for the part of the map on screen.
    private func searchArea() {
        guard let text = lastSearch, let region = visibleRegion else { return }
        run(text, inArea: region) {
            // Apple Maps may answer with places outside the area it was given.
            let found = await PlaceSearch.places(matching: text, near: region).filter { item in
                let c = item.placemark.coordinate
                return abs(c.latitude - region.center.latitude) <= region.span.latitudeDelta * 0.55
                    && abs(c.longitude - region.center.longitude) <= region.span.longitudeDelta * 0.55
            }
            return nearestFirst(found, orFrom: region.center)
        }
    }

    // MARK: - Suggestions and results

    /// Short enough that the map stays visible underneath.
    @ViewBuilder
    private var searchPanel: some View {
        if let message {
            Text(message)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        } else if !results.isEmpty {
            panel {
                // Otherwise it looks like the same list as before the tap.
                Text("\(results.count) places found. Which one?")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.top, 12)
                ForEach(results, id: \.self) { item in
                    row(
                        icon: "mappin.circle.fill",
                        title: item.name ?? "Place",
                        subtitle: [distanceText(to: item), item.placemark.title]
                            .compactMap { $0 }.joined(separator: " · ")
                    ) { pick(item) }
                }
            }
        } else if focus == .search && !search.suggestions.isEmpty && !query.isEmpty {
            panel {
                ForEach(search.suggestions, id: \.self) { suggestion in
                    row(icon: "magnifyingglass", title: suggestion.title, subtitle: suggestion.subtitle) {
                        choose(suggestion)
                    }
                }
            }
        }
    }

    private func panel<Rows: View>(@ViewBuilder rows: () -> Rows) -> some View {
        ScrollView {
            VStack(spacing: 0) { rows() }
        }
        .frame(maxHeight: 280)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
        .clipShape(RoundedRectangle(cornerRadius: 20))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
    }

    private func row(icon: String, title: String, subtitle: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .font(.title3)
                    .foregroundStyle(Color.secondary)
                    .frame(width: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).foregroundStyle(Color.primary).lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(Color.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func distanceText(to item: MKMapItem) -> String? {
        guard let here else { return nil }
        let c = item.placemark.coordinate
        let meters = here.distance(from: CLLocation(latitude: c.latitude, longitude: c.longitude))
        return Measurement(value: meters, unit: UnitLength.meters)
            .formatted(.measurement(width: .abbreviated, usage: .road))
    }

    private func clearSearch() {
        request += 1
        isSearching = false
        query = ""
        results = []
        message = nil
        lastSearch = nil
        search.suggest(for: "", near: nil)
        focus = .search
    }

    private func choose(_ suggestion: MKLocalSearchCompletion) {
        focus = nil
        fillIn(suggestion.title)
        run(suggestion.title) {
            let found = await PlaceSearch.places(for: suggestion)
            // The exact place that was tapped goes straight to the pin.
            if let exact = PlaceSearch.exactMatch(for: suggestion, in: found) { return [exact] }
            return found
        }
    }

    private func fillIn(_ text: String) {
        filledIn = text
        query = text
    }

    private func searchTyped() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        focus = nil
        let region = visibleRegion
        run(text) { await PlaceSearch.places(matching: text, near: region) }
    }

    /// One match goes straight to the pin; several are listed and shown on the map.
    /// Searching an area keeps the map where it is, and the old list until the new one is in.
    private func run(
        _ text: String, inArea area: MKCoordinateRegion? = nil, _ find: @escaping () async -> [MKMapItem]
    ) {
        request += 1
        let mine = request
        isSearching = true
        lastSearch = text
        searchedRegion = area ?? visibleRegion
        if area == nil {
            results = []
            message = nil
        }
        here = CLLocationManager().location
        Task { @MainActor in
            let found = await find()
            guard mine == request else { return }
            isSearching = false
            if found.isEmpty {
                results = []
                message = area == nil
                    ? "Nothing found. Try another name, or tap the map."
                    : "Nothing found here. Move the map or zoom out, then search again."
            } else if found.count == 1 {
                pick(found[0])
            } else {
                pin = nil
                message = nil
                results = found
                if area == nil {
                    let fit = Self.region(showing: found)
                    searchedRegion = fit
                    withAnimation { camera = .region(fit) }
                }
            }
        }
    }

    /// Fits all the pins, with some room around them.
    private static func region(showing items: [MKMapItem]) -> MKCoordinateRegion {
        let latitudes = items.map(\.placemark.coordinate.latitude)
        let longitudes = items.map(\.placemark.coordinate.longitude)
        let south = latitudes.min() ?? 0, north = latitudes.max() ?? 0
        let west = longitudes.min() ?? 0, east = longitudes.max() ?? 0
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: (south + north) / 2, longitude: (west + east) / 2),
            span: MKCoordinateSpan(
                latitudeDelta: min(max((north - south) * 1.4, 0.01), 170),
                longitudeDelta: min(max((east - west) * 1.4, 0.01), 350)
            )
        )
    }

    // MARK: - Picking

    private func pick(_ item: MKMapItem) {
        request += 1
        results = []
        message = nil
        lastSearch = nil
        fillIn(item.name ?? query)
        place(at: item.placemark.coordinate, name: item.name, address: item.placemark.title)
        moveCamera(to: item.placemark.coordinate)
    }

    private func drop(at coordinate: CLLocationCoordinate2D, reach fixedReach: Double? = nil) {
        request += 1
        let mine = request
        results = []
        message = nil
        lastSearch = nil
        query = ""
        place(at: coordinate, name: nil, address: nil)
        // About a fingertip on the map, in meters.
        let metersPerPoint = (visibleRegion?.span.latitudeDelta ?? 0.05) * 111_000 / Double(max(mapHeight, 1))
        let reach = fixedReach ?? metersPerPoint * 22
        Task { @MainActor in
            // Zoomed far out, a fingertip covers whole streets: don't guess a shop.
            if reach <= 100, let item = await PlaceSearch.landmark(at: coordinate, within: max(reach, 15)) {
                guard mine == request else { return }
                place(at: item.placemark.coordinate, name: item.name, address: item.placemark.title)
                return
            }
            let found = await PlaceSearch.address(at: coordinate)
            guard mine == request else { return }
            address = found
        }
    }

    /// Only goes to where the phone is. Apple's button also cycles through
    /// following and turning the map.
    private var whereIAmButton: some View {
        Button(action: goToWhereIAm) {
            Image(systemName: "location.fill")
                .font(.body.weight(.semibold))
                .foregroundStyle(Color.tapBlue)
                .frame(width: 48, height: 48)
                .background(.regularMaterial, in: Circle())
                .contentShape(Circle())
                .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Show where I am")
        .padding(.trailing, 12)
        .padding(.bottom, showsCard ? 0 : 8)
    }

    private func goToWhereIAm() {
        Task { @MainActor in
            var found = GeofenceManager.shared.lastKnownLocation
            if found == nil { found = await PlaceSearch.currentLocation(accuracy: 20_000) }
            if let found {
                withAnimation { camera = Self.position(around: found) }
            } else if results.isEmpty {
                lastSearch = nil
                message = "Can't find where you are yet. Check that Waqt can use your location, then try again."
            }
        }
    }

    private func useCurrentLocation() {
        guard let location = CLLocationManager().location else {
            lastSearch = nil
            message = "Can't find where you are yet. Check that Waqt can use your location, then try again."
            return
        }
        moveCamera(to: location.coordinate)
        drop(at: location.coordinate, reach: 40)
    }

    /// Moves the map to the phone when it opened without knowing where that is,
    /// or on an old position far away. Not once the map is in use.
    private func showWhereIAm() async {
        guard start == nil, pin == nil else { return }
        guard let found = await PlaceSearch.currentLocation(accuracy: 20_000), !Task.isCancelled else { return }
        guard pin == nil, results.isEmpty, !isSearching else { return }
        if let center = visibleRegion?.center {
            let shown = CLLocation(latitude: center.latitude, longitude: center.longitude)
            let far = max(1000, found.horizontalAccuracy)
            // Already there, or dragged away from the right place.
            if shown.distance(from: found) < far { return }
            if let openedAt, openedAt.distance(from: found) < far { return }
        }
        camera = Self.position(around: found)
    }

    private func place(at coordinate: CLLocationCoordinate2D, name found: String?, address: String?) {
        pin = coordinate
        self.address = address
        if name.isEmpty || name == nameFromMap {
            name = found ?? ""
            nameFromMap = found
        }
    }

    /// A rough position shows a wider area.
    private static func position(around location: CLLocation) -> MapCameraPosition {
        position(around: location.coordinate, radius: min(max(location.horizontalAccuracy, 150), 5000))
    }

    private static func position(around coordinate: CLLocationCoordinate2D, radius: Double) -> MapCameraPosition {
        let size = max(radius * 6, 800)
        return .region(MKCoordinateRegion(
            center: coordinate, latitudinalMeters: size, longitudinalMeters: size
        ))
    }

    private func moveCamera(to coordinate: CLLocationCoordinate2D, animated: Bool = true) {
        let position = Self.position(around: coordinate, radius: radius)
        if animated {
            withAnimation { camera = position }
        } else {
            camera = position
        }
    }

    // MARK: - Bottom card

    private static let sizes: [(label: String, icon: String, meters: Double)] = [
        ("House", "house.fill", 150),
        ("Mall", "bag.fill", 500),
        ("Airport", "airplane", 900),
    ]

    @ViewBuilder
    private var bottomCard: some View {
        Group {
            if pin == nil {
                VStack(spacing: 12) {
                    Label("Tap the map to choose a place", systemImage: "hand.tap.fill")
                        .font(.headline)
                    Button(action: useCurrentLocation) {
                        Label("Use where I am now", systemImage: "location.fill")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                }
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) {
                        if nameRequired { emojiButton }
                        nameField
                    }
                    if focus != .name {
                        if let address {
                            Text(address)
                                .font(.footnote)
                                .foregroundStyle(Color.secondary)
                                .lineLimit(2)
                        }
                        sizeControls
                    }
                    Button(action: save) {
                        Text("Save")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(LinearGradient.tapBrand.opacity(canSave ? 1 : 0.35), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSave)
                }
            }
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))
        .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private var shownEmoji: String { emoji ?? SavedPlace.suggestedEmoji(for: name) }

    /// Boxed and with a clear button: a name filled in by the map or a
    /// suggestion otherwise looks like a title that can't be changed.
    private var nameField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Name").font(.caption).foregroundStyle(Color.secondary)
            HStack(spacing: 0) {
                TextField("Home, Work, Gym…", text: $name)
                    .font(.title3.weight(.semibold))
                    .focused($focus, equals: .name)
                    .submitLabel(.done)
                    .frame(minHeight: 44)
                if !name.isEmpty {
                    Button {
                        name = ""
                        focus = .name
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(Color.secondary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear name")
                }
            }
            .padding(.leading, 12)
            .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func spokenName(_ icon: String) -> String {
        icon == SavedPlace.dumbbell ? "Dumbbell" : icon
    }

    private var emojiButton: some View {
        Button {
            focus = nil
            showEmojis = true
        } label: {
            PlaceIcon(icon: shownEmoji)
                .font(.title2)
                .frame(width: 48, height: 48)
                .background(Color.tapBlue.opacity(0.12), in: Circle())
                .overlay(alignment: .bottomTrailing) {
                    // Shows that it can be changed.
                    Image(systemName: "pencil.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.white, Color.tapBlue)
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Emoji for this place")
        .accessibilityValue(spokenName(shownEmoji))
    }

    private var emojiGrid: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 8) {
                    ForEach(SavedPlace.emojiChoices, id: \.self) { choice in
                        Button {
                            emoji = choice
                            showEmojis = false
                        } label: {
                            PlaceIcon(icon: choice)
                                .font(.largeTitle)
                                .frame(width: 52, height: 52)
                                .background(
                                    Color.tapBlue.opacity(choice == shownEmoji ? 0.2 : 0),
                                    in: RoundedRectangle(cornerRadius: 12)
                                )
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(spokenName(choice))
                        .accessibilityAddTraits(choice == shownEmoji ? .isSelected : [])
                    }
                }
                .padding()
            }
            .navigationTitle("Pick an emoji")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showEmojis = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var sizeControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Area: \(Int(radius)) m around the pin").font(.footnote).foregroundStyle(Color.secondary)
            HStack(spacing: 8) {
                ForEach(Self.sizes, id: \.label) { size in
                    let selected = radius == size.meters
                    Button {
                        radius = size.meters
                        if let pin { moveCamera(to: pin) }
                    } label: {
                        Label(size.label, systemImage: size.icon)
                            .font(.subheadline.weight(.medium))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .tint(selected ? Color.tapBlue : Color.secondary)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Slider(value: $radius, in: 50...1000, step: 25)
                .accessibilityLabel("Area in meters")
        }
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var canSave: Bool { pin != nil && (!nameRequired || !trimmedName.isEmpty) }

    private func save() {
        guard let pin, canSave else { return }
        onSave(PickedSpot(name: trimmedName, coordinate: pin, radius: radius, emoji: emoji))
        dismiss()
    }

    private func loadStart() {
        guard pin == nil else { return }
        if name.isEmpty { name = suggestedName }
        guard let start else { return }
        name = start.name
        pin = start.coordinate
        radius = start.radius
        emoji = start.emoji
    }
}
