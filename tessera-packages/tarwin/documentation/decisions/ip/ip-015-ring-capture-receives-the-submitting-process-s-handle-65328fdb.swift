import DocKit

/// DocKit conversion of `IP-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-015 — Ring capture receives the submitting process's handle-table writer, not merely a…", path: "tarwin/decisions/ip/ip-015-ring-capture-receives-the-submitting-process-s-handle-65328fdb")
enum DecisionIP015RingCaptureReceivesTheSubmittingProcess65328FDB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ring capture receives the submitting process's handle-table writer, not merely a reader, because channel ring operations move handles out of or into that table in the same critical section that authorizes the endpoint. Signal and timer backends still use it only as a read/validation capability. Channel ring write/read resolve and authorize the endpoint before touching user buffers; small writes copy directly from pinned user memory into the channel queue, eligible page-aligned writes use the memory manager's copy-on-write capture, and reads pin byte and handle outputs together before dequeuing. A semantic channel `ShouldWait` is a completion error, while only implementation capacity or completion-queue pressure leaves the record unacknowledged. A too-small read completes BufferTooSmall with detail and result0 equal to required bytes and result1 equal to required handles, leaving the message queued.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.1 makes handle transfer part of Channel.write/read and section 10.5 carries those operations in rings, but does not state which process-table capability ring capture receives. Reborrowing the already held writer is the narrowest correct authority: splitting validation and transfer would reopen a close/replacement race. The memory ordering follows the syscall validation rules while preserving copy once; paired output pinning prevents a fault in one output region from losing a message after the other half was written.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 691, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
