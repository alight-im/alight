import DocKit

/// DocKit conversion of `NET-124` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-124 — The multipath pipe's MpSendSchedule runs over fixed memory established at pipe…", path: "tarwin/decisions/net/net-124-the-multipath-pipe-s-mpsendschedule-runs-over-fixed-aca46d9a")
enum DecisionNET124TheMultipathPipeSMpsendscheduleRunsACA46D9A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The multipath pipe's `MpSendSchedule` runs over fixed memory established at pipe creation: one plain-stream-sized send byte ring, 1,024 issued-mapping chunks, coupled storage for the same 32 subflows and a bounded early-backup index. Session SendBuffer growth beyond the fixed memory is refused when set; a full chunk list is scheduling backpressure rather than loss; pending first-transmission assignments hold stable ring views instead of copying payload slices. TFO adoption failure rewinds its never-observed tail because value copies of the scheduler share the fixed memory and are no longer transactional.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin's multipath scheduler is kernel-plane state whose memory and backpressure must be exact owner geometry rather than lazy hosted growth. Fixed storage makes admission and memory occupancy explicit, keeps first-transmission payload ownership stable while mappings await issuance and prevents an unbounded chunk or backup index from making scheduling cost follow unrelated connection state. Tests: multipath pipe/scheduler fixed-memory, adoption-failure and backpressure cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 62, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
