import DocKit

/// DocKit conversion of `NET-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-083 — An endpoint-filter invocation reads its packet through PacketBytes, the same bounded…", path: "tarwin/decisions/net/net-083-an-endpoint-filter-invocation-reads-its-packet-through-57328e67")
enum DecisionNET083AnEndpointFilterInvocationReadsIts57328E67 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An endpoint-filter invocation reads its packet through `PacketBytes`, the same bounded view the packet-filter seam uses (`tarwin-net/Sources/TarwinNet/EndpointFilter.swift`). The context is valid only for the synchronous handler call and exposes bounded big-endian reads plus scalar endpoint, protocol and flow facts; a handler keeps scalars, never the view. The hosted worker's attachment table and the array-taking delivery closure move to `EndpointFilterWorker.swift` until that owner is converted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.3 requires a packet delivered to an endpoint to be visible to a verified probe, while NET-036 requires kernel fast paths not to allocate or copy merely because a probe ran. A view preserves exactly the demuxed packet without giving mutable packet memory to the probe or paying a copy per hit. Making the lifetime synchronous follows the packet-filter contract: hook execution is already serialized inside the network worker, and probe state belongs to the probe, not to borrowed wire memory. `EndpointFilterTests` covers reads, ordering, silent drops, detach and per-endpoint isolation through the worker.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1986, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
