import Foundation

/// What MyTown.xcconfig says about this copy of the app.
enum Town {
    static let name = setting("CFBundleDisplayName") ?? "NeighborhoodMap"
    /// Used when someone setting up leaves the address blank. An address, a zip code or a town.
    static let home = setting("MapHome") ?? ""
    /// How far around home the map reaches. Nil means no limit.
    static let miles = radius(setting("MapRadiusMiles"))

    static func radius(_ text: String?) -> Double? {
        guard let miles = Double((text ?? "").trimmingCharacters(in: .whitespaces)), miles.isFinite, miles > 0 else { return nil }
        // Any smaller and the map couldn't move. Any bigger and there is nothing to limit.
        return miles > 1000 ? nil : max(miles, 0.1)
    }

    private static func setting(_ key: String) -> String? {
        let text = (Bundle.main.object(forInfoDictionaryKey: key) as? String)?.trimmingCharacters(in: .whitespaces)
        return text?.isEmpty ?? true ? nil : text
    }

    /// True for "62704" or "Springfield, IL 62704", where a zip code was meant rather than a house.
    /// False when other numbers remain, so a mistyped street address isn't taken for its zip code.
    static func isZipOnly(_ text: String, zip: String?) -> Bool {
        func plain(_ text: String) -> String { text.uppercased().filter { $0.isLetter || $0.isNumber } }
        guard let zip, !plain(zip).isEmpty else { return false }
        // The last four digits of a long zip code don't matter.
        let short = text.replacingOccurrences(of: #"(\d{5})-\d{4}\b"#, with: "$1", options: .regularExpression)
        guard let found = plain(short).range(of: plain(zip)) else { return false }
        return !plain(short).replacingCharacters(in: found, with: "").contains { $0.isNumber }
    }
}

/// The circle around home that the map covers.
struct MapArea: Equatable {
    struct Spot: Equatable { var latitude, longitude: Double }
    struct Box: Equatable { var middle: Spot; var tall, wide: Double }

    var home: Spot
    var miles: Double
    var meters: Double { miles * 1609.344 }

    /// The square around the circle, in degrees, stretched to keep every one of `others` in reach.
    func box(holding others: [Spot] = []) -> Box {
        let tall = meters / 111_320
        let wide = tall / max(cos(home.latitude * .pi / 180), 0.01)
        let latitudes = others.map(\.latitude) + [home.latitude - tall, home.latitude + tall]
        let longitudes = others.map(\.longitude) + [home.longitude - wide, home.longitude + wide]
        let south = max(latitudes.min()!, -90), north = min(latitudes.max()!, 90)
        let west = max(longitudes.min()!, -180), east = min(longitudes.max()!, 180)
        return Box(middle: Spot(latitude: (south + north) / 2, longitude: (west + east) / 2),
                   tall: north - south, wide: east - west)
    }
}
