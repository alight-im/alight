import DocKit

/// DocKit conversion of `BO-149` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-149 — The early-boot composition admits the kernel image's exact measured physical extent…", path: "tarwin/decisions/bo/bo-149-the-early-boot-composition-admits-the-kernel-image-fe9acac5")
enum DecisionBO149TheEarlyBootCompositionAdmitsTheFE9ACAC5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The early-boot composition admits the kernel image's exact measured physical extent even though revision 1 of the boot-information block carries only its base. `admitKernelImageExtent` requires the admitted handoff and immutable base, at least the 4 KiB structural kernel prefix and a representable nonzero extent, then rewalks the same pinned memory-map bytes and requires complete piecewise coverage by reserved-memory entries. Usable-memory overlap is allocator ownership corruption, overlap with another owner names the first kind, and incomplete coverage is exact refusal evidence. Admission is one-shot and inert. The aarch64 and rv64 startup drives require the artifact and require their direct physical entry inside its half-open extent before any doorbell; allocator memory remains the more exact refusal when both apply, and an outside entry is `startupEntryOutsideKernelImage`. x64 is unchanged because its architectural entry is the admitted copied trampoline page.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        BO-142 could prove a direct secondary entry outside usable memory but not inside the kernel image, leaving a positive-containment hole through which CPU_ON or `hart_start` could release a processor into memory that merely was not allocator-owned. The kernel image is measured and installed as one physical object, so entry outside it is substitution evidence rather than a valid boot. Validating against the same pinned memory map keeps admission evidence exact without changing the revision-1 handoff format. Tests: extent admission, map-owner and coverage refusals, one-shot behavior, pre-machine aarch64/rv64 entry containment and x64 trampoline invariance.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 19, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
