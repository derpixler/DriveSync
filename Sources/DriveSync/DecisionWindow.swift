import AppKit
import SwiftUI

/// Window listing everything DriveSync will not do without asking.
@MainActor
enum DecisionWindow {
    private static var window: NSWindow?

    static func show(_ controller: SyncController) {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: DecisionView(controller: controller)))
            window.title = "DriveSync – Bitte entscheiden"
            window.styleMask.insert(.resizable)
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    static func close() { window?.close() }
}

private struct DecisionView: View {
    @ObservedObject var controller: SyncController
    @State private var selected: Set<String> = []

    private struct Group {
        let kind: PendingDecision.Kind
        let title: String
        let approve: String
        let reject: String
    }

    private let groups = [
        Group(kind: .deleteInDrive, title: "Auf dem Mac gelöscht",
              approve: "Bestätigen: auch in Drive löschen (vorher Backup)",
              reject: "Ablehnen: aus Drive wiederherstellen"),
        Group(kind: .deleteOnMac, title: "In Drive gelöscht",
              approve: "Bestätigen: auch auf dem Mac löschen (vorher Backup)",
              reject: "Ablehnen: wieder nach Drive hochladen"),
        Group(kind: .upload, title: "Neu auf dem Mac, noch nicht in Drive",
              approve: "Bestätigen: nach Drive hochladen",
              reject: "Ablehnen: nur auf dem Mac behalten, nicht mehr fragen"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Diese Änderungen führt DriveSync nur mit deiner Zustimmung aus.")
                .font(.headline)
            Text("Wähle Dateien aus und klicke auf „Bestätigen“ oder „Ablehnen“. Was du offen lässt, wird beim nächsten Mal wieder gezeigt. Vor jedem Löschen oder Überschreiben legt DriveSync ein Backup an (Menü → Backups öffnen).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            List {
                ForEach(groups, id: \.kind) { group in
                    let items = controller.pending.filter { $0.kind == group.kind }
                    if !items.isEmpty {
                        Section {
                            ForEach(items) { item in
                                Toggle(isOn: binding(for: item.id)) {
                                    VStack(alignment: .leading) {
                                        Text((item.path as NSString).lastPathComponent)
                                        Text("\(item.pairName): \(item.path)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        } header: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(group.title) (\(items.count))").font(.headline)
                                Text(group.approve).font(.caption)
                                Text(group.reject).font(.caption)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            }

            HStack {
                Button(allSelected ? "Keine auswählen" : "Alle auswählen") {
                    selected = allSelected ? [] : Set(controller.pending.map(\.id))
                }
                Spacer()
                if controller.isSyncing { ProgressView().controlSize(.small) }
                Button("Ablehnen") { resolve(approve: [], reject: selected) }
                    .disabled(selected.isEmpty)
                Button("Bestätigen") { resolve(approve: selected, reject: []) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(selected.isEmpty)
            }
        }
        .padding()
        .frame(minWidth: 620, minHeight: 420)
        .onChange(of: controller.pending) { _, pending in
            selected.formIntersection(pending.map(\.id))
        }
    }

    private var allSelected: Bool {
        !controller.pending.isEmpty && selected.count == controller.pending.count
    }

    private func binding(for id: String) -> Binding<Bool> {
        Binding(get: { selected.contains(id) },
                set: { if $0 { selected.insert(id) } else { selected.remove(id) } })
    }

    private func resolve(approve: Set<String>, reject: Set<String>) {
        selected = []
        controller.resolve(approve: approve, reject: reject)
    }
}
