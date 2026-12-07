import DocKit

/// DocKit conversion of `DV-123` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-123 — The DeviceRoot registry surface is three more calls in the same 0x10a00 bank…", path: "tarwin/decisions/dv/dv-123-the-deviceroot-registry-surface-is-three-more-calls-eb7f0cf6")
enum DecisionDV123TheDevicerootRegistrySurfaceIsThreeEB7F0CF6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The DeviceRoot registry surface is three more calls in the same `0x10a00` bank: `DeviceRoot.change(root, after)`, `DeviceRoot.snapshotNode(root, revision, index, output)` and `DeviceRoot.changeEvent(root, revision, index, output)`. `after` is the last revision the manager consumed, or `UInt64.max` to request a snapshot; revisions stop before that value so the sentinel cannot collide with a real one. `change` answers the kind in `detail` (0 unchanged, 1 snapshot, 2 changes), the current revision in `first` and the record count in `second`. The record calls serve only that exact current revision: a reconciliation before they run is `BadState`, so a manager never assembles a tree from mixed revisions. A node record is 512 little-endian bytes, version 1: boot-local node and parent identifiers, location kind and values, stable identifier, trusted identity, class, IOMMU group, aperture count, wired-interrupt count, power-state mask, wake flag, then sixteen aperture triples (base, length, flags). An event record is 528 bytes: kind (orderly removal, surprise removal or addition), the removed node identifier, then the node record for an addition. The records are written to the caller with the fault-recoverable user copy after the fixed record is built under the registry lock. Slot granting needs no fourth call: `createSlot` names the driver process and puts one transferable handle in the manager's table, and the bootstrap channel transfer is the grant (DV-122).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §9.4 gives the DeviceKit manager one DeviceRoot resource to enumerate hardware and §19.1 requires it to read the registry and hot-plug changes, but neither names a wire format or call shape (spec-audit open question 14). Fixed records keep the kernel non-allocating and bounded; reading by index rather than a kernel-held cursor means a restart of the manager cannot lose or replay kernel state, and a lapped reader simply takes the registry's snapshot fallback. Keeping the revision check in every record read is what makes removals and additions atomic as a tree rather than as independent records. `DeviceSpaceTests.testDeviceRootChangeReadsASnapshotRecordThroughTheKernelAuthorityPath` and `.testDeviceRootChangeEventRecordsAreExactForTheirRevision` exercise authority, exact layout, deltas, removals, stale revisions and invalid output; `DeviceSpaceBenchmarkTests.testARegistryReadCostsTheSameHoweverManyDevicesAreEnumerated` shows summary and record-read cost flat from 16 to 4,000 devices.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2715, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
