import Foundation

final class LaunchAgentManager {
    static let label = "com.intothederk.audioanchor"

    private let fileManager: FileManager

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    var plistURL: URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/LaunchAgents", isDirectory: true)
            .appendingPathComponent("\(Self.label).plist", isDirectory: false)
    }

    var logURL: URL {
        fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Logs/AudioAnchor.log", isDirectory: false)
    }

    var defaultExecutablePath: String {
        if let bundlePath = Bundle.main.executablePath,
           bundlePath.hasSuffix(".app/Contents/MacOS/AudioAnchor") {
            return bundlePath
        }
        return fileManager.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/AudioAnchor.app/Contents/MacOS/AudioAnchor", isDirectory: false)
            .path
    }

    func isInstalled() -> Bool {
        fileManager.fileExists(atPath: plistURL.path)
    }

    @discardableResult
    func install(executablePath: String? = nil) throws -> Bool {
        let exePath = executablePath ?? defaultExecutablePath
        let launchAgentsDir = plistURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: launchAgentsDir.path) {
            try fileManager.createDirectory(at: launchAgentsDir, withIntermediateDirectories: true)
        }

        let logsDir = logURL.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: logsDir.path) {
            try fileManager.createDirectory(at: logsDir, withIntermediateDirectories: true)
        }

        let plist: [String: Any] = [
            "Label": Self.label,
            "ProgramArguments": [exePath],
            "RunAtLoad": true,
            "KeepAlive": ["SuccessfulExit": false],
            "ProcessType": "Interactive",
            "LimitLoadToSessionType": "Aqua",
            "StandardOutPath": logURL.path,
            "StandardErrorPath": logURL.path
        ]

        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        try data.write(to: plistURL, options: .atomic)
        return true
    }

    func uninstall() throws {
        let uid = getuid()
        _ = runLaunchctl(["bootout", "gui/\(uid)/\(Self.label)"])
        if fileManager.fileExists(atPath: plistURL.path) {
            try fileManager.removeItem(at: plistURL)
        }
    }

    @discardableResult
    private func runLaunchctl(_ args: [String]) -> Int32 {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        proc.arguments = args
        proc.standardOutput = Pipe()
        proc.standardError = Pipe()
        do {
            try proc.run()
            proc.waitUntilExit()
            return proc.terminationStatus
        } catch {
            return -1
        }
    }
}
