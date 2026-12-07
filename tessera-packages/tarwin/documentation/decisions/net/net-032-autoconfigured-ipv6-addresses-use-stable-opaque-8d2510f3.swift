import DocKit

/// DocKit conversion of `NET-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-032 — Autoconfigured IPv6 addresses use stable opaque identifiers (RFC 7217) and, when the…", path: "tarwin/decisions/net/net-032-autoconfigured-ipv6-addresses-use-stable-opaque-8d2510f3")
enum DecisionNET032AutoconfiguredIpv6AddressesUseStableOpaque8D2510F3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Autoconfigured IPv6 addresses use stable opaque identifiers (RFC 7217) and, when the composition gives a temporary policy, a temporary address beside each (RFC 8981). The stable identifier is the first 64 bits of SHA-256 over prefix, length-prefixed interface name, length-prefixed network identifier, attempt number and the host secret, in that order; the composition supplies the secret, the hash and the random source. An address refused by duplicate detection is replaced at once by the next attempt (stable) or a new draw (temporary), at most three times per prefix while the refused addresses remain valid; a caller-fixed identifier is never retried. Identifiers reserved by RFC 5453 and the IANA Ethernet block are not used. A temporary address is preferred for at most 1 day less a per-address random desynchronization of up to 10 minutes and valid for at most 2 days, both counted from its creation and never extended by advertisements; its successor is made 2 s plus three duplicate-detection rounds before it stops being preferred, and none is made for a prefix whose preferred time is shorter than that. The neighbor runtime includes that moment in its wake deadline.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §21.1 requires IPv6 autoconfiguration without saying how identifiers are chosen. RFC 8504 recommends RFC 7217 over hardware-derived identifiers, and Tessera's privacy position rules out an address that names the machine on every network. The lifetimes and retry counts are the defaults of RFC 8981 section 3.8 and RFC 7217 section 5 (TEMP_PREFERRED_LIFETIME, TEMP_VALID_LIFETIME, TEMP_IDGEN_RETRIES, IDGEN_RETRIES); the desynchronization bound is smaller than RFC 8981's 0.4 × preferred lifetime so an address is not given up hours early, while still spreading hosts that started together. Counting lifetimes from creation keeps a router, or a neighbor forging one, from holding a temporary address in use indefinitely.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1935, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
