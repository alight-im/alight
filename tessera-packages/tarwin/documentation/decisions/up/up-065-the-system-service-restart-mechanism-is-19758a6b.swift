import DocKit

/// DocKit conversion of `UP-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-065 — The system-service restart mechanism is SystemServiceRestart (Sources/TarwinUpdateLive/ServiceRestart.swift).", path: "tarwin/decisions/up/up-065-the-system-service-restart-mechanism-is-19758a6b")
enum DecisionUP065TheSystemServiceRestartMechanismIs19758A6B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The system-service restart mechanism is `SystemServiceRestart` (`Sources/TarwinUpdateLive/ServiceRestart.swift`). The service manager supplies process control through `UpdateSystemServiceControl`; the restart owns only ordering and snapshot binding accounting, in fixed caller-pinned storage (`SystemServiceRestartStorage`) rather than a copyable existential or allocation. Services stop in reverse start order and start in start order. Every running service is asked to stop even after another refuses; every stopped service is asked to start even after another does not come back. A service that refuses to stop keeps its old binding and process; one that stopped releases that binding before it is started, and one that does not come back stays stopped because it cannot be put back on a released binding. `SnapshotBinding.unbound` is a never-live sentinel (index 255 outside the sixteen-entry snapshot table) solely so fixed storage has a defined initial binding value. A restart reports false when anything did not stop, its binding accounting was invalid, or it did not come back; because activation has already measured and switched the current snapshot, the existing activation result for this is reboot required rather than a pretend rollback. Measured: `system service restart` at 8 and 256 services in `tarwin-update-bench`. Tests: `ServiceRestartTests`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.2 says system services restart on the new snapshot but does not define service dependency ordering or partial-failure semantics. Reverse/forward order is the service manager's usual start-order contract, expressed through its index order rather than a hard-coded service list. Continuing after individual failures keeps every independent service that can run running, while the false result preserves the spec's safety property that not all system services are yet on the activated snapshot. The binding must be released when the old process stops: holding it would pin the old snapshot forever, while trying to restart the old process after failure would violate the rule that restarted services run from the new snapshot.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2149, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
