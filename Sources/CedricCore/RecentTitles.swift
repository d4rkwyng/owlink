import Foundation

/// The titles of File › Open Recent.
public enum RecentTitles {
    /// Each file's name; files that share a name get their folder too
    /// (`README.md — docs`), and as many folders above it as it takes to
    /// tell them apart. The command palette lists these titles as well, where
    /// two files of one name looked the same and counted as one (astra-428).
    public static func titles(_ urls: [URL]) -> [String] {
        let parts = urls.map { $0.standardizedFileURL.pathComponents.filter { $0 != "/" } }
        return parts.indices.map { i in
            let own = parts[i]
            guard let name = own.last else { return urls[i].lastPathComponent }
            let others = parts.indices.filter { $0 != i && parts[$0].last == name && parts[$0] != own }.map { parts[$0] }
            guard !others.isEmpty, own.count > 1 else { return name }
            var depth = 1
            while depth < own.count - 1, others.contains(where: { $0.suffix(depth + 1) == own.suffix(depth + 1) }) { depth += 1 }
            return name + " — " + own.suffix(depth + 1).dropLast().joined(separator: "/")
        }
    }
}
