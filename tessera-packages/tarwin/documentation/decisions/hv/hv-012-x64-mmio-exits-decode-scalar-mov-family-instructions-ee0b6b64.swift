import DocKit

/// DocKit conversion of `HV-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-012 — x64 MMIO exits decode scalar MOV-family instructions only from the stopped vCPU's exact…", path: "tarwin/decisions/hv/hv-012-x64-mmio-exits-decode-scalar-mov-family-instructions-ee0b6b64")
enum DecisionHV012X64MmioExitsDecodeScalarMovEE0B6B64 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 MMIO exits decode scalar MOV-family instructions only from the stopped vCPU's exact faulting instruction bytes, bounded by the architectural 15-byte maximum and required to consume exactly the hardware-reported instruction length. The fault qualification supplies direction and the guest-physical address; decoding consumes ModRM/SIB/displacement bytes for 16/32/64-bit addressing and moffs forms, immediate MOV stores, MOVZX/MOVSX/MOVSXD input/output widths, and legacy high-byte lanes only when the register operand is truly byte-sized. Unaligned scalar accesses remain representable. A store exit carries immediate bits or the source register's exact low-width lane; load completion applies architectural byte/word writeback preservation or 32/64-bit extension. LOCK and read-modify-write instructions are rejected rather than split into falsely independent MMIO effects.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.3 requires x64 MMIO width, direction, data and target register to be decoded by the kernel but does not define how multi-effect x86 instructions fit one exit tuple. The scalar MOV family is the exact single-access subset that the tuple can represent without inventing ordering or hidden writes. Exact instruction-length equality prevents trailing bytes from being reinterpreted as a second instruction, while bounded prefix/ModRM consumption keeps decode cost independent of guest history. Rejecting contradictory or multi-effect encodings preserves a fail-closed architectural exception boundary instead of corrupting device ownership.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1204, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
