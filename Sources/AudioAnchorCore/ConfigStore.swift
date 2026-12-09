import Foundation

public final class ConfigStore {
    public let fileURL: URL
    private let fileManager: FileManager

    public init(
        fileURL: URL = ConfigStore.defaultConfigURL(),
        fileManager: FileManager = .default
    ) {
        self.fileURL = fileURL
        self.fileManager = fileManager
    }

    public static func defaultConfigDirectory(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport.appendingPathComponent("AudioAnchor", isDirectory: true)
    }

    public static func defaultConfigURL(fileManager: FileManager = .default) -> URL {
        defaultConfigDirectory(fileManager: fileManager).appendingPathComponent("config.json", isDirectory: false)
    }

    public func exists() -> Bool {
        fileManager.fileExists(atPath: fileURL.path)
    }

    public func load() throws -> AppConfig? {
        guard exists() else {
            return nil
        }
        let data = try Data(contentsOf: fileURL)
        let decoder = JSONDecoder()
        let decoded = try decoder.decode(AppConfig.self, from: data)
        return decoded.normalized()
    }

    public func save(_ config: AppConfig) throws {
        let normalized = config.normalized()
        let parentDir = fileURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: parentDir.path) {
            try fileManager.createDirectory(at: parentDir, withIntermediateDirectories: true)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(normalized)
        try data.write(to: fileURL, options: .atomic)
    }

    public static func makeInitialConfig(
        outputs: [AudioDeviceInfo],
        inputs: [AudioDeviceInfo],
        currentOutputUID: String?,
        currentInputUID: String?
    ) -> AppConfig {
        let outputEntries = buildEntries(devices: outputs, preferredUID: currentOutputUID)
        let inputEntries = buildEntries(devices: inputs, preferredUID: currentInputUID)
        return AppConfig(
            outputPriority: outputEntries,
            inputPriority: inputEntries
        ).normalized()
    }

    private static func buildEntries(devices: [AudioDeviceInfo], preferredUID: String?) -> [PriorityEntry] {
        let sorted = devices.sorted { lhs, rhs in
            if lhs.uid == preferredUID && rhs.uid != preferredUID {
                return true
            }
            if rhs.uid == preferredUID && lhs.uid != preferredUID {
                return false
            }
            return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
        }
        var entries = sorted.map {
            PriorityEntry.device(uid: $0.uid, cachedName: $0.name, transport: $0.transport)
        }
        entries.append(.unknownDevicesPlaceholder)
        return entries
    }
}
