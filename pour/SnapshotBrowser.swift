import SwiftUI

private nonisolated struct SnapshotItem: Identifiable, Sendable {
    let path: String
    let folder: Bool
    var id: String { path }

    static func list(root: URL, folder: String, search: String) throws -> [Self] {
        let directory = root.appendingPathComponent(folder, isDirectory: true)
        guard directory.resolvingSymlinksInPath().standardizedFileURL.path == directory.standardizedFileURL.path,
              try directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
            throw FormError("Не удалось открыть папку снимка.")
        }
        var result: [Self] = []
        var pending = [directory]
        while let next = pending.popLast() {
            try Task.checkCancellation()
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
            let children = try FileManager.default.contentsOfDirectory(at: next, includingPropertiesForKeys: Array(keys),
                                                                      options: [])
            for child in children {
                let values = try child.resourceValues(forKeys: keys)
                guard values.isSymbolicLink != true, values.isDirectory == true || values.isRegularFile == true else { continue }
                let relative = child.pathComponents.dropFirst(root.pathComponents.count).joined(separator: "/")
                if search.isEmpty || relative.localizedCaseInsensitiveContains(search) {
                    result.append(Self(path: relative, folder: values.isDirectory == true))
                }
                if !search.isEmpty && values.isDirectory == true { pending.append(child) }
            }
        }
        return result.sorted {
            if $0.folder != $1.folder { return $0.folder }
            return $0.path.localizedStandardCompare($1.path) == .orderedAscending
        }
    }
}

struct SnapshotBrowser: View {
    let root: URL
    let changed: Set<String>
    let open: (String) -> Void
    @State private var folder = ""
    @State private var search = ""
    @State private var items: [SnapshotItem] = []
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Button {
                    search = ""
                    folder = folder.split(separator: "/").dropLast().joined(separator: "/")
                } label: { Image(systemName: "chevron.backward") }
                .buttonStyle(PourButtonStyle(.icon))
                .accessibilityLabel("На папку выше")
                .disabled(folder.isEmpty)

                Text(folder.isEmpty ? "project/" : folder + "/")
                    .lineLimit(1).truncationMode(.head)
                    .help("project/" + folder)
            }
            .padding(.horizontal, 7)

            TextField("Поиск по имени или пути", text: $search)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 10)

            if let problem {
                Text(problem).foregroundStyle(.orange).padding(.horizontal, 10)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(items) { item in
                        Button {
                            if item.folder { search = ""; folder = item.path }
                            else { open(item.path) }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: item.folder ? "folder" : "doc")
                                    .foregroundStyle(PourStyle.secondary)
                                Text(search.isEmpty ? (item.path as NSString).lastPathComponent : item.path)
                                    .lineLimit(2).truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                if changed.contains(item.path) { Image(systemName: "pencil") }
                            }
                        }
                        .buttonStyle(PourButtonStyle(.row))
                        .help(item.path)
                    }
                }.padding(.horizontal, 7)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: [folder, search]) {
            items = []
            problem = nil
            let job = Task.detached(priority: .userInitiated) { [folder, search, root] in
                try SnapshotItem.list(root: root, folder: folder, search: search)
            }
            do {
                let found = try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
                if !Task.isCancelled { items = found }
            } catch { if !Task.isCancelled { problem = error.localizedDescription } }
        }
    }
}
