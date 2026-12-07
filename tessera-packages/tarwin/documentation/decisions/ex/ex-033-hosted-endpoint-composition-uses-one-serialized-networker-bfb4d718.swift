import DocKit

/// DocKit conversion of `EX-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-033 — Hosted endpoint composition uses one serialized NetWorker generation (interface 1…", path: "tarwin/decisions/ex/ex-033-hosted-endpoint-composition-uses-one-serialized-networker-bfb4d718")
enum DecisionEX033HostedEndpointCompositionUsesOneSerializedBFB4D718 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted endpoint composition uses one serialized NetWorker generation (interface 1, epoch 1), driven only from the tarwind kernel loop. Until a real transmit bridge exists, egress on that loopback generation is reinjected in bounded groups rather than fabricating external reachability; the BSD-backed hosted shortcut remains the external-networking path. Endpoint completions re-resolve the destination port handle at completion time, require Write then, and post kind Net (7) with a monotonic timestamp. Hosted port slabs hold 256 completions, matching the hosted fixed-quota composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted HS-012 backs hosted external networking with BSD sockets, while the spec does not say how a hosted kernel without a driver bridge exposes the native packet worker. Loopback reinjection is the only behavior that does not invent external connectivity; re-resolution prevents a closed or right-reduced port handle from retaining authority merely because an operation was submitted earlier.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 715, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
