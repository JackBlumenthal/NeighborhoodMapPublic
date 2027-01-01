// Checks the settings in MyTown.xcconfig and the circle they draw. Run from the project folder:
//   swiftc -swift-version 5 -parse-as-library -module-name NeighborhoodMap NeighborhoodMap/Core/Town.swift Tests/TownSettings.swift -o /tmp/town && /tmp/town
import Foundation

@main
enum TownChecks {
    static func main() {
        var failed = 0
        func check(_ right: Bool, _ what: String) {
            print(right ? "ok  " : "FAIL", what)
            if !right { failed += 1 }
        }

        check(Town.radius("4") == 4 && Town.radius(" 1.5 ") == 1.5, "a radius is read")
        check([nil, "", "0", "-2", "four", "inf", "nan", "5000"].allSatisfy { Town.radius($0) == nil }, "anything else means no limit")
        check(Town.radius("0.0001") == 0.1, "a tiny radius still leaves room to move")

        check(Town.isZipOnly("02139", zip: "02139") && Town.isZipOnly("Cambridge, MA 02139", zip: "02139"), "a zip code is enough")
        check(Town.isZipOnly("02139-4307", zip: "02139"), "so is a long one")
        check(Town.isZipOnly("sw1a1aa", zip: "SW1A 1AA") && Town.isZipOnly("London SW1A 1AA", zip: "SW1A 1AA"), "and one with letters")
        check(!Town.isZipOnly("12 Okk Street, Cambridge 02139", zip: "02139"), "a mistyped street isn't taken for its zip code")
        check(!Town.isZipOnly("Cambridge, MA", zip: "02139") && !Town.isZipOnly("Cambridge", zip: nil)
              && !Town.isZipOnly("Cambridge", zip: ""), "a town alone isn't a zip code")

        // Towns at different latitudes, where a degree of longitude is a different length.
        for (town, latitude, longitude) in [("Chicago", 41.88, -87.63), ("Honolulu", 21.31, -157.86), ("Anchorage", 61.22, -149.9)] {
            let area = MapArea(home: .init(latitude: latitude, longitude: longitude), miles: 4)
            let box = area.box()
            func miles(_ there: MapArea.Spot) -> Double {
                let up = (there.latitude - latitude) * .pi / 180, over = (there.longitude - longitude) * .pi / 180
                let a = pow(sin(up / 2), 2) + cos(latitude * .pi / 180) * cos(there.latitude * .pi / 180) * pow(sin(over / 2), 2)
                return 2 * 3958.8 * asin(sqrt(a))
            }
            let north = miles(.init(latitude: latitude + box.tall / 2, longitude: longitude))
            let east = miles(.init(latitude: latitude, longitude: longitude + box.wide / 2))
            check(abs(north - 4) < 0.05 && abs(east - 4) < 0.05, "\(town) reaches 4 miles north and east")
            check(abs(box.middle.latitude - latitude) < 1e-9 && abs(box.middle.longitude - longitude) < 1e-9, "\(town) stays in the middle")
        }

        let area = MapArea(home: .init(latitude: 42, longitude: -71), miles: 1)
        let near = area.box(holding: [.init(latitude: 42.001, longitude: -71.001)])
        check(abs(near.tall - area.box().tall) < 1e-9, "a house inside the circle changes nothing")
        let far = area.box(holding: [.init(latitude: 43, longitude: -70)])
        check(abs(far.middle.latitude + far.tall / 2 - 43) < 1e-9 && abs(far.middle.longitude + far.wide / 2 + 70) < 1e-9,
              "a house outside the circle can still be reached")

        print(failed == 0 ? "All good." : "\(failed) failed.")
        exit(failed == 0 ? 0 : 1)
    }
}
