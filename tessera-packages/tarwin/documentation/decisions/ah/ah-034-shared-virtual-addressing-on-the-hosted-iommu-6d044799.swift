import DocKit

/// DocKit conversion of `AH-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-034 — Shared virtual addressing on the hosted IOMMU (SharedAddressing.swift).…", path: "tarwin/decisions/ah/ah-034-shared-virtual-addressing-on-the-hosted-iommu-6d044799")
enum DecisionAH034SharedVirtualAddressingOnTheHosted6D044799 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Shared virtual addressing on the hosted IOMMU (`SharedAddressing.swift`). `enableSharedAddressing` gives an attached device PASIDs `0 ..< 2^pasidBits` (at most 20 bits) and an allowance of unanswered page requests (at most 256, none unless asked for); `bind(device:pasid:table:)` binds a `HostedTranslationTable` (AH-030) of the unit's page size to a PASID that has none. An access with a PASID (`deviceRead` and `deviceWrite` with `pasid:`) is translated by the tables bound to it, below the user address limit, with the process's permissions: a read needs `read`, a write needs `write`, so a shadow-stack page is not writable by a device; allocation tags are not checked. The transfer ends at the first page the device cannot reach and says how: a PASID with nothing bound, a device without shared addressing and an address beyond the limit are recorded faults (`HostedDMAFault.pasid`, reason `noPASID` for the first two); a page the tables do not give with the access asked for is a fault when the device has no allowance and otherwise a `HostedPageRequest` (device, PASID, page address, read or write, a nine-bit group index unique among the device's outstanding requests) in the unit's queue, which raises `pageRequestLine`. The same page asked for again while its answer is awaited is the same request. A device at its allowance, or a full queue (counted in `lostPageRequestCount`), ends the access as `throttled` with no request and no fault. The kernel takes requests in order (`takePageRequest`), answers each once (`respond(to:_:)`: `success`, `invalid`, `failure`), and the device model receives the answer (`takePageResponse`), which frees the allowance; the model repeats the access after `success`. The unit caches translations per device and PASID, and a device attached with `translationCache` keeps its own; a cached translation with the access asked for is used whether or not the tables still hold it or the PASID is still bound, until `invalidateShared` (the unit's) and `invalidateDeviceShared` (the device's) have dropped it, the unit's first, since the device refills from the unit. `staleSharedTranslationCount` says whether any is left. Disabling shared addressing or detaching the device drops its bindings, caches and outstanding requests; requests already queued stay in the queue and can no longer be answered.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.12 has the kernel bind process page tables to a device's PASID and service device page requests like CPU faults with the same permissions, and section 19.4 item 3 forbids reuse of a page before the IOTLB and device caches are invalidated; neither says what the hardware under a hosted test does. The shapes follow PCIe PASID, ATS and PRI as SMMUv3, VT-d scalable mode and the RISC-V IOMMU expose them (a 20-bit PASID, a page request group index of nine bits, an outstanding page request allocation per device, a response of success, invalid or failure), reduced to one page per request. A full queue throttles instead of answering for the kernel so that a request is never invented or silently satisfied.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2042, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
