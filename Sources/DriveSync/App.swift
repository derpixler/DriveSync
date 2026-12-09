import AppKit
import ServiceManagement
import SwiftUI

@main
enum Main {
    static func main() {
        let args = CommandLine.arguments.dropFirst()
        guard let command = args.first else {
            DriveSyncApp.main()
            return
        }
        exit(CLI.run(command))
    }
}

/// Headless commands, handy for testing and scripting.
enum CLI {
    static func run(_ command: String) -> Int32 {
        let config = AppConfig.load()
        var exitCode: Int32 = 0
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            do {
                switch command {
                case "--sign-in":
                    try await OAuth(config: config).signIn()
                    print("Angemeldet.")
                case "--sync-once":
                    for pair in config.pairs where pair.enabled {
                        let summary = try await SyncEngine(config: config, pair: pair).run()
                        print("\(pair.displayName): \(summary.text)")
                        summary.errors.forEach { print("  \($0)") }
                        summary.pending.forEach { print("  offen: \($0.kind.rawValue) \($0.path)") }
                        if !summary.errors.isEmpty { exitCode = 2 }
                    }
                default:
                    print("Verwendung: DriveSync [--sign-in | --sync-once]")
                    exitCode = 64
                }
            } catch {
                print("Fehler: \(error.localizedDescription)")
                exitCode = 1
            }
            done.signal()
        }
        done.wait()
        return exitCode
    }
}

struct DriveSyncApp: App {
    @StateObject private var controller = SyncController()

    var body: some Scene {
        MenuBarExtra {
            MenuContent().environmentObject(controller)
        } label: {
            Image(systemName: controller.isSyncing ? "arrow.triangle.2.circlepath"
                  : !controller.pending.isEmpty ? "questionmark.circle"
                  : controller.lastError != nil ? "exclamationmark.icloud" : "icloud")
        }

        Window("DriveSync", id: "settings") {
            SettingsView().environmentObject(controller)
        }
        .windowResizability(.contentSize)
    }
}

struct MenuContent: View {
    @EnvironmentObject private var controller: SyncController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(controller.status)
        if !controller.pending.isEmpty {
            Button("\(controller.pending.count) Entscheidung(en) offen …") { DecisionWindow.show(controller) }
        }
        if controller.needsWriteAccess {
            Text("Für das Hochladen braucht DriveSync Schreibrechte.")
            Button("Neu bei Google anmelden") { Task { await controller.signIn() } }
        }
        Divider()
        ForEach(controller.config.pairs) { pair in
            Menu(title(for: pair)) {
                let info = controller.pairStatus[pair.id]
                Text(info?.text ?? "Noch nicht abgeglichen")
                if let date = info?.lastSync {
                    Text("Zuletzt: \(date.formatted(date: .abbreviated, time: .shortened))")
                }
                if let error = info?.lastError { Text("⚠︎ \(error)") }
                Text("Drive prüfen: \(SyncPair.intervalLabel(pair.effectiveInterval(default: controller.config.intervalMinutes)))")
                Divider()
                Button("Jetzt synchronisieren") { controller.sync(pairIds: [pair.id]) }
                    .disabled(controller.runningPairId == pair.id || controller.queuedPairIds.contains(pair.id))
                Button("Ordner öffnen") { NSWorkspace.shared.open(URL(fileURLWithPath: pair.localPath)) }
                Button("Protokoll öffnen") { NSWorkspace.shared.open(Paths.log(for: pair)) }
                    .disabled(!FileManager.default.fileExists(atPath: Paths.log(for: pair).path))
            }
        }
        Divider()
        Button("Alle synchronisieren") { controller.sync() }
        if controller.isSyncing {
            Button("Abgleich abbrechen") { controller.cancelSync() }
        }
        Divider()
        Button("App-Protokoll öffnen") { NSWorkspace.shared.open(Paths.log) }
        Button("Backups öffnen") {
            try? FileManager.default.createDirectory(at: Paths.backups, withIntermediateDirectories: true)
            NSWorkspace.shared.open(Paths.backups)
        }
        Button("Einstellungen …") {
            openWindow(id: "settings")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("DriveSync beenden") { NSApp.terminate(nil) }
    }

    private func title(for pair: SyncPair) -> String {
        let info = controller.pairStatus[pair.id]
        let mark: String
        if !pair.enabled { mark = "⏸" }
        else if controller.runningPairId == pair.id { mark = "⟳" }
        else if controller.queuedPairIds.contains(pair.id) { mark = "…" }
        else if !(info?.pending.isEmpty ?? true) { mark = "?" }
        else if info?.lastError != nil { mark = "⚠︎" }
        else if info?.lastSync != nil { mark = "✓" }
        else { mark = "○" }
        return "\(mark)  \(pair.displayName)"
    }
}

struct SettingsView: View {
    @EnvironmentObject private var controller: SyncController
    @State private var draft = AppConfig()
    @State private var editingPair: SyncPair?
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginItemError: String?

    var body: some View {
        Form {
            Section("Google-Zugang") {
                TextField("OAuth-Client-ID", text: $draft.clientId)
                SecureField("OAuth-Client-Secret", text: $draft.clientSecret)
                HStack {
                    Text(controller.needsWriteAccess ? "Nur Lesezugriff – bitte neu anmelden"
                         : controller.signedIn ? "Angemeldet" : "Nicht angemeldet")
                        .foregroundStyle(controller.needsWriteAccess ? .orange : controller.signedIn ? .green : .secondary)
                    Spacer()
                    if controller.needsWriteAccess {
                        Button("Neu anmelden") { Task { await controller.signIn() } }
                    } else if controller.signedIn {
                        Button("Abmelden") { controller.signOut() }
                    } else {
                        Button("Bei Google anmelden") {
                            controller.save(draft)
                            Task { await controller.signIn() }
                        }
                        .disabled(draft.clientId.isEmpty || draft.clientSecret.isEmpty)
                    }
                }
            }

            Section {
                ForEach($draft.pairs) { $pair in
                    HStack(alignment: .top) {
                        Toggle("", isOn: $pair.enabled).labelsHidden()
                            .help("Pausieren / fortsetzen")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pair.remoteFolderName ?? pair.remoteFolderId).lineLimit(1).truncationMode(.head)
                            Text("↔ \(pair.localPath)").font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.head)
                            Text("Drive prüfen: \(SyncPair.intervalLabel(pair.effectiveInterval(default: draft.intervalMinutes)))"
                                 + (pair.intervalMinutes == nil ? " (Standard)" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .opacity(pair.enabled ? 1 : 0.5)
                        Spacer()
                        Button("Ändern …") { editingPair = pair }
                        Button(role: .destructive) {
                            draft.pairs.removeAll { $0.id == pair.id }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Paar entfernen (Dateien bleiben überall erhalten)")
                    }
                }
                Button("Ordnerpaar hinzufügen …") {
                    editingPair = SyncPair(remoteFolderId: "", localPath: "")
                }
                .disabled(!controller.signedIn)
            } header: {
                Text("Ordnerpaare (Drive ↔ Mac)")
            } footer: {
                Text("Ein Paar entfernen beendet nur den Abgleich – es wird nichts gelöscht.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("Allgemein") {
                Stepper("Standard: Drive alle \(draft.intervalMinutes) Minuten prüfen", value: $draft.intervalMinutes, in: 5...240, step: 5)
                Toggle("Beim Anmelden am Mac starten", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let loginItemError {
                    Text(loginItemError).foregroundStyle(.red).font(.caption)
                }
            }

            if let error = controller.lastError {
                Section("Letzter Fehler") {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    ProgressLine(progress: controller.progress, fallback: controller.status)
                    Spacer()
                    if controller.isSyncing {
                        Button("Abgleich abbrechen") { controller.cancelSync() }
                    }
                    Button("Speichern") {
                        controller.save(draft)
                        controller.sync()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft == controller.config)
                }
                if controller.isSyncing {
                    Text("Es läuft gerade ein Abgleich. Gespeicherte Änderungen gelten ab dem nächsten Durchlauf, der direkt danach startet.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 620)
        .onAppear { draft = controller.config }
        .sheet(item: $editingPair) { pair in
            PairEditor(pair: pair, config: draft) { updated in
                if let index = draft.pairs.firstIndex(where: { $0.id == updated.id }) {
                    draft.pairs[index] = updated
                } else {
                    draft.pairs.append(updated)
                }
            }
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginItemError = nil
        } catch {
            loginItemError = "Autostart nicht geändert: \(error.localizedDescription)"
        }
    }
}

/// Live per-file progress; observes only `SyncProgress`, so it can update often.
struct ProgressLine: View {
    @ObservedObject var progress: SyncProgress
    let fallback: String

    var body: some View {
        Text(progress.text.isEmpty ? fallback : progress.text)
            .foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
    }
}

/// Choose the Drive folder and the local folder of one pair.
struct PairEditor: View {
    @State var pair: SyncPair
    let config: AppConfig
    let onSave: (SyncPair) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var showDrivePicker = false

    private var problem: String? {
        if pair.remoteFolderId.isEmpty { return "Bitte einen Drive-Ordner wählen." }
        if pair.localPath.isEmpty { return "Bitte einen lokalen Ordner wählen." }
        return config.conflict(for: pair)
    }

    var body: some View {
        Form {
            LabeledContent("Drive-Ordner") {
                HStack {
                    Text(pair.remoteFolderName ?? (pair.remoteFolderId.isEmpty ? "–" : pair.remoteFolderId))
                        .lineLimit(1).truncationMode(.head)
                    Button("Wählen …") { showDrivePicker = true }
                }
            }
            LabeledContent("Lokaler Ordner") {
                HStack {
                    Text(pair.localPath.isEmpty ? "–" : pair.localPath).lineLimit(1).truncationMode(.head)
                    Button("Wählen …", action: chooseLocalFolder)
                }
            }
            Picker("Drive prüfen", selection: $pair.intervalMinutes) {
                Text("Standard (\(SyncPair.intervalLabel(config.intervalMinutes)))").tag(Int?.none)
                ForEach([5, 15, 30, 60, 240], id: \.self) { minutes in
                    Text(SyncPair.intervalLabel(minutes)).tag(Int?(minutes))
                }
                Text("Nur manuell").tag(Int?(0))
            }
            Text("Lokale Änderungen werden unabhängig davon etwa 10 Sekunden nach dem Speichern abgeglichen – außer bei „Nur manuell“ nicht automatisch nach Drive geprüft.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Tipp: Für einen Drive-Ordner, der neu abgeglichen wird, am besten einen neuen, leeren lokalen Ordner wählen.")
                .font(.caption).foregroundStyle(.secondary)
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Abbrechen") { dismiss() }
                Spacer()
                Button("Übernehmen") {
                    onSave(pair)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(problem != nil)
            }
        }
        .formStyle(.grouped)
        .frame(width: 560)
        .sheet(isPresented: $showDrivePicker) {
            DriveFolderPicker(config: config) { id, displayPath in
                pair.remoteFolderId = id
                pair.remoteFolderName = displayPath
            }
        }
    }

    private func chooseLocalFolder() {
        // Menu bar apps are not frontmost by default; without this the panel opens behind other windows.
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Auswählen"
        if !pair.localPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: pair.localPath).deletingLastPathComponent()
        }
        if panel.runModal() == .OK, let url = panel.url { pair.localPath = url.path }
    }
}
