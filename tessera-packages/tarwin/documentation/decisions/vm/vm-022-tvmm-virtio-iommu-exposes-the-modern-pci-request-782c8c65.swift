import DocKit

/// DocKit conversion of `VM-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-022 — tvmm virtio-iommu exposes the modern PCI request/event queues with INPUT_RANGE…", path: "tarwin/decisions/vm/vm-022-tvmm-virtio-iommu-exposes-the-modern-pci-request-782c8c65")
enum DecisionVM022TvmmVirtioIommuExposesTheModern782C8C65 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm virtio-iommu exposes the modern PCI request/event queues with INPUT_RANGE, DOMAIN_RANGE, MAP_UNMAP, PROBE and MMIO; bypass remains unadvertised because unattached endpoints must not gain DMA authority. PROBE uses one fixed 512-byte property window, with RESV_MEM properties canonicalized into sorted non-overlapping order and at most one MSI doorbell. An endpoint property list too large for that window is INVAL and incoherent host composition is DEVERR; a successful or failed answer never partially writes properties. Attachment treats exact canonical property-set and MMIO-aperture equality as compatibility within one domain. MMIO apertures are bounded to 64 per endpoint, sorted, non-overlapping, page-granular and disjoint from RAM; incoherent composition is DEVERR. MAP rejects any overlap with that domain's reserved virtual addresses as RANGE before host installation, and an MMIO translation must fit wholly inside one authorized aperture. The host installation boundary implements the MMIO bit as device-memory semantics or fails the whole snapshot; ordinary-RAM treatment is invalid. Endpoint identifiers are machine-supplied requester IDs, never driver inventions. ATTACH moves an endpoint by atomically replacing the whole sorted domain/translation snapshot at the host boundary; a false host answer is definite pre-commit and leaves the prior snapshot retryable. MAP overlap is INVAL, while UNMAP need not be page-aligned but must cover every affected mapping wholly; a split fails atomically as RANGE. Fault reports are validated 24-byte records in a bounded 64-entry device queue. A valid posted event buffer remains device-owned when no fault exists, an undersized buffer completes unused, a report is never split across independent buffers, and acceptance owns exactly one copy so transport failure cannot cause duplication.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Virtio 1.3 §5.13 makes PROBE, bypass and MMIO optional but requires exact attach/detach, probe-property shape, whole-mapping unmap, atomic endpoint ownership and fault-report shape; it does not choose tvmm's probe window, endpoint aperture source, property-compatibility rule, resource bounds or host starvation ownership. The 512-byte window matches the reference virtio implementation and bounds one response to at most 21 complete RESV_MEM properties. Exact equality is the narrowest compatibility rule that never lets one endpoint inherit a translation domain unable to enforce another endpoint's reserved ranges or device-memory footprint. Offering bypass would give unattached endpoints DMA authority contrary to the reference VMM's isolation default. Page-granular exact apertures are real machine-composition grants rather than fabricated device-memory semantics, while RAM disjointness prevents one guest-physical page from carrying ambiguous memory types. Snapshot replacement is the narrowest boundary that can move endpoints and mappings without a partially programmed nested IOMMU. Bounded fault retention follows the specification's permission to drop when buffers are unavailable without letting host pressure or duplicate retries reorder ownership.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1260, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
