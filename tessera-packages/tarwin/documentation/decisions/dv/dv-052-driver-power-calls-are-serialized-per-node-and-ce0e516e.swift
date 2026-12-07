import DocKit

/// DocKit conversion of `DV-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-052 — Driver power calls are serialized per node and committed only by their exact successful answer.", path: "tarwin/decisions/dv/dv-052-driver-power-calls-are-serialized-per-node-and-ce0e516e")
enum DecisionDV052DriverPowerCallsAreSerializedPerCE0E516E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Driver power calls are serialized per node and committed only by their exact successful answer. `On` is never a suspend target. A failed suspend leaves the node Running and a failed resume leaves it Suspended; power policy may evaluate the node again after the call completes. A crash, hang, restart or removal invalidates the outstanding answer, so a replacement instance never consumes the old process's power result.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.3 makes Running↔Suspended transitions conditional on successful `suspend`/`resume` calls but does not define overlapping-call or failure behavior. Asynchronous driver transport makes a late answer possible; serializing and epoch-invalidating the call is the only way to keep the registry state exact. Leaving the prior state unchanged on failure is the conservative reading because the driver did not commit to the requested transition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1160, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
