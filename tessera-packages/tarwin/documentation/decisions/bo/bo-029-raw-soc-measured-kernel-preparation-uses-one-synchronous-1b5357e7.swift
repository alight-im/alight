import DocKit

/// DocKit conversion of `BO-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-029 — Raw-SoC measured-kernel preparation uses one synchronous composition: the pinned…", path: "tarwin/decisions/bo/bo-029-raw-soc-measured-kernel-preparation-uses-one-synchronous-1b5357e7")
enum DecisionBO029RawSocMeasuredKernelPreparationUses1B5357E7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Raw-SoC measured-kernel preparation uses one synchronous composition: the pinned inventory must already cover the incoming boot set, device tree and TBIB extent; the kernel virtual and physical draws consume fresh entropy only after authentication and measurement; the selected kernel extent is emitted as reserved and the complete TBIB/map are written in the pinned boot-information extent before `installMeasuredKernel` may write or relocate any image byte. The platform supplies exact physical-memory views through a bounded callback rather than a copied allocation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        BO-024 already requires the kernel extent to be reserved before installation, but the primitive placement and map writers did not enforce that ordering across authentication, entropy use and image installation. A proof-carrying composition makes the boot path atomic in type structure, keeps all allocation outside the loader, and prevents a raw payload from accidentally installing into memory that the handoff still publishes as usable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 302, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
