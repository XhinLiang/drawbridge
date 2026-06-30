import Foundation
import DrawbridgeCore

enum ConfigStore {
    static func load(_ url: URL) -> DrawbridgeConfig? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(DrawbridgeConfig.self, from: data)
    }
    static func save(_ c: DrawbridgeConfig, to url: URL) throws {
        let enc = JSONEncoder(); enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try enc.encode(c).write(to: url, options: .atomic)
    }
}
