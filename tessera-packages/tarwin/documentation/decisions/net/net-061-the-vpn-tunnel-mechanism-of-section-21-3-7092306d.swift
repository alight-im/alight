import DocKit

/// DocKit conversion of `NET-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-061 — The VPN tunnel mechanism of section 21.3 rule 3 is in the kernel profile…", path: "tarwin/decisions/net/net-061-the-vpn-tunnel-mechanism-of-section-21-3-7092306d")
enum DecisionNET061TheVpnTunnelMechanismOfSection7092306D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The VPN tunnel mechanism of section 21.3 rule 3 is in the kernel profile (`tarwin-net/Sources/TarwinNet/Tunnel.swift`, compiled by `check-kernel-profile.sh`). `TunnelRouteTable` keeps the selected prefixes in words its owner supplies: a keyed (SipHash) index from prefix and length to a route record, a chain of records per tunnel, a count per prefix length with a bitmap of the lengths in use, and a direct-mapped memo of recent destinations stamped with a generation that every change of routes advances. A lookup consults the memo, then probes the lengths in use from the longest; nothing is scanned. `replace(tunnel:routes:)` is whole or nothing without scratch memory: each named route is stamped with the replacement's number (one already held by the tunnel is kept, a new one is entered ahead of the old chain), a route owned by another tunnel or named twice undoes the entries made and answers `refused`, and only on success are the old routes the set left out dropped; the index is formatted with room for one tunnel's limit beyond the route capacity so a full table can still exchange a set. `refused` (the request is wrong: tunnel 0, over the per-tunnel limit, a duplicate, another tunnel's prefix) is decided before `full` (the storage has no route or tunnel slot left), so the answer to a wrong request does not depend on how full the table is. `TunnelRing` is the endpoint's handoff queue: packet bytes in a byte ring, six words of facts a packet, a packet and byte budget shared with the packets the application injected that the stack has not consumed; an offloaded checksum is finished in the ring's bytes after the copy, so a selected packet is copied once. It refuses an empty packet. `cancelInjection` returns the budget and the sent counts of an injected packet the stack refused; `NetWorker.injectTunnel` calls it, where before the reservation was simply not stored. The worker draws the index key from its entropy source when its first tunnel is activated. `NetworkTunnelTable` and `NetworkTunnel` (`LegacyArrayForms.swift`) own and grow the storage for the unconverted worker, which now changes a tunnel where it is held instead of copying it out of its dictionary and back for each packet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        AC-008 and NET-036 require every kernel module to compile as Embedded Swift without allocation; the previous forms were dictionaries of arrays, a dictionary memo cleared on change and an array of array-owning packets. Section 21.3 rule 3 routes the configured traffic into the tunnel ring; a configuration is one unit, so a partly applied one would route traffic the application never selected. A keyed index keeps a peer who chooses destinations from choosing collisions.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        A binary trie of prefixes: 128 steps and a node allocation per bit for IPv6 where the installed lengths are few. Building the new set aside and swapping: needs a second table's storage for every replacement. Completing the checksum before the copy into the ring: a second copy of each selected packet. Reporting `full` first: a wrong request would be retried with larger storage by a growing owner.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1964, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
