import AppKit
import Foundation

public struct SpriteClipManifest: Codable {
    public let frames: [String]
    public let durationsMs: [Int]
    public let loop: Bool
    public let scale: Double
    public let anchorX: Double
    public let anchorY: Double
}

public struct LoadedSpriteClip {
    public let frames: [NSImage]
    public let durationsMs: [Int]
    public let loop: Bool
    public let scale: CGFloat
    public let anchorX: CGFloat
    public let anchorY: CGFloat
}

@MainActor
public final class SpriteBank {
    public static let shared = SpriteBank()

    private var cache: [PetId: [PetClipKey: LoadedSpriteClip]] = [:]

    private init() {
        loadAll()
    }

    public func clip(for pet: PetId, key: PetClipKey) -> LoadedSpriteClip? {
        cache[pet]?[key] ?? cache[pet]?[.idle]
    }

    public func firstFrame(for pet: PetId, key: PetClipKey = .idle) -> NSImage? {
        clip(for: pet, key: key)?.frames.first
    }

    private func resolveSpritesDirectory() -> URL? {
        // 1. Standalone .app bundle: Contents/Resources/Sprites
        if let appSprites = Bundle.main.resourceURL?.appendingPathComponent("Sprites", isDirectory: true),
           FileManager.default.fileExists(atPath: appSprites.appendingPathComponent("manifest.json").path) {
            return appSprites
        }
        // 2. Standalone .app bundle with copied SwiftPM resource bundle inside Contents/Resources
        if let resURL = Bundle.main.resourceURL {
            let nested = resURL
                .appendingPathComponent("PetDuo_PetDuo.bundle", isDirectory: true)
                .appendingPathComponent("Sprites", isDirectory: true)
            if FileManager.default.fileExists(atPath: nested.appendingPathComponent("manifest.json").path) {
                return nested
            }
        }
        // 3. SwiftPM `swift run` development mode: Bundle.module
        #if SWIFT_PACKAGE
        if let moduleURL = Bundle.module.url(forResource: "manifest", withExtension: "json", subdirectory: "Sprites") {
            return moduleURL.deletingLastPathComponent()
        }
        #endif
        return nil
    }

    private func loadAll() {
        guard let spritesDir = resolveSpritesDirectory() else {
            NSLog("[PetDuo] Warning: Could not locate Sprites directory.")
            return
        }
        let manifestURL = spritesDir.appendingPathComponent("manifest.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let raw = try? JSONDecoder().decode([String: [String: SpriteClipManifest]].self, from: data) else {
            NSLog("[PetDuo] Warning: Could not decode manifest.json at %@", manifestURL.path)
            return
        }

        var imagePool: [String: NSImage] = [:]

        for pet in PetId.allCases {
            guard let petDict = raw[pet.rawValue] else { continue }
            var petClips: [PetClipKey: LoadedSpriteClip] = [:]
            for clipKey in PetClipKey.allCases {
                guard let spec = petDict[clipKey.rawValue] else { continue }
                var images: [NSImage] = []
                for filename in spec.frames {
                    if let existing = imagePool[filename] {
                        images.append(existing)
                    } else {
                        let fileURL = spritesDir.appendingPathComponent(filename)
                        if let img = NSImage(contentsOf: fileURL) {
                            img.size = NSSize(width: 256, height: 256)
                            imagePool[filename] = img
                            images.append(img)
                        }
                    }
                }
                if !images.isEmpty {
                    petClips[clipKey] = LoadedSpriteClip(
                        frames: images,
                        durationsMs: spec.durationsMs,
                        loop: spec.loop,
                        scale: CGFloat(spec.scale),
                        anchorX: CGFloat(spec.anchorX),
                        anchorY: CGFloat(spec.anchorY)
                    )
                }
            }
            cache[pet] = petClips
        }
    }
}
