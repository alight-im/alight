import DocKit

/// DocKit conversion of `ST-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-033 — A TRFS Watch payload owns caller-pinned fixed bytes as a bounded packed WatchEvent queue.", path: "tarwin/decisions/st/st-033-a-trfs-watch-payload-owns-caller-pinned-fixed-713eeae5")
enum DecisionST033ATrfsWatchPayloadOwnsCaller713EEAE5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A TRFS Watch payload owns caller-pinned fixed bytes as a bounded packed `WatchEvent` queue. Records use the exact LibTessera field layout and zero padding, reads drain only whole records, `Recursive` is never serialized as an event bit, rename events carry a nonzero pairing cookie and non-rename events carry zero. Capacity exhaustion arms one overrun; the next read discards stale queued bytes and reports `Overrun` once. Minting requires Enumerate on a directory or Read on a file, recursive scope is valid only on a directory with Traverse, and symbolic-link watches are unsupported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §13 fixes the packed event shape and overrun recovery but not the kernel queue representation, cookie canonicalization or link behavior. Caller-pinned fixed storage preserves the no-implicit-allocation object contract and makes compaction cost independent of event history. Once any event is dropped, surviving bytes cannot reconstruct a complete ordering; because the specified consumer recovery is a rescan after `Overrun`, discarding them cannot lose additional semantic information. The rights split is the exact one named by `Node.watch`, with Traverse added only for the subtree authority recursive scope claims.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1391, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
