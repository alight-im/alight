import DocKit

/// DocKit conversion of `ST-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-010 — TRFS v1 supports no-replace directory moves, and replace with an absent destination, by…", path: "tarwin/decisions/st/st-010-trfs-v1-supports-no-replace-directory-moves-and-e842fed7")
enum DecisionST010TrfsV1SupportsNoReplaceDirectoryE842FED7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS v1 supports no-replace directory moves, and replace with an absent destination, by publishing the source whiteout and destination entry in the same anchor transaction. The destination parent is first proved not to be the directory or one of its descendants through a bounded live-subtree scan. Replace/exchange of an existing directory remains unsupported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The format's rename rule explicitly covers files and links but is silent for directories, while LibTessera rename applies to namespace nodes generally. Directory entries use the same immutable record form, so the single-anchor publication already provides the required atomicity. Cycle prevention is mandatory because TRFS directories are a tree and later readers must not inherit a cyclic namespace; replacing a nonempty directory has no spec-defined atomic subtree disposition in v1.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1368, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
