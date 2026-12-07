import DocKit

/// DocKit conversion of `GP-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-002 — Device-local GPU memory validation is bound to a trusted aperture descriptor and…", path: "tarwin/decisions/gp/gp-002-device-local-gpu-memory-validation-is-bound-to-657dd927")
enum DecisionGP002DeviceLocalGpuMemoryValidationIs657DD927 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Device-local GPU memory validation is bound to a trusted aperture descriptor and nonzero kernel device identity supplied with the device slot, not to limits or a device number in a driver request. A driver-described physical range must be page-aligned, nonzero, inside the device aperture, non-overlapping, composable only with a context for the same kernel device identity and, when CPU-visible, wholly inside the resizable-BAR subwindow. Each aperture has caller-owned records linked as an intrusive AVL tree by base address; insertion, exact removal, lookup and overlap-neighbor discovery are logarithmic in live objects of that aperture, while free-slot selection is constant and no payload moves for rebalancing. Range overlap comparisons subtract the lower base instead of adding an end address, so an aperture ending at the top of physical memory cannot alias zero or fail validation. Dirty table storage fails initialization.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.1 requires device-local memory to be described as physical memory objects over the device's aperture but does not define the validator's representation or how that aperture is tied to the context device. Binding the nonzero kernel device identity into the table closes cross-device substitution without trusting a driver request. The fixed intrusive tree preserves the kernel's no-implicit-allocation rule and rejects overlapping driver descriptions without trusting driver-supplied aperture sizes; its cost grows only logarithmically with live objects of that one device slot rather than linearly with unrelated devices, processes or payload moves. Half-open range subtraction is the only overflow-free comparison at the physical-address-space boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1275, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
