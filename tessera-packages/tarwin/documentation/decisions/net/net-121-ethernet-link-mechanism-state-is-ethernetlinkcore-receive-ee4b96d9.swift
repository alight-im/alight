import DocKit

/// DocKit conversion of `NET-121` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-121 — Ethernet link mechanism state is EthernetLinkCore: receive validation, next-hop choice…", path: "tarwin/decisions/net/net-121-ethernet-link-mechanism-state-is-ethernetlinkcore-receive-ee4b96d9")
enum DecisionNET121EthernetLinkMechanismStateIsEthernetlinkcoreEE4B96D9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ethernet link mechanism state is `EthernetLinkCore`: receive validation, next-hop choice, neighbor-resolution holds, expiry reports and VLAN framing over owner-supplied word and byte memory fixed before the link exists. The keyed pending-next-hop index, per-hop packet queues, destination-unreachable ring, input tag-removal scratch and output framing scratch are formatted in that memory. Each held packet occupies one owner-configured fixed packet slot (the hosted default is 65,575 bytes, the largest ordinary non-jumbogram IP packet), so packet-count admission is exact memory geometry rather than lazy allocation. Route state is the owner-supplied `EthernetRouteTable`; neighbor runtimes remain composition-owned behind the serialized synchronous `EthernetLinkRuntimes` access surface. `EthernetLinkHosted.swift` keeps the class facade, runtime array, link allocations and packet copies outside the kernel profile.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.1 puts ARP, neighbor discovery, router advertisements and IPv4/IPv6 input in the kernel stack, while §8.2's kernel collections never allocate implicitly. A link whose pending packets or next-hop index grows in hosted objects cannot enter the kernel profile, and scanning unrelated next hops violates the repository performance rule. Fixed geometrically exact slots preserve the existing packet-count backpressure, keyed lookup costs the target hop rather than population, and keeping runtime objects outside the mechanism makes interface memory and lifetime ownership explicit. Compile coverage: `check-kernel-profile.sh` on aarch64, x86-64 and RISC-V.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 97, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
