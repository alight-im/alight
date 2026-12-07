import DocKit

/// DocKit conversion of `NET-098` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-098 — An InterfaceAddress carries whether it is an RFC 8981 temporary IPv6 address, encoded…", path: "tarwin/decisions/net/net-098-an-interfaceaddress-carries-whether-it-is-an-rfc-f11039d0")
enum DecisionNET098AnInterfaceaddressCarriesWhetherItIsF11039D0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An `InterfaceAddress` carries whether it is an RFC 8981 temporary IPv6 address, encoded in one metadata bit of `InterfaceAddressList` (`tarwin-net/Sources/TarwinNet/NetInterface.swift`, compiled by `check-kernel-profile.sh`). IPv6 source selection applies RFC 6724 rule 7 after the worker's loopback and link-local scope choices: among valid preferred ordinary addresses, a temporary address is chosen before a stable one; a deprecated temporary address does not participate. Only IPv6 inventory may carry the flag.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.1 requires SLAAC temporary addresses, and RFC 6724 rule 7 requires temporary-address preference in source selection. Address generation already records the flag, but the interface inventory dropped it, so composition could not implement the rule without a parallel database. Carrying the bit beside lifetime and family keeps one authoritative assignment record in the kernel-profile storage. Scope choices remain ahead of the preference because a link-local or loopback destination must not acquire a global temporary source. `InterfaceAddressListTests` covers round-trip storage, refusal of IPv4 temporary inventory and temporary-first selection; `NetWorkerEndpointTests` covers worker selection and deprecated-temporary fallback.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1998, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
