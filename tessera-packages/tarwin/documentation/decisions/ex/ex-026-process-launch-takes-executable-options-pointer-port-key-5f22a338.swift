import DocKit

/// DocKit conversion of `EX-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-026 — Process.launch takes (executable, options pointer, port, key).", path: "tarwin/decisions/ex/ex-026-process-launch-takes-executable-options-pointer-port-key-5f22a338")
enum DecisionEX026ProcessLaunchTakesExecutableOptionsPointer5F22A338 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Process.launch` takes (executable, options pointer, port, key). Parent startup entries are capped at 256: the spec does not bound the list, and an unbounded copy is an amplification channel. The boundary resolves the executable and port before any user copy (§9.3.2), re-validates the job handle from the copied options, and validates entry tags (1-2 minted by the Launcher, 15-4095 reserved) since entries are moved, not copied, at submission. The reserved options word must be zero.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes the structs and the brokering but not the wire shape, the entry cap, or who validates tags; moving tag validation to the boundary keeps handle consumption atomic with validation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 708, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
