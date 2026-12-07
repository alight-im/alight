import DocKit

/// DocKit conversion of `SE-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-002 — Verify the BLAKE3 tree proof for the exact page on every code page-in.", path: "tarwin/decisions/se/se-002-verify-the-blake3-tree-proof-for-the-exact-6f02456c")
enum DecisionSE002VerifyTheBlake3TreeProofFor6F02456C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Verify the BLAKE3 tree proof for the exact page on every code page-in. A mismatch invalidates the image permanently and terminates the process once; it is not retried or unloaded silently.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Caching an earlier verification cannot prove the page being faulted in, and a bad code page has no safe execution state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 500, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
