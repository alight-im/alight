import DocKit

/// DocKit conversion of `BO-096` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-096 — Kernel boot-handoff completeness in TarwinBootOpts goes beyond TarwinBoot's byte…", path: "tarwin/decisions/bo/bo-096-kernel-boot-handoff-completeness-in-tarwinbootopts-goes-d2762871")
enum DecisionBO096KernelBootHandoffCompletenessInTarwinbootoptsD2762871 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel boot-handoff completeness in `TarwinBootOpts` goes beyond TarwinBoot's byte validation by requiring the architecture's exact §7.6 virtual position, page granularity and strictest measured load alignment, reserved memory continuously covering the whole exact measured kernel reservation (whether split at map boundaries or merged with memory already reserved), a nonzero entropy seed, coherent 4-byte-aligned framebuffer geometry that never overlaps usable memory (MMIO holes need no covering entry), any nonzero previous-panic-record address equal to the base of the panic-record memory extent, the event log inside the boot chain's reserved or firmware-owned kinds, all physical extents the block names pairwise disjoint, and no nonzero firmware-table address inside usable memory. The validator receives the measured kernel extent separately because TBIB revision 1 carries neither kernel length nor load alignment.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 6.6, 7.5 and 7.6 make the block the kernel's only boot authority but do not state how deeply the kernel re-proves it before trusting fields. These checks close the length gap BO-028 leaves to measured geometry and prevent malformed ownership evidence from turning allocator memory, the framebuffer or firmware tables into ambiguously owned physical memory; framebuffer apertures are device memory, so absence from every memory-map entry is safe while overlap with usable memory is not. They remain structural checks: authentication, measurement, CPU admission and train-window validation still precede them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3000, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
