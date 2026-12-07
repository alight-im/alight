import DocKit

/// DocKit conversion of `IM-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-012 — The bootstrap has two stages.", path: "tarwin/decisions/im/im-012-the-bootstrap-has-two-stages-the-physical-stage-8e1445ab")
enum DecisionIM012TheBootstrapHasTwoStagesThe8E1445AB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The bootstrap has two stages. The physical stage runs position independent at the handed-off physical placement, touching only its stack and linker-reserved storage inside the image: it decodes the TBIB, checks the train, admits its placement (IM-006), builds the image's tables and a transition window (identity map of the image and of the memory map's pages; on aarch64 in its own TTBR0 root), enables translation and switches to a first machine context whose entry is the virtual stage. The virtual stage draws the four startup ranges, maps every memory-map extent into the direct map as non-executable data, drops the transition window, erases the entropy seed from its record and installs the boot processor's trap vectors. Any refusal halts the processor. The stage reached is published in the record page.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.6 enters the kernel at a physical address with tables that do not contain its virtual base, §7.6 has the direct map and the other ranges randomized separately at startup, and §13.14 requires W^X and a non-executable direct map; the order between them is not specified. A context switch is the one architecture-package primitive that changes stack and program counter together.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2255, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
