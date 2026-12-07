import DocKit

/// DocKit conversion of `AH-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-048 — The serial port of the hosted machine (SerialPort.swift; sections 4, 6 and 28.5: the…", path: "tarwin/decisions/ah/ah-048-the-serial-port-of-the-hosted-machine-serialport-e4d22173")
enum DecisionAH048TheSerialPortOfTheHostedE4D22173 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The serial port of the hosted machine (`SerialPort.swift`; sections 4, 6 and 28.5: the early console of a debug image and the kernel debugger's serial line). It is a 16550A, the part x64 and rv64 platforms have, behind eight byte-wide registers mapped as device memory; an access of another width is refused (a store ignored, a load all ones) and counted, since the part has a byte-wide bus. The hosted machine has no clock that advances a device, so the wire is not timed: the test is the far end and bytes move when it acts. A port without a `wireCapacity` has a far end that takes each byte as it is stored, so the transmitter is always empty and the newest `transmitLogBytes` bytes are kept for the test; with one, the wire holds that many bytes until `takeTransmitted`, the rest wait in the transmitter (16 bytes with the FIFOs on, one without), and a byte stored into a full transmitter is lost and counted. A received byte beyond the receiver's depth is lost to an overrun, which the line status reports once. The character timeout is reported whenever enabled received bytes sit below the trigger level, since without wire time the far end has by definition stopped sending. The interrupt output drives a wired line as a level under the port's lock, so the line always follows the newest register state; the transmitter-empty interrupt is reported once per emptying (and once on enabling it with an empty transmitter) and withdrawn by reading the identification or storing a byte. The divisor and line format are kept and readable by the test but do not change how bytes move. Outside loopback the modem inputs read carrier, data-set-ready and clear-to-send asserted; the modem status deltas and the modem-status interrupt are not modelled because those inputs never change.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 4 makes the early console a boot-critical driver of debug images and section 28.5 has the debugger stub speak over a serial line; both are polled drivers written against a UART's registers, with interrupts masked, and their faults (not waiting for the transmitter, not draining the receiver, leaving the divisor latch open) show only against a part that behaves like one. Pacing by the far end rather than by time keeps tests deterministic while still letting a test hold the transmitter full. The 16550A is modelled rather than the PL011 because one register model is enough for the generic driver logic and it is the simpler, most widely emulated part
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2056, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
