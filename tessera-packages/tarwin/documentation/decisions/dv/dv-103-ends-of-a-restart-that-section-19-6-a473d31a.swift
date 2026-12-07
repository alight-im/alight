import DocKit

/// DocKit conversion of `DV-103` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-103 — Ends of a restart that section 19.6 does not spell out.", path: "tarwin/decisions/dv/dv-103-ends-of-a-restart-that-section-19-6-a473d31a")
enum DecisionDV103EndsOfARestartThatSectionA473D31A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ends of a restart that section 19.6 does not spell out. (1) Removal is decided by the registry's events: `KernelDeviceSpace.commit(restarts:teardown:hardware:)` commits with the wrapped teardown and then, for every `removed` event of the step, completes the pending operations of the lease that named that node with `DeviceRemoved` and forgets the group. The registry retires every node of a group whose membership changed, so a device whose group changed is a removed node and a new node: its old requests complete as removed and are not replayed to the driver of the new node. No D0002 is raised for a removal. (2) When DeviceKit starts no replacement (restart budget exhausted, node `Failed`, DeviceKit.md section 8.5) the manager's kernel path calls `abandon(group:hardware:)`: the kept requests complete through `DeviceRestartHardware.abandon` (the data path's unavailable error) and the group is forgotten, so a later lease starts with nothing to replay. (3) `release(group:)` before a deliberate stop (driver unload) makes the teardown an ordinary one. (4) A group revoked by a reconciliation whose leased node stays would wait for a replacement like a failed instance and report D0002 with cause `.terminated` after the commit; `DriverFailure` has no reconciliation case. (5) Budgets are measured, not enforced: `DeviceRestartHardware.resumed` receives the report with `missedBudget`, and a late restart still resumes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Step 5 says "if the device has gone" without saying who decides; the registry's change events are the kernel's one statement of what left, and DeviceKit.md's surprise-removal text has the kernel fail outstanding requests with `DeviceRemoved`. Without an abandon path, requests kept for a driver that will never return would wait for ever, which step 2's "yet" does not allow. Step 6 is a budget on a duration; failing I/O because it was late would turn a slow restart into the application error the section exists to prevent.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2620, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
