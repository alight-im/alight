import DocKit

/// DocKit conversion of `ST-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-009 — A same-directory, same-name replace or exchange is an atomic no-op success because the…", path: "tarwin/decisions/st/st-009-a-same-directory-same-name-replace-or-exchange-a8ab8600")
enum DecisionST009ASameDirectorySameNameReplaceA8AB8600 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A same-directory, same-name replace or exchange is an atomic no-op success because the namespace is already in the only possible final state; no-replace still fails because the destination is not absent. An exchange whose two distinct names resolve to one object is invalid. These operations do not publish a synthetic whiteout/entry pair.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS requires an absent destination for no-replace but does not define degenerate same-name replace/exchange. Their postconditions are already satisfied, so succeeding without an anchor write preserves atomicity and avoids a meaningless record pair; no-replace has a contrary normative requirement and cannot succeed. Distinct aliases of one object cannot exchange two inode IDs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1367, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
