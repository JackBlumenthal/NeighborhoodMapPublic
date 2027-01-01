import ImageIO
import SwiftUI
import UIKit

/// Colors borrowed from New England house paint.
enum Paint {
    static let ink = Color(red: 0.13, green: 0.15, blue: 0.17)
    static let plate = Color(red: 1.0, green: 0.99, blue: 0.96)
    /// Saving and every other action. Red is kept for deleting.
    static let green = Color(red: 0.12, green: 0.48, blue: 0.30)
    /// Green for words and small icons, brighter in the dark so it stays readable.
    static let link = Color(UIColor { $0.userInterfaceStyle == .dark
        ? UIColor(red: 0.44, green: 0.83, blue: 0.63, alpha: 1) : UIColor(red: 0.11, green: 0.43, blue: 0.27, alpha: 1) })
    static let slate = Color(red: 0.29, green: 0.33, blue: 0.36)
    static let brick = Color(red: 0.69, green: 0.23, blue: 0.18)

    static let choices: [(name: String, color: Color)] = [
        ("Brick red", brick),
        ("Shutter blue", Color(red: 0.17, green: 0.38, blue: 0.58)),
        ("Pine green", Color(red: 0.16, green: 0.42, blue: 0.29)),
        ("Mustard", Color(red: 0.80, green: 0.56, blue: 0.11)),
        ("Plum", Color(red: 0.46, green: 0.24, blue: 0.47)),
        ("Slate", Color(red: 0.36, green: 0.41, blue: 0.45))
    ]

    static func house(_ index: Int) -> Color {
        return choices.indices.contains(index) ? choices[index].color : brick
    }
}

extension View {
    /// The floating card at the bottom of the map.
    func card() -> some View {
        self
            .padding(12)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20))
            .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
            .padding(.horizontal, 12)
            .padding(.bottom, 6)
    }
}

extension MapStore {
    /// Connects a text box straight to one field. Every letter is saved and sent.
    func box(_ id: String, _ field: Field) -> Binding<String> {
        Binding(get: { self.text(id, field) }, set: { self.set(id, field, .text($0)) })
    }
}

/// A green button that turns into "Saved" once the save has really happened.
struct SaveButton: View {
    /// How long "Saved" stays up.
    static let pause: UInt64 = 1_100_000_000

    let saved: Bool
    var title = "Save"
    var enabled = true
    let action: () -> Void

    var body: some View {
        Button {
            if !saved { action() }
        } label: {
            // Not a Label: inside a form its icon would be green on green.
            HStack(spacing: 8) {
                Image(systemName: saved ? "checkmark.circle.fill" : "square.and.arrow.down").accessibilityHidden(true)
                Text(saved ? "Saved" : title)
            }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 34)
        }
        .buttonStyle(.borderedProminent)
        .tint(Paint.green)
        .disabled(!enabled && !saved)
        .sensoryFeedback(.success, trigger: saved) { _, now in now }
    }
}

enum Pictures {
    /// Shrinks a photo so it syncs quickly, keeping it the right way up.
    static func shrink(_ data: Data, to size: Int, quality: CGFloat) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: size
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return UIImage(cgImage: small).jpegData(compressionQuality: quality)
    }
}
