import DocKit

/// DocKit conversion of `NET-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-004 — VPN tunnel endpoints are kernel endpoint objects whose only transport units are inner IP packets.", path: "tarwin/decisions/net/net-004-vpn-tunnel-endpoints-are-kernel-endpoint-objects-whose-bd4f8204")
enum DecisionNET004VpnTunnelEndpointsAreKernelEndpointBD4F8204 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        VPN tunnel endpoints are kernel endpoint objects whose only transport units are inner IP packets. Destination-prefix policy selects egress before loopback or NIC publication through a longest-prefix exact-key table; selected traffic backpressures or drops inside the tunnel path and never falls back to the physical interface. The application-facing handoff preserves NetEgress departure time, flow identity and background attribution, is bounded at activation to at most 1024 packets and 16 MiB, software-finishes checksum-offload seeds because ring metadata is not an inner wire packet, and forces selected zero-copy scatter datagrams through the contiguous fallback. Decapsulated input reservations share that same endpoint memory budget until RSS staging hands them to a pass, then re-enter the same transport validation pipeline as driver input. VPN encapsulation, cryptography, outer transport and ring serialization remain user-space/composition responsibilities.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.3 requires tunnel endpoints and user-space VPN protocols but does not define selection lookup storage, backpressure behavior or handoff metadata. Longest-prefix matching is the ordinary meaning of prefix-selected VPN routing; exact-key length probes plus a bounded exact-destination memo keep lookup independent of tunnel and route count while bounding attacker-controlled memo memory. Failing closed against physical-interface leakage follows the security purpose of traffic selection, while carrying §21.5 pacing/QoS metadata preserves the kernel fast-path contract across the user-space VPN boundary. Fixed activation bounds implement the kernel memory-limit requirement without inventing unlimited ring storage.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1263, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
