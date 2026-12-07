import DocKit

/// DocKit conversion of `NET-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-051 — IPv6 router discovery and address configuration of a link is RouterDiscoveryTable, in…", path: "tarwin/decisions/net/net-051-ipv6-router-discovery-and-address-configuration-of-a-62e8e709")
enum DecisionNET051Ipv6RouterDiscoveryAndAddressConfiguration62E8E709 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        IPv6 router discovery and address configuration of a link is `RouterDiscoveryTable`, in words the owner supplies (`storageWords(capacity:)`): the default routers, the advertised prefixes and the configured addresses as three dense lists in the order they were made, at most 64 of each. Frames are read through `PacketBytes` and written into the caller's `PacketWriter`; an advertisement is walked twice, once to validate it whole and once to apply it, so nothing of it is stored. Identifiers come through the `AddressIdentifiers` protocol, passed `inout` to each call: the stable identifier of a prefix and fresh random bits. `OpaqueAddressIdentifiers` is the kernel's source: RFC 7217 with SHA-256 over the prefix, the interface name, the network name, the attempt and a 256-bit secret, and random bits as SHA-256 over a 256-bit seed and a counter, the seed drawn by the owner from its entropy source when the interface comes up. The temporary-address lifetimes are `TemporaryAddressPolicy`. `RouterDiscovery` and `AddressGeneration`, with arrays and closures, are their array forms in `LegacyArrayForms.swift`. `RouterDiscovery.swift` joins `check-kernel-profile.sh`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The state was three arrays of records holding byte arrays, and the identifier source two escaping closures, so neither could be part of the kernel image (NET-036). A protocol the calls are generic over is specialized by the compiler and needs no closure context. Section 21 does not say where temporary identifiers' randomness comes from; a keyed hash over a counter needs no call into another package on the address path and gives draws that are unpredictable without the seed, which is what RFC 8981 asks. The bound of 64 is the one the array form already enforced; it makes every operation a bounded scan, measured after 200,000 prefixes have come and gone.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1954, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
