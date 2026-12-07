import DocKit

/// DocKit conversion of `NET-103` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-103 — IPv6 Redirects in tarwin/tarwin-net/ipv6 are exact-destination host facts rather than prefix routes.", path: "tarwin/decisions/net/net-103-ipv6-redirects-in-tarwin-tarwin-net-ipv6-are-786ce9e8")
enum DecisionNET103Ipv6RedirectsInTarwinTarwinNet786CE9E8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        IPv6 Redirects in `tarwin/tarwin-net/ipv6` are exact-destination host facts rather than prefix routes. Wire validation requires RFC 4861 hop-limit/checksum/code/address evidence; a target different from the destination must be a link-local router, while a target equal to the destination means the destination itself is on-link. Acceptance additionally requires the message source to equal the composition-provided current first-hop router. Redirects are held in a fixed-capacity exact-match cache with keyed lookup and constant-time oldest-first eviction because RFC 4861 gives a redirect no independent lifetime; an interface epoch owns invalidation. A target link-layer option updates neighbor resolution evidence but enters as STALE rather than proving reachability.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 4861 makes Redirect validation depend on the router actually used for the destination, but the mechanism package has no endpoint/route-composition object that knows that router. The cache therefore enforces the check at the acceptance boundary through explicit composition input instead of silently trusting any link-local sender. RFC 4861 specifies neither a redirect lifetime nor a storage bound; oldest-first replacement under the owner-selected capacity preserves constant-cost behavior while newer redirects replace older facts exactly. Target link-layer evidence resolves an address but is not a solicited advertisement or upper-layer forward progress, so STALE preserves neighbor-unreachability detection. Tests: `IPv6RedirectTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3026, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
