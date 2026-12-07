import DocKit

/// DocKit conversion of `DV-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-065 — A recording-backed simulated device exposes MMIO and PCIe configuration backends that…", path: "tarwin/decisions/dv/dv-065-a-recording-backed-simulated-device-exposes-mmio-and-ef41e4ae")
enum DecisionDV065ARecordingBackedSimulatedDeviceExposesEF41E4AE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A recording-backed simulated device exposes MMIO and PCIe configuration backends that share one serialized replay cursor. The MMIO backend is constructed for a trusted physical range base and byte extent; zero is a valid physical base, extent arithmetic must not overflow, and the backend translates only validated naturally aligned in-range offsets before matching the absolute recorded address. Reads reproduce the recorded value only for a completed operation; recorded refusal becomes invalid-request evidence and faulted or uncertain completion becomes device-nonresponse. Writes reproduce their recorded outcome after exact matching. All interfaces of one simulated device share cursor order, so an interrupt or configuration access recorded between two MMIO operations cannot be reordered; the simulator shell explicitly delivers interrupts and owns DMA/object translation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §20.3 requires recordings replayed with response matching but does not define how the portable driver access interfaces consume them. Separate cursors would let cross-interface evidence reorder, while treating the recorded physical base as a host pointer or forbidding address zero would invent memory or platform rules not present in the recording. Reproducing the recorded outcome preserves failure behavior instead of converting every matched access into success; DMA remains outside these backends because object identity and memory contents are owned by the simulator composition, not by a register response.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1173, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
