import DocKit

/// DocKit conversion of `HS-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-004 — The gate is a combined mach_msg send and receive on the task's kernel port, with a send-once reply right.", path: "tarwin/decisions/hs/hs-004-the-gate-is-a-combined-mach-msg-send-90a91a44")
enum DecisionHS004TheGateIsACombinedMach90A91A44 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The gate is a combined `mach_msg` send and receive on the task's kernel port, with a send-once reply right. Arguments and results use the register layout of Tarwin.md section 10.2 in the message body. A blocking call is answered when it completes; it holds no `tarwind` thread meanwhile.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 552, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
