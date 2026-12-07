import DocKit

/// DocKit conversion of `TS-093` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-093 — A per-CPU run queue holds 64 resident threads inline and extends into caller-pinned…", path: "tarwin/decisions/ts/ts-093-a-per-cpu-run-queue-holds-64-resident-07283452")
enum DecisionTS093APerCpuRunQueueHolds07283452 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A per-CPU run queue holds 64 resident threads inline and extends into caller-pinned `SchedulerQueueSlot` storage, one more resident per element, through `BootstrapCPU.init?(now:identity:extending:)` and `SchedulerHeart.init?(now:identity:machine:extending:)`. One element carries a thread slot, one position of the resident permutation, one position of each class's ready-age heap and two identity buckets, so every index grows with the queue and nothing is allocated. Free slots are the tail of a slot permutation, so allocation and release are constant. This supersedes the fixed 64-slot queue of TS-050, the occupancy mask of TS-064 and TS-080 and the 128-bucket table of TS-078; `slotStorageBytes` stays the stride of one thread slot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §32 allows 8,192 threads per process by default and 65,536 by job policy; a CPU that could hold 64 residents could not carry them, and the boot queue must still work before any memory exists.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1604, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
