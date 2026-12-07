import DocKit

/// DocKit conversion of `OB-082` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-082 — The interrupt byte (0x03) outside a packet, while the machine runs, makes…", path: "tarwin/decisions/ob/ob-082-the-interrupt-byte-0x03-outside-a-packet-while-4f5ef291")
enum DecisionOB082TheInterruptByte0x03OutsideA4F5EF291 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The interrupt byte (0x03) outside a packet, while the machine runs, makes `DebugTransport.receive` return `interrupted`; the composition stops the machine and reports it with `machineStopped`. While the machine is stopped, or before a debugger is connected, the byte is ignored; inside a packet it is data.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The remote protocol defines the byte and gives it no reply of its own; the stop reply is the only answer, and it can be sent only once every processor is held.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 472, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
