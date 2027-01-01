import Contacts
import CoreLocation
import MapKit
import SwiftUI

/// A spot you tapped that isn't a house on the map yet.
struct Draft: Identifiable {
    let id = UUID()
    let place: CLLocationCoordinate2D
}

enum Panel: Identifiable {
    case house(String), people, settings
    var id: String {
        switch self {
        case .house(let id): return id
        case .people: return "people"
        case .settings: return "settings"
        }
    }
}

/// What the map should show when it opens.
enum MapStart: Hashable {
    case ours
    case house(String)
    case spot(latitude: Double, longitude: Double)
    /// Setting up without an address: the next tap is the household's own house.
    case pickOurs(name: String)
}

struct MapScreen: View {
    let start: MapStart
    let goHome: () -> Void

    @Environment(MapStore.self) private var store

    @AppStorage("satellite") private var satellite = true
    @State private var camera: MapCameraPosition = LastView.load().map { .region($0) } ?? .userLocation(fallback: .automatic)
    @State private var picking = false
    /// Who to put in the house just picked, while setting up.
    @State private var pickName = ""
    @State private var opened = false
    /// How much of the world is showing, in degrees from top to bottom.
    @State private var height = 0.0
    @State private var closeUp = true
    @State private var draft: Draft?
    @State private var panel: Panel?
    @State private var movingID: String?
    @State private var location = LocationAccess()
    /// A place looked up beyond the edge, so the map can still go there.
    @State private var lookedUp: CLLocationCoordinate2D?

    private var moving: House? { movingID.flatMap { store.house($0) } }

    var body: some View {
        MapReader { proxy in
            Map(position: $camera, bounds: bounds) {
                UserAnnotation()
                if let area {
                    MapCircle(center: CLLocationCoordinate2D(area.home), radius: area.meters)
                        .foregroundStyle(.clear)
                        .stroke(Paint.green, lineWidth: 3)
                }
                ForEach(store.houses) { house in
                    Annotation(house.displayName, coordinate: house.place, anchor: .center) {
                        HouseLabel(house: house, closeUp: closeUp, faded: movingID == house.id)
                            .accessibilityAction { panel = .house(house.id) }
                    }
                    .annotationTitles(.hidden)
                }
                if let ourHouse {
                    Annotation("Home", coordinate: ourHouse, anchor: .bottom) {
                        // Sits just above the name plate.
                        Image(systemName: "house.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Paint.green, in: Circle())
                            .overlay { Circle().stroke(.white, lineWidth: 2) }
                            .padding(.bottom, 18)
                            .allowsHitTesting(false)
                    }
                    .annotationTitles(.hidden)
                }
                if let draft {
                    Annotation("New house", coordinate: draft.place, anchor: .bottom) {
                        Image(systemName: "mappin")
                            .font(.system(size: 38, weight: .bold))
                            .foregroundStyle(Paint.brick)
                            .shadow(color: .white, radius: 2)
                    }
                    .annotationTitles(.hidden)
                }
            }
            .mapStyle(satellite
                      ? .hybrid(elevation: .flat, pointsOfInterest: .excludingAll)
                      : .standard(elevation: .flat, pointsOfInterest: .excludingAll))
            .mapControls {
                MapUserLocationButton()
                MapCompass()
            }
            .onMapCameraChange(frequency: .onEnd) { change in
                height = change.region.span.latitudeDelta
                closeUp = height < 0.008
                LastView.save(change.region)
            }
            .onTapGesture(coordinateSpace: .local) { point in
                tapped(point, proxy)
            }
        }
        .overlay(alignment: .topLeading) {
            Button { satellite.toggle() } label: {
                Image(systemName: satellite ? "map" : "globe.americas.fill")
                    .frame(width: 44, height: 44)
                    .background(.regularMaterial, in: Circle())
            }
            .padding(.leading, 14)
            .padding(.top, 8)
            .accessibilityLabel(satellite ? "Show street map" : "Show satellite map")
            .tint(Paint.link).dynamicTypeSize(...DynamicTypeSize.xxLarge)
        }
        // Bigger than this, the controls would cover the map and each other.
        .safeAreaInset(edge: .bottom) { bottom.tint(Paint.link).dynamicTypeSize(...DynamicTypeSize.xxLarge) }
        .onChange(of: store.household) { old, new in
            // A new address in Settings moves the map behind it.
            guard case .settings = panel, let place = ourHouse,
                  old?.latitude != new?.latitude || old?.longitude != new?.longitude else { return }
            centre(place)
        }
        .sheet(item: $panel) { panel in
            switch panel {
            case .house(let id):
                HouseDetail(id: id) {
                    self.panel = nil
                    movingID = id
                }
                .presentationDetents([.medium, .large])
            case .people:
                PeopleList(open: show, goTo: goTo)
            case .settings:
                SettingsView(goHome: goHome)
            }
        }
        .alert(Town.name, isPresented: hasMessage) {
            Button("OK") {}
        } message: {
            Text(store.notice ?? "")
        }
        .onAppear(perform: begin)
        .toolbar(.hidden, for: .navigationBar)
    }

    private func begin() {
        guard !opened else { return }
        opened = true
        location.ask()
        switch start {
        case .ours:
            // Where the household is, else where the map was, else where the houses are.
            if let place = ourHouse ?? (LastView.load() == nil ? store.houses.first?.place : nil) { goTo(place) }
        case .house(let id):
            if let house = store.house(id) { show(house) }
        case .spot(let latitude, let longitude):
            goTo(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
        case .pickOurs(let name):
            pickName = name
            picking = true
        }
    }

    private var ourHouse: CLLocationCoordinate2D? {
        guard let latitude = store.household?.latitude, let longitude = store.household?.longitude else { return nil }
        return CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    /// What MyTown.xcconfig asks for, around this household's home. No limit until there is one.
    private var area: MapArea? {
        guard let ourHouse, let miles = Town.miles else { return nil }
        return MapArea(home: MapArea.Spot(ourHouse), miles: miles)
    }

    /// Keeps the map near home. Houses already on it stay in reach, however far away they are.
    private var bounds: MapCameraBounds? {
        guard let area else { return nil }
        let places = store.houses.map(\.place) + [lookedUp].compactMap { $0 }
        let box = area.box(holding: places.map { MapArea.Spot($0) })
        let region = MKCoordinateRegion(center: CLLocationCoordinate2D(box.middle),
                                        span: MKCoordinateSpan(latitudeDelta: box.tall, longitudeDelta: box.wide))
        // High enough to see the whole circle on a narrow screen.
        return MapCameraBounds(centerCoordinateBounds: region, maximumDistance: max(box.tall * 111_320, 2 * area.meters) * 5)
    }

    private var hasMessage: Binding<Bool> {
        Binding(get: { store.notice != nil && panel == nil },
                set: { if !$0 { store.notice = nil } })
    }

    /// True when nothing is wrong, so the line above the search bar is just a tip.
    private var calm: Bool { store.status == .upToDate || store.status == .starting }

    /// One line above the search bar, only when there is something worth saying.
    private var hint: String? {
        switch store.status {
        case .offline: return "Offline. Changes will send later."
        case .signedOut: return "Sign in to iCloud to sync"
        case .stopped: return "This map is no longer shared"
        case .waiting: return "Fetching the shared map…"
        case .problem: return "Sync needs attention"
        default: return store.houses.isEmpty ? "Tap a house to say who lives there" : nil
        }
    }

    @ViewBuilder private var bottom: some View {
        if picking {
            HStack {
                Text(farAway ? "Tap your area to zoom in" : "Tap your own house").font(.headline)
                Spacer()
                Button { panel = .people } label: {
                    Image(systemName: "magnifyingglass").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Find a street or address")
                Button("Cancel") { picking = false }.frame(minHeight: 44)
            }
            .card()
        } else if let moving {
            HStack {
                Text("Tap where \(moving.displayName) should go").font(.headline)
                Spacer()
                Button("Cancel") { movingID = nil }.frame(minHeight: 44)
            }
            .card()
        } else if let draft {
            QuickAdd(draft: draft) { names, address in
                let id = add(draft.place, address, names)
                return store.saveNow() ? id : nil
            } done: { id, openAfter in
                // Leave a newer pin alone if one was dropped in the meantime.
                guard self.draft?.id == draft.id else { return }
                self.draft = nil
                if openAfter { panel = .house(id) }
            } cancel: {
                self.draft = nil
            }
            .id(draft.id)
        } else {
            HStack(spacing: 6) {
                Button(action: goHome) {
                    Image(systemName: "house.fill").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Household home page")
                Button { panel = .people } label: {
                    Label("Find a name or story", systemImage: "magnifyingglass")
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .foregroundStyle(.primary)
                Button {
                    if let ourHouse { goTo(ourHouse) } else { picking = true }
                } label: {
                    Image(systemName: "scope").frame(width: 44, height: 44)
                }
                .accessibilityLabel(ourHouse == nil ? "Choose our house" : "Back to our house")
                .contextMenu {
                    Button("Choose a different house as ours", systemImage: "house") { picking = true }
                }
                Button { panel = .settings } label: {
                    Image(systemName: "gearshape.fill").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Settings")
            }
            .card()
            .overlay(alignment: .top) {
                if let hint {
                    Text(hint)
                        .font(.headline)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(calm ? Paint.green : Paint.slate, in: Capsule())
                        .foregroundStyle(.white)
                        .offset(y: -52)
                        .allowsHitTesting(false)
                }
            }
        }
    }

    /// One tap handler for everything, so a tap on a label can never also drop a new pin.
    private func tapped(_ point: CGPoint, _ proxy: MapProxy) {
        guard let place = proxy.convert(point, from: .local) else { return }
        if picking {
            if farAway { zoomIn(on: place) } else { pick(place, house(at: point, proxy)) }
            return
        }
        if let moving {
            store.move(moving.id, latitude: place.latitude, longitude: place.longitude)
            movingID = nil
            return
        }
        if let hit = house(at: point, proxy) {
            draft = nil
            panel = .house(hit.id)
        } else {
            draft = Draft(place: place)
        }
    }

    /// Too far out to tell one house from another.
    private var farAway: Bool { height > 0.012 }

    private func zoomIn(on place: CLLocationCoordinate2D) {
        let next = max(height / 12, 0.004)
        let span = MKCoordinateSpan(latitudeDelta: next, longitudeDelta: next)
        withAnimation { camera = .region(MKCoordinateRegion(center: place, span: span)) }
    }

    private func pick(_ place: CLLocationCoordinate2D, _ hit: House?) {
        let spot = hit?.place ?? place
        store.placeHousehold(latitude: spot.latitude, longitude: spot.longitude, address: hit?.address ?? "")
        if hit?.address.isEmpty ?? true {
            // Fills in the address when it is found, unless the house has been changed since.
            Task {
                guard let found = await Finder.address(at: spot), let now = store.household, now.address.isEmpty,
                      now.latitude == spot.latitude, now.longitude == spot.longitude else { return }
                store.placeHousehold(latitude: spot.latitude, longitude: spot.longitude, address: found)
            }
        }
        if hit == nil, !pickName.isEmpty {
            findAddress(of: store.addOurHouse(latitude: place.latitude, longitude: place.longitude,
                                              address: "", name: pickName), at: place)
        }
        pickName = ""
        picking = false
    }

    private func house(at point: CGPoint, _ proxy: MapProxy) -> House? {
        var best: (house: House, distance: CGFloat)?
        for house in store.houses {
            guard let centre = proxy.convert(house.place, to: .local) else { continue }
            let reach = HouseLabel.reach(for: house, closeUp: closeUp)
            let across = abs(centre.x - point.x)
            let down = abs(centre.y - point.y)
            guard across <= reach.width, down <= reach.height else { continue }
            let distance = hypot(across, down)
            if best == nil || distance < best!.distance { best = (house, distance) }
        }
        return best?.house
    }

    private func add(_ place: CLLocationCoordinate2D, _ address: String?, _ names: String) -> String {
        let id = store.addHouse(latitude: place.latitude, longitude: place.longitude,
                                address: address ?? "", names: names)
        // Saved before the address was found, so fill it in when it is.
        if address == nil { findAddress(of: id, at: place) }
        return id
    }

    private func findAddress(of id: String, at place: CLLocationCoordinate2D) {
        Task {
            if let found = await Finder.address(at: place), store.text(id, .address).isEmpty {
                store.set(id, .address, .text(found))
            }
        }
    }

    private func show(_ house: House) {
        goTo(house.place)
        panel = .house(house.id)
    }

    private func goTo(_ place: CLLocationCoordinate2D) {
        panel = nil
        lookedUp = place
        centre(place)
    }

    private func centre(_ place: CLLocationCoordinate2D) {
        let span = MKCoordinateSpan(latitudeDelta: 0.003, longitudeDelta: 0.003)
        withAnimation { camera = .region(MKCoordinateRegion(center: place, span: span)) }
    }
}

/// The name plate that sits on a house.
struct HouseLabel: View {
    let house: House
    let closeUp: Bool
    var faded = false

    var body: some View {
        let color = Paint.house(house.color)
        Group {
            if closeUp {
                HStack(spacing: 6) {
                    Circle().fill(color).frame(width: 11, height: 11)
                    Text(HouseLabel.short(house))
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .foregroundStyle(Paint.ink)
                        .lineLimit(1)
                    if !house.stories.isEmpty {
                        Image(systemName: "book.closed.fill").font(.system(size: 11)).foregroundStyle(color)
                    }
                }
                .padding(.horizontal, 10)
                .frame(height: 30)
                .fixedSize()
                .background(Paint.plate, in: Capsule())
                .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
            } else {
                Circle()
                    .fill(color)
                    .stroke(.white, lineWidth: 2)
                    .frame(width: 16, height: 16)
            }
        }
        .opacity(faded ? 0.4 : 1)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(house.displayName)
        .accessibilityAddTraits(.isButton)
    }

    /// Keeps long names from covering the houses next door.
    static func short(_ house: House) -> String {
        let name = house.displayName
        return name.count > 22 ? name.prefix(21) + "…" : name
    }

    /// Half the tappable size of the label, matched to the text it shows.
    static func reach(for house: House, closeUp: Bool) -> CGSize {
        guard closeUp else { return CGSize(width: 20, height: 20) }
        let text = CGFloat(short(house).count) * 7.6
        let book: CGFloat = house.stories.isEmpty ? 0 : 18
        return CGSize(width: max(24, (text + 40 + book) / 2), height: 22)
    }
}

/// The card that slides in after you tap a new house.
struct QuickAdd: View {
    let draft: Draft
    /// Saves the house and gives back its id, or nil if it could not be saved.
    let save: (_ names: String, _ address: String?) -> String?
    let done: (_ id: String, _ openAfter: Bool) -> Void
    let cancel: () -> Void

    @State private var names = ""
    @State private var address: String?
    /// Which button did the saving: nil until then, true for "Add details".
    @State private var savedForMore: Bool?
    @FocusState private var typing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(address ?? "New house").font(.headline)
                Spacer()
                Button(action: cancel) { Image(systemName: "xmark").frame(width: 44, height: 44) }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Cancel")
            }
            TextField("Who lives here? Maya and Tom", text: $names)
                .font(.title3)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($typing)
                .onSubmit { commit(false) }
                .padding(12)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
            HStack(spacing: 10) {
                Button { commit(true) } label: {
                    Text(savedForMore == true ? "Saved" : "Add details").frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.bordered)
                SaveButton(saved: savedForMore == false) { commit(false) }
            }
        }
        .card()
        .task { address = await Finder.address(at: draft.place) }
    }

    private func commit(_ openAfter: Bool) {
        guard savedForMore == nil, let id = save(names, address) else { return }
        typing = false
        savedForMore = openAfter
        Task {
            try? await Task.sleep(nanoseconds: SaveButton.pause)
            done(id, openAfter)
        }
    }
}

/// A home address Apple recognised. For a zip code or a town, `street` is empty and the place is its middle.
struct HomeAddress {
    var street: String
    var full: String
    var latitude: Double
    var longitude: Double
}

enum Finder {
    struct Problem: LocalizedError {
        var errorDescription: String?
    }

    /// Looks up a home address or a zip code. A town on its own counts only if `townIsEnough`.
    static func home(_ text: String, townIsEnough: Bool = false) async throws -> HomeAddress {
        let place: CLPlacemark?
        do {
            place = try await look(up: text)
        } catch let error as CLError where error.code == .network {
            throw Problem(errorDescription: "This phone is offline or Apple's maps can't be reached. Try again in a moment.")
        } catch {
            place = nil
        }
        guard let place, let spot = place.location?.coordinate,
              place.thoroughfare != nil || townIsEnough || Town.isZipOnly(text, zip: place.postalCode) else {
            throw Problem(errorDescription: "That address wasn't found. Check the street and town, or use a zip code.")
        }
        let street = [place.subThoroughfare, place.thoroughfare].compactMap { $0 }.joined(separator: " ")
        // The zip code is worth showing only when there is no street.
        let state = [place.administrativeArea, street.isEmpty ? place.postalCode : nil].compactMap { $0 }.joined(separator: " ")
        let full = [street, place.locality ?? "", state].filter { !$0.isEmpty }.joined(separator: ", ")
        return HomeAddress(street: street, full: full, latitude: spot.latitude, longitude: spot.longitude)
    }

    /// Digits alone could be a zip code in many countries, so those are looked up in the phone's own.
    private static func look(up text: String) async throws -> CLPlacemark? {
        guard text.allSatisfy({ $0.isNumber || $0 == "-" }), let country = Locale.current.region?.identifier else {
            return try await CLGeocoder().geocodeAddressString(text).first
        }
        let zip = CNMutablePostalAddress()
        zip.postalCode = text
        zip.isoCountryCode = country
        return try await CLGeocoder().geocodePostalAddress(zip).first
    }

    static func address(at place: CLLocationCoordinate2D) async -> String? {
        let spot = CLLocation(latitude: place.latitude, longitude: place.longitude)
        guard let mark = try? await CLGeocoder().reverseGeocodeLocation(spot).first else { return nil }
        let parts = [mark.subThoroughfare, mark.thoroughfare].compactMap { $0 }
        return parts.isEmpty ? mark.name : parts.joined(separator: " ")
    }
}

extension MapArea.Spot {
    init(_ place: CLLocationCoordinate2D) { self.init(latitude: place.latitude, longitude: place.longitude) }
}

extension CLLocationCoordinate2D {
    init(_ spot: MapArea.Spot) { self.init(latitude: spot.latitude, longitude: spot.longitude) }
}

extension House {
    var place: CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: latitude, longitude: longitude) }
}

/// Remembers where the map was. Nothing is remembered before the first look at a neighborhood.
enum LastView {
    private static let key = "lastView"

    static func load() -> MKCoordinateRegion? {
        guard let values = UserDefaults.standard.array(forKey: key) as? [Double], values.count == 4 else { return nil }
        return MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: values[0], longitude: values[1]),
            span: MKCoordinateSpan(latitudeDelta: values[2], longitudeDelta: values[3])
        )
    }

    static func save(_ region: MKCoordinateRegion) {
        // Before the phone knows where it is, the map can show a whole country. Don't come back to that.
        guard region.span.latitudeDelta < 1 else { return }
        UserDefaults.standard.set([region.center.latitude, region.center.longitude,
                                   region.span.latitudeDelta, region.span.longitudeDelta], forKey: key)
    }
}

/// Asks once for location, used only to draw the blue dot.
final class LocationAccess {
    private let manager = CLLocationManager()
    func ask() {
        if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
    }
}
