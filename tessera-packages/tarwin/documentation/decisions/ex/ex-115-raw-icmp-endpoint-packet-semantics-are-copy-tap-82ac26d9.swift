import DocKit

/// DocKit conversion of `EX-115` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-115 — Raw/ICMP endpoint packet semantics are copy-tap network datagrams.", path: "tarwin/decisions/ex/ex-115-raw-icmp-endpoint-packet-semantics-are-copy-tap-82ac26d9")
enum DecisionEX115RawIcmpEndpointPacketSemanticsAre82AC26D9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Raw/ICMP endpoint packet semantics are copy-tap network datagrams. Raw endpoint units are transport payloads below IP and `NetAddress.port` carries the IP protocol number; bind port zero is wildcard receive, nonzero fixes the selector. ICMP endpoint units are ICMP type/code/body messages; the kernel owns ICMP checksums on output, validates them on input, and zeroes the checksum field in delivered units. Input copies to every matching endpoint after reassembly without consuming normal protocol demux; raw copies remain wire-exact even when an ICMP checksum is invalid. `sendTo`/`receiveFrom`/`sendMany`/`receiveMany` are supported, connected `send`/`connect` have no meaning, More corking has no mechanism, ReceiveBuffer/Broadcast/HopLimit/TypeOfService/ReceiveTimestamps apply, and SendBuffer, multicast membership/loop/ttl and ReceiveErrorQueue are Unsupported rather than silent no-ops. Raw receives use bounded kernel mailboxes and completion copies, not the UDP direct registered ring; messages remain dynamic memory, so the HK-024 charging boundary is unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §15 names Raw and Icmp endpoint protocols but does not define header boundaries, a raw protocol selector, ICMP checksum ownership, demux interactions or option applicability. `NetAddress.port` is otherwise meaningless below transport, and using it as the protocol selector avoids inventing a syscall shape. Copy-tap demux preserves required kernel ICMP echo/error/group behavior while giving system endpoints exact observability; checksum ownership matches the distinction between a raw transport payload and an ICMP endpoint message.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 905, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
