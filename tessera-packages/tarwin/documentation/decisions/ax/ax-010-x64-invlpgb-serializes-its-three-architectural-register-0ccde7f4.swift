import DocKit

/// DocKit conversion of `AX-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-010 — x64 INVLPGB serializes its three architectural register inputs explicitly: RAX is the…", path: "tarwin/decisions/ax/ax-010-x64-invlpgb-serializes-its-three-architectural-register-0ccde7f4")
enum DecisionAX010X64InvlpgbSerializesItsThreeArchitectural0CCDE7F4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 INVLPGB serializes its three architectural register inputs explicitly: RAX is the page-aligned canonical VA plus VA/PCID/ASID/global/final-only/nested flags, RCX is stride bit 31 plus the extra-page count, and RDX is PCID[11:0] at bits 27:16 with ASID zero in bits 15:0. The ASID match bit is always set and nonzero host ASIDs are outside the Tarwin serializer; INVLPGB remains optional evidence gated by CPUID, with TLBSYNC and migration exclusion owned by composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §18.3 requires INVLPGB/TLBSYNC use on x64 CPUs that support them. The instruction has implicit register operands rather than a memory descriptor, so without a fixed serializer each caller could encode count-off-by-one, PCID position or ASID scope differently; an unscoped broadcast could invalidate translations belonging to another ASID context.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1332, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
