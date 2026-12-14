import Foundation

/// RED stub: the behaviour on main (the scrub in front of the importer), under the new names.
public enum RichCopyHTML {
    public static func make(markdown: String, vault: WikiVault?) -> String {
        sanitize(MarkdownExport.page(markdown: markdown, title: "x", vault: vault), documentFolder: vault?.documentFolder, root: vault?.root)
    }
    public static func sanitize(_ html: String, documentFolder: URL? = nil, root: URL? = nil) -> String { HTMLScrub.noScriptNoRemote(html) }
    static func isLocalPath(_ path: String) -> Bool { true }
}
