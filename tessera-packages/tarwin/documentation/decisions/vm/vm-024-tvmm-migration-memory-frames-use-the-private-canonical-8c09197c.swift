import DocKit

/// DocKit conversion of `VM-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-024 — tvmm migration memory frames use the private canonical TVMM revision-1 little-endian…", path: "tarwin/decisions/vm/vm-024-tvmm-migration-memory-frames-use-the-private-canonical-8c09197c")
enum DecisionVM024TvmmMigrationMemoryFramesUseThe8C09197C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm migration memory frames use the private canonical `TVMM` revision-1 little-endian stream encoding: one 44-byte typed header, then either a terminal empty frame or one contiguous dirty-page batch whose payload is bounded by the migration transport limit of 1 MiB. Base page size is exactly the architectural 4 KiB or 16 KiB shape admitted by the hypervisor mapping layer. Frame sequence numbers are strict positions within one authenticated migration epoch: a new epoch starts at zero and a reconnection resumes at the receiver's acknowledged next position, a redirtied page may recur only in a later frame, malformed bytes never perform a memory write, and a write callback's definite false answer retains the sequence for retransmission. The terminal frame is accepted only after every guest page has been covered at least once; a sparse dirty-page stream is an incremental snapshot delta, not a complete migration image. Dirty bitmap expansion validates exact word count and zero tail bits, emits contiguous runs split only at the payload bound, and costs in bitmap words rather than migration history. Authentication, stream durability, CPU/device state, TRFS clone placement and the source-fencing commit decision remain in the migration transport and Checkpoint machine.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires snapshots, restore and live migration but does not choose a migration memory wire representation, retransmission rule or completeness proof. Canonical explicit-endian bytes keep host layout out of migration and snapshot storage. Strict sequencing is required because retransmission after an uncertain write is otherwise indistinguishable from replay; requiring complete coverage before the terminal frame prevents a clean-page omission from becoming silent memory corruption. Chunking at 1 MiB is the migration transport resource bound; it is deliberately independent of device-DMA accounting because a migration frame is copied stream data, not pinned guest DMA. Keeping cryptographic authentication and ownership commit outside this byte layer is the narrow boundary: the frame format cannot by itself prove transport authority or prevent both hosts from resuming.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1499, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
