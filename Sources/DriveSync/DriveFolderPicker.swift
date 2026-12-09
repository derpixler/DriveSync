import SwiftUI

/// Browse the user's Drive and pick the folder to mirror.
struct DriveFolderPicker: View {
    struct Crumb: Hashable {
        let id: String
        let name: String
    }

    let config: AppConfig
    let onSelect: (_ id: String, _ displayPath: String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var path: [Crumb] = [Crumb(id: "root", name: "Meine Ablage")]
    @State private var folders: [DriveFile] = []
    @State private var isLoading = false
    @State private var error: String?

    private var current: Crumb { path[path.count - 1] }
    private var displayPath: String { path.map(\.name).joined(separator: " › ") }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button {
                    path.removeLast()
                } label: {
                    Image(systemName: "chevron.left")
                }
                .disabled(path.count == 1)
                Text(displayPath).font(.headline).lineLimit(1).truncationMode(.head)
            }

            List(folders, id: \.id) { folder in
                Button {
                    path.append(Crumb(id: folder.id, name: folder.name))
                } label: {
                    HStack {
                        Label(folder.name, systemImage: "folder")
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .overlay {
                if isLoading {
                    ProgressView()
                } else if let error {
                    Text(error).foregroundStyle(.red).padding()
                } else if folders.isEmpty {
                    Text("Keine Unterordner").foregroundStyle(.secondary)
                }
            }

            Text(path.count == 1
                 ? "„Meine Ablage“ wählen synchronisiert deinen kompletten Drive (ohne „Für mich freigegeben“)."
                 : "Tipp: Für einen anderen Drive-Ordner am besten auch einen neuen, leeren Zielordner wählen.")
                .font(.caption)
                .foregroundStyle(.secondary)

            HStack {
                Button("Abbrechen") { dismiss() }
                Spacer()
                Button("„\(current.name)“ synchronisieren") {
                    onSelect(current.id, displayPath)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding()
        .frame(width: 500, height: 460)
        .task(id: current) { await load() }
    }

    private func load() async {
        isLoading = true
        error = nil
        do {
            folders = try await DriveAPI(auth: OAuth(config: config))
                .children(of: current.id, foldersOnly: true)
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        } catch {
            folders = []
            self.error = error.localizedDescription
        }
        isLoading = false
    }
}
