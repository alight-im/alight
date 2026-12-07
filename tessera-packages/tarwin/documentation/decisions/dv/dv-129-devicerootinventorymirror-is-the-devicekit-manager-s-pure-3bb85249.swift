import DocKit

/// DocKit conversion of `DV-129` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-129 — DeviceRootInventoryMirror is the DeviceKit manager's pure reconciliation decision core…", path: "tarwin/decisions/dv/dv-129-devicerootinventorymirror-is-the-devicekit-manager-s-pure-3bb85249")
enum DecisionDV129DevicerootinventorymirrorIsTheDevicekitManagerS3BB85249 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeviceRootInventoryMirror` is the DeviceKit manager's pure reconciliation decision core for DeviceRoot snapshots and retained events. The kernel boot-local node identifier is reused as the manager registry identifier because that is the identifier `DeviceRoot.createSlot` later names; the salted stable identity remains the cross-boot identity. Planning and commit are separate: a removal plan carries the exact section 8.7 prepare/stop script computed before mutation, the shell performs those driver calls, and only then `apply` mutates the registry. All retained removal events of one DeviceRoot revision are planned as a batch, and both snapshot and batch reconciliation compact disappeared provider subtrees to their highest absent hardware root; this is what keeps orderly removal two leaf-to-root phases rather than interleaving each node event's prepare and stop. Because a lapped reader has lost the events' orderly/surprise evidence, such disappearances are planned as surprise removals; retained delta events preserve their kernel ordering evidence. Malformed snapshots — zero or duplicate IDs, or a parent that does not precede a child — are rejected without mutation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 19.1 makes DeviceRoot the manager's registry readout but does not say how its boot-local identifiers, fixed snapshots/deltas and DeviceKit.md section 8.7 removal lifecycle compose. A mirror set is necessary because driver-published nodes are manager-assigned and must never be mistaken for kernel hardware merely because they are absent from a snapshot. Reusing the kernel boot-local identifier avoids a second hardware-node mapping at slot creation; stable identifiers remain the only cross-boot matching identity. Two-phase planning is the smallest semantics that does not stop drivers after the registry has already forgotten their nodes, while compacting lapped removals prevents duplicate subtree scripts. `DeviceKitDeviceRootMirrorTests` covers initial projection insertion, orderly lifecycle order before commit, lapped snapshot compaction and surprise order, one-revision subtree removal as a single two-phase script, unchanged-snapshot idempotence, malformed input rejection and flat event-replacement cost at registry scale.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2837, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
