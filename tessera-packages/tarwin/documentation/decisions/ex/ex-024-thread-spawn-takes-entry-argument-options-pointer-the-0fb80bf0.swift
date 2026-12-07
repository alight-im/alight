import DocKit

/// DocKit conversion of `EX-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-024 — Thread.spawn takes (entry, argument, options pointer).", path: "tarwin/decisions/ex/ex-024-thread-spawn-takes-entry-argument-options-pointer-the-0fb80bf0")
enum DecisionEX024ThreadSpawnTakesEntryArgumentOptions0FB80BF0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Thread.spawn` takes (entry, argument, options pointer). The 40-byte options struct is copied and validated synchronously (qos ≤ 5, only flag bit0, name ≤ 64 bytes in range) before the boundary runs; entry must be non-zero. NotEntitled maps to AccessDenied (4), matching the existing provider convention. `threadCreate`/`threadStart` numbers stay unimplemented: the spec exposes only the fused spawn, so the decomposed pair does not exist.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes the struct and semantics but not the syscall wire shape; the fused-vs-decomposed reading follows "if the spec does not say it, it does not exist".
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 706, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
