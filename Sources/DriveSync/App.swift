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
                    print("Signed in.")
                case "--sync-once":
                    for pair in config.pairs where pair.enabled {
                        let summary = try await SyncEngine(config: config, pair: pair).run()
                        print("\(pair.displayName): \(summary.text)")
                        summary.errors.forEach { print("  \($0)") }
                        summary.pending.forEach { print("  pending: \($0.kind.rawValue) \($0.path)") }
                        if !summary.errors.isEmpty { exitCode = 2 }
                    }
                default:
                    print("Usage: DriveSync [--sign-in | --sync-once]")
                    exitCode = 64
                }
            } catch {
                print("Error: \(error.localizedDescription)")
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
            Button("\(controller.pending.count) decision(s) pending …") { DecisionWindow.show(controller) }
        }
        if controller.needsWriteAccess {
            Text("DriveSync needs write access to upload.")
            Button("Sign in to Google again") { Task { await controller.signIn() } }
        }
        Divider()
        ForEach(controller.config.pairs) { pair in
            Menu(title(for: pair)) {
                let info = controller.pairStatus[pair.id]
                Text(info?.text ?? "Not synced yet")
                if let date = info?.lastSync {
                    Text("Last sync: \(date.formatted(date: .abbreviated, time: .shortened))")
                }
                if let error = info?.lastError { Text("⚠︎ \(error)") }
                Text("Check Drive: \(SyncPair.intervalLabel(pair.effectiveInterval(default: controller.config.intervalMinutes)))")
                Divider()
                Button("Sync now") { controller.sync(pairIds: [pair.id]) }
                    .disabled(controller.runningPairId == pair.id || controller.queuedPairIds.contains(pair.id))
                Button("Open folder") { NSWorkspace.shared.open(URL(fileURLWithPath: pair.localPath)) }
                Button("Open log") { NSWorkspace.shared.open(Paths.log(for: pair)) }
                    .disabled(!FileManager.default.fileExists(atPath: Paths.log(for: pair).path))
            }
        }
        Divider()
        Button("Sync all") { controller.sync() }
        if controller.isSyncing {
            Button("Cancel sync") { controller.cancelSync() }
        }
        Divider()
        Button("Open app log") { NSWorkspace.shared.open(Paths.log) }
        Button("Open backups") {
            try? FileManager.default.createDirectory(at: Paths.backups, withIntermediateDirectories: true)
            NSWorkspace.shared.open(Paths.backups)
        }
        Button("Settings …") {
            openWindow(id: "settings")
            NSApp.activate(ignoringOtherApps: true)
        }
        Divider()
        Button("Quit DriveSync") { NSApp.terminate(nil) }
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
            Section("Google access") {
                TextField("OAuth client ID", text: $draft.clientId)
                SecureField("OAuth client secret", text: $draft.clientSecret)
                HStack {
                    Text(controller.needsWriteAccess ? "Read-only access – please sign in again"
                         : controller.signedIn ? "Signed in" : "Not signed in")
                        .foregroundStyle(controller.needsWriteAccess ? .orange : controller.signedIn ? .green : .secondary)
                    Spacer()
                    if controller.needsWriteAccess {
                        Button("Sign in again") { Task { await controller.signIn() } }
                    } else if controller.signedIn {
                        Button("Sign out") { controller.signOut() }
                    } else {
                        Button("Sign in with Google") {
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
                            .help("Pause / resume")
                        VStack(alignment: .leading, spacing: 2) {
                            Text(pair.remoteFolderName ?? pair.remoteFolderId).lineLimit(1).truncationMode(.head)
                            Text("↔ \(pair.localPath)").font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.head)
                            Text("Check Drive: \(SyncPair.intervalLabel(pair.effectiveInterval(default: draft.intervalMinutes)))"
                                 + (pair.intervalMinutes == nil ? " (default)" : ""))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .opacity(pair.enabled ? 1 : 0.5)
                        Spacer()
                        Button("Edit …") { editingPair = pair }
                        Button(role: .destructive) {
                            draft.pairs.removeAll { $0.id == pair.id }
                        } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .help("Remove pair (files are kept on both sides)")
                    }
                }
                Button("Add folder pair …") {
                    editingPair = SyncPair(remoteFolderId: "", localPath: "")
                }
                .disabled(!controller.signedIn)
            } header: {
                Text("Folder pairs (Drive ↔ Mac)")
            } footer: {
                Text("Removing a pair only stops syncing it – nothing is deleted.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            Section("General") {
                Stepper("Default: check Drive every \(draft.intervalMinutes) minutes", value: $draft.intervalMinutes, in: 5...240, step: 5)
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in setLaunchAtLogin(enabled) }
                if let loginItemError {
                    Text(loginItemError).foregroundStyle(.red).font(.caption)
                }
            }

            if let error = controller.lastError {
                Section("Last error") {
                    Text(error).foregroundStyle(.red).textSelection(.enabled)
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    ProgressLine(progress: controller.progress, fallback: controller.status)
                    Spacer()
                    if controller.isSyncing {
                        Button("Cancel sync") { controller.cancelSync() }
                    }
                    Button("Save") {
                        controller.save(draft)
                        controller.sync()
                    }
                    .keyboardShortcut(.defaultAction)
                    .disabled(draft == controller.config)
                }
                if controller.isSyncing {
                    Text("A sync is running. Saved changes apply from the next run, which starts right after it.")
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
            loginItemError = "Launch at login not changed: \(error.localizedDescription)"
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
        if pair.remoteFolderId.isEmpty { return "Please choose a Drive folder." }
        if pair.localPath.isEmpty { return "Please choose a local folder." }
        return config.conflict(for: pair)
    }

    var body: some View {
        Form {
            LabeledContent("Drive folder") {
                HStack {
                    Text(pair.remoteFolderName ?? (pair.remoteFolderId.isEmpty ? "–" : pair.remoteFolderId))
                        .lineLimit(1).truncationMode(.head)
                    Button("Choose …") { showDrivePicker = true }
                }
            }
            LabeledContent("Local folder") {
                HStack {
                    Text(pair.localPath.isEmpty ? "–" : pair.localPath).lineLimit(1).truncationMode(.head)
                    Button("Choose …", action: chooseLocalFolder)
                }
            }
            Picker("Check Drive", selection: $pair.intervalMinutes) {
                Text("Default (\(SyncPair.intervalLabel(config.intervalMinutes)))").tag(Int?.none)
                ForEach([5, 15, 30, 60, 240], id: \.self) { minutes in
                    Text(SyncPair.intervalLabel(minutes)).tag(Int?(minutes))
                }
                Text("Manual only").tag(Int?(0))
            }
            Text("Local changes are synced about 10 seconds after saving regardless. With “Manual only”, Drive is not checked automatically.")
                .font(.caption).foregroundStyle(.secondary)
            Text("Tip: for a Drive folder that is synced for the first time, best choose a new, empty local folder.")
                .font(.caption).foregroundStyle(.secondary)
            if let problem {
                Text(problem).font(.caption).foregroundStyle(.orange)
            }
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Apply") {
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
        panel.prompt = "Choose"
        if !pair.localPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: pair.localPath).deletingLastPathComponent()
        }
        if panel.runModal() == .OK, let url = panel.url { pair.localPath = url.path }
    }
}
