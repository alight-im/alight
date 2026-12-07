import DocKit

/// DocKit conversion of `NET-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-042 — Receive-side input staging is RssLanes, in words the owner supplies…", path: "tarwin/decisions/net/net-042-receive-side-input-staging-is-rsslanes-in-words-62f88c34")
enum DecisionNET042ReceiveSideInputStagingIsRsslanes62F88C34 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Receive-side input staging is `RssLanes`, in words the owner supplies (`storageWords(capacity:queueCount:indirectionCount:)`): the lanes hold frame records (arrival queue, lane, offload report, segment size, tunnel), not bytes, and staging names the slot it took so the owner keeps the frame's bytes under that name; the name is free again once the frame is taken. Each lane is a linked first-in-first-out list of slots and a bitmap of the lanes holding frames finds the next lane of the round-robin turn, so staging and taking a frame cost the same however many frames wait. Staging is bounded by its formatted capacity and refuses with `.full`, changing nothing; `move(into:)` carries every frame, with its name, lane order and the turn, into larger storage. The transport tuple is read with `parseTcpSegment` and `decodeUdp` into inline `NetAddress` values. `RssIngress` in `LegacyArrayForms.swift` is the array-taking form: it owns the words and the bytes, doubles the staging when it fills (its callers bound what they stage), and its copies share one staging where the array form's copies were independent.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes flow affinity and per-queue input (21.4) and that the kernel never allocates on the packet path (8.2), not how staged frames are held. Records separate from bytes let the composition stage frames that stay in the driver's receive buffers; a bitmap keeps the turn from scanning empty queues.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.4, 8.2
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1945, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
