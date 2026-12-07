import DocKit

/// DocKit conversion of `NET-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-026 — Packet-filter probes compose with tarwin-net through a layer-4 hook seam rather than a…", path: "tarwin/decisions/net/net-026-packet-filter-probes-compose-with-tarwin-net-through-271b65b7")
enum DecisionNET026PacketFilterProbesComposeWithTarwin271B65B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Packet-filter probes compose with tarwin-net through a layer-4 hook seam rather than a package dependency on tarwin-probe. A hook chain is per interface worker and direction, bounded at 64 attachments, ordered by attachment, and evaluated over the exact contiguous interface unit before ingress reassembly/transport demux or egress tunnel selection/interface queueing. The context exposes scalar interface, direction, transport-protocol and flow facts plus bounds-checked big-endian packet reads. Pass continues, drop consumes intentionally, redirect captures into a nonzero live tunnel endpoint and otherwise fails closed as a drop, and mark terminates the chain with opaque kernel metadata carried on egress/tunnel handoff rather than wire bytes. Scatter zero-copy UDP publication is unavailable while egress filters exist so the endpoint provider uses the contiguous policy-checked path; an unfiltered interface keeps the fast path.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.3 requires filters to run as packet-filter probes and §27 defines verdicts, while §36 places tarwin-net below tarwin-probe. The spec does not define packet shape, chain ordering, redirect authority, mark ownership or interaction with zero-copy egress. This seam preserves layering and makes probe verification/composition a linking exercise without letting scatter transmission bypass policy. Bounded ordered chains keep per-packet work predictable; failing invalid redirects closed is required because silently passing traffic would invert the filter's authority. Marks are metadata because §27 does not make them wire-visible and drivers or tunnels must not reinterpret them as offload state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1929, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
