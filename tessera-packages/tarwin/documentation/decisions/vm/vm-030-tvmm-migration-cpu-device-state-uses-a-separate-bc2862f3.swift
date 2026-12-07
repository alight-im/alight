import DocKit

/// DocKit conversion of `VM-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-030 — tvmm migration CPU/device state uses a separate private canonical TVMS revision-1…", path: "tarwin/decisions/vm/vm-030-tvmm-migration-cpu-device-state-uses-a-separate-bc2862f3")
enum DecisionVM030TvmmMigrationCpuDeviceStateUsesBC2862F3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm migration CPU/device state uses a separate private canonical `TVMS` revision-1 little-endian stream, independent of memory-frame sequence numbers. One fixed 36-byte typed header precedes one opaque payload bounded to 1 MiB; logical object state larger than that bound is unrepresentable in revision 1 and fails migration closed rather than being truncated or split across ownership aliases. CPU records are nonzero, use zero-based indexes below Tarwin's 512-vCPU architectural limit and are emitted in index order; device records use stable machine-device indexes below 64, matching Checkpoint's required-device bitmask, and are emitted in ascending bit order. A receiver validates the whole frame, enforces strict epoch/sequence positions, permits exactly one owner record per required CPU or device, retains its sequence across definite pre-application backpressure, and accepts the terminal empty frame only after complete coverage. Payload compatibility, completeness and atomic installation remain the owning hypervisor or device backend's responsibility; transport acceptance is never proof that opaque bytes are valid state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires complete machine-state snapshots, restore and live migration but does not choose the stopped CPU/device-state representation or its retransmission rule. Keeping these frames separate from memory precopy reflects their different lifetime: memory changes continuously, while CPU/device state exists only after CPUs exit and DMA drains. Canonical explicit-endian bytes keep host layout out of migration, strict positions make retransmission after uncertain application distinguishable from replay, and fixed architectural bitmaps make coverage cost independent of stream history. Opaque typed chunks are the narrow boundary because no device-independent transport can validate architectural register files or device-private queues without duplicating every backend's state contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1645, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
