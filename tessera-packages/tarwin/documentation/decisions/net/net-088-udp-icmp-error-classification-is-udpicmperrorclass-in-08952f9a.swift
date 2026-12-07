import DocKit

/// DocKit conversion of `NET-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-088 — UDP ICMP error classification is udpIcmpErrorClass in…", path: "tarwin/decisions/net/net-088-udp-icmp-error-classification-is-udpicmperrorclass-in-08952f9a")
enum DecisionNET088UdpIcmpErrorClassificationIsUdpicmperrorclass08952F9A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        UDP ICMP error classification is `udpIcmpErrorClass` in `tarwin-net/Sources/TarwinNet/UdpErrors.swift`, compiled by `check-kernel-profile.sh`: fatal errors, ReceiveErrorQueue-gated extended errors and path-MTU evidence are separate results, with the IPv4 destination-unreachable subcodes 6, 7, 8, 14 and 15 fatal and other IPv4 subcodes extended, while ICMPv6 code 2 is the sole extended non-table code. The classification moved unchanged out of the unconverted mailbox file; `tests/TarwinNetTests/UdpErrors.swift` covers every class boundary in both families.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.1 requires ICMP errors to reach transport users, and the kernel profile (AC-008, NET-036) can compile this pure family-and-code decision even though the mailbox class is still hosted. Keeping the classification separate prevents the endpoint-completion surface from conflating PMTU evidence with a fatal or transient asynchronous error.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the classification beside the mailbox (not expressible in the profile). Treat every unreachable as fatal (would hide diagnostics behind a socket option the errors do not need) or every one as extended (would require an option for fatal socket behavior). Put the subcode table in the endpoint object (classification is wire semantics, not per-endpoint policy).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 568, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
