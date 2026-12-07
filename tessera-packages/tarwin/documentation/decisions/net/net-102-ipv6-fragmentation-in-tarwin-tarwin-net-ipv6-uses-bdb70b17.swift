import DocKit

/// DocKit conversion of `NET-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-102 — IPv6 fragmentation in tarwin/tarwin-net/ipv6 uses RFC 8200's post-RFC-7112 packet…", path: "tarwin/decisions/net/net-102-ipv6-fragmentation-in-tarwin-tarwin-net-ipv6-uses-bdb70b17")
enum DecisionNET102Ipv6FragmentationInTarwinTarwinNetBDB70B17 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        IPv6 fragmentation in `tarwin/tarwin-net/ipv6` uses RFC 8200's post-RFC-7112 packet divisions exactly: the per-fragment prefix ends after the Routing header when one is present, otherwise after the Hop-by-Hop header when present, otherwise at the fixed header; every following Destination Options header and the complete upper-layer header is first-fragment evidence outside the fragmentable byte offsets. The implemented upper-layer evidence is TCP's data offset and UDP's fixed header, while other protocols are unsupported composition input rather than guessed lengths. Outbound planning refuses atomic fragments, and reassembly treats a received atomic fragment as an independent whole datagram under RFC 6946.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8200 makes fragment offsets relative to bytes after the upper-layer header and RFC 7112 requires the whole header chain in the first fragment, but neither supplies a universal upper-layer header length. TCP and UDP are the transport profile section 21 assigns to the network stack and have exact lengths; guessing ICMPv6 or encapsulated-protocol boundaries would corrupt reassembly. Atomic generation is prohibited by RFC 8021, while independent atomic reception removes a fragmentation-cache attack surface. Tests: `IPv6FragmentationTests` covers wire fragment shape, reverse-order reassembly, per-fragment extension separation, atomic independence, incomplete first chains, unsupported protocols and refusal-before-writing.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3025, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
