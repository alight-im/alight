import DocKit

/// DocKit conversion of `NET-021` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-021 — IPv6 extension-header error generation is split between exact wire evidence and…", path: "tarwin/decisions/net/net-021-ipv6-extension-header-error-generation-is-split-between-644bad26")
enum DecisionNET021Ipv6ExtensionHeaderErrorGenerationIs644BAD26 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        IPv6 extension-header error generation is split between exact wire evidence and composition-selected source identity. The chain parser carries RFC 8200 Parameter Problem code/pointer evidence for unrecognized-option actions and live unrecognized routing types, while still delivering zero-segments-left routing headers and repeated destination options. NetPump owns rate-limited paced emission and never answers ICMP errors/redirects or unspecified/multicast sources. NetWorker supplies the RFC 4443 source decision: reuse the original destination when it is valid assigned interface inventory, otherwise choose a valid preferred unicast source for the reply destination; no lawful inventory fails closed rather than emitting a multicast, unspecified or foreign source.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.1 requires IPv6 and ICMPv6 in the kernel but does not assign where address inventory enters error generation. RFC 8200 defines the extension discard evidence and RFC 4443 requires a unicast node source, which the transport demux mechanism cannot prove by itself. Keeping parser evidence exact avoids encoding policy into wire validation, while the per-interface worker is the narrow composition layer that already owns assignment lifetimes and source selection. Failing closed without inventory preserves correctness because emitting an unlawful source is not a conforming alternative.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1559, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
