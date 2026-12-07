import DocKit

/// DocKit conversion of `DV-107` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-107 — Section 19.4 rule 1 gives each device group its own IOMMU domain and names no kernel structure for it.", path: "tarwin/decisions/dv/dv-107-section-19-4-rule-1-gives-each-device-0ddde314")
enum DecisionDV107Section194Rule1Gives0DDDE314 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 19.4 rule 1 gives each device group its own IOMMU domain and names no kernel structure for it. `DmaTranslation` (`tarwin-device/Sources/TarwinDevice/DmaTranslation.swift`) is the one shape the SMMUv3, VT-d scalable-mode, AMD-Vi and RISC-V IOMMU backends share (make a domain, bind, activate and retire a requester, map, detach and invalidate a page, read a leaf's state, invalidate a device's cache), and `IommuDma` (`tarwin-device/kernel/Sources/TarwinDeviceKernel/IommuDma.swift`) is a `DeviceDmaHardware` over any of them, so the device calls drive the kernel's own unit driver. Choices where the section is silent: (1) a group keeps one domain for as long as the composition knows the group, across leases; the backends never free a table page, and a domain is empty once every mapping retired (the engine counts installed pages and refuses to detach requesters while one remains), so a new lease starts with an empty domain without rebuilding it; `forget(group:)` returns the record when the group leaves the machine. (2) The domain identifier is the record's index plus one; a unit with fewer identifiers than records refuses the attach. (3) Group lookup is an open-addressed index over caller storage and free records are a list, so attach, lookup and detach do not depend on the groups attached (benchmark `IommuDmaTests.testAMappingCostsTheSameHoweverManyGroupsAreAttached`). (4) The backends' invalidation waits for the unit's synchronization, which is also what orders in-flight device writes, so `drainWrites` answers by checking that every leaf of the range is vacant; a leaf that cannot be read counts as not drained. (5) Each backend domain gains a read-only `leaf(iova:)` (`DmaLeaf`: vacant, live, detached, damaged), so each retirement step can be repeated after a partial failure and a quarantined mapping that holds fewer pages than its range retires through the same steps. (6) A mapping that fails partway takes its installed pages out again before answering; a page it cannot take out then stays counted and is retired with the range. (7) A device's translation cache is invalidated with the smallest aligned power-of-two span that covers the range, for every requester of the group; a group that was offered no caches answers at once. (8) `IommuTeardown` wraps the composition's `GroupTeardown`: after the mappings retired it resets the devices once, then blocks the group's requesters at the unit, and a detachment that cannot finish is retried without a second reset. (9) VT-d scalable mode has no activation step (the unit walks the root table on every request and caches no absent entry), so `activate` answers true. (10) `DmaMemoryPins` is the boundary to `tarwin-mm` (object size, pin, frame of a pinned page, unpin, peer consent, random word); `tarwin-device/device-memory` conforms to it (DV-110, DV-111). Verified against each backend's emulated hardware walk (`testServesTheKernelDmaPathAsATranslation` in the four backend test files) and through the device calls over the RISC-V unit (`IommuDmaTests`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2647, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
