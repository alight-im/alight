import DocKit

/// DocKit conversion of `OB-071` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-071 — The stub's serial transport is PolledSerial16550: a 16550-compatible port found by its…", path: "tarwin/decisions/ob/ob-071-the-stub-s-serial-transport-is-polledserial16550-a-3ca6103e")
enum DecisionOB071TheStubSSerialTransportIs3CA6103E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The stub's serial transport is `PolledSerial16550`: a 16550-compatible port found by its scratch register, interrupts off, 8N1 at the divisor the composition gives, FIFOs on, polled for a received byte and for room to send, with every wait bounded by the composition. Register access is the composition's (`DebugSerialRegisters`): port I/O, memory-mapped, or a PCI function's I/O BAR.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 names "a serial line"; with every processor stopped and interrupts off, only a polled driver can serve it. The 16550 is the serial port of the x64 platform, of QEMU's machines and of PCI serial cards; other UARTs are further conformances of the same protocol.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 461, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
