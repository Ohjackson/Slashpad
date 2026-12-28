import CryptoKit
import Foundation

/// Where this copy of the app keeps its things. `SLASHPAD_DATA_DIR` moves all of them at once
/// (files, preferences and Keychain items), so a development copy never touches the real ones.
struct AppPaths {
    static let current = AppPaths(environment: ProcessInfo.processInfo.environment)

    let dataDirectory: URL
    /// nil: the app's standard preferences.
    let defaultsSuiteName: String?
    let keychainService: String

    var conversationsURL: URL { dataDirectory.appendingPathComponent("conversations.json") }

    init(environment: [String: String]) {
        if let path = environment["SLASHPAD_DATA_DIR"], !path.isEmpty {
            dataDirectory = URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true).standardizedFileURL
            let tag = SHA256.hash(data: Data(dataDirectory.path.utf8)).prefix(4).map { String(format: "%02x", $0) }.joined()
            defaultsSuiteName = "dev.micheal.Slashpad.data-\(tag)"
            keychainService = "Slashpad MCP \(tag)"
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            dataDirectory = support.appendingPathComponent("Slashpad", isDirectory: true)
            defaultsSuiteName = nil
            keychainService = "Slashpad MCP"
        }
    }

    var defaults: UserDefaults {
        defaultsSuiteName.flatMap(UserDefaults.init(suiteName:)) ?? .standard
    }

    func createDataDirectory() {
        try? FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
    }

    /// Holds a lock on the data folder until the process ends. False when another copy has it.
    func acquireSingleInstanceLock() -> Bool {
        createDataDirectory()
        let fd = open(dataDirectory.appendingPathComponent(".lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o644)
        guard fd >= 0 else { return true } // an unwritable folder shouldn't keep the app from starting
        if flock(fd, LOCK_EX | LOCK_NB) == 0 { return true } // the descriptor stays open on purpose
        close(fd)
        return false
    }
}
