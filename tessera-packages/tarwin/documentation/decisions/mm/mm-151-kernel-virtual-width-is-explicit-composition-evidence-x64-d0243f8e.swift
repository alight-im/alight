import DocKit

/// DocKit conversion of `MM-151` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-151 — Kernel virtual width is explicit composition evidence: x64 and rv64 use the selected…", path: "tarwin/decisions/mm/mm-151-kernel-virtual-width-is-explicit-composition-evidence-x64-d0243f8e")
enum DecisionMM151KernelVirtualWidthIsExplicitCompositionD0243F8E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel virtual width is explicit composition evidence: x64 and rv64 use the selected user translation width, while aarch64 uses 47 bits unless the machine composition supplies its FEAT_LPA2 evidence, which selects the §13.1 52-bit TTBR1 high range. The flag is invalid for every other ISA rather than silently ignored.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.1 makes the widened aarch64 kernel range conditional on FEAT_LPA2. Keeping the capability as explicit input lets the memory-policy package reject widened placements on machines without the feature while remaining independent of the architecture package's feature-detection implementation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1240, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
