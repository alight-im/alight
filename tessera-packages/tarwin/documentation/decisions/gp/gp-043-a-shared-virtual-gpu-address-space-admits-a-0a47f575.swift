import DocKit

/// DocKit conversion of `GP-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-043 — A shared-virtual GPU address space admits a range only through mapShared: the GPU…", path: "tarwin/decisions/gp/gp-043-a-shared-virtual-gpu-address-space-admits-a-0a47f575")
enum DecisionGP043ASharedVirtualGpuAddressSpace0A47F575 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A shared-virtual GPU address space admits a range only through `mapShared`: the GPU address is the CPU address of the space's own process's mapping of the allocation's Memory object, the mapping covers the whole charged allocation, and device read or fetch needs a CPU-readable mapping and device write a CPU-writable one. `mapSystem` and `mapDeviceLocal` refuse a shared-virtual space and `mapShared` refuses a driver-managed one. Command addresses are checked with `resolve`, which answers nothing once the space is disconnected. `GpuSvaRetirement` stops new requests, then polls detach PASID, invalidate IOMMU and device translations, drain writes, release page tables in that order; the admitted ranges leave after the write drain.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md 8.1 and 29.3 say shared virtual addressing never replaces object admission, never falls back silently, and retires in a fixed order; Tarwin.md 22.1 has such drivers use the process's page tables. The spec does not say which component keeps the admitted ranges or which evidence releases them. Keeping them in the same address-space tree keeps one command-address check for both modes; tarwin-device (DV-017) still owns the PASID hardware steps, which the retirement only orders.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2363, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
