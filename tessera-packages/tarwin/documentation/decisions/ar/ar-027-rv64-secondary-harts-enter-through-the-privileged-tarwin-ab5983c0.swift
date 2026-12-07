import DocKit

/// DocKit conversion of `AR-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-027 — rv64 secondary harts enter through the privileged tarwin_rv64_secondary_entry veneer…", path: "tarwin/decisions/ar/ar-027-rv64-secondary-harts-enter-through-the-privileged-tarwin-ab5983c0")
enum DecisionAR027Rv64SecondaryHartsEnterThroughTheAB5983C0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 secondary harts enter through the privileged `tarwin_rv64_secondary_entry` veneer, whose SBI HSM opaque value is the physical address of one 64-byte-aligned five-qword boot block: kernel secondary-root satp value, kernel-virtual boot stack top, kernel-virtual per-CPU base, kernel-virtual noreturn bootstrap entry, and the expected uniform vlenb (zero defers the check). The secondary root identity-maps the veneer and boot-block pages; every other mapping is the kernel higher half. The veneer enables eager FS/VS and user-mode senvcfg LPE|SSE before any kernel code, validates the block under bare translation, switches satp with exactly one fence, and finishes in a register-only tail ending in the virtual bootstrap jump.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.7 requires SBI HSM secondary starts with security features enabled before any other kernel code but does not define how a bare-translation hart reaches a higher-half kernel. Every field the tail needs must cross the translation switch in registers, because instruction fetches between the satp write and the virtual jump can only resolve through the identity map; loading them beforehand removes any dependence on how much of the block remains fetchable. Requiring the identity map in the composition root is the architectural mechanism every production kernel uses for this transition, and vlenb uniformity evidence at the veneer keeps heterogeneous vector machines terminal before SMP publication.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1424, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
