import DocKit

/// DocKit conversion of `NET-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-027 — Per-application interface policy is one decision per application per worker…", path: "tarwin/decisions/net/net-027-per-application-interface-policy-is-one-decision-per-d3dd5244")
enum DecisionNET027PerApplicationInterfacePolicyIsOneD3DD5244 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Per-application interface policy is one decision per application per worker: `NetWorker.setApplicationInterfaceAccess(application:allowed:authority:)`. A worker serves one interface generation, so the set of interfaces an application may use is the set of workers that have not barred it. The call takes a `NetworkAuthority`, which can only be built from a resource object the resource directory registered as `network`. Endpoints carry the application of the caller that created them (`EndpointCallContext.callerApplication()`; 0 when the composition attributes nothing, and 0 is itself addressable by policy); an accepted stream takes its listener's application. A denial is applied before the call returns: every bind, listen, connect, send, group join and tunnel activation of the application's endpoints is refused with NotEntitled, existing streams, listeners (with their unaccepted streams), mailboxes, tunnels and streams still closing after their endpoint was destroyed leave the pump without a FIN, RST or leave report, in-flight operations complete Cancelled, and the endpoints signal peer-closed. Allowing the application again admits new endpoints only. Revocation reads the application's own endpoint set, never the endpoint table. Filtering rules stay on the packet-filter hook chain (NET-026).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §21.3 rule 2 says the network service installs which interfaces an application may use but gives no call, no identity for an application and no rule for traffic already flowing. Refusing only new traffic would let an established stream keep using a forbidden interface (for example cellular data), so the safest reading removes it; emitting a reset would itself be a packet on the forbidden interface. A revoked endpoint has lost its transport state, so reviving it on re-allow would present a stream whose sequence state is gone. Requiring the resource object rather than an entitlement bit follows §9.4, where the Network resource is the authority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1930, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
