import DocKit

/// DocKit conversion of `OB-105` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-105 — The serial debugger composition is a set of free functions over separately pinned…", path: "tarwin/decisions/ob/ob-105-the-serial-debugger-composition-is-a-set-of-de42c65c")
enum DecisionOB105TheSerialDebuggerCompositionIsADE42C65C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The serial debugger composition is a set of free functions over separately pinned `PolledSerial16550`, `DebugTransport`, fixed output storage and shared 4,096-byte packet scratch. Serial has no handshake: before a session only `$` and the protocol interrupt byte are meaningful, either attempts `DebugTransport.connect`, and every other byte is line noise. Output is buffered in fixed erasing storage and drained without waiting through `sendNow`; overflow abandons the session, resumes through the transport closeout and erases the partial reply rather than emitting a truncated packet. As on the network composition, the interrupt byte is only reported to the architecture polling loop and the later synchronous all-CPU stop alone publishes the stop reply. The network endpoint and serial line share the same output-storage implementation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires the GDB remote stub over a serial line or network but does not define serial connection or transmit-failure behavior. A serial byte stream has neither a TCP handshake nor a reset segment, so treating packet start or control-C as the connection attempt is the smallest canonical boundary that still lets verified-debug and exclusive-transport policy gate access. Buffered nonblocking output keeps the byte pump itself bounded and synchronous; abandoning an overlarge reply is fail-closed because a half-valid framed response is worse than a dropped debugger session. Sharing scratch and output storage removes the network/serial duplication that otherwise makes erasing and truncation behavior diverge.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3082, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
