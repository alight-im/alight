import DocKit

/// DocKit conversion of `EX-116` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-116 — Packetdrill conformance begins with a deterministic in-test harness rather than a…", path: "tarwin/decisions/ex/ex-116-packetdrill-conformance-begins-with-a-deterministic-in-1627dc8b")
enum DecisionEX116PacketdrillConformanceBeginsWithADeterministic1627DC8B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Packetdrill conformance begins with a deterministic in-test harness rather than a tun-device clone: scripts use packetdrill timestamp, direction, sequence-range, flag, ACK and window notation, but execute directly against `TcpConnection` with fixture address/port and initial-sequence normalization. The first supported core is active-open syscall order (`connect`, `write`, `read`, `close`), exact outbound packet order, inbound packet injection, out-of-order acknowledgment behavior and timer-driven retransmission. Unsupported packetdrill constructs are parse harness gaps, never loosely ignored; the upstream corpus, passive opens, option assertions and timing tolerances remain outside this slice.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21 requires packetdrill TCP suites but packetdrill itself depends on a host tun device and live kernel sockets, neither of which exists inside TarwinNet unit tests. Direct connection execution preserves the normative part — exact wire packets, sequence space, timestamps and syscall ordering — without inventing a network-namespace substrate. Rejecting unsupported syntax is necessary because silent approximation would turn a conformance suite into a self-confirming fixture rather than evidence of RFC behavior.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 906, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
