import DocKit

/// DocKit conversion of `FZ-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-045 — The sync-wait-address target drives the physical-address wait queues through a…", path: "tarwin/decisions/fz/fz-045-the-sync-wait-address-target-drives-the-physical-f7b05c77")
enum DecisionFZ045TheSyncWaitAddressTargetDrivesF7B05C77 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `sync-wait-address` target drives the physical-address wait queues through a normalized operation script rather than raw words. Shape bytes choose the page size, bucket count and sleeper-slot count of a real `AddressQueue` built on caller-owned storage; each operation's three 64-bit words are folded through boundary tables so mutations land on exact alignment edges, width validity boundaries, canonical versus forged priority-inheritance owners, deadline horizons and matching or non-matching object signal masks. The oracle is a FIFO model of section 15.2 bucketed exactly as the implementation is, and comparison is over the implementation's own published event stream (block, ready, move) rather than over internal state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.2 fixes wait32/wait64/wake/requeue behavior but not the bucket lattice's internal order, the exact point at which the deadline is sampled or how many times the load callback may run. FIFO wake order within one key is the only order compatible with the section's fairness requirement; sampling the deadline only after validation passes and loading exactly once before enqueue is the only behavior under which a hostile load cannot observe queue state or a forging owner cannot inherit priority. The requeue narrow-target rule (a wide waiter never moves to a key invalid at width 8) makes the whole requeue fail atomically because a partial move would strand waiters no wake can find. Tests `SyncFuzzTests`; target `tarwin-fuzz --target sync-wait-address`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2893, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
