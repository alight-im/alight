import DocKit

/// DocKit conversion of `TS-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-064 — Work-interval membership is a sorted prefix in the caller-pinned member storage, with…", path: "tarwin/decisions/ts/ts-064-work-interval-membership-is-a-sorted-prefix-in-72ee7bcb")
enum DecisionTS064WorkIntervalMembershipIsASorted72EE7BCB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Work-interval membership is a sorted prefix in the caller-pinned member storage, with rare join/leave shifting and scheduler-time binary lookup. Per-CPU scheduler slots carry a 64-bit occupancy mask alongside the fixed slot array; the mask changes only at create/remove and migration import/export, letting SMP observations visit occupied threads without scanning every empty slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.4 and 12.7 do not specify membership or observational indexes, while Tarwin's performance rule forbids a periodic frequency update whose cost is proportional to empty fixed slots or linear membership capacity. Sorting uses storage the caller already pins and preserves the no-implicit-allocation rule; the occupancy mask is a fixed-word redundant index over occupancy transitions that already serialize through the same queue lock.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1221, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
