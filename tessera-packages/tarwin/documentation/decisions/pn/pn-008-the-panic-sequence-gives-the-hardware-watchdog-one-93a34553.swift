import DocKit

/// DocKit conversion of `PN-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-008 — The panic sequence gives the hardware watchdog one last service before it starts and…", path: "tarwin/decisions/pn/pn-008-the-panic-sequence-gives-the-hardware-watchdog-one-93a34553")
enum DecisionPN008ThePanicSequenceGivesTheHardware93A34553 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The panic sequence gives the hardware watchdog one last service before it starts and never services it again.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The panic path may hang (storage, firmware); §30.2's guarantee that a kernel that stops scheduling is reset must cover the panic path too, while a full timeout is enough to write the record.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2772, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
