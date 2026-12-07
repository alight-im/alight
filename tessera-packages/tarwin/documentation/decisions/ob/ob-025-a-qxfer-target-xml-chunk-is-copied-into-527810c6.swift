import DocKit

/// DocKit conversion of `OB-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-025 — A qXfer target-XML chunk is copied into a fixed 256-byte inline scratch buffer before…", path: "tarwin/decisions/ob/ob-025-a-qxfer-target-xml-chunk-is-copied-into-527810c6")
enum DecisionOB025AQxferTargetXmlChunkIs527810C6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A qXfer target-XML chunk is copied into a fixed 256-byte inline scratch buffer before the reply frame is emitted, so no XML byte is reread after `$` and no accessor failure can produce a torn partial packet. The debugger serves smaller valid chunks rather than holding a larger buffer on a kernel stack.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 28.5 requires the GDB remote stub but does not define failure behavior while streaming the architecture description. Once `$` and the chunk prefix are emitted, discovering a missing byte leaves no protocol-valid way to abort the packet. Copy-then-send preserves all-or-nothing framing for an unstable or translation-backed accessor while retaining fixed bounded storage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 415, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
