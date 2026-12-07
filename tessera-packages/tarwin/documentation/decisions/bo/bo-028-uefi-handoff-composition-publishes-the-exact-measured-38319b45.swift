import DocKit

/// DocKit conversion of `BO-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-028 — UEFI handoff composition publishes the exact measured-kernel physical reservation as…", path: "tarwin/decisions/bo/bo-028-uefi-handoff-composition-publishes-the-exact-measured-38319b45")
enum DecisionBO028UefiHandoffCompositionPublishesTheExact38319B45 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        UEFI handoff composition publishes the exact measured-kernel physical reservation as Appendix A.1 reserved memory (type 1). The writer requires the reservation's base to equal the TBIB kernel physical base and requires the kernel, boot-set and boot-information allocations to be pairwise disjoint exact loader-owned extents. Because TBIB revision 1 carries no kernel length, the portable handoff reader additionally proves that a reserved descriptor covers the first 4 KiB at the kernel physical base; the kernel's own measured image geometry remains the authority for validating the rest.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.1 has no kernel-specific memory type, while §§6.2 and 7.6 make the randomized physical placement private kernel memory. Reserved is the only existing type that neither grants it to the allocator nor confuses it with the boot set or handoff block. The first-page reader check is the strongest portable structural proof available without extending the frozen wire layout; writer-side exact extents and the kernel's measured geometry close the remaining length validation gap.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 301, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
