import DocKit

/// DocKit conversion of `EX-117` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-117 — Packetdrill passive-open execution composes TcpListener rather than simulating a…", path: "tarwin/decisions/ex/ex-117-packetdrill-passive-open-execution-composes-tcplistener-e2c7da4c")
enum DecisionEX117PacketdrillPassiveOpenExecutionComposesTcplistenerE2C7DA4C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Packetdrill passive-open execution composes `TcpListener` rather than simulating a server: `listen` creates the fixture listener, inbound SYNs are admitted through its real backlog/promotion path, the promoted `TcpConnection` takes over subsequent input, and listener retransmission pumping remains exact. Packet annotations and syscalls are strict whitelists in this harness; malformed sequence ranges, unknown packet fields and unknown syscalls fail parsing rather than being skipped. `write` and `read` compare the packetdrill `= result` value, so conformance scripts can assert partial writes and empty reads instead of treating syscall success as implicit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Packetdrill conformance must exercise the same listener and connection state machines production uses, or the suite would prove only the harness. Strict rejection is the only honest subset boundary: silently ignoring an option, ioctl or setup syscall can change the very TCP behavior under test. Return-value assertions are part of packetdrill notation and are especially necessary for validation scripts whose purpose is proving that malformed input did not become readable data.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 907, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
