import DocKit

/// DocKit conversion of `DV-144` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-144 — The DeviceKit manager's restart center retires a lease's manager-side authority as soon…", path: "tarwin/decisions/dv/dv-144-the-devicekit-manager-s-restart-center-retires-a-12d23b75")
enum DecisionDV144TheDevicekitManagerSRestartCenter12D23B75 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The DeviceKit manager's restart center retires a lease's manager-side authority as soon as containment is ordered, not when a replacement is later launched. A replacement lease is recorded only when the per-binding orchestrator and the IOMMU-group inventory both admit the same exact node/group/process/epoch with an epoch strictly newer than the failed lease. Expansion or removal of any member of an inseparable group invalidates the lease granted for the old topology, terminal removed bindings and the epoch state of a fully removed topology are forgotten after their final effects, and only a budget-exhausted failed candidate may be retired so the next matching driver can bind.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §19.2 makes a slot exact device-or-group authority and §19.6 requires revocation before restart, but does not define how the manager composes those rules across process, registry and kernel events. Treating the containment decision as the end of authority prevents a hung process from remaining the inventory's current lease while its device access is being revoked. Expansion invalidates the lease because the authority was exact to the smaller inseparable topology, matching the kernel registry's removal-and-re-enumeration treatment. Requiring both admissions closes the gap in which either correct epoch ordering without group membership or correct membership without containment evidence could mint a lease. Forgetting terminal records is required by the workspace performance rule: years of hot-plug history cannot make restart lookup or memory grow. Dropping the floor of a fully removed topology is safe because the kernel registry mints slot epochs monotonically across hot-plug rather than recycling them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3040, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
