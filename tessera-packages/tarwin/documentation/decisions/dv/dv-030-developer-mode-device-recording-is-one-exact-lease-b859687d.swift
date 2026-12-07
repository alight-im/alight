import DocKit

/// DocKit conversion of `DV-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-030 — Developer-mode device recording is one exact-lease session per IOMMU group, opened only…", path: "tarwin/decisions/dv/dv-030-developer-mode-device-recording-is-one-exact-lease-b859687d")
enum DecisionDV030DeveloperModeDeviceRecordingIsOneB859687D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Developer-mode device recording is one exact-lease session per IOMMU group, opened only with DeviceRoot authority and after the platform has enabled register capture (trap emulation or hardware trace) for that group. Events use a fixed kernel-owned ring allocated at recorder creation: MMIO read/write events carry physical address, byte width, zero-extended value and outcome; PCIe configuration read/write events carry config offset, byte width, zero-extended value and outcome; interrupt events carry vector, Interrupt KOID, port key and outcome; DMA events carry IOVA, Memory KOID, exact pinned offset/length, access and outcome. A full ring overwrites the oldest event, with monotonically increasing sequence numbers and an overwrite count exposing every gap; recording never allocates, blocks, backpressures or changes the driver's result. Stopping requires a synchronous capture drain, and a failed drain keeps the session active and the group fenced; the exact revoked epoch ends capture, never a replacement epoch.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §20.2 requires register, interrupt and DMA recordings with timestamps on developer-mode devices but does not define admission, capacity or loss behavior. Kernel memory cannot grow with driver-controlled MMIO rates, so a fixed ring is mandatory; explicit sequence gaps are preferable to overwriting silently or perturbing the driver being debugged. Because MMIO is normally direct user memory, starting without platform capture would make the recording incomplete by construction, and re-enabling direct MMIO after a lost drain could make later accesses invisible while the recorder still claims the session. Exact lease comparison preserves the restart isolation of Tarwin §19.6.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1138, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
