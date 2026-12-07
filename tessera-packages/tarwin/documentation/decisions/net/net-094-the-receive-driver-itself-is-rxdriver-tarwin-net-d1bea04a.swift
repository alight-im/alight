import DocKit

/// DocKit conversion of `NET-094` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-094 — The receive driver itself is RxDriver (tarwin-net/Sources/TarwinNet/RxDriver.swift…", path: "tarwin/decisions/net/net-094-the-receive-driver-itself-is-rxdriver-tarwin-net-d1bea04a")
enum DecisionNET094TheReceiveDriverItselfIsRxdriverD1BEA04A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The receive driver itself is `RxDriver` (`tarwin-net/Sources/TarwinNet/RxDriver.swift`, compiled by `check-kernel-profile.sh`) over owner-supplied lane bytes, receive slots, pin-index words, retry-table words and one fixed-size DMA frame pool. Slots are statically partitioned queue-major and posted under caller-supplied IOVAs; completion validates a ring record once, synchronizes its pin, lends the exact frame bytes and offload or VLAN report to the synchronous consumer, and reposts the slot whether the consumer accepts or drops the frame. A synchronization failure stays in `RxCompletionRetries`, whose `removeAll` runs after successful epoch recovery because the old completions are reclaimed and can never be retried. The hosted `NetRxDriver` is only the allocating owner and worker/Ethernet adaptation layer; a kernel composition sizes the stores once and uses `RxDriver` directly. `tests/TarwinNetTests/RxDriver.swift` covers exact-byte delivery and reposting, consumer refusal, synchronization retry without revalidation, and rejection of an old-epoch completion after recovery.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 requires one ring pair per hardware queue and safe DMA buffer ownership on the kernel fast path, while the kernel profile (AC-008, NET-036) allows no class, allocation or stored closure. Static queue-major partitioning keeps one queue's traffic from starving another's buffers; lending the completed bytes only for the synchronous consumer preserves immediate pool reuse without hiding the copy-or-parse decision inside the driver. Clearing retries at recovery is required because those completions belonged to the drained DMA domain, not because their identifiers necessarily repeat.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the hosted class as the only form (not expressible in the profile). Copy the frame inside the kernel driver before offering it upward (an extra copy the consumer may not need). Store the IOVA closure in the driver (an escaping closure is hosted state the profile cannot carry). Leave synchronization retries across recovery (they can never complete after reclaim and eventually occupy the bounded table). Revalidate a retry record (the lane rightly rejects a second receive of the same completion).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1994, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
