import CryptoKit
import Darwin
import Foundation

// MARK: - Persistent state

/// What both sides looked like after the last sync, keyed by Drive ID.
/// A change on either side is detected by comparing against this snapshot.
struct SyncState: Codable {
    struct Entry: Codable {
        var path: String          // relative to the local root
        var modifiedTime: String  // Drive's modifiedTime when last synced
        var localMtime: Double?
        var localSize: Int64?
        var localInode: UInt64?
    }

    struct Folder: Codable {
        var path: String
        var localInode: UInt64?
    }

    var rootFolderId = ""
    var localRoot = ""
    var entries: [String: Entry] = [:]
    var folders: [String: Folder] = [:]
    /// Lowercased paths of local files the user chose to keep out of Drive.
    var ignored: Set<String> = []
}

extension SyncState {
    private enum CodingKeys: String, CodingKey { case rootFolderId, localRoot, entries, folders, ignored }

    // Tolerates state files written by older versions (no `folders`).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        rootFolderId = try c.decodeIfPresent(String.self, forKey: .rootFolderId) ?? ""
        localRoot = try c.decodeIfPresent(String.self, forKey: .localRoot) ?? ""
        entries = try c.decodeIfPresent([String: Entry].self, forKey: .entries) ?? [:]
        folders = try c.decodeIfPresent([String: Folder].self, forKey: .folders) ?? [:]
        ignored = try c.decodeIfPresent(Set<String>.self, forKey: .ignored) ?? []
    }
}

struct SyncSummary {
    var downloaded = 0
    var uploaded = 0
    var moved = 0
    var deletedLocal = 0
    var deletedRemote = 0
    var conflicts = 0
    var unchanged = 0
    var skipped = 0
    /// Deletions and new local files that wait for the user's decision.
    var pending: [PendingDecision] = []
    var errors: [String] = []

    var text: String {
        var parts: [String] = []
        if downloaded > 0 { parts.append("↓ \(downloaded)") }
        if uploaded > 0 { parts.append("↑ \(uploaded)") }
        if moved > 0 { parts.append("\(moved) verschoben") }
        if deletedLocal + deletedRemote > 0 { parts.append("\(deletedLocal + deletedRemote) gelöscht") }
        if conflicts > 0 { parts.append("\(conflicts) Konflikt(e)") }
        if skipped > 0 { parts.append("\(skipped) übersprungen") }
        if !pending.isEmpty { parts.append("\(pending.count) Entscheidung(en) offen") }
        if !errors.isEmpty { parts.append("\(errors.count) Fehler") }
        return parts.isEmpty ? "Alles aktuell (\(unchanged) Dateien)" : parts.joined(separator: ", ")
    }
}

/// Something the engine will not do on its own: it waits for the user's decision.
struct PendingDecision: Identifiable, Hashable {
    enum Kind: String {
        case deleteInDrive  // deleted on the Mac → approve: trash in Drive · reject: restore from Drive
        case deleteOnMac    // deleted in Drive → approve: trash on the Mac · reject: upload again
        case upload         // new on the Mac   → approve: upload       · reject: keep local only, never ask again
    }

    let pairId: String
    let pairName: String
    let kind: Kind
    let key: String   // Drive ID for deletions, lowercased path for uploads
    let path: String

    var id: String { "\(pairId):\(kind.rawValue):\(key)" }
}

/// Google-native types and the Office format they are exported to.
enum ExportFormat {
    static let byGoogleType: [String: (mimeType: String, ext: String)] = [
        "application/vnd.google-apps.document":
            ("application/vnd.openxmlformats-officedocument.wordprocessingml.document", "docx"),
        "application/vnd.google-apps.spreadsheet":
            ("application/vnd.openxmlformats-officedocument.spreadsheetml.sheet", "xlsx"),
        "application/vnd.google-apps.presentation":
            ("application/vnd.openxmlformats-officedocument.presentationml.presentation", "pptx"),
        "application/vnd.google-apps.drawing": ("application/pdf", "pdf"),
    ]
}

enum SyncError: LocalizedError {
    case notAFolder(String)
    case localRootMissing(String)

    var errorDescription: String? {
        switch self {
        case .notAFolder(let name):
            return "„\(name)“ ist kein Drive-Ordner."
        case .localRootMissing(let path):
            return "Zielordner \(path) fehlt (Laufwerk nicht verbunden?). Abgleich angehalten, damit nichts in Drive gelöscht wird."
        }
    }
}

// MARK: - Snapshots of both sides

private struct RemoteTree {
    struct Folder { var path: String; var parentId: String }
    struct File { var file: DriveFile; var path: String; var parentId: String }

    var rootId = ""
    var folders: [String: Folder] = [:]
    var files: [String: File] = [:]
    private(set) var folderIndex: [String: String] = [:]   // lowercased path → ID

    mutating func addFolder(id: String, path: String, parentId: String) {
        folders[id] = Folder(path: path, parentId: parentId)
        folderIndex[path.lowercased()] = id
    }

    mutating func removeFolder(id: String) {
        if let path = folders[id]?.path { folderIndex[path.lowercased()] = nil }
        folders[id] = nil
    }

    /// Re-roots everything at or below `old` to `new` (after a folder rename/move).
    mutating func rewrite(from old: String, to new: String) {
        for id in folders.keys where isPath(folders[id]!.path, under: old) {
            folders[id]!.path = new + folders[id]!.path.dropFirst(old.count)
        }
        for id in files.keys where isPath(files[id]!.path, under: old) {
            files[id]!.path = new + files[id]!.path.dropFirst(old.count)
        }
        folderIndex = Dictionary(folders.map { ($0.value.path.lowercased(), $0.key) }, uniquingKeysWith: { a, _ in a })
    }

    func hasFiles(under path: String) -> Bool {
        files.values.contains { isPath($0.path, under: path) }
    }
}

private struct LocalItem {
    let path: String
    let size: Int64
    let mtime: Double
    let inode: UInt64
}

private func isPath(_ path: String, under prefix: String) -> Bool {
    let p = path.lowercased(), q = prefix.lowercased()
    return p == q || p.hasPrefix(q + "/")
}

private func parentPath(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
private func lastComponent(_ path: String) -> String { (path as NSString).lastPathComponent }

// MARK: - Engine

/// Two-way sync between a Drive folder and a local folder.
///
/// Decisions are made per file against the last synced snapshot (`SyncState`):
/// changed on one side → copy to the other; changed on both → keep both (conflict copy);
/// deleted on one side → `PendingDecision`, carried out only after the user approved it.
/// New local files are uploaded only after approval, too.
///
/// Nothing is ever deleted or overwritten without first copying the old version into
/// `Paths.backups`; if that copy fails, the change is not made.
final class SyncEngine {
    struct Options {
        /// `PendingDecision.id`s the user approved.
        var approved: Set<String> = []
        /// `PendingDecision.id`s the user rejected.
        var rejected: Set<String> = []
    }

    static let parallelDownloads = 6
    /// Files modified more recently than this are probably still being written.
    private static let settleSeconds = 5.0

    private let config: AppConfig
    private let pair: SyncPair
    private let options: Options
    private let api: DriveAPI
    private let fm = FileManager.default
    private let root: URL
    var onProgress: ((String) -> Void)?

    private var state = SyncState()
    private var remote = RemoteTree()
    private var summary = SyncSummary()
    /// Lowercased paths that must be uploaded without asking (user chose "restore in Drive").
    private var forcedUploads: Set<String> = []
    private let backupRoot: URL = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        return Paths.backups.appendingPathComponent(formatter.string(from: Date()), isDirectory: true)
    }()

    init(config: AppConfig, pair: SyncPair, options: Options = Options()) {
        self.config = config
        self.pair = pair
        self.options = options
        self.api = DriveAPI(auth: OAuth(config: config))
        self.root = URL(fileURLWithPath: pair.localPath, isDirectory: true)
    }

    private func makeDecision(_ kind: PendingDecision.Kind, key: String, path: String) -> PendingDecision {
        PendingDecision(pairId: pair.id, pairName: pair.displayName, kind: kind, key: key, path: path)
    }

    func run() async throws -> SyncSummary {
        state = JSONStore.load(SyncState.self, from: Paths.state(for: pair.id)) ?? SyncState()
        if state.rootFolderId != pair.remoteFolderId || state.localRoot != pair.localPath {
            state = SyncState(rootFolderId: pair.remoteFolderId, localRoot: pair.localPath)
        }
        if !fm.fileExists(atPath: root.path) {
            // A vanished root must never be read as "the user deleted everything".
            guard state.entries.isEmpty else { throw SyncError.localRootMissing(root.path) }
            try fm.createDirectory(at: root, withIntermediateDirectories: true)
        }

        onProgress?("Lese Drive …")
        try await readRemote()
        applyRemoteFolderMoves()

        onProgress?("Prüfe lokale Dateien …")
        let local = scanLocal()
        try await applyLocalFolderMoves(local)

        var untracked = untrackedFiles(local)
        let movedTo = detectLocalFileMoves(local, untracked: &untracked)
        var pendingRemoteTrash: [String] = []

        try await syncTrackedFiles(local, movedTo: movedTo, untracked: &untracked, pendingRemoteTrash: &pendingRemoteTrash)
        try stopIfCancelled()
        try await syncNewRemoteFiles(untracked: &untracked)
        try stopIfCancelled()
        try await uploadNewLocalFiles(untracked)
        try stopIfCancelled()
        await syncFolders()
        await offerNewLocalFolders(local)
        try await applyRemoteDeletions(pendingRemoteTrash, local: local)
        createNewRemoteFoldersLocally()

        saveState()
        log("Abgleich fertig (\(pair.displayName)): \(summary.text)")
        return summary
    }

    private func log(_ message: String) { Log.write(message, pair: pair) }

    /// On cancellation: keep what was done so far, then stop.
    private func stopIfCancelled() throws {
        guard Task.isCancelled else { return }
        saveState()
        throw CancellationError()
    }

    // MARK: Read both sides

    private func readRemote() async throws {
        let rootFolder = try await api.file(pair.remoteFolderId)
        guard rootFolder.mimeType == folderMimeType else { throw SyncError.notAFolder(rootFolder.name) }
        remote = RemoteTree()
        remote.rootId = rootFolder.id

        var pending: [(id: String, path: String)] = [(rootFolder.id, "")]
        while !pending.isEmpty {
            try Task.checkCancellation()
            let folder = pending.removeFirst()
            onProgress?("Lese Drive … (\(remote.folders.count) Ordner, \(remote.files.count) Dateien)")
            var usedNames: Set<String> = []
            for file in try await api.children(of: folder.id).sorted(by: { $0.id < $1.id }) {
                if file.mimeType == folderMimeType {
                    let path = Self.join(folder.path, Self.uniqueName(Self.sanitize(file.name), id: file.id, used: &usedNames))
                    remote.addFolder(id: file.id, path: path, parentId: folder.id)
                    pending.append((file.id, path))
                    continue
                }
                var name = Self.sanitize(file.name)
                if file.isGoogleType {
                    guard let format = ExportFormat.byGoogleType[file.mimeType] else {
                        summary.skipped += 1
                        continue
                    }
                    if !name.lowercased().hasSuffix(".\(format.ext)") { name += ".\(format.ext)" }
                }
                let path = Self.join(folder.path, Self.uniqueName(name, id: file.id, used: &usedNames))
                remote.files[file.id] = .init(file: file, path: path, parentId: folder.id)
            }
        }
    }

    private func scanLocal() -> (files: [String: LocalItem], dirs: [String: LocalItem]) {
        var files: [String: LocalItem] = [:], dirs: [String: LocalItem] = [:]
        var pending = [""]
        while let dir = pending.popLast() {
            let names = (try? fm.contentsOfDirectory(atPath: url(dir).path)) ?? []
            for name in names where !Self.isIgnored(name) {
                let path = Self.join(dir, name)
                var st = stat()
                guard lstat(url(path).path, &st) == 0 else { continue }
                let item = LocalItem(path: path, size: Int64(st.st_size),
                                     mtime: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9,
                                     inode: UInt64(st.st_ino))
                switch st.st_mode & S_IFMT {
                case S_IFDIR:
                    dirs[path.lowercased()] = item
                    pending.append(path)
                case S_IFREG:
                    files[path.lowercased()] = item
                default:
                    break  // symlinks, sockets, …
                }
            }
        }
        return (files, dirs)
    }

    private static func isIgnored(_ name: String) -> Bool {
        name.hasPrefix(".") || name.hasPrefix("~$") || name == "Icon\r"
    }

    // MARK: Folder renames/moves

    /// Folder renamed/moved in Drive → move the local folder along (keeps contents, no re-download).
    private func applyRemoteFolderMoves() {
        for id in state.folders.keys.sorted(by: { depth(state.folders[$0]!.path) < depth(state.folders[$1]!.path) }) {
            guard let tracked = state.folders[id], let now = remote.folders[id],
                  now.path.lowercased() != tracked.path.lowercased() else { continue }
            let from = url(tracked.path), to = url(now.path)
            if fm.fileExists(atPath: from.path) && !fm.fileExists(atPath: to.path) {
                do {
                    try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try fm.moveItem(at: from, to: to)
                    summary.moved += 1
                    log("Ordner verschoben (Drive): \(tracked.path) → \(now.path)")
                } catch {
                    record(tracked.path, error)
                    continue
                }
            }
            rewriteState(from: tracked.path, to: now.path)
        }
    }

    /// Folder renamed/moved locally (same inode, new path) → move it in Drive.
    private func applyLocalFolderMoves(_ local: (files: [String: LocalItem], dirs: [String: LocalItem])) async throws {
        let trackedPaths = Set(state.folders.values.map { $0.path.lowercased() })
        var candidates: [UInt64: LocalItem] = [:]
        for dir in local.dirs.values
        where !trackedPaths.contains(dir.path.lowercased()) && remote.folderIndex[dir.path.lowercased()] == nil {
            candidates[dir.inode] = dir
        }
        for id in state.folders.keys.sorted(by: { depth(state.folders[$0]!.path) < depth(state.folders[$1]!.path) }) {
            guard let tracked = state.folders[id], let current = remote.folders[id],
                  local.dirs[tracked.path.lowercased()] == nil,
                  let inode = tracked.localInode, let moved = candidates[inode] else { continue }
            do {
                let newParent = try await ensureRemoteFolder(parentPath(moved.path))
                let changesParent = newParent != current.parentId
                _ = try await api.update(id, name: lastComponent(moved.path),
                                         addParent: changesParent ? newParent : nil,
                                         removeParent: changesParent ? current.parentId : nil)
                remote.folders[id]?.parentId = newParent
                remote.rewrite(from: current.path, to: moved.path)
                rewriteState(from: tracked.path, to: moved.path)
                summary.moved += 1
                log("Ordner verschoben (lokal): \(tracked.path) → \(moved.path)")
            } catch {
                record(tracked.path, error)
            }
        }
    }

    // MARK: Files

    private func untrackedFiles(_ local: (files: [String: LocalItem], dirs: [String: LocalItem])) -> [String: LocalItem] {
        let tracked = Set(state.entries.values.map { $0.path.lowercased() })
        return local.files.filter { !tracked.contains($0.key) }
    }

    /// A tracked file missing at its path that reappears elsewhere (same inode or same size+mtime) was moved.
    private func detectLocalFileMoves(_ local: (files: [String: LocalItem], dirs: [String: LocalItem]),
                                      untracked: inout [String: LocalItem]) -> [String: String] {
        var movedTo: [String: String] = [:]
        for (id, entry) in state.entries.sorted(by: { $0.key < $1.key })
        where local.files[entry.path.lowercased()] == nil {
            guard let size = entry.localSize else { continue }
            var match = untracked.values.first { $0.inode == entry.localInode && $0.size == size }
            if match == nil, let mtime = entry.localMtime {
                let candidates = untracked.values.filter { $0.size == size && abs($0.mtime - mtime) < 1 }
                if candidates.count == 1 { match = candidates[0] }
            }
            if let match {
                movedTo[id] = match.path
                untracked[match.path.lowercased()] = nil
            }
        }
        return movedTo
    }

    private func syncTrackedFiles(_ local: (files: [String: LocalItem], dirs: [String: LocalItem]),
                                  movedTo: [String: String],
                                  untracked: inout [String: LocalItem],
                                  pendingRemoteTrash: inout [String]) async throws {
        for id in state.entries.keys.sorted(by: { state.entries[$0]!.path < state.entries[$1]!.path }) {
            guard let entry = state.entries[id] else { continue }
            let localItem = local.files[(movedTo[id] ?? entry.path).lowercased()]
            if let localItem, isSettling(localItem) { continue }

            let remoteChanged = remote.files[id].map { ($0.file.modifiedTime ?? "") != entry.modifiedTime } ?? false
            let localChanged = localItem.map { item in
                guard let size = entry.localSize, let mtime = entry.localMtime else { return false }
                return item.size != size || abs(item.mtime - mtime) > 1
            } ?? false

            do {
                guard let remoteFile = remote.files[id] else {
                    // Gone from Drive.
                    guard let localItem else {
                        state.entries[id] = nil
                        continue
                    }
                    if localChanged {
                        state.entries[id] = nil
                        untracked[localItem.path.lowercased()] = localItem  // edited here → upload again
                        continue
                    }
                    let decision = makeDecision(.deleteOnMac, key: id, path: localItem.path)
                    if options.approved.contains(decision.id) {
                        try backupLocal(localItem.path)
                        try fm.trashItem(at: url(localItem.path), resultingItemURL: nil)
                        state.entries[id] = nil
                        summary.deletedLocal += 1
                        log("Lokal in den Papierkorb (in Drive gelöscht, bestätigt): \(localItem.path)")
                    } else if options.rejected.contains(decision.id) {
                        state.entries[id] = nil
                        untracked[localItem.path.lowercased()] = localItem
                        forcedUploads.insert(localItem.path.lowercased())
                        log("Wird wieder nach Drive hochgeladen: \(localItem.path)")
                    } else {
                        summary.pending.append(decision)  // keep entry, ask again next run
                    }
                    continue
                }

                guard let localItem else {
                    // Gone locally.
                    if remoteChanged { try await download(id) } else { pendingRemoteTrash.append(id) }
                    continue
                }

                var currentPath = localItem.path
                if movedTo[id] != nil {
                    if currentPath.lowercased() != remoteFile.path.lowercased() {
                        try await moveRemoteFile(id, to: currentPath)
                    }
                } else if remoteFile.path.lowercased() != currentPath.lowercased() {
                    // Renamed/moved in Drive.
                    let target = url(remoteFile.path)
                    if !fm.fileExists(atPath: target.path) {
                        try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try fm.moveItem(at: url(currentPath), to: target)
                        currentPath = remoteFile.path
                        summary.moved += 1
                        log("Verschoben (Drive): \(entry.path) → \(remoteFile.path)")
                    }
                }

                if remoteChanged && localChanged {
                    let conflictPath = conflictCopyPath(for: currentPath)
                    try fm.moveItem(at: url(currentPath), to: url(conflictPath))
                    if let item = localItemAt(conflictPath) { untracked[conflictPath.lowercased()] = item }
                    summary.conflicts += 1
                    log("Konflikt: \(currentPath) – lokale Fassung als \(lastComponent(conflictPath)) behalten")
                    try await download(id)
                } else if remoteChanged {
                    try await download(id)
                } else if localChanged {
                    try await uploadChanges(id, localPath: currentPath)
                } else {
                    refreshEntry(id, path: currentPath)
                    summary.unchanged += 1
                }
            } catch {
                record(entry.path, error)
            }
        }
    }

    /// Files that are new in Drive. If an untracked local file sits at the same path,
    /// adopt it when identical, otherwise keep it as a conflict copy.
    private func syncNewRemoteFiles(untracked: inout [String: LocalItem]) async throws {
        let newIds = remote.files.keys.filter { state.entries[$0] == nil }
            .sorted { remote.files[$0]!.path < remote.files[$1]!.path }
        var toDownload: [String] = []
        for id in newIds {
            guard let remoteFile = remote.files[id] else { continue }
            let key = remoteFile.path.lowercased()
            do {
                if let localItem = untracked[key] {
                    if isSettling(localItem) { continue }
                    untracked[key] = nil
                    if isSameContent(localItem, remoteFile.file) {
                        refreshEntry(id, path: localItem.path)
                        summary.unchanged += 1
                        continue
                    }
                    let conflictPath = conflictCopyPath(for: localItem.path)
                    try fm.moveItem(at: url(localItem.path), to: url(conflictPath))
                    if let item = localItemAt(conflictPath) { untracked[conflictPath.lowercased()] = item }
                    summary.conflicts += 1
                }
                toDownload.append(id)
            } catch {
                record(remoteFile.path, error)
            }
        }
        await downloadInParallel(toDownload)
    }

    /// Downloads several files at once. Only the network/disk part runs concurrently;
    /// bookkeeping happens here, one result at a time.
    private func downloadInParallel(_ ids: [String]) async {
        let jobs = ids.compactMap { id in remote.files[id].map { (id: id, file: $0) } }
        guard !jobs.isEmpty else { return }
        var next = 0
        var finished = 0
        await withTaskGroup(of: (String, Error?).self) { group in
            func startNext() {
                guard next < jobs.count else { return }
                let job = jobs[next]
                next += 1
                group.addTask {
                    do {
                        try await self.fetch(job.file)
                        return (job.id, nil)
                    } catch {
                        return (job.id, error)
                    }
                }
            }
            for _ in 0..<Self.parallelDownloads { startNext() }

            while let (id, error) = await group.next() {
                finished += 1
                let remoteFile = remote.files[id]!
                if let error {
                    record(remoteFile.path, error)
                } else {
                    state.entries[id] = .init(path: remoteFile.path, modifiedTime: remoteFile.file.modifiedTime ?? "")
                    refreshEntry(id, path: remoteFile.path)
                    summary.downloaded += 1
                    log("Geladen: \(remoteFile.path)")
                }
                onProgress?("Lade \(finished)/\(jobs.count): \(remoteFile.file.name)")
                // Keep progress if the run is interrupted; the next run continues from here.
                if finished % 25 == 0 { try? JSONStore.save(state, to: Paths.state(for: pair.id)) }
                startNext()
            }
        }
    }

    private func uploadNewLocalFiles(_ untracked: [String: LocalItem]) async throws {
        for item in untracked.values.sorted(by: { $0.path < $1.path }) where !isSettling(item) {
            let key = item.path.lowercased()
            if isIgnored(key) { continue }
            let decision = makeDecision(.upload, key: key, path: item.path)
            if options.rejected.contains(decision.id) {
                state.ignored.insert(key)
                log("Bleibt nur lokal: \(item.path)")
                continue
            }
            guard forcedUploads.contains(key) || options.approved.contains(decision.id) else {
                summary.pending.append(decision)
                continue
            }
            do {
                onProgress?("Lade hoch: \(lastComponent(item.path))")
                let parentId = try await ensureRemoteFolder(parentPath(item.path))
                let file = try await api.upload(fileAt: url(item.path), name: lastComponent(item.path),
                                                parentId: parentId, existingId: nil)
                remote.files[file.id] = .init(file: file, path: item.path, parentId: parentId)
                state.entries[file.id] = .init(path: item.path, modifiedTime: file.modifiedTime ?? "")
                refreshEntry(file.id, path: item.path)
                summary.uploaded += 1
                log("Hochgeladen (neu): \(item.path)")
            } catch {
                record(item.path, error)
            }
        }
    }

    // MARK: Folders and deletions

    /// Folders deleted in Drive: once empty locally, ask before removing them on the Mac.
    /// New local folders are created in Drive only together with an approved upload.
    private func syncFolders() async {
        let gone = state.folders.filter { remote.folders[$0.key] == nil }
        for (id, folder) in gone.sorted(by: { depth($0.value.path) > depth($1.value.path) }) {
            let dir = url(folder.path)
            guard fm.fileExists(atPath: dir.path) else {
                state.folders[id] = nil
                continue
            }
            guard isEffectivelyEmpty(dir) else { continue }  // files inside still wait for decisions
            let decision = makeDecision(.deleteOnMac, key: id, path: folder.path + "/")
            do {
                if options.approved.contains(decision.id) {
                    try fm.trashItem(at: dir, resultingItemURL: nil)
                    state.folders[id] = nil
                    log("Leeren Ordner auf dem Mac entfernt (bestätigt): \(folder.path)")
                } else if options.rejected.contains(decision.id) {
                    state.folders[id] = nil
                    _ = try await ensureRemoteFolder(folder.path)
                } else {
                    summary.pending.append(decision)
                }
            } catch {
                record(folder.path, error)
            }
        }
    }

    /// New local folders without files waiting for upload (e.g. empty ones) are offered on their own.
    /// Folders with new files come along automatically once one of those files is approved.
    private func offerNewLocalFolders(_ local: (files: [String: LocalItem], dirs: [String: LocalItem])) async {
        let pendingUploads = summary.pending.filter { $0.kind == .upload }.map(\.key)
        let goneFromDrive = Set(state.folders.filter { remote.folders[$0.key] == nil }.map { $0.value.path.lowercased() })
        for dir in local.dirs.values.sorted(by: { $0.path < $1.path }) {
            let path = dir.path.lowercased()
            let key = path + "/"
            guard remote.folderIndex[path] == nil, !goneFromDrive.contains(path), !isIgnored(path),
                  fm.fileExists(atPath: url(dir.path).path),
                  !pendingUploads.contains(where: { $0.hasPrefix(key) }) else { continue }
            let decision = makeDecision(.upload, key: key, path: dir.path + "/")
            do {
                if options.approved.contains(decision.id) {
                    _ = try await ensureRemoteFolder(dir.path)
                } else if options.rejected.contains(decision.id) {
                    state.ignored.insert(key)
                    log("Ordner bleibt nur lokal: \(dir.path)")
                } else {
                    summary.pending.append(decision)
                }
            } catch {
                record(dir.path, error)
            }
        }
    }

    /// Kept local-only by the user: the path itself or anything inside an ignored folder ("…/").
    private func isIgnored(_ lowercasedPath: String) -> Bool {
        state.ignored.contains(lowercasedPath)
            || state.ignored.contains { $0.hasSuffix("/") && (lowercasedPath + "/").hasPrefix($0) }
    }

    private func applyRemoteDeletions(_ ids: [String], local: (files: [String: LocalItem], dirs: [String: LocalItem])) async throws {
        for id in ids {
            guard let remoteFile = remote.files[id] else { continue }
            let decision = makeDecision(.deleteInDrive, key: id, path: remoteFile.path)
            do {
                if options.approved.contains(decision.id) {
                    try await backupRemote(remoteFile)
                    try await api.trash(id)
                    remote.files[id] = nil
                    state.entries[id] = nil
                    summary.deletedRemote += 1
                    log("In Drive in den Papierkorb (lokal gelöscht, bestätigt): \(remoteFile.path)")
                } else if options.rejected.contains(decision.id) {
                    try await download(id)
                    log("Lokal wiederhergestellt: \(remoteFile.path)")
                } else {
                    summary.pending.append(decision)
                }
            } catch {
                record(remoteFile.path, error)
            }
        }
        // Folders deleted locally: ask once nothing but (also deleted) subfolders is left in Drive.
        let missing = state.folders.filter { remote.folders[$0.key] != nil && !fm.fileExists(atPath: url($0.value.path).path) }
        for (id, folder) in missing.sorted(by: { depth($0.value.path) > depth($1.value.path) }) {
            guard !remote.hasFiles(under: folder.path),
                  !remote.folders.values.contains(where: { isPath($0.path, under: folder.path)
                      && fm.fileExists(atPath: url($0.path).path) }) else { continue }
            let decision = makeDecision(.deleteInDrive, key: id, path: folder.path + "/")
            do {
                if options.approved.contains(decision.id) {
                    try await api.trash(id)
                    remote.removeFolder(id: id)
                    state.folders[id] = nil
                    log("Leeren Ordner in Drive in den Papierkorb (bestätigt): \(folder.path)")
                } else if options.rejected.contains(decision.id) {
                    try fm.createDirectory(at: url(folder.path), withIntermediateDirectories: true)
                } else {
                    summary.pending.append(decision)
                }
            } catch {
                record(folder.path, error)
            }
        }
    }

    private func createNewRemoteFoldersLocally() {
        for (id, folder) in remote.folders where state.folders[id] == nil {
            try? fm.createDirectory(at: url(folder.path), withIntermediateDirectories: true)
        }
    }

    private func saveState() {
        var folders: [String: SyncState.Folder] = [:]
        for (id, folder) in remote.folders {
            if !fm.fileExists(atPath: url(folder.path).path), let old = state.folders[id] {
                folders[id] = old  // deleted locally, deletion still pending
                continue
            }
            folders[id] = .init(path: folder.path, localInode: localItemAt(folder.path)?.inode)
        }
        // Gone from Drive but still on the Mac: keep until the user decided.
        for (id, folder) in state.folders where remote.folders[id] == nil {
            folders[id] = folder
        }
        state.folders = folders
        try? JSONStore.save(state, to: Paths.state(for: pair.id))
    }

    // MARK: Transfers

    private func download(_ id: String) async throws {
        guard let remoteFile = remote.files[id] else { return }
        onProgress?("Lade: \(remoteFile.file.name)")
        try await fetch(remoteFile)
        state.entries[id] = .init(path: remoteFile.path, modifiedTime: remoteFile.file.modifiedTime ?? "")
        refreshEntry(id, path: remoteFile.path)
        summary.downloaded += 1
        log("Geladen: \(remoteFile.path)")
    }

    /// Network + disk only, no bookkeeping – safe to run concurrently.
    private func fetch(_ remoteFile: RemoteTree.File) async throws {
        let file = remoteFile.file
        let dest = url(remoteFile.path)
        try place(try await api.download(sourceURL(for: file)), at: dest)
        if let modified = file.modifiedTime.flatMap(Self.parseDate) {
            try? fm.setAttributes([.modificationDate: modified], ofItemAtPath: dest.path)
        }
    }

    private func uploadChanges(_ id: String, localPath: String) async throws {
        onProgress?("Lade hoch: \(lastComponent(localPath))")
        if let remoteFile = remote.files[id] { try await backupRemote(remoteFile) }
        let file = try await api.upload(fileAt: url(localPath), name: nil, parentId: nil, existingId: id)
        remote.files[id]?.file = file
        state.entries[id]?.modifiedTime = file.modifiedTime ?? ""
        refreshEntry(id, path: localPath)
        summary.uploaded += 1
        log("Hochgeladen (geändert): \(localPath)")
    }

    private func moveRemoteFile(_ id: String, to newPath: String) async throws {
        guard let remoteFile = remote.files[id] else { return }
        let newParent = try await ensureRemoteFolder(parentPath(newPath))
        var name = lastComponent(newPath)
        if let format = ExportFormat.byGoogleType[remoteFile.file.mimeType],
           name.lowercased().hasSuffix(".\(format.ext)") {
            name = String(name.dropLast(format.ext.count + 1))  // "Notiz.docx" → Google Doc "Notiz"
        }
        let changesParent = newParent != remoteFile.parentId
        let file = try await api.update(id, name: name,
                                        addParent: changesParent ? newParent : nil,
                                        removeParent: changesParent ? remoteFile.parentId : nil)
        remote.files[id] = .init(file: file, path: newPath, parentId: newParent)
        state.entries[id]?.path = newPath
        summary.moved += 1
        log("Verschoben (lokal): \(remoteFile.path) → \(newPath)")
    }

    /// Returns the Drive ID for a local folder path, creating missing folders in Drive.
    private func ensureRemoteFolder(_ path: String) async throws -> String {
        if path.isEmpty { return remote.rootId }
        if let id = remote.folderIndex[path.lowercased()] { return id }
        let parentId = try await ensureRemoteFolder(parentPath(path))
        let folder = try await api.createFolder(name: lastComponent(path), parentId: parentId)
        remote.addFolder(id: folder.id, path: path, parentId: parentId)
        state.folders[folder.id] = .init(path: path, localInode: localItemAt(path)?.inode)
        log("Ordner in Drive angelegt: \(path)")
        return folder.id
    }

    /// Moves `source` to `dest`, replacing an existing file atomically.
    private func place(_ source: URL, at dest: URL) throws {
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard fm.fileExists(atPath: dest.path) else {
            try fm.moveItem(at: source, to: dest)
            return
        }
        let relative = String(dest.standardizedFileURL.path.dropFirst(root.standardizedFileURL.path.count + 1))
        do {
            try backupLocal(relative)
        } catch {
            try? fm.removeItem(at: source)
            throw error
        }
        // Stage next to the destination so the replace happens on the same volume.
        let staged = dest.deletingLastPathComponent().appendingPathComponent(".drivesync-\(UUID().uuidString)")
        try fm.moveItem(at: source, to: staged)
        do {
            _ = try fm.replaceItemAt(dest, withItemAt: staged)
        } catch {
            try? fm.removeItem(at: staged)
            throw error
        }
    }

    // MARK: Backups

    private func sourceURL(for file: DriveFile) -> URL {
        if let format = ExportFormat.byGoogleType[file.mimeType] {
            return file.exportLinks?[format.mimeType].flatMap(URL.init(string:))
                ?? api.exportURL(for: file.id, mimeType: format.mimeType)
        }
        return api.mediaURL(for: file.id)
    }

    /// Copies the local file at `path` into this run's backup folder ("Mac/…").
    private func backupLocal(_ path: String) throws {
        let dest = try backupURL(side: "Mac", path: path)
        try fm.copyItem(at: url(path), to: dest)
        log("Backup (Mac): \(path)")
    }

    /// Downloads the current Drive version into this run's backup folder ("Drive/…").
    private func backupRemote(_ remoteFile: RemoteTree.File) async throws {
        let tmp = try await api.download(sourceURL(for: remoteFile.file))
        let dest = try backupURL(side: "Drive", path: remoteFile.path)
        try fm.moveItem(at: tmp, to: dest)
        log("Backup (Drive): \(remoteFile.path)")
    }

    private func backupURL(side: String, path: String) throws -> URL {
        var dest = backupRoot.appendingPathComponent(Self.sanitize(pair.displayName))
            .appendingPathComponent(side).appendingPathComponent(path)
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: dest.path) {
            let ext = dest.pathExtension
            let stem = dest.deletingPathExtension().lastPathComponent
            let name = "\(stem) \(UUID().uuidString.prefix(4))" + (ext.isEmpty ? "" : ".\(ext)")
            dest = dest.deletingLastPathComponent().appendingPathComponent(name)
        }
        return dest
    }

    // MARK: Helpers

    private func url(_ path: String) -> URL {
        path.isEmpty ? root : root.appendingPathComponent(path)
    }

    private func depth(_ path: String) -> Int { path.split(separator: "/").count }

    private func localItemAt(_ path: String) -> LocalItem? {
        var st = stat()
        guard lstat(url(path).path, &st) == 0 else { return nil }
        return LocalItem(path: path, size: Int64(st.st_size),
                         mtime: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9,
                         inode: UInt64(st.st_ino))
    }

    /// Stores the local fingerprint so the next run can tell whether the file was edited here.
    private func refreshEntry(_ id: String, path: String) {
        guard let item = localItemAt(path) else { return }
        if state.entries[id] == nil, let remoteFile = remote.files[id] {
            state.entries[id] = .init(path: path, modifiedTime: remoteFile.file.modifiedTime ?? "")
        }
        state.entries[id]?.path = path
        state.entries[id]?.localSize = item.size
        state.entries[id]?.localMtime = item.mtime
        state.entries[id]?.localInode = item.inode
    }

    private func rewriteState(from old: String, to new: String) {
        for id in state.entries.keys where isPath(state.entries[id]!.path, under: old) {
            state.entries[id]!.path = new + state.entries[id]!.path.dropFirst(old.count)
        }
        for id in state.folders.keys where isPath(state.folders[id]!.path, under: old) {
            state.folders[id]!.path = new + state.folders[id]!.path.dropFirst(old.count)
        }
    }

    private func isSettling(_ item: LocalItem) -> Bool {
        Date().timeIntervalSince1970 - item.mtime < Self.settleSeconds
    }

    private func isSameContent(_ item: LocalItem, _ file: DriveFile) -> Bool {
        if let md5 = file.md5Checksum {
            return Self.md5(of: url(item.path)) == md5
        }
        // Exported Google files: we stamp downloads with Drive's modifiedTime.
        guard let modified = file.modifiedTime.flatMap(Self.parseDate) else { return false }
        return abs(item.mtime - modified.timeIntervalSince1970) < 2
    }

    private func isEffectivelyEmpty(_ dir: URL) -> Bool {
        ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? ["?"]).allSatisfy(Self.isIgnored)
    }

    private func conflictCopyPath(for path: String) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH-mm"
        let ext = (path as NSString).pathExtension
        let stem = (path as NSString).deletingPathExtension
        var candidate = "\(stem) (Konflikt \(formatter.string(from: Date())))" + (ext.isEmpty ? "" : ".\(ext)")
        var n = 2
        while fm.fileExists(atPath: url(candidate).path) {
            candidate = "\(stem) (Konflikt \(formatter.string(from: Date())) \(n))" + (ext.isEmpty ? "" : ".\(ext)")
            n += 1
        }
        return candidate
    }

    private func record(_ path: String, _ error: Error) {
        summary.errors.append("\(path): \(error.localizedDescription)")
        log("FEHLER \(path): \(error.localizedDescription)")
    }

    // MARK: Names

    /// Drive allows "/" in names and duplicate names in one folder; the file system doesn't.
    static func sanitize(_ name: String) -> String {
        let cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." { return "_" }
        return cleaned
    }

    /// Appends a short ID tag when the (case-insensitive) name is already taken in this folder.
    static func uniqueName(_ name: String, id: String, used: inout Set<String>) -> String {
        var result = name
        if used.contains(name.lowercased()) {
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            result = "\(stem) [\(id.prefix(6))]" + (ext.isEmpty ? "" : ".\(ext)")
        }
        used.insert(result.lowercased())
        return result
    }

    static func join(_ parent: String, _ name: String) -> String {
        parent.isEmpty ? name : "\(parent)/\(name)"
    }

    static func parseDate(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: string) ?? ISO8601DateFormatter().date(from: string)
    }

    static func md5(of url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = Insecure.MD5()
        while let chunk = try? handle.read(upToCount: 1 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
