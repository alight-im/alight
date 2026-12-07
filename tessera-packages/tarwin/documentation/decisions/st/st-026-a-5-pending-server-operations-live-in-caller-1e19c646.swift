import DocKit

/// DocKit conversion of `ST-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-026 — A.5 pending server operations live in caller-pinned FsPendingSlot storage whose count…", path: "tarwin/decisions/st/st-026-a-5-pending-server-operations-live-in-caller-1e19c646")
enum DecisionST026A5PendingServerOperationsLive1E19C646 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A.5 pending server operations live in caller-pinned `FsPendingSlot` storage whose count is the fixed outstanding-operation limit. Requests are compacted in that slab; a completed request is removed by copying the last live slot over it. The mount owner pins the initialized slab for the channel lifetime.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.5 fixes the operation space and concurrency bound but does not prescribe where the kernel keeps per-request revocation state. General Swift collection growth is unavailable to the kernel's no-implicit-allocation profile. Compaction keeps begin/finish/disconnect bounded by the configured slab and independent of identifier history while preserving the exact grant and wire record needed for synchronous revocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1384, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
