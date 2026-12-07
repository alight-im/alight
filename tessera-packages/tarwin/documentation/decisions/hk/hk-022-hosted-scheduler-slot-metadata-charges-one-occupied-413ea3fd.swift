import DocKit

/// DocKit conversion of `HK-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-022 — Hosted scheduler-slot metadata charges one occupied BootstrapCPU thread-slot stride for…", path: "tarwin/decisions/hk/hk-022-hosted-scheduler-slot-metadata-charges-one-occupied-413ea3fd")
enum DecisionHK022HostedSchedulerSlotMetadataChargesOne413EA3FD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted scheduler-slot metadata charges one occupied `BootstrapCPU` thread-slot stride for each registered scheduler thread to the live process executing it, exactly matching `ThreadExecution` ownership. Occupancy lasts from scheduler create until remove regardless of sleep, suspension, migration or realtime revocation; slots whose thread has no live executing process are external, and free capacity in the fixed 64-slot queue remains kernel slack. The stride crosses the module boundary only as `BootstrapCPU.slotStorageBytes`, keeping the slot type private to the scheduler lane.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes kernel memory in process footprint and HK-021 deferred these slots to the owning lane, but the ownership rule itself is not scheduler policy: the slot exists because the executing process registered a thread and is released only when that registration ends. A read-only audit seam preserves lane ownership of all scheduling semantics while letting memory accounting follow the executing process rather than the movable thread handle, mirroring HK-008.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1005, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
