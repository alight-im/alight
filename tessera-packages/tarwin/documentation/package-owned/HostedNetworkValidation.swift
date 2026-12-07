import DocKit

/// Operator and validation contract converted from `tessera-packages/tarwin/tarwin-net/hosted/tarwin-net-hosted/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit markdown nodes and
/// represents lower-level headings as typed DocKit headings. The first markdown heading is represented by the
/// page title. No source statement is intentionally summarised or dropped. The markdown original is retained as
/// source evidence while the remaining package-owned markdown inventory is reconciled.
@DocPage(title: "Hosted network endpoints and filtering (H4)", path: "tarwin/validation/hosted-network-endpoints")
enum HostedNetworkValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Tessera.app networking (TarwinHosted.md HS-012, piece H4): each Tarwin
        network endpoint is one BSD socket opened by tarwind. No vmnet, no raw
        sockets, no name lookups (addresses are numeric).

        - `HostedNetwork` is the only place hosted Tarwin opens host sockets:
          `connect` (TCP), `listen`/`accept` (TCP) and `datagram` (UDP). Sockets are
          non-blocking, close-on-exec and never raise SIGPIPE; each app has an open
          endpoint limit. Endpoint families are exact: IPv6 sockets are explicitly
          IPv6-only on every host, while an unscoped IPv4-mapped IPv6 peer is
          normalized to the IPv4 transport it names. Scoped IPv6 literals carry
          numeric RFC 4007 zones (`fe80::1%3`) into `sin6_scope_id`; interface names
          are never looked up. Scoped prefixes in filter rules match their exact
          zone, while an unscoped prefix such as `fe80::/10` spans every zone.
          UDP sockets carry the host broadcast mechanism, but no endpoint may use a
          broadcast destination before policy allows that flow.
        - `NetPolicy` filters every flow before the socket call: rules first (first
          match wins, by app, protocol, direction, prefix and ports), then the app's
          signed entitlements. `client` allows outbound flows and replies to them;
          `server` allows listening beyond loopback and peers from beyond it;
          `local` allows link-local and multicast discovery. Unknown apps are
          denied. Limited broadcast is implied by no entitlement and needs an
          explicit allow rule.
        - UDP multicast membership is endpoint-local and policy-mediated: joining a
          group is a listen decision and never reaches `setsockopt` when denied.
          Joining a held membership or leaving one already absent is idempotent;
          the port in a group spelling is not membership state. Membership uses
          protocol-independent numeric interface indexes; an IPv6
          group's RFC 4007 zone supplies its index, and interface names are never
          looked up. IPv4 multicast is exactly 224/4 (240/4 is reserved), IPv6
          multicast is ff00::/8, and only 255.255.255.255 is limited broadcast — a
          directed broadcast cannot be recognized without interface-prefix state.
          Multicast egress exposes Tarwin's MulticastTtl and MulticastLoop
          endpoint controls — hop limit default 1 with zero valid, sender-copy
          loopback default on — plus the hosted numeric output-interface selection
          needed to place host multicast egress without interface-name lookups.
        - Filtered peers are closed at `accept`, and UDP datagrams from denied
          sources are dropped unless the app sent to that peer first. A denied flow
          never reaches `socket()`. Endpoint addresses hold their four or sixteen
          bytes inline, and datagram ancillary-data room is fixed inline storage:
          receive, destination-evidence decoding, normalization and filtering do not
          allocate address or control storage for each datagram.

        Run `swift test` here.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
