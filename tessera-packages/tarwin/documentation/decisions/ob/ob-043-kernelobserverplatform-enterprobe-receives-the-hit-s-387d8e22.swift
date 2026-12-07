import DocKit

/// DocKit conversion of `OB-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-043 — KernelObserverPlatform.enterProbe receives the hit's ProbePacket (PR-043), empty at…", path: "tarwin/decisions/ob/ob-043-kernelobserverplatform-enterprobe-receives-the-hit-s-387d8e22")
enum DecisionOB043KernelobserverplatformEnterprobeReceivesTheHitS387D8E22 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `KernelObserverPlatform.enterProbe` receives the hit's `ProbePacket` (PR-043), empty at every hook but the two filters. Whether a redirect verdict's endpoint is a live tunnel endpoint is asked of the caller of `filterPacket`, per hit, not of the architecture. `TarwinObserveNet` composes the filters with the network worker: `NetWorker.attachPacketProbe` and `attachEndpointProbe` install, under the hook point's identifier as the worker's hook token, a handler that runs the armed probe on the worker's packet and returns its verdict (pass, drop, redirect, mark; pass or drop for an endpoint). A point of another hook family, an unregistered point or a token already attached is refused. The composition attaches after the probe is armed and detaches on the network task before the hook point is unpublished and drained, so an interface or endpoint without a probe has no handler.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.3 puts packet filters at interface ingress and egress and endpoint filters at endpoints; NET-026 and NET-034 left the handler to this composition. The observer could decide a verdict but never handed the packet to the probe, so a filter could not read what it filters. Tunnel endpoints live in the network worker, not in an architecture port, so the port cannot answer for them. One token per point keeps detach a single keyed removal, and attaching only armed points keeps the unfiltered packet path free of a handler call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 433, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
