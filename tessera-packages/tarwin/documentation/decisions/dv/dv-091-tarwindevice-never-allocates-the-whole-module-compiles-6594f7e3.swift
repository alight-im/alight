import DocKit

/// DocKit conversion of `DV-091` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-091 — TarwinDevice never allocates: the whole module compiles with allocation disabled.", path: "tarwin/decisions/dv/dv-091-tarwindevice-never-allocates-the-whole-module-compiles-6594f7e3")
enum DecisionDV091TarwindeviceNeverAllocatesTheWholeModule6594F7E3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinDevice` never allocates: the whole module compiles with allocation disabled. State that grows with the machine lives in storage its owner supplies, sized by a `storageBytes` function and refused when short or misaligned: the hardware registry (two node arrays swapped on commit, the event list, slots and their indexes), the recorder (ring, sessions) and an SVA domain (bindings by PASID). Every lookup those types answer — node by identity or location, slot by group, recording session by group or identifier, SVA binding by process or PASID — is one probe of an open-addressed index kept at most half full, with backward-shift deletion; nothing scans. A staged snapshot is checked for repeated identities and locations through those indexes. Overlap and repeat checks with no index to lean on (MMIO apertures across a snapshot, interrupt objects, vectors, MSI-X batches, writable configuration registers) sort caller scratch in place with a heap sort and compare neighbours. A configuration write finds its classified register from a bitmap of register starts with a running count per 64 bytes, one population count whatever the number classified. Small per-device sets are inline with a fixed bound and report overflow instead of truncating silently: 16 MMIO apertures per device (a registry snapshot holding an overflowed list is rejected), 64 security capabilities per function, six BAR extents, 16 firmware-call words, and bitmaps for MSI-X vectors and protected configuration bytes. Batch operations (`MsiXVectorProgramming`, `MsiXVectorRetirement`, `PciConfigWriteFilter`, `SlotInterruptInventory`, `SlotVectorAllocation`, `SlotFirmwareServices`) read buffers the caller keeps alive; the two interrupt calls take the handle-name scratch from the caller and fail with the status of a refused allocation when it is smaller than the request. A registry consumer reads a change as a count and then pages nodes or events by index. Array-taking forms of the same operations exist only in hosted builds, for tests and tools.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.2 has the kernel use collections that never allocate implicitly and decision AC-008 holds each kernel module to an allocation-disabled compile; the device module failed that gate on every target. Section 19 fixes none of these containers. Caller storage puts the cost where section 14.1 wants it (the owner charges and frees it), an index per lookup is what the performance rule requires of paths that run on every mediated device call, and heap sort is the in-place sort with a worst case that does not depend on firmware-chosen order. The bounds follow hardware: a PCI function has six BARs plus ROM and a platform device rarely more than a few `reg` entries, and extended configuration space cannot hold more than 64 of the protected capabilities without overlap. Rejecting on overflow keeps the registry from publishing a device with apertures missing.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2401, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
