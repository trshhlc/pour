import SwiftUI

nonisolated struct SnapshotItem: Identifiable, Sendable {
    let path: String
    let folder: Bool
    var remote = false
    var id: String { path }

    static func serverListing(_ response: String, folder: String) throws -> [Self] {
        guard response.isEmpty || response.last == "\0" else { throw FormError("Неполный список файлов сервера.") }
        return try response.split(separator: "\0").compactMap { row in
            guard row.first == "d" || row.first == "f" else { throw FormError("Не удалось прочитать список файлов сервера.") }
            let name = String(row.dropFirst())
            let path = folder.isEmpty ? name : folder + "/" + name
            guard !name.contains("/"), (try? ProjectBrowser.relativeComponents(path)) != nil,
                  !path.hasPrefix("-"), !name.contains("\u{fffd}") else { return nil }
            return Self(path: path, folder: row.first == "d", remote: true)
        }
    }

    static func ordered(_ lhs: Self, _ rhs: Self) -> Bool {
        if lhs.folder != rhs.folder { return lhs.folder }
        return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
    }

    static func list(root: URL, folder: String, search: String) throws -> [Self] {
        let directory = root.appendingPathComponent(folder, isDirectory: true)
        if !FileManager.default.fileExists(atPath: directory.path) { return [] }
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
        return result.sorted(by: ordered)
    }
}

struct SnapshotBrowser: View {
    let root: URL
    let changed: Set<String>
    let prepared: Set<String>
    let loadServer: (String) async throws -> [SnapshotItem]
    let open: (String, Bool) -> Void
    @State private var listings: [String: [SnapshotItem]] = [:]
    @State private var serverProblem: String?
    @State private var loading = false
    @State private var retry = 0
    @State private var folder = ""
    @State private var search = ""
    @State private var items: [SnapshotItem] = []
    @State private var problem: String?

    private var displayed: [SnapshotItem] {
        let local = Set(items.map(\.path))
        let remote = (listings[folder] ?? []).filter {
            !local.contains($0.path) && (search.isEmpty || $0.path.localizedCaseInsensitiveContains(search))
        }
        return (items + remote).sorted(by: SnapshotItem.ordered)
    }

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
                Text(problem).foregroundStyle(PourColor.orange.color).padding(.horizontal, 10)
            }
            if loading {
                ProgressView("Читаю имена с сервера…").controlSize(.mini)
                    .padding(.horizontal, 10)
            } else if let serverProblem {
                Button("Повторить загрузку имён") { retry += 1 }
                    .help(serverProblem).padding(.horizontal, 7)
                Text(serverProblem).foregroundStyle(PourColor.orange.color).lineLimit(2)
                    .help(serverProblem).padding(.horizontal, 10)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(displayed) { item in
                        Button {
                            if item.folder { search = ""; folder = item.path }
                            else { open(item.path, item.remote && !prepared.contains(item.path)) }
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: item.folder ? "folder" : "doc")
                                    .foregroundStyle(PourStyle.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(search.isEmpty ? (item.path as NSString).lastPathComponent : item.path)
                                        .lineLimit(2).truncationMode(.middle)
                                    if item.remote && !prepared.contains(item.path) {
                                        Text("На сервере").font(.caption).foregroundStyle(PourStyle.secondary)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                if changed.contains(item.path) { Image(systemName: "pencil") }
                            }
                        }
                        .buttonStyle(PourButtonStyle(.row))
                        .help(item.remote ? item.path + " · На сервере" : item.path)
                    }
                }.padding(.horizontal, 7)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .task(id: [folder, String(retry)]) {
            let requested = folder
            serverProblem = nil
            loading = listings[requested] == nil
            guard loading else { return }
            do {
                let entries = try await loadServer(requested)
                if !Task.isCancelled { listings[requested] = entries }
            } catch { if !Task.isCancelled { serverProblem = error.localizedDescription } }
            if !Task.isCancelled { loading = false }
        }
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
