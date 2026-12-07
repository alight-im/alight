import DocKit

/// DocKit conversion of `NET-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-078 — A multi-queue receive bridge is NetRxLanes…", path: "tarwin/decisions/net/net-078-a-multi-queue-receive-bridge-is-netrxlanes-tarwin-edfa5c94")
enum DecisionNET078AMultiQueueReceiveBridgeIsEDFA5C94 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A multi-queue receive bridge is `NetRxLanes` (`tarwin-net/Sources/TarwinNet/NetRxLanes.swift`, compiled by `check-kernel-profile.sh`): the `InterfaceRxQueue` objects of the hardware queues are placed by the owner in contiguous raw lane storage at `MemoryLayout<InterfaceRxQueue>.stride`, and the bridge-wide exclusion of a live receive pin is a `WordMap` in owner words whose capacity is exactly the total number of receive slots and whose value is the owning queue plus one. `storageBytes(queueCount:)` and `pinStorageWords(queueCount:slotsPerQueue:)` size the two kinds of storage; posting, completion and delivery go through the dense queue number, recovery drains the old DMA domain once after every lane is known stopped, and a delivered or reclaimed pin leaves the index at that moment. A copy of `NetRxLanes` names the same storage. `NetRxBridge` is now only the hosted owner of the lane, slot and pin-index memory and forwards to the lanes; `tests/TarwinNetTests/NetRxBridge.swift` checks the shared-storage behavior and the existing cross-queue, offload and recovery contracts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21.4 requires one ring pair per hardware queue, and the kernel profile (AC-008, NET-036) allows no allocation. The bridge kept each queue in a class box and the pin owners in a dictionary, so constructing the bridge allocated per queue and every posting and delivery depended on dictionary storage. Exact total-slot capacity is sufficient because every live pin occupies one slot of one lane; it is necessary because a writable DMA buffer must never be live on two hardware queues.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the hosted class shape in the kernel image (not expressible in the profile). Store queue numbers in the pins themselves (the pin is a caller token, not a queue fact, and delivery still needs an index for duplicate detection). Serialize the per-lane objects in a byte format (their state is small but the queue already owns a typed slab; placement keeps one implementation rather than a second wire format).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1981, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
