import DocKit

/// DocKit conversion of `AR-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-041 — rv64 MMIO primitives operate only on naturally aligned canonical kernel-half virtual addresses.", path: "tarwin/decisions/ar/ar-041-rv64-mmio-primitives-operate-only-on-naturally-aligned-9f75cfc8")
enum DecisionAR041Rv64MmioPrimitivesOperateOnlyOn9F75CFC8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 MMIO primitives operate only on naturally aligned canonical kernel-half virtual addresses. Loads use `fence i, ir` after the scalar input access, stores use `fence w, o` before the scalar output access, and the explicit ordering primitive uses a full `fence iorw, iorw`; write completion or acknowledgment still requires the device-specific contract. One IMSIC interrupt is the 32-bit identity store at offset zero of the target supervisor interrupt file's already mapped page. Kernel IPI identity allocation and target-hart routing remain interrupt-composition policy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §18 requires AIA/IMSIC and §18.3 requires IPIs, while §19.3 requires I/O-memory attributes, but neither specifies how normal-memory ordering crosses into the rv64 I/O domain. The directional fences are the minimum architectural ordering boundary: input before following input/ordinary reads and ordinary writes before output. The prior indiscriminate I/O-only fence did not order descriptor memory publication into a doorbell, while a full fence on every register access would impose needless cost. Requiring an already mapped interrupt-file page keeps physical memory-layout translation in the memory composition where it belongs.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1726, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
