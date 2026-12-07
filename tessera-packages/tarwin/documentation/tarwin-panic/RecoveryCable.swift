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

        DocText("USB CDC ACM").docHeading(1).tocID("usb-cdc-acm")

        DocText(#"""
        `UsbCdcAcmFunction` is the device's USB form of that same byte stream. It enumerates as one communications-class device with a control interface, an interrupt notification endpoint and a pair of bulk endpoints. Full speed advertises 64-byte bulk packets and high speed 512-byte packets. Enumeration follows the host's control-read length exactly: a positive length truncates the descriptor answer, while a zero-length control read completes with only its status stage because USB gives it no data stage. String descriptors use `wIndex` as the USB language field: the language table is requested with zero, while text is answered only in the advertised language. ACM line coding and control-line state are accepted and reported because host serial drivers expect them, but they do not reframe recovery bytes: the bulk pipes carry the ordered bytes unchanged. Reserved control-line bits are refused rather than being silently discarded.
        """#)

        DocText(#"""
        Enumeration state is protocol evidence owned by the function rather than an assumption left to controller integration. Endpoints cannot be configured straight from the post-reset default state: a nonzero `SET_CONFIGURATION` is valid only after `SET_ADDRESS` has moved the device to USB's addressed state, while re-addressing is refused once configured. Deconfiguration keeps the assigned address; bus reset and disconnect are what return enumeration to the default state. A reset is itself attachment evidence, so the function does not depend on a controller first manufacturing a separate attach event. Endpoint configuration failure is fail-closed as well: because controller hardware is not required to make multi-endpoint configuration atomic, the function retires any partial endpoint shape before stalling the control request.
        """#)

        DocText(#"""
        USB packet boundaries are transport mechanics, not message boundaries. OUT packets, including legal zero-length packets, are concatenated exactly before the recovery frame scanner sees them; IN traffic is chunked no larger than the advertised endpoint packet. When a nonempty write is an exact multiple of that packet size the device appends a zero-length packet, because otherwise a host controller read for more than one packet can remain open even though every byte reached the wire; the terminator contributes no recovery byte. Reception offers the controller exactly one advertised-maximum-sized packet window even when the platform pinned a larger allocation. Spare memory is never USB packet storage, never contributes to erasure cost and cannot make a packet legally larger; a controller that nevertheless claims a negative or oversized packet is wire damage and fails the link rather than having its impossible bytes truncated into the stream or silently starving recovery. Control data reception is confined to the exact pending stage and counts are validated before they become memory ranges; an impossible count stalls that control request rather than trapping in the recovery kernel or writing spare descriptor scratch. A controller error, a reset/disconnect after configuration, deconfiguration or a repeated configuration can also drop bytes already committed to a frame, so the link fails instead of silently inventing a contiguous stream. Endpoint halt is not a software pretence either: endpoint status reads the controller's state and the standard feature requests perform the exact hardware transition or stall. The composition-owned `UsbDeviceController` copies each control or bulk payload synchronously into controller storage; no asynchronous DMA buffer lifetime crosses into the recovery program. The function erases its own pinned receive packet bytes as they are consumed and erases the bounded packet window after a stream-ending bus event, because erase credentials must not survive as a second transport copy after the recovery program scrubs its frame memory.
        """#)

        DocText("Serial terminals").docHeading(1).tocID("serial-terminals")

        DocText(#"""
        A serial device opened by `tarwin-recover` is put into raw eight-bit mode with no flow control. Raw mode is not optional hygiene: canonical input, echo, carriage-return translation and control-character handling all corrupt binary frames. Pseudoterminal tests intentionally begin in cooked mode so the host kernel proves that the open path really enters raw mode before any frame is trusted. The open itself is non-blocking because a physically absent line must not trap the recovery operator before bounded cable behavior can begin.
        """#)

        DocText(#"""
        Baud-rate encoding is platform-specific. Darwin termios speed values are numeric rates; Linux and musl use `B…` encoded constants, including their extended rates through 4 Mbit/s where those constants exist. `openRecoveryDevice` translates the requested rate into the platform representation and refuses a rate the platform cannot express before changing the terminal. A successful speed test therefore compares against the platform's own `cfsetspeed` reference rather than assuming the integer 115200 has the same meaning on every host.
        """#)

        DocText("Evidence boundaries").docHeading(1).tocID("evidence-boundaries")

        DocText(#"""
        Unix-socket tests prove framing, reassembly, recovery sequencing and file export behavior. Pseudoterminal tests additionally prove the host terminal discipline on that host kernel. QEMU serial tests prove the recovery program and UART drivers on machine code. USB CDC ACM tests prove device-side enumeration, control behavior, endpoint-halt status/feature transitions, stream loss at endpoint-retiring configuration changes and packet-to-stream behavior against the controller contract, but not a concrete controller, host operating-system enumeration or a physical cable. None of these alone proves production storage or machine composition; report each boundary separately.
        """#)
    }
}
