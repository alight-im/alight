import DocKit

/// DocKit conversion of `VM-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-074 — A migration state stream is retransmitted by object position as well as byte-stream sequence.", path: "tarwin/decisions/vm/vm-074-a-migration-state-stream-is-retransmitted-by-object-200f6468")
enum DecisionVM074AMigrationStateStreamIsRetransmitted200F6468 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A migration state stream is retransmitted by object position as well as byte-stream sequence. `MigrationStateReceiver` enforces the canonical object order (every CPU once by index, every required device once by ascending bit, then finish) and exposes `acceptedObjectCount`; `emitMigrationStateFramesResuming` takes that frontier with the destination's next sequence, emits exactly the unaccepted suffix, and treats an already finished stream as complete. The object count is session state, not encoded wire state; skipping it never rereads or reserializes an accepted owner and is bounded by the fixed 512-CPU topology and 64-bit device mask.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires live migration but does not define how a stopped-state stream resumes after transport backpressure or reconnection. The sequence number alone does not say which owner must occupy it after a partial emission, resending from CPU zero would violate exactly-once ownership, and accepting reordered records would make the receiver's count ambiguous as a resume frontier. Canonical order plus an explicit object frontier makes retransmission exact without weakening authentication, stream ordering or fail-closed reception.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 319, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
