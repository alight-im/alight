import DocKit

/// DocKit conversion of `GP-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-074 — The tessera.tvgpu guest-visible device is a memory-mapped platform device described in…", path: "tarwin/decisions/gp/gp-074-the-tessera-tvgpu-guest-visible-device-is-a-484d622a")
enum DecisionGP074TheTesseraTvgpuGuestVisibleDevice484D622A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `tessera.tvgpu` guest-visible device is a memory-mapped platform device described in the guest's DTSpec tree, never virtio and never a PCI function: one contiguous uncached MMIO region whose page 0 is the control page and whose following 64 KiB slots hold one trapped doorbell page each, plus one interrupt per lane. Lane count is 1…64, control registers are exact-width naturally aligned little-endian accesses, and every other access faults.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 22.12 names `tessera.tvgpu` the paravirtual GPU device contract and section 24.3 lists it apart from the virtio devices, but neither says how a guest discovers the device or negotiates a lane over the machine boundary; the in-memory negotiation proof cannot cross it. A platform device fits how tvmm already describes machines to Tarwin guests (deterministic DTSpec trees, decisions VM-038 and following), needs no PCI or virtio machinery the contract never uses, and makes the doorbell pages ordinary device-aperture bytes the hosting machine never backs. The 64 KiB stride holds every supported guest page size so the doorbell offset does not depend on the guest's page granularity. The interface is stated in `tarwin-gpu/MosaicDisplay.md`, "Device interface 1".
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1271, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
