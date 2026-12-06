import DocKit

/// Conceptual documentation for Tarwin's SPI family and its first hardware
/// controller driver, the ARM PrimeCell PL022.
@DocPage(title: "SPI and the PL022 controller", path: "tarwin/drivers/spi-pl022")
enum SPIAndPL022 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        SPI is a synchronous full-duplex bus. A transaction is not a write followed by an unrelated read: every frame the controller clocks out clocks exactly one frame in while chip select remains asserted. Tarwin's SPI family exposes that truth directly. A caller supplies outgoing frames and a count of trailing zero-padded frames; the result is one input frame for every clocked frame, in wire order.
        """#)

        DocText("Whole transactions").docHeading(1).tocID("whole-transactions")

        DocText(#"""
        Chip-select ownership is the transaction boundary. A controller serializes transactions and never interleaves frames from two targets. Validation happens before the select edge: empty or overlong exchanges, bits that do not fit the target's frame width, unsupported chip selects and unreachable clock rates are refused with no device-visible register write. This is the low-speed-bus equivalent of write-nothing refusal.
        """#)

        DocText(#"""
        Device drivers receive a scoped endpoint, not raw controller access. The endpoint pins the chip-select index, frame width, clock mode and maximum clock rate that firmware or composition evidence assigned to that device. A driver for flash, a touchscreen controller or a sensor cannot accidentally or maliciously reprogram another device's electrical mode merely because both share a controller.
        """#)

        DocText("PL022 evidence").docHeading(1).tocID("pl022-evidence")

        DocText(#"""
        The PL022 driver claims Motorola-format host-mode SPI only. It supports the part's four-to-sixteen-bit frames, all four clock polarity and phase combinations, its eight-entry transmit and receive FIFOs, and the architected clock divider input divided by CPSDVSR times SCR+1. The driver chooses the fastest established clock not above the peripheral's limit; it never rounds upward and never guesses the controller input clock because the part has no register that proves it.
        """#)

        DocText(#"""
        Transfers use bounded polling rather than interrupts because the family operation is already synchronous and serialized. Bounded does not mean timing by instruction count: the controller's status bits decide progress, and an unresponsive register file becomes terminal hardware evidence after a generous finite number of stalled polls. On success or failure the serial port is disabled so chip select is not left asserted across the next owner's operation.
        """#)

        DocText(#"""
        The PL022 has one native chip-select output. Systems that put several SPI devices behind GPIO-controlled demultiplexing must describe that routing honestly as board composition. The controller driver must not invent chip-select numbers it cannot electrically select.
        """#)

        DocText("What simulation proves").docHeading(1).tocID("simulation")

        DocText(#"""
        The Swift PL022 model includes the peripheral end of the wire and follows QEMU's independent device model for FIFO occupancy, loopback, exact rather than line-speed transfer, status-bit derivation and receive-FIFO stall behavior. Tests therefore prove frame order, full-duplex answer accounting, validation ordering and lifecycle refusal against behavior a hardware implementation would expose. They do not prove electrical timing, pinmuxing, reset ordering or physical board routing; documentation must not broaden them into those claims.
        """#)

        DocText(#"""
        TI synchronous serial format, Microwire format, peripheral mode, interrupt-driven asynchronous completion and DMA remain outside the implemented surface. They are not missing details of SPI's Motorola host-mode contract. If a future device needs one of them, its evidence and client contract must be added explicitly rather than smuggled through the existing SPI endpoint.
        """#)
    }
}
