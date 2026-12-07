import DocKit

/// DocKit conversion of `AH-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-004 — A device line delivered to the handler is in service (masked) until completeLine(line…", path: "tarwin/decisions/ah/ah-004-a-device-line-delivered-to-the-handler-is-ab5f04db")
enum DecisionAH004ADeviceLineDeliveredToTheAB5F04DB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A device line delivered to the handler is in service (masked) until `completeLine(line, sequence:)` names that delivery's sequence; a stale or repeated completion is refused. Edges arriving while disabled or in service latch once; a level line is delivered again after completion while asserted. A pending delivery whose line was disabled or rerouted before the CPU took it is dropped and counted as spurious.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.2: the interrupt is acknowledged and masked by the kernel and unmasked by `Interrupt.complete`. The sequence keeps a completion from a restarted driver from unmasking a later delivery.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2012, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
