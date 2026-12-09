import AppKit
import SwiftUI

/// Window listing everything DriveSync will not do without asking.
@MainActor
enum DecisionWindow {
    private static var window: NSWindow?

    static func show(_ controller: SyncController) {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: DecisionView(controller: controller)))
            window.title = "DriveSync – Please decide"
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
        Group(kind: .deleteInDrive, title: "Deleted on the Mac",
              approve: "Confirm: delete in Drive too (backup first)",
              reject: "Reject: restore from Drive"),
        Group(kind: .deleteOnMac, title: "Deleted in Drive",
              approve: "Confirm: delete on the Mac too (backup first)",
              reject: "Reject: upload to Drive again"),
        Group(kind: .upload, title: "New on the Mac, not in Drive yet",
              approve: "Confirm: upload to Drive",
              reject: "Reject: keep on the Mac only, don’t ask again"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("DriveSync only makes these changes with your approval.")
                .font(.headline)
            Text("Select items and click “Confirm” or “Reject”. Anything left undecided is shown again next time. Before deleting or overwriting anything, DriveSync makes a backup (menu → Open backups).")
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
                Button(allSelected ? "Select none" : "Select all") {
                    selected = allSelected ? [] : Set(controller.pending.map(\.id))
                }
                Spacer()
                if controller.isSyncing { ProgressView().controlSize(.small) }
                Button("Reject") { resolve(approve: [], reject: selected) }
                    .disabled(selected.isEmpty)
                Button("Confirm") { resolve(approve: selected, reject: []) }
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
