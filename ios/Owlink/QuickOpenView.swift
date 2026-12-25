import SwiftUI
import CedricCore

/// File › Open Quickly, as a sheet: the open Markdown document's headings
/// (`#` in the query, or the only list when no folder can be read) and the
/// files under a folder this app can list. The index is built when the
/// sheet opens. There is no folder sidebar and no live watcher.
struct QuickOpenView: View {
    let headings: [MarkdownOutline.Heading]
    /// Finds a folder `FileIndex` can list. Nil: files stay unavailable.
    let findRoot: () async -> URL?
    var onHeading: (MarkdownOutline.Heading) -> Void
    /// The file, and the folder it was listed in.
    var onFile: (URL, URL) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var root: URL?
    @State private var looking = true
    @State private var query = ""
    @State private var match: FileMatchIndex?
    @State private var truncated = false
    @State private var indexing = false

    var body: some View {
        NavigationStack {
            List {
                switch QuickOpen.parseWithoutMenu(query, canListFiles: looking || root != nil) {
                case .commands:
                    Text(String(localized: "Menu commands are on the Mac. Type # to search this document’s headings."))
                        .foregroundStyle(.secondary)
                case .headings(let q):
                    headingRows(q)
                    if root == nil && !looking {
                        Text(String(localized: "Only this document’s headings are listed: Owlink can’t list a folder for this file. Open the folder from the preview to find files."))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                case .files(let q):
                    fileRows(q)
                }
            }
            .accessibilityIdentifier("quickopen.list")
            .navigationTitle(String(localized: "Open Quickly"))
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, prompt: Text(String(localized: "File or # heading")))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done")) { dismiss() }
                }
            }
        }
        .task { await indexFolder() }
    }

    @ViewBuilder private func headingRows(_ q: String) -> some View {
        if headings.isEmpty {
            Text(String(localized: "No headings in this document."))
                .foregroundStyle(.secondary)
        } else {
            let ranked = QuickOpen.rankHeadings(headings, query: q).prefix(QuickOpen.shownLimit)
            ForEach(Array(ranked), id: \.self) { i in
                let h = headings[i]
                Button {
                    onHeading(h)
                } label: {
                    HStack {
                        Text(h.title.isEmpty ? String(localized: "Heading") : h.title)
                            .lineLimit(1)
                            .padding(.leading, CGFloat(max(0, h.level - 1)) * 12)
                        Spacer()
                        Text("\(h.line + 1)")
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                .accessibilityIdentifier("quickopen.heading")
            }
        }
    }

    @ViewBuilder private func fileRows(_ q: String) -> some View {
        if (looking || indexing) && match == nil {
            HStack {
                ProgressView()
                Text(String(localized: "Reading the folder…"))
                    .foregroundStyle(.secondary)
            }
        } else if let match {
            let hits = match.rank(q) { contained($0, match) }
            if hits.isEmpty {
                Text(String(localized: "No matching files."))
                    .foregroundStyle(.secondary)
            }
            ForEach(hits, id: \.self) { i in
                let path = match.paths[i]
                Button {
                    if let root, let file = containedFile(path) { onFile(file, root) }
                } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(match.name(i)).lineLimit(1)
                        if path.contains("/") {
                            Text(path).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                }
                .accessibilityIdentifier("quickopen.file")
            }
            if truncated {
                Text(String(localized: "The folder has more files than Open Quickly lists."))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// `paths[i]`, when its resolved path is a file under `root`.
    private func contained(_ i: Int, _ match: FileMatchIndex) -> Bool {
        containedFile(match.paths[i]) != nil
    }

    /// The file to open, or nil when the path leaves the folder (a symlink
    /// out, a directory, a missing file). Same containment as a preview link.
    private func containedFile(_ path: String) -> URL? {
        guard let root else { return nil }
        return QuickOpen.containedFile(root.appendingPathComponent(path), under: root)
    }

    private func indexFolder() async {
        root = await findRoot()
        looking = false
        guard let root else { return }
        indexing = true
        let built = await Task.detached(priority: .userInitiated) {
            FileIndex.build(root: root, showHidden: false)
        }.value
        guard !Task.isCancelled else { return }
        match = FileMatchIndex(paths: built.paths)
        truncated = built.truncated
        indexing = false
    }
}
