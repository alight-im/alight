import DocKit

/// DocKit conversion of `ST-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-008 — A terminal symbolic link is followed only when the starting Node carries Traverse, even…", path: "tarwin/decisions/st/st-008-a-terminal-symbolic-link-is-followed-only-when-70a03a8a")
enum DecisionST008ATerminalSymbolicLinkIsFollowed70A03A8A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A terminal symbolic link is followed only when the starting Node carries Traverse, even when the target happens to remain in the same directory. Intermediate descents already require Traverse. This is stricter than name-only lookup of a direct child and does not expose a symlink Node as a traversal primitive.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §20.4 requires links to resolve inside the authorized Node but does not classify whether expanding a terminal link is descent. Because a target can enter a subdirectory or use `..`, treating expansion as traversal is the safest first rule; it cannot enlarge authority, and the confined resolver still implements the required relative-link behavior for holders of Traverse.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1366, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
