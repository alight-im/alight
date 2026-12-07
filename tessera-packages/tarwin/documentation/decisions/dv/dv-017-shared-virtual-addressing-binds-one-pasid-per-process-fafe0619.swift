import DocKit

/// DocKit conversion of `DV-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-017 — Shared virtual addressing binds one PASID per process per IOMMU domain: PASID zero is…", path: "tarwin/decisions/dv/dv-017-shared-virtual-addressing-binds-one-pasid-per-process-fafe0619")
enum DecisionDV017SharedVirtualAddressingBindsOnePasidFAFE0619 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Shared virtual addressing binds one PASID per process per IOMMU domain: PASID zero is never allocated (it names the function's no-PASID traffic on every supported interconnect), the kernel chooses the lowest never-quarantined PASID, and a process holding a live or retiring binding cannot bind again in the same domain. Retirement follows one mandatory order — stop device page requests, detach the PASID, invalidate the IOTLB, invalidate the device ATC, drain writes, release the page-table pin — with idempotent steps, uncertain completion quarantining the PASID and pin for retry at exactly the failed step, and never a deferred invalidation. A page request naming a PASID that is not in the live bound state is failed to the device, never serviced.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.4(5) and §13.12 require PASID binding and device-fault servicing with CPU permissions but do not define allocation, duplicate binding or teardown ordering. Reuse of a PASID or page tables while the device may still translate would reintroduce exactly the DMA-escape class §19.4(3) forbids, so the same mandatory synchronous invalidation discipline is the narrowest reading; duplicate per-process bindings would multiply page-request lifetime ownership without any spec-named benefit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1125, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
