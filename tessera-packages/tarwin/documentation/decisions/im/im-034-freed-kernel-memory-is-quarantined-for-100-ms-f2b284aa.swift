import DocKit

/// DocKit conversion of `IM-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-034 — Freed kernel memory is quarantined for 100 ms.", path: "tarwin/decisions/im/im-034-freed-kernel-memory-is-quarantined-for-100-ms-f2b284aa")
enum DecisionIM034FreedKernelMemoryIsQuarantinedForF2B284AA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Freed kernel memory is quarantined for 100 ms. One kernel thread owns the interval: it freezes what was freed into a batch, sleeps the interval and releases the batch; with nothing freed it sleeps without a deadline and the next free wakes it. A `Sleepable` allocation that finds no memory sleeps one interval and tries again, twice (the batch in flight and the one frozen after it), then fails; an `AnyContext` allocation is one attempt. Every heap entry runs with the boot processor's interrupts masked.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §14.3 requires a quarantine before reuse without a duration, and §14.5 has sleepable allocations wait for reclamation; MM-045 leaves the waiting to the caller. Until page reclamation and jetsam are composed, the quarantine is the only memory the kernel can reclaim for itself, and after two releases everything freed before the call has been offered. An idle kernel must not wake periodically for an empty quarantine.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2277, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
