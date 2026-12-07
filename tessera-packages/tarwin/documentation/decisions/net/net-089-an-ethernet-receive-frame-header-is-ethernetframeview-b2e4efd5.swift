import DocKit

/// DocKit conversion of `NET-089` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-089 — An Ethernet receive frame header is EthernetFrameView…", path: "tarwin/decisions/net/net-089-an-ethernet-receive-frame-header-is-ethernetframeview-b2e4efd5")
enum DecisionNET089AnEthernetReceiveFrameHeaderIsB2E4EFD5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An Ethernet receive frame header is `EthernetFrameView` (`tarwin-net/Sources/TarwinNet/EthernetInput.swift`, compiled by `check-kernel-profile.sh`): inline destination and source link addresses, EtherType, network-payload offset, VLAN identifier and whether hardware supplied the tag, read in place from one `PacketBytes`. The implemented receive profile accepts one in-frame 802.1Q tag or one driver-reported tag, treats a priority tag as VLAN zero, and refuses short frames, 802.1ad tags, nested tags and a tag present both in bytes and hardware metadata. `EthernetLink.vlanIdentifier` is now only the hosted array spelling of the same parse, and link input parses once before deciding whether the frame belongs to its VLAN. `tests/TarwinNetTests/EthernetInput.swift` checks in-place payload bounds, both tag sources, each refusal and that parse cost does not grow with frame size.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.4 makes VLAN insertion/removal and frame demultiplexing part of the kernel interface path, while the kernel profile (AC-008, NET-036) allows no array. The hosted link re-read bytes through integer indexing for VLAN classification and copied frames before transport processing; an inline view is the boundary the allocation-free input path can build on without changing wire behavior.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the array byte indexing (not expressible in the profile and repeats the same bounds reasoning at each use). Copy or physically remove a tag before classifying (one copy of every tagged frame merely to parse four bytes). Collapse priority and identifier into the reported tag control value (the link's membership decision is by identifier, and priority is orthogonal). Accept stacked tags as outer VLAN membership (the implemented profile never negotiated provider bridging, and guessing an inner payload offset would misdeliver traffic).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1989, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
