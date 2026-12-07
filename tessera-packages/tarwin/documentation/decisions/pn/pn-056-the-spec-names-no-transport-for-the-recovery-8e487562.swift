import DocKit

/// DocKit conversion of `PN-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-056 — The spec names no transport for the recovery link (PN-053 leaves it an ordered byte stream).", path: "tarwin/decisions/pn/pn-056-the-spec-names-no-transport-for-the-recovery-8e487562")
enum DecisionPN056TheSpecNamesNoTransportFor8E487562 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The spec names no transport for the recovery link (PN-053 leaves it an ordered byte stream). `SerialRecoveryLink` (`recovery/Sources/TarwinPanicRecovery/SerialLink.swift`) is a `RecoveryLink` over a UART, for the Arm PL011 (`PL011Port`) and the 16550 family (`NS16550Port`), reached through a `SerialRegisterIO` the composition gives. It is polled and takes no interrupt: the recovery program is single-threaded, has nothing else to do while it waits for the host, and must work when the interrupt controller does not. A port masks its interrupts, sets eight data bits, no parity, one stop bit, turns its FIFOs on and takes the speed asked, or leaves the divisor firmware set when none is given; a speed the clock cannot make refuses the port rather than running at another. A byte the receiver marks damaged (framing, parity, break) is dropped and counted, and a receiver overrun is counted on the byte that carries it: neither is repaired here, because the frame's CRC-32C already refuses a damaged frame and the host asks again. `receive` and `send` wait as long as the composition's `SerialLinkWait` says; `SerialWaitForever` is what a recovery kernel with nothing else to do uses, and a wait that gives up ends the call with the link lost. `drain()` waits until the transmitter has shifted out its last byte: the program's answer to `restart` is still in the FIFO when `serve()` returns, and a reset before it drains would cut it off.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A serial port is what every development board and emulated machine has before any USB function exists, and the host tool already speaks to one (PN-054). Dropping damaged bytes instead of delivering them keeps the frame check the single place integrity is decided.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2820, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
