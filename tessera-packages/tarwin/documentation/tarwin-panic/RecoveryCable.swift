import DocKit

/// Operator guide to the recovery cable: framing, resynchronization, serial
/// terminal behavior and the evidence each host-side mechanism supplies.
@DocPage(title: "Tarwin recovery cable", path: "tarwin/panic/recovery-cable")
enum RecoveryCable {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Recovery uses a deliberately narrow cable protocol. The host may ask for status, slot recovery, erase, erase continuation, diagnostics export or restart; it may also answer device train reads and artifact verdicts. It receives no memory shell, no storage primitive and no path around train authentication. This page is the operational contract for the bytes on that cable and for the host implementation that carries them.
        """#)

        DocText("Framing and resynchronization").docHeading(1).tocID("framing")

        DocText(#"""
        Every frame starts with the four bytes `TRCV`, a kind, revision 1, a zero reserved field, a little-endian payload length and the CRC-32C of the first twelve header bytes with the payload. Noise before a frame is skipped one byte at a time until another `TRCV` appears. A rejected frame does not make the next valid request part of the rejected payload: the device scans forward in exactly the same way. This behavior is required because serial lines and emulated serial sockets both inject noise, lose bytes and fragment writes.
        """#)

        DocText(#"""
        CRC-32C is accidental-damage evidence, not authentication. A recovery train is still authenticated by the device before anything it describes is installed. Conversely, a checksum failure means the frame is not acted on even when its kind and payload look plausible; this is particularly important for erase credentials and recovery commands.
        """#)

        DocText(#"""
        Frame revision 1 and answer revisioning are different layers. The frame format is unchanged; a revision-2 `status` answer is a larger payload whose slot-state artifact carries watchdog-reset evidence. Current hosts read both revision-1 and revision-2 status answers. Older evidence remains useful, but absence of watchdog evidence in it is unknown rather than proof that no watchdog reset occurred.
        """#)

        DocText("Host streams").docHeading(1).tocID("host-streams")

        DocText(#"""
        `FileDescriptorStream` is the host stream for sockets, serial devices and USB serial functions. It puts its descriptor in non-blocking mode. A write therefore has the same bounded behavior as a read: once the peer's transmit buffer is full, the stream waits only its configured number of milliseconds for more room and then reports failure instead of blocking the recovery tool forever. Non-blocking mode is part of the stream contract; callers retain ownership only of closing the descriptor.
        """#)

        DocText(#"""
        The host receive window is compacted as frames are consumed. Fragmentation is normal wire behavior, not an error: a frame may arrive one byte at a time and must be reassembled exactly before its checksum and kind are interpreted. The host-side tests include a dribbling cable specifically so a large export crosses repeated compaction and refill cycles byte-for-byte.
        """#)

        DocText("Serial terminals").docHeading(1).tocID("serial-terminals")

        DocText(#"""
        A serial device opened by `tarwin-recover` is put into raw eight-bit mode with no flow control. Raw mode is not optional hygiene: canonical input, echo, carriage-return translation and control-character handling all corrupt binary frames. Pseudoterminal tests intentionally begin in cooked mode so the host kernel proves that the open path really enters raw mode before any frame is trusted.
        """#)

        DocText(#"""
        Baud-rate encoding is platform-specific. Darwin termios speed values are numeric rates; Linux and musl use `B…` encoded constants. `openRecoveryDevice` translates the requested rate into the platform representation and refuses a rate the platform cannot express before changing the terminal. A successful speed test therefore compares against the platform's own `cfsetspeed` reference rather than assuming the integer 115200 has the same meaning on every host.
        """#)

        DocText("Evidence boundaries").docHeading(1).tocID("evidence-boundaries")

        DocText(#"""
        Unix-socket tests prove framing, reassembly, recovery sequencing and file export behavior. Pseudoterminal tests additionally prove the host terminal discipline on that host kernel. QEMU serial tests prove the recovery program and UART drivers on machine code. None of these alone proves a physical serial cable, USB recovery function or production storage stack; report each boundary separately.
        """#)
    }
}
