import DocKit

/// DocKit conversion of `GP-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-056 — A shared-virtual GPU address space is made, filled and retired through…", path: "tarwin/decisions/gp/gp-056-a-shared-virtual-gpu-address-space-is-made-d7778b4c")
enum DecisionGP056ASharedVirtualGpuAddressSpaceD7778B4C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A shared-virtual GPU address space is made, filled and retired through `GpuSharedVirtualSpace` (`tarwin-gpu/gpu-memory`, `TarwinGPUMemory`), which joins `GpuAddressSpace` to the device's PASIDs (`SvaDomain`, tarwin-device) and to the memory manager (`SharedVirtualAddressingTable`, `UserAddressSpace` and `MemoryComposition`, tarwin-mm). Making one takes the PASID the device's domain chooses, records the (device group, PASID, process) binding in the memory manager, and has the IOMMU pin and attach the process's page tables (`GpuSharedVirtualHardware.attach`); a refusal at any point (`invalid`, `capacity`, `alreadyBound`, `attachFailed`) leaves no PASID, no binding and nothing attached, and is reported, never replaced by a driver-managed space. A process has one shared-virtual space on a device. `map` takes the client's address, not facts: it reads the mapping the process's address space holds there and admits the range only when that mapping is a shared (not private copy-on-write) mapping of the Memory object named, covers the whole allocation from that address, and allows what the device is asked to do; the device may write only where the mapping is read-write. `pageRequest` turns a device page request the domain accepts into the request the memory manager answers with the process's own permissions; a PASID that is unbound or retiring gets none. `retire` first stops the space resolving and admitting, then runs the domain's retirement (stop requests, detach, invalidate the IOMMU's and the device's translations, drain writes, release page tables) as far as the hardware reports complete, and resumes at the unfinished step on the next call. The admitted ranges leave only after the device's writes drained; the memory manager's binding leaves with the page tables. A PASID the domain retired itself (`retireAll`, slot revocation) is not retired twice. The records a retired space used are made pristine by their owner before reuse.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 22.1 rule 3 says a GPU address space with shared virtual addressing uses the process's page tables (section 13.12) and section 19.4 item 5 gives the retirement order; neither says which structure holds the three views (the driver's admitted ranges, the device's PASID, the memory manager's binding) together, and before this the package took the process's mapping as evidence stated by its caller. Reading the mapping at the address is the only way the admitted range is the process's own. A private mapping is refused because its pages stop being the Memory object's at the first write, so the allocation charged for that object would not be what the device reaches. One space for each process and device follows from both tables, which hold one binding for each. Admitted ranges outlive detachment up to the drain because a write the device already started still lands in those pages. A range is not withdrawn when the process unmaps: the device then faults as the CPU would and the page request is refused, which costs nothing on unmap and grants nothing. The six steps of `SvaDomain` map onto the four of `GpuSvaRetirement` (GP-043) as: detach done after `detaching`, translations after `invalidatingAtc`, writes after `drainingWrites`, page tables after `releasingPageTables`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2648, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
