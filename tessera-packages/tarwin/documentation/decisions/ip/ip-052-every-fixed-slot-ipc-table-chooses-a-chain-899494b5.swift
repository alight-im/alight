import DocKit

/// DocKit conversion of `IP-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-052 — Every fixed-slot IPC table chooses a chain's home slot by split-mixing the key and…", path: "tarwin/decisions/ip/ip-052-every-fixed-slot-ipc-table-chooses-a-chain-899494b5")
enum DecisionIP052EveryFixedSlotIpcTableChooses899494B5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every fixed-slot IPC table chooses a chain's home slot by split-mixing the key and taking the high half of its 64×64-bit product with the slot count (`fixedBucket`, `tarwin-ipc/Sources/TarwinIPC/FixedBuckets.swift`), not by a remainder; channel rings wrap their positions with a compare and subtract. The mapping is defined for any positive slot count, so table storage stays whatever size its owner charges for. A direct reply that fits the caller's message area is not also checked for channel back-pressure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4.4 bounds a 64-byte call and reply at 0.6 µs, and section 10.5 puts port rings on the same hot path. The specification fixes no table layout. One synchronous round trip touches about a dozen chains across the waiter, active-call and transaction tables, and a remainder is a 64-bit division for each; the multiply-high reduction is uniform over a mixed key and needs no power-of-two storage. Exact stored keys remain authoritative after bucketing, so the choice of reduction cannot change any observable result. `DirectSwitchBenchmarkTests` measures the round trip both through the production scheduler boundary and with a CPU that keeps only the boundary's ordering facts, so the IPC state machine's share of the budget is recorded separately from the scheduler's.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1782, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
