import DocKit

/// GPIO-controlled SPI chip selects as exact board composition evidence.
@DocPage(title: "GPIO-controlled SPI chip selects", path: "tarwin/drivers/spi-gpio-chip-selects")
enum GPIOSPIChipSelects {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Many boards wire the logical chip selects of one SPI controller through GPIO lines. That routing is board control, not extra hardware inside the SPI controller. Tarwin represents it as a composition in front of a single-select controller: each logical select has exactly one firmware-proven GPIO owner, and the upstream controller is never published as an independent multi-select device.
        """#)

        DocText("Firmware evidence").docHeading(1).tocID("firmware-evidence")

        DocText(#"""
        On device-tree systems the controller's `cs-gpios` property is the evidence. Entry order is the chip-select number: the first entry serves select zero, the second select one, and so on. The GPIO specifier must be the standard two-cell form of pin and flags. Tarwin understands the active-low flag and refuses unsupported flags, wrong widths, truncated entries, unknown controller references and duplicated lines. It does not treat malformed bytes as an empty list and then fall back to native select zero.
        """#)

        DocText(#"""
        `PlatformSPIRegistry` resolves each decoded line to the GPIO controller's registry node. The result is assignment evidence, not ownership by itself: the manager or composition builder still has to acquire the scoped GPIO line and its required pinmux lease before constructing the controller. Empty valid evidence means the board has no GPIO chip selects. Malformed evidence means the composition may not be published.
        """#)

        DocText("Polarity").docHeading(1).tocID("polarity")

        DocText(#"""
        A direct chip-select wire has one polarity. The GPIO flag and the SPI device's `spi-cs-high` or ACPI select polarity must describe the same electrical behavior. Tarwin does not invert twice and does not choose one source over the other. Contradictory evidence is firmware rejection before a device-visible write. Active-low and active-high devices can coexist only because each device has its own exact GPIO line.
        """#)

        DocText("Transfer ownership").docHeading(1).tocID("transfer-ownership")

        DocText(#"""
        Construction parks every line inactive. A transfer then validates the logical frame shape and the rewritten upstream target before touching a GPIO line, serializes against all other transfers, asserts only the selected line, performs the complete full-duplex upstream transaction and deselects that line. Unselected lines are never scanned or rewritten per transfer, so the cost does not grow with the number of chip selects or with transfer history.
        """#)

        DocText(#"""
        An upstream transfer failure is still followed by deselection. If that deselection cannot be proven, the completed transfer's answer is not rewritten after the fact: the frames already clocked remain exact. What changes is ownership evidence. The composition records the loss terminally and refuses later transfers rather than pretending it knows whether the peripheral is still selected. Recovery belongs to explicit board reset or removal evidence, never to a retry that guesses.
        """#)

        DocText("Evidence limits").docHeading(1).tocID("evidence-limits")

        DocText(#"""
        This surface covers direct one-GPIO-per-device routing. It is not a general demultiplexer or expander driver: a GPIO that feeds address inputs of a demultiplexer, a decoder with shared enable lines or firmware-managed multiplexing behind firmware calls needs its own exact board evidence and control surface. Simulation and host tests prove ordering, validation-before-write behavior, target rewriting and failure ownership; they do not prove rise time, pinmux correctness on a physical board or that a particular machine routes its pins this way.
        """#)
    }
}
