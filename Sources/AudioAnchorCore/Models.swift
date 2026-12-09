import Foundation

public enum AudioDirection: String, Codable, CaseIterable, Sendable {
    case output
    case input

    public var displayName: String {
        switch self {
        case .output: return "Output"
        case .input: return "Input"
        }
    }
}

public enum DeviceTransport: String, Codable, Sendable, Hashable {
    case bluetooth
    case usb
    case builtIn
    case hdmi
    case displayPort
    case virtual
    case continuity
    case unknown

    public var displayLabel: String {
        switch self {
        case .bluetooth: return "Bluetooth"
        case .usb: return "USB"
        case .builtIn: return "Built-in"
        case .hdmi: return "HDMI"
        case .displayPort: return "DisplayPort"
        case .virtual: return "Virtual"
        case .continuity: return "Continuity"
        case .unknown: return "Other"
        }
    }

    public var symbolName: String {
        switch self {
        case .bluetooth: return "headphones"
        case .usb: return "cable.connector"
        case .builtIn: return "macstudio"
        case .hdmi, .displayPort: return "display"
        case .virtual: return "waveform.circle"
        case .continuity: return "iphone"
        case .unknown: return "speaker.wave.2"
        }
    }
}

public struct AudioDeviceInfo: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let uid: String
    public let name: String
    public let transport: DeviceTransport
    public let direction: AudioDirection
    public let canMute: Bool

    public var id: String { uid }

    public init(
        uid: String,
        name: String,
        transport: DeviceTransport,
        direction: AudioDirection,
        canMute: Bool = true
    ) {
        self.uid = uid
        self.name = name
        self.transport = transport
        self.direction = direction
        self.canMute = canMute
    }
}

public enum PriorityEntry: Codable, Equatable, Hashable, Identifiable, Sendable {
    case device(uid: String, cachedName: String, transport: DeviceTransport)
    case unknownDevicesPlaceholder

    public static let unknownPlaceholderID = "__unknown_devices__"

    public var id: String {
        switch self {
        case .device(let uid, _, _):
            return uid
        case .unknownDevicesPlaceholder:
            return Self.unknownPlaceholderID
        }
    }

    public var isUnknownPlaceholder: Bool {
        if case .unknownDevicesPlaceholder = self {
            return true
        }
        return false
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case uid
        case cachedName
        case transport
    }

    private enum EntryType: String, Codable {
        case device
        case unknownDevices
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(EntryType.self, forKey: .type)
        switch type {
        case .device:
            let uid = try container.decode(String.self, forKey: .uid)
            let cachedName = try container.decode(String.self, forKey: .cachedName)
            let transport = try container.decodeIfPresent(DeviceTransport.self, forKey: .transport) ?? .unknown
            self = .device(uid: uid, cachedName: cachedName, transport: transport)
        case .unknownDevices:
            self = .unknownDevicesPlaceholder
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .device(let uid, let cachedName, let transport):
            try container.encode(EntryType.device, forKey: .type)
            try container.encode(uid, forKey: .uid)
            try container.encode(cachedName, forKey: .cachedName)
            try container.encode(transport, forKey: .transport)
        case .unknownDevicesPlaceholder:
            try container.encode(EntryType.unknownDevices, forKey: .type)
        }
    }
}

public enum OverrideDuration: Equatable, Hashable, Sendable {
    case minutes(Int)
    case untilChangedBack

    public func expirationDate(from now: Date) -> Date? {
        switch self {
        case .minutes(let mins):
            return now.addingTimeInterval(TimeInterval(max(1, mins) * 60))
        case .untilChangedBack:
            return nil
        }
    }

    public var shortLabel: String {
        switch self {
        case .minutes(let mins):
            if mins >= 60 && mins % 60 == 0 {
                let hrs = mins / 60
                return "\(hrs) hr"
            }
            return "\(mins) min"
        case .untilChangedBack:
            return "Until I change back"
        }
    }
}

public struct ManualOverride: Equatable, Sendable {
    public let direction: AudioDirection
    public let targetUID: String
    public let targetName: String
    public let startedAt: Date
    public let expiresAt: Date?
    public let connectedAtStart: Set<String>

    public init(
        direction: AudioDirection,
        targetUID: String,
        targetName: String,
        startedAt: Date,
        expiresAt: Date?,
        connectedAtStart: Set<String>
    ) {
        self.direction = direction
        self.targetUID = targetUID
        self.targetName = targetName
        self.startedAt = startedAt
        self.expiresAt = expiresAt
        self.connectedAtStart = connectedAtStart
    }
}

public struct PendingManualChange: Equatable, Sendable {
    public let direction: AudioDirection
    public let newDevice: AudioDeviceInfo
    public let expectedPreferred: AudioDeviceInfo
    public let detectedAt: Date
    public let autoRevertAt: Date

    public init(
        direction: AudioDirection,
        newDevice: AudioDeviceInfo,
        expectedPreferred: AudioDeviceInfo,
        detectedAt: Date,
        autoRevertAt: Date
    ) {
        self.direction = direction
        self.newDevice = newDevice
        self.expectedPreferred = expectedPreferred
        self.detectedAt = detectedAt
        self.autoRevertAt = autoRevertAt
    }
}

public struct AppConfig: Codable, Equatable, Sendable {
    public var version: Int
    public var enabled: Bool
    public var enforceOutput: Bool
    public var enforceInput: Bool
    public var syncSystemAlertOutput: Bool
    public var outputPriority: [PriorityEntry]
    public var inputPriority: [PriorityEntry]
    public var muteOnDisconnectEnabled: Bool
    public var muteOnDisconnectAllBluetooth: Bool
    public var muteOnDisconnectDeviceUIDs: Set<String>
    public var reassertOnHigherPriorityConnect: Bool
    public var promptAutoRevertSeconds: Int
    public var topologyGraceWindowSeconds: Double

    public init(
        version: Int = 1,
        enabled: Bool = true,
        enforceOutput: Bool = true,
        enforceInput: Bool = true,
        syncSystemAlertOutput: Bool = true,
        outputPriority: [PriorityEntry] = [.unknownDevicesPlaceholder],
        inputPriority: [PriorityEntry] = [.unknownDevicesPlaceholder],
        muteOnDisconnectEnabled: Bool = true,
        muteOnDisconnectAllBluetooth: Bool = true,
        muteOnDisconnectDeviceUIDs: Set<String> = [],
        reassertOnHigherPriorityConnect: Bool = true,
        promptAutoRevertSeconds: Int = 15,
        topologyGraceWindowSeconds: Double = 2.5
    ) {
        self.version = version
        self.enabled = enabled
        self.enforceOutput = enforceOutput
        self.enforceInput = enforceInput
        self.syncSystemAlertOutput = syncSystemAlertOutput
        self.outputPriority = outputPriority
        self.inputPriority = inputPriority
        self.muteOnDisconnectEnabled = muteOnDisconnectEnabled
        self.muteOnDisconnectAllBluetooth = muteOnDisconnectAllBluetooth
        self.muteOnDisconnectDeviceUIDs = muteOnDisconnectDeviceUIDs
        self.reassertOnHigherPriorityConnect = reassertOnHigherPriorityConnect
        self.promptAutoRevertSeconds = promptAutoRevertSeconds
        self.topologyGraceWindowSeconds = topologyGraceWindowSeconds
    }

    public func priorityList(for direction: AudioDirection) -> [PriorityEntry] {
        switch direction {
        case .output: return outputPriority
        case .input: return inputPriority
        }
    }

    public mutating func setPriorityList(_ entries: [PriorityEntry], for direction: AudioDirection) {
        let normalizedEntries = Self.normalizePriorityEntries(entries)
        switch direction {
        case .output: outputPriority = normalizedEntries
        case .input: inputPriority = normalizedEntries
        }
    }

    public func isEnforced(direction: AudioDirection) -> Bool {
        guard enabled else { return false }
        switch direction {
        case .output: return enforceOutput
        case .input: return enforceInput
        }
    }

    public func normalized() -> AppConfig {
        var copy = self
        copy.outputPriority = Self.normalizePriorityEntries(copy.outputPriority)
        copy.inputPriority = Self.normalizePriorityEntries(copy.inputPriority)
        copy.promptAutoRevertSeconds = max(3, min(120, copy.promptAutoRevertSeconds))
        copy.topologyGraceWindowSeconds = max(0.5, min(10.0, copy.topologyGraceWindowSeconds))
        return copy
    }

    private static func normalizePriorityEntries(_ entries: [PriorityEntry]) -> [PriorityEntry] {
        var seenIDs = Set<String>()
        var result: [PriorityEntry] = []
        var hasPlaceholder = false

        for entry in entries {
            let id = entry.id
            if seenIDs.contains(id) {
                continue
            }
            seenIDs.insert(id)
            if entry.isUnknownPlaceholder {
                hasPlaceholder = true
            }
            result.append(entry)
        }

        if !hasPlaceholder {
            result.append(.unknownDevicesPlaceholder)
        }
        return result
    }
}
