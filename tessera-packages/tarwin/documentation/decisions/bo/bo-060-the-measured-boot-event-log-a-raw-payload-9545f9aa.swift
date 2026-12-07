import DocKit

/// DocKit conversion of `BO-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-060 — The measured-boot event log a raw payload hands over lies in memory the handed-off map…", path: "tarwin/decisions/bo/bo-060-the-measured-boot-event-log-a-raw-payload-9545f9aa")
enum DecisionBO060TheMeasuredBootEventLogA9545F9AA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The measured-boot event log a raw payload hands over lies in memory the handed-off map marks reserved: the payload adds the log's page to the device tree's reservations before composing the map.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 hands the kernel the event log's address, and the kernel-side reader (`readHandoff`) accepts a block only when the log lies in reserved or firmware-table memory. The payload allocated the log from its own working memory, which the map reports as free, so the kernel refused the block; again found by the first run that reached kernel entry.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1747, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
