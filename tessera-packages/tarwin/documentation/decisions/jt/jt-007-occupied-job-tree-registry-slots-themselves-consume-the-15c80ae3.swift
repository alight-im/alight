import DocKit

/// DocKit conversion of `JT-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "JT-007 — Occupied job-tree registry slots themselves consume the owning job's memory ceiling.", path: "tarwin/decisions/jt/jt-007-occupied-job-tree-registry-slots-themselves-consume-the-15c80ae3")
enum DecisionJT007OccupiedJobTreeRegistrySlotsThemselves15C80AE3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Occupied job-tree registry slots themselves consume the owning job's memory ceiling. Creating a child job atomically charges the architecture-sized memory of its occupied `JobNode` slot to the owner parent named by the child object's header, rolls that charge back if fixed registry capacity is exhausted before admission, and releases it only inside `remove`, the job object's destruction edge. Attaching a process likewise charges its occupied `JobMember` slot to the containing job and reverses that charge in the same detach walk that removes population and footprint, so process termination releases membership storage exactly once even in a killed subtree. The kernel-owned root job slot is never charged to a user job.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.13 counts kernel memory charged to the job on whose behalf it is allocated, and JT-006 made that ceiling exact but left the primitive without a supplier. Although the slabs are caller-pinned, an occupied slot is fixed kernel registry storage held for exactly one object; treating it as free would let jobs populate kernel object registries without memory ownership, while charging a free slot would tax a job for capacity it does not own. Charging occupation rather than physical slab reservation preserves fixed-pool allocation behavior and exact object-lifetime reversal. Tests: `JobTreeTests.testOccupiedRegistrySlotsAreChargedToTheirOwnersAndReleasedExactly`, `testMemberRegistrySlotAdmissionConsumesTheContainingJobsCeiling`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 212, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
