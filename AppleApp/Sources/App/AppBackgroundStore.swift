import Foundation
import Observation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The listener's own background picture, kept in Application Support next to
/// its opacity and blur preferences. The same idea as BitChord PC's custom
/// background: one image behind the whole app, softened to taste.
@MainActor
@Observable
final class AppBackgroundStore {
    static let shared = AppBackgroundStore()

    private(set) var imageData: Data?
    var opacity: Double {
        didSet { savePreferences() }
    }
    var blur: Double {
        didSet { savePreferences() }
    }

    private static let opacityKey = "custom_background_opacity"
    private static let blurKey = "custom_background_blur"
    private static let fileName = "custom-background.jpg"

    var hasImage: Bool { imageData != nil }

    private init() {
        let defaults = UserDefaults.standard
        let storedOpacity = defaults.object(forKey: Self.opacityKey) as? Double
        let storedBlur = defaults.object(forKey: Self.blurKey) as? Double
        opacity = storedOpacity ?? 0.55
        blur = storedBlur ?? 0
        imageData = try? Data(contentsOf: Self.fileURL())
    }

    private func savePreferences() {
        let defaults = UserDefaults.standard
        defaults.set(opacity, forKey: Self.opacityKey)
        defaults.set(blur, forKey: Self.blurKey)
    }

    private static func fileURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Background", isDirectory: true)
            .appendingPathComponent(fileName)
    }

    func setImage(from data: Data) {
        guard let prepared = Self.prepare(data) else { return }
        let url = Self.fileURL()
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try prepared.write(to: url, options: .atomic)
            imageData = prepared
        } catch {
            NSLog("[BitChord] custom background save failed: %@", error.localizedDescription)
        }
    }

    func clearImage() {
        try? FileManager.default.removeItem(at: Self.fileURL())
        imageData = nil
    }

    /// Keeps the stored picture a sensible size: a 12 MP photo is far more
    /// than a blurred backdrop needs, and decoding one on every launch costs
    /// both time and memory.
    private static func prepare(_ data: Data) -> Data? {
        #if os(iOS)
        guard let image = UIImage(data: data) else { return nil }
        let maxSide: CGFloat = 2560
        let longest = max(image.size.width, image.size.height)
        let scale = longest > maxSide ? maxSide / longest : 1
        let size = CGSize(width: max(1, image.size.width * scale), height: max(1, image.size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let rendered = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIGraphicsGetCurrentContext()?.interpolationQuality = .high
            image.draw(in: CGRect(origin: .zero, size: size))
        }
        return rendered.jpegData(compressionQuality: 0.9) ?? data
        #else
        return data
        #endif
    }
}
