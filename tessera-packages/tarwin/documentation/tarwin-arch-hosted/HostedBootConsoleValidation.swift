import DocKit

/// Conceptual contract of hosted early-console validation: tarwin-boot's
/// production 16550A driver over the hosted machine's real UART model.
@DocPage(title: "Hosted serial-console validation", path: "tarwin/arch-hosted/serial-console")
enum HostedBootConsoleValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The early serial console is one of the first kernel outputs whose ordering and bounded completion matter. A mock register file can prove the driver's byte sequence, but it cannot prove that the sequence works against the device state transitions the sequence itself causes. `TarwinArchHostedBoot` therefore conforms `HostedSerialPort` directly to tarwin-boot's `UART16550Registers`, allowing the production `UART16550` driver to run against the hosted machine's 16550A model.
        """#)

        DocText(#"""
        The adapter is deliberately only a naming boundary. `readUART16550` and `writeUART16550` perform exactly one byte-wide access at the architectural register index the driver requested. The hosted UART continues to own divisor-latch routing, FIFO depth and reset behavior, transmitter and wire occupancy, loopback, overrun and interrupt identification. No queue or second transmitter is introduced in the port, because even one hidden byte would make console ordering evidence meaningless.
        """#)

        DocText("Startup is device identification").docHeading(1).tocID("startup-device-identification")

        DocText(#"""
        Production startup reads line status, disables interrupts, selects eight data bits with no parity and one stop bit, enables and resets both FIFOs, asserts the modem outputs and then proves the part through scratch-register round trips and FIFO-present identification bits. The hosted test does not restate those steps in a mock. It starts the real driver and observes the machine: firmware's divisor remains intact, no byte is transmitted during startup, UART interrupts remain disabled and output can then be drained through the real transmitter state.
        """#)

        DocText(#"""
        This boundary matters because a wrong register index or an accidental wide access is device-visible behavior. The hosted UART counts malformed widths and out-of-window offsets. A passing startup plus zero refused accesses is stronger evidence than comparing a list of writes in a test double: it proves the exact driver sequence is one the modelled part accepts as a 16550A.
        """#)

        DocText("Wire behavior is the evidence").docHeading(1).tocID("wire-behavior")

        DocText(#"""
        Logical console text is not a binary channel. The production driver expands a newline to carriage return followed by line feed while preserving an existing carriage return. Hosted tests therefore compare the bytes the far end takes from the wire, not merely the driver's report. A binary `writeByte` path is checked separately so a newline in binary data reaches the wire unchanged.
        """#)

        DocText(#"""
        The machine can pace the wire by giving it finite capacity. In that configuration bytes wait in the transmitter when the far end has not collected them, and the driver's bounded status polling is interacting with real device occupancy. Taking bytes at the far end opens room in order. This is the behavioral difference between a UART and an infinite test buffer: the transmitter may be empty while bytes are still on the wire, and the driver must not confuse one state with the other.
        """#)

        DocText("Scale and evidence boundary").docHeading(1).tocID("scale-evidence-boundary")

        DocText(#"""
        The port performs one register access for one driver operation. Its benchmark compares byte-write cost after a small and a larger output history while asserting that every byte was transmitted. Cost must not grow with the host-side transmit log or output count; history is test observation, not device state the driver scans.
        """#)

        DocText(#"""
        These tests are hosted development evidence. They prove the production driver's startup, newline behavior, binary writes, bounded polling and exact register indexing against a stateful UART model. They do not prove a reference board's input clock, divisor selection, interrupt routing, RS-232 flow-control wiring or the electrical behavior of a serial cable. Those remain boot-chain and reference-machine validation concerns.
        """#)
        DocText(#"""
        The supplemental conformance row `hosted.boot.serial-console` executes this boundary as one registry-visible hosted case: production startup identification, logical newline expansion, paced binary ordering and exact byte-wide register discipline. It remains development evidence rather than acceptance on a reference serial part.
        """#)
    }
}
