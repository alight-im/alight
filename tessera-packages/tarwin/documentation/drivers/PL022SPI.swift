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
        Device drivers receive a scoped endpoint, not raw controller access. The endpoint pins the chip-select index and assertion polarity, frame width, clock mode and maximum clock rate that firmware or composition evidence assigned to that device. A driver for flash, a touchscreen controller or a sensor cannot accidentally or maliciously reprogram another device's electrical mode merely because both share a controller.
        """#)

        DocText("Platform composition").docHeading(1).tocID("platform-composition")

        DocText(#"""
        Firmware says more than a bare chip-select number. ACPI `SpiSerialBus` resources and device-tree `spi-*` properties name the controller path, select polarity, wire form, frame width, clock phase and polarity and maximum rate. `PlatformSPIRegistry` joins that evidence to the controller's registry node and returns a scoped endpoint whose target is exactly the firmware target. It refuses unbound controllers, absent or ambiguous connections, frame widths outside the family contract and three-wire devices rather than narrowing evidence silently.
        """#)

        DocText(#"""
        The present SPI family is a full-duplex contract, so a three-wire half-duplex peripheral cannot be represented honestly by it. The correct expansion is an explicit half-duplex family surface, not an undocumented narrowing of the transfer result. Chip-select polarity is representable and is carried through the target: active-high devices may compose against controllers that implement it, while a controller that cannot drive that polarity must refuse before touching its register file.
        """#)

        DocText("PL022 evidence").docHeading(1).tocID("pl022-evidence")

        DocText(#"""
        The PL022 driver claims Motorola-format host-mode SPI only. It supports the part's four-to-sixteen-bit frames, all four clock polarity and phase combinations, its eight-entry transmit and receive FIFOs, and the architected clock divider input divided by CPSDVSR times SCR+1. The driver chooses the fastest established clock not above the peripheral's limit; it never rounds upward and never guesses the controller input clock because the part has no register that proves it.
        """#)

        DocText(#"""
        Transfers use bounded polling rather than interrupts because the family operation is already synchronous and serialized. Bounded does not mean timing by instruction count: the controller's status bits decide progress, and an unresponsive register file becomes terminal hardware evidence after a generous finite number of stalled polls. On success or failure the serial port is disabled so chip select is not left asserted across the next owner's operation.
        """#)

        DocText(#"""
        The PL022 has one native chip-select output, driven active low. Direct one-GPIO-per-device routing is represented by the GPIO chip-select composition documented separately: it rewrites logical targets to the PL022's one physical target while owning each device's select line around the whole transaction. The controller driver itself still does not invent chip-select numbers it cannot electrically select or assert the opposite polarity silently; further demultiplexers need their own exact board evidence.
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
