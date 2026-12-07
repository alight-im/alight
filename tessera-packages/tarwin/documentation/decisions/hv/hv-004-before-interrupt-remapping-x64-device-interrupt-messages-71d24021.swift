import DocKit

/// DocKit conversion of `HV-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-004 — Before interrupt remapping, x64 device interrupt messages are accepted only in the…", path: "tarwin/decisions/hv/hv-004-before-interrupt-remapping-x64-device-interrupt-messages-71d24021")
enum DecisionHV004BeforeInterruptRemappingX64DeviceInterrupt71D24021 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Before interrupt remapping, x64 device interrupt messages are accepted only in the coherent edge-triggered fixed or lowest-priority xAPIC form: the 0xFEE address prefix, zero reserved address bits and upper half, vector 16–255, zero reserved data bits, and no level/trigger, SMI, NMI, INIT, startup or ExtINT encoding. Posted-interrupt storage is the architectural 64-byte descriptor (256 vector bits plus outstanding-notification bit); posting validates the vector and relies on caller-supplied atomic release-ordered RMW in private pinned memory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §23.4 requires local APICs with APICv or AVIC posted interrupts but does not restate the x64 message encoding. Accepting reserved or special-delivery encodings would make device input indistinguishable from control interrupts or malformed state. Refusal is the safe boundary until interrupt remapping supplies a translated message; the descriptor composition must own atomicity because losing the outstanding bit after setting the vector can drop the kick.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1197, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
