import DocKit

/// DocKit conversion of `AH-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-029 — The hosted IOMMU (IOMMU.swift) is a HostedIOMMU beside the machine, not part of it…", path: "tarwin/decisions/ah/ah-029-the-hosted-iommu-iommu-swift-is-a-hostediommu-cb6c8d04")
enum DecisionAH029TheHostedIommuIommuSwiftIsCB6C8D04 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted IOMMU (`IOMMU.swift`) is a `HostedIOMMU` beside the machine, not part of it: domains of page-granular mappings from I/O virtual addresses onto caller-owned host pages, each with the directions the device may use, and devices (the identities `signalMessage(from:)` takes) attached to at most one domain. A device model performs DMA only through `deviceRead` and `deviceWrite`; a device in no domain, an address beyond the unit's width, an unmapped page or a wrong direction ends the transfer at that byte and is recorded in a fixed fault record (overflow counted, an optional machine line raised per fault). The unit keeps a direct-mapped translation cache per domain and a device attached with `translationCache` keeps one of its own (an ATC); `unmap` changes only the tables, so a cached translation keeps reaching the old host page, even after the address is mapped again, until `invalidate`/`invalidateAll` (the unit) and `invalidateDevice` (the device) drop it. A cached translation lacking the attempted direction is walked again. Invalidation is synchronous: device accesses of the domain in flight have ended when it returns. `staleTranslationCount(in:)` reports cached translations the tables no longer hold. Destroying a domain is refused while a device is attached; detaching forgets the device's cache. Peer-to-peer apertures and PASID-bound process tables (section 19.4 items 4 and 5) are not modelled.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.2 makes an IOMMU mandatory and section 19.4 item 3 requires invalidation of the IOTLB and device ATCs before a page is reused. A model that dropped translations at `unmap` could not fail a kernel that forgot either invalidation; keeping both caches until they are invalidated makes the omission observable as a device write into a reused page, and the stale count gives tests the condition to assert without a scan. Faulting at the refused byte matches hardware, which aborts the transaction it cannot translate.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2037, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
