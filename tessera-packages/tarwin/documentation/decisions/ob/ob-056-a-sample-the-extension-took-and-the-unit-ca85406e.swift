import DocKit

/// DocKit conversion of `OB-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-056 — A sample the extension took and the unit cannot deliver is counted in the unit's…", path: "tarwin/decisions/ob/ob-056-a-sample-the-extension-took-and-the-unit-ca85406e")
enum DecisionOB056ASampleTheExtensionTookAndCA85406E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A sample the extension took and the unit cannot deliver is counted in the unit's `lostSamples` and not as a session sample: an SPE record cut at the end of the buffer or without an instruction address, a buffer fault, the extension's own data-loss flag; a PEBS record that does not parse; an IBS sample whose address the CPU calls invalid or whose privilege level the session does not sample; and every record still undelivered when the session leaves the CPU.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A record's chain is walked from the interrupted context, which after a context switch is another thread's; delivering late would attribute callers to the wrong instruction. The count keeps the loss visible instead of silent.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 446, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
