import Foundation

/// Fine-grained progress ("Lade 12/279 …"). Kept out of `SyncController` on purpose: the menu
/// observes the controller and is rebuilt on every change, which makes open submenus flicker.
@MainActor
final class SyncProgress: ObservableObject {
    @Published var text = ""
}

/// What the menu shows for one folder pair.
struct PairStatus {
    var text = "Noch nicht abgeglichen"
    var lastSync: Date?
    var lastError: String?
    var pending: [PendingDecision] = []
}

/// Runs folder pairs one at a time from a queue. Pairs are queued by their own timer,
/// by local file changes, by the user ("Jetzt synchronisieren") or by decisions.
@MainActor
final class SyncController: ObservableObject {
    @Published private(set) var config: AppConfig
    @Published private(set) var signedIn = false
    /// Signed in, but only with the read-only permission of an older version.
    @Published private(set) var needsWriteAccess = false
    @Published private(set) var pairStatus: [String: PairStatus] = [:]
    @Published private(set) var runningPairId: String?
    @Published private(set) var queuedPairIds: [String] = []
    @Published private(set) var status = "Bereit"
    /// Per-file progress for the settings window – not used by the menu.
    let progress = SyncProgress()

    var isSyncing: Bool { runningPairId != nil }
    var pending: [PendingDecision] { config.pairs.flatMap { pairStatus[$0.id]?.pending ?? [] } }
    var lastError: String? {
        config.pairs.compactMap { pair in pairStatus[pair.id]?.lastError.map { "\(pair.displayName): \($0)" } }.first
    }

    private var queuedOptions: [String: SyncEngine.Options] = [:]
    private var worker: Task<Void, Never>?
    private var currentRun: Task<Void, Never>?
    private var lastStarted: [String: Date] = [:]
    private var ticker: Timer?
    private var watchers: [String: FolderWatcher] = [:]
    private var debounces: [String: Task<Void, Never>] = [:]

    init() {
        config = AppConfig.load()
        refreshSignInState()
        watchLocalFolders()
        ticker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        tick()
    }

    // MARK: Settings & sign-in

    func save(_ newConfig: AppConfig) {
        config = newConfig
        do {
            try JSONStore.save(newConfig, to: Paths.config, isPrivate: true)
        } catch {
            status = "Einstellungen nicht gespeichert: \(error.localizedDescription)"
        }
        watchLocalFolders()
    }

    func signIn() async {
        status = "Warte auf Google-Anmeldung im Browser …"
        do {
            try await OAuth(config: config).signIn()
            refreshSignInState()
            status = "Angemeldet"
            sync()
        } catch {
            status = "Anmeldung fehlgeschlagen: \(error.localizedDescription)"
        }
    }

    func signOut() {
        OAuth.signOut()
        refreshSignInState()
    }

    // MARK: Queue

    /// Queues the given pairs (default: all enabled ones). Decisions in `options` are merged
    /// into an already queued run of the same pair.
    func sync(pairIds: [String]? = nil, options: SyncEngine.Options = .init()) {
        guard config.isComplete else { status = "Noch nicht eingerichtet"; return }
        guard signedIn else { status = "Nicht angemeldet"; return }
        guard !needsWriteAccess else { status = "Für das Hochladen bitte neu anmelden"; return }

        let ids = pairIds ?? config.pairs.filter(\.enabled).map(\.id)
        for id in ids where config.pairs.contains(where: { $0.id == id }) {
            if var queued = queuedOptions[id] {
                queued.approved.formUnion(options.approved)
                queued.rejected.formUnion(options.rejected)
                queuedOptions[id] = queued
            } else {
                queuedOptions[id] = options
                queuedPairIds.append(id)
            }
        }
        startWorker()
    }

    /// Carries out the user's decisions by syncing the affected pairs.
    func resolve(approve: Set<String>, reject: Set<String>) {
        let pairIds = Set(approve.union(reject).compactMap { $0.split(separator: ":").first.map(String.init) })
        sync(pairIds: Array(pairIds), options: .init(approved: approve, rejected: reject))
    }

    /// Stops the running pair after the files in transfer and drops the queue; finished work is kept.
    func cancelSync() {
        queuedPairIds.removeAll()
        queuedOptions.removeAll()
        currentRun?.cancel()
        status = "Wird abgebrochen …"
    }

    private func startWorker() {
        guard worker == nil else { return }
        worker = Task { [weak self] in
            await self?.drainQueue()
            self?.worker = nil
        }
    }

    private func drainQueue() async {
        while !queuedPairIds.isEmpty {
            let id = queuedPairIds.removeFirst()
            let options = queuedOptions.removeValue(forKey: id) ?? .init()
            guard let pair = config.pairs.first(where: { $0.id == id }) else { continue }
            let run = Task { await self.run(pair, options: options) }
            currentRun = run
            await run.value
            currentRun = nil
        }
        status = "Bereit"
    }

    private func run(_ pair: SyncPair, options: SyncEngine.Options) async {
        runningPairId = pair.id
        lastStarted[pair.id] = Date()
        var pairState = pairStatus[pair.id] ?? PairStatus()
        status = "⟳ \(pair.displayName) wird abgeglichen …"

        let engine = SyncEngine(config: config, pair: pair, options: options)
        progress.text = "\(pair.displayName): Synchronisiere …"
        engine.onProgress = { [weak self] message in
            Task { @MainActor in self?.progress.text = "\(pair.displayName): \(message)" }
        }
        let knownPending = Set(pending.map(\.id))
        do {
            let summary = try await engine.run()
            Log.write("Abgleich fertig (\(pair.displayName)): \(summary.text)")
            pairState.text = summary.text
            pairState.lastSync = Date()
            pairState.pending = summary.pending
            pairState.lastError = summary.errors.isEmpty ? nil : summary.errors.prefix(3).joined(separator: "\n")
        } catch is CancellationError {
            pairState.text = "Abgebrochen"
            Log.write("Abgleich abgebrochen", pair: pair)
            Log.write("Abgleich abgebrochen (\(pair.displayName))")
        } catch {
            pairState.text = "Fehlgeschlagen"
            pairState.lastError = error.localizedDescription
            Log.write("Abgleich fehlgeschlagen: \(error.localizedDescription)", pair: pair)
            Log.write("Abgleich fehlgeschlagen (\(pair.displayName)): \(error.localizedDescription)")
            if case OAuthError.tokenEndpoint = error { refreshSignInState() }
        }
        pairStatus[pair.id] = pairState
        runningPairId = nil
        progress.text = ""

        if pending.isEmpty {
            DecisionWindow.close()
        } else if pending.contains(where: { !knownPending.contains($0.id) }) {
            DecisionWindow.show(self)  // something new to decide → ask right away
        }
    }

    // MARK: Triggers

    /// Queues every enabled pair whose interval has elapsed (on launch: all except manual-only).
    private func tick() {
        for pair in config.pairs where pair.enabled {
            let interval = pair.effectiveInterval(default: config.intervalMinutes)
            if interval == 0 { continue }
            if let last = lastStarted[pair.id], Date().timeIntervalSince(last) < TimeInterval(interval * 60) { continue }
            if runningPairId == pair.id || queuedPairIds.contains(pair.id) { continue }
            sync(pairIds: [pair.id])
        }
    }

    /// Local edits are synced ~10 s after the last change. Changes during a run are queued,
    /// so nothing saved meanwhile is missed (the app's own writes cost one extra, quiet run).
    private func watchLocalFolders() {
        var updated: [String: FolderWatcher] = [:]
        for pair in config.pairs where pair.enabled {
            let key = "\(pair.id)|\(pair.localPath)"  // a changed path needs a new watcher
            if let existing = watchers[key] {
                updated[key] = existing
                continue
            }
            let id = pair.id
            updated[key] = FolderWatcher(path: pair.localPath) { [weak self] in
                Task { @MainActor in self?.localChange(in: id) }
            }
        }
        watchers = updated
    }

    private func localChange(in pairId: String) {
        debounces[pairId]?.cancel()
        debounces[pairId] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, let self else { return }
            if !self.queuedPairIds.contains(pairId) { self.sync(pairIds: [pairId]) }
        }
    }

    private func refreshSignInState() {
        let tokens = OAuth.loadTokens()
        signedIn = tokens != nil
        needsWriteAccess = tokens.map { !$0.canWrite } ?? false
        if needsWriteAccess { status = "Für das Hochladen bitte neu anmelden" }
    }
}
