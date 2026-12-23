import Foundation

public enum Region: String, Codable, CaseIterable, Identifiable {
    case workspace, leftDeck, waveform, rightDeck, crates, library, leftVinyl, rightVinyl
    public var id: String { rawValue }
    public var isVinyl: Bool { self == .leftVinyl || self == .rightVinyl }
}

public struct Artwork: Codable, Equatable {
    public var image: Data
    public var opacity: Double
    public var zoom: Double
    public var x: Double
    public var y: Double
    public init(image: Data, opacity: Double = 0.8, zoom: Double = 1, x: Double = 0, y: Double = 0) {
        self.image = image
        self.opacity = opacity
        self.zoom = zoom
        self.x = x
        self.y = y
    }
}

public struct Theme: Codable, Equatable {
    public static let schema = 1
    public static let maxImageBytes = 8 * 1024 * 1024
    public static let maxImageTotal = 40 * 1024 * 1024
    public static let maxFileBytes = 56 * 1024 * 1024
    public var schemaVersion: Int
    public var name: String
    public var accentHex: String
    public var artwork: [String: Artwork]
    public var rotateVinyl: Bool

    public init(name: String = "SHADY / RED", accentHex: String = "#E63B48",
                artwork: [String: Artwork] = [:], rotateVinyl: Bool = false) {
        self.schemaVersion = Self.schema
        self.name = name
        self.accentHex = accentHex
        self.artwork = artwork
        self.rotateVinyl = rotateVinyl
    }

    public subscript(region: Region) -> Artwork? {
        get { artwork[region.rawValue] }
        set { artwork[region.rawValue] = newValue }
    }

    public func validated() throws -> Theme {
        guard schemaVersion == Self.schema else { throw ThemeError.unsupportedSchema }
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name.count <= 80 else { throw ThemeError.invalidName }
        guard accentHex.range(of: "^#[0-9A-Fa-f]{6}$", options: .regularExpression) != nil else {
            throw ThemeError.invalidColor
        }
        var bytes = 0
        for (region, item) in artwork {
            guard Region(rawValue: region) != nil else { throw ThemeError.unknownRegion }
            guard !item.image.isEmpty, item.image.count <= Self.maxImageBytes else { throw ThemeError.tooLarge }
            bytes += item.image.count
            guard item.opacity.isFinite, (0...1).contains(item.opacity),
                  item.zoom.isFinite, (1...3).contains(item.zoom),
                  item.x.isFinite, (-1...1).contains(item.x),
                  item.y.isFinite, (-1...1).contains(item.y) else { throw ThemeError.invalidTransform }
        }
        guard bytes <= Self.maxImageTotal else { throw ThemeError.tooLarge }
        return self
    }

    public func encoded() throws -> Data {
        let valid = try validated()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(valid)
        guard data.count <= Self.maxFileBytes else { throw ThemeError.tooLarge }
        return data
    }

    public static func decode(_ data: Data) throws -> Theme {
        guard data.count <= maxFileBytes else { throw ThemeError.tooLarge }
        return try JSONDecoder().decode(Theme.self, from: data).validated()
    }
}

public enum ThemeError: Error, Equatable {
    case unsupportedSchema, invalidName, invalidColor, unknownRegion, tooLarge, invalidTransform, unsafeFile, invalidImage
}

public struct Backup: Identifiable, Equatable {
    public let id: String
    public let date: Date
    public let name: String
    public init(id: String, date: Date, name: String) {
        self.id = id
        self.date = date
        self.name = name
    }
}
