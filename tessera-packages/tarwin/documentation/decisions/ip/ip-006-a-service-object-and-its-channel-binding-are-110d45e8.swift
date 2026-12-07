import DocKit

/// DocKit conversion of `IP-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-006 — A Service object and its channel binding are distinct capabilities in the synchronous-call fast path.", path: "tarwin/decisions/ip/ip-006-a-service-object-and-its-channel-binding-are-110d45e8")
enum DecisionIP006AServiceObjectAndItsChannel110D45E8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A Service object and its channel binding are distinct capabilities in the synchronous-call fast path. The private service object koid is the scheduler wait/donation identity, while the bound channel endpoint koid remains the transport liveness identity used for peer-close revocation. `ServiceEnd` is the kernel assembly's binding witness; endpoint-based direct calls remain only as a compatibility edge for existing bootstrap composition until service creation is wired.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 16.4 requires a Service object bound to the server end but does not define how its identity relates to the channel endpoint. Separating scheduler identity from transport liveness lets several service threads share one service object without making the transport object the scheduling capability, while preserving exact peer-death semantics on the channel. The compatibility edge avoids breaking existing composition before the private service creation path exists.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 682, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
