import Foundation

/// One Drive folder mirrored to one local folder.
struct SyncPair: Codable, Equatable, Identifiable {
    /// "default" for the pair migrated from single-folder configs (keeps using state.json).
    var id: String = UUID().uuidString
    var remoteFolderId: String
    /// Display path of the Drive folder, e.g. "My Drive › Projects".
    var remoteFolderName: String?
    var localPath: String
    var enabled = true
    /// Minutes between Drive checks; nil = app default, 0 = manual only.
    var intervalMinutes: Int?

    func effectiveInterval(default fallback: Int) -> Int { intervalMinutes ?? fallback }

    static func intervalLabel(_ minutes: Int) -> String {
        switch minutes {
        case 0: return "manual only"
        case ..<60: return "every \(minutes) min"
        case 60: return "hourly"
        default: return "every \(minutes / 60) h"
        }
    }

    var displayName: String {
        guard let name = remoteFolderName else { return remoteFolderId }
        return name.components(separatedBy: " › ").last ?? name
    }
}

struct AppConfig: Codable, Equatable {
    var clientId: String = ""
    var clientSecret: String = ""
    var pairs: [SyncPair] = []
    var intervalMinutes: Int = 15

    var isComplete: Bool { !clientId.isEmpty && !clientSecret.isEmpty && !pairs.isEmpty }

    static func load() -> AppConfig {
        JSONStore.load(AppConfig.self, from: Paths.config) ?? AppConfig()
    }

    /// Why `candidate` can't be added next to the other pairs, or nil if it can.
    /// Overlapping pairs would sync the same files twice and fight each other.
    func conflict(for candidate: SyncPair) -> String? {
        for other in pairs where other.id != candidate.id {
            let a = (candidate.localPath as NSString).standardizingPath + "/"
            let b = (other.localPath as NSString).standardizingPath + "/"
            if a.hasPrefix(b) || b.hasPrefix(a) {
                return "The local folder overlaps with “\(other.displayName)” (\(other.localPath))."
            }
            if candidate.remoteFolderId == other.remoteFolderId {
                return "This Drive folder is already synced with \(other.localPath)."
            }
            if let x = candidate.remoteFolderName, let y = other.remoteFolderName {
                // Compare below the root ("My Drive" / older "Meine Ablage" are the same folder).
                let below = { (name: String) in name.components(separatedBy: " › ").dropFirst().joined(separator: " › ") }
                let p = below(x) + " › ", q = below(y) + " › "
                if p.hasPrefix(q) || q.hasPrefix(p) {
                    return "The Drive folder is inside or above “\(other.displayName)”, which is already synced."
                }
            }
        }
        return nil
    }
}

extension AppConfig {
    private enum CodingKeys: String, CodingKey {
        case clientId, clientSecret, pairs, intervalMinutes
        case remoteFolderId, remoteFolderName, localPath  // single-folder format of older versions
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        clientId = try c.decodeIfPresent(String.self, forKey: .clientId) ?? ""
        clientSecret = try c.decodeIfPresent(String.self, forKey: .clientSecret) ?? ""
        intervalMinutes = try c.decodeIfPresent(Int.self, forKey: .intervalMinutes) ?? 15
        if let pairs = try c.decodeIfPresent([SyncPair].self, forKey: .pairs) {
            self.pairs = pairs
        } else if let remote = try c.decodeIfPresent(String.self, forKey: .remoteFolderId),
                  let local = try c.decodeIfPresent(String.self, forKey: .localPath) {
            pairs = [SyncPair(id: "default", remoteFolderId: remote,
                              remoteFolderName: try c.decodeIfPresent(String.self, forKey: .remoteFolderName),
                              localPath: local)]
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(clientId, forKey: .clientId)
        try c.encode(clientSecret, forKey: .clientSecret)
        try c.encode(pairs, forKey: .pairs)
        try c.encode(intervalMinutes, forKey: .intervalMinutes)
    }
}

enum Paths {
    static let supportDir: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("DriveSync", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    static var config: URL { supportDir.appendingPathComponent("config.json") }
    static var tokens: URL { supportDir.appendingPathComponent("tokens.json") }
    /// Sync snapshot per folder pair; the migrated pair keeps the original file name.
    static func state(for pairId: String) -> URL {
        supportDir.appendingPathComponent(pairId == "default" ? "state.json" : "state-\(pairId).json")
    }
    /// Old versions of files before DriveSync deleted or overwrote them. Never cleaned up automatically.
    static var backups: URL { supportDir.appendingPathComponent("Backups", isDirectory: true) }
    static var log: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DriveSync.log")
    }
    static var pairLogs: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DriveSync", isDirectory: true)
    }
    /// One log per pair, named after its Drive folder (plus a short ID so equal names don't collide).
    static func log(for pair: SyncPair) -> URL {
        let name = pair.displayName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        return pairLogs.appendingPathComponent("\(name) [\(pair.id.prefix(4))].log")
    }
}

enum JSONStore {
    static func load<T: Decodable>(_ type: T.Type, from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    /// Writes atomically; `isPrivate` restricts the file to the current user (0600).
    static func save<T: Encodable>(_ value: T, to url: URL, isPrivate: Bool = false) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
        if isPrivate {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}

/// Accepts a Drive folder link (…/folders/<id>, …?id=<id>) or a bare ID.
func parseFolderId(_ input: String) -> String {
    let s = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if let r = s.range(of: "/folders/") {
        return String(s[r.upperBound...].prefix { $0 != "?" && $0 != "/" && $0 != "#" })
    }
    if let id = URLComponents(string: s)?.queryItems?.first(where: { $0.name == "id" })?.value {
        return id
    }
    return s
}

/// App-wide events go to ~/Library/Logs/DriveSync.log, everything about one folder pair to
/// ~/Library/Logs/DriveSync/<pair>.log. Above `maxBytes` a log is rotated to "<name>.1"
/// (replacing the previous one), so each log has at most two files.
enum Log {
    private static let lock = NSLock()
    private static let maxBytes: UInt64 = 5 * 1024 * 1024

    static func write(_ message: String) {
        append(message, to: Paths.log)
    }

    static func write(_ message: String, pair: SyncPair) {
        append(message, to: Paths.log(for: pair))
    }

    private static func append(_ message: String, to url: URL) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(message)\n"
        let data = Data(line.utf8)
        lock.lock(); defer { lock.unlock() }
        FileHandle.standardError.write(data)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        rotateIfNeeded(url)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(data)
            try? handle.close()
        } else {
            try? data.write(to: url)
        }
    }

    private static func rotateIfNeeded(_ url: URL) {
        let fm = FileManager.default
        guard let size = (try? fm.attributesOfItem(atPath: url.path))?[.size] as? UInt64,
              size > maxBytes else { return }
        let previous = url.appendingPathExtension("1")
        try? fm.removeItem(at: previous)
        try? fm.moveItem(at: url, to: previous)
    }
}
