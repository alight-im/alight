import DocKit

/// DocKit conversion of `IP-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-062 — A Service is bound to a channel end by the first Service.receive on it or by the first…", path: "tarwin/decisions/ip/ip-062-a-service-is-bound-to-a-channel-end-abe63272")
enum DecisionIP062AServiceIsBoundToAABE63272 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A Service is bound to a channel end by the first `Service.receive` on it or by the first blocking `Channel.call` sent to it, whichever comes first; a closed end is never bound. A binding holds a reference to its end's object header, returned when the binding is removed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §16.4 rule 1 says a Service "is bound to the server end" without saying when. A caller that arrives before any server thread must still be recorded against the service so its server can inherit its class (IP-050); the reference keeps the channel pair in memory until every CPU has let go of the service.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1792, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
