import DocKit

/// Conceptual documentation for DesignWare I2C high-speed-mode evidence.
///
/// The page explains why high-speed operation is a hardware capability and
/// a two-phase wire contract rather than merely a faster SCL number, and how
/// the driver proves both sides before admitting a transaction.
@DocPage(title: "DesignWare I2C high-speed mode", path: "tarwin/drivers/designware-i2c-high-speed")
enum DesignWareI2CHighSpeedDocumentation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        I2C high-speed mode is not fast mode clocked harder. A 3.4 MHz transaction begins with the high-speed master code while the bus is still using fast-mode timing. Only after that prefix and the repeated start may the controller use the high-speed SCL counts for the addressed data phase. Treating the mode as one flat clock rate would violate the wire contract even if the arithmetic rate looked correct.
        """#)

        DocText("Capability evidence").docHeading(1).tocID("capability-evidence")

        DocText(#"""
        The DesignWare controller's parameter register is the capability evidence. Speed-mode value three proves a high-speed implementation; a controller reporting standard or fast capability never has the mode enabled because a target or firmware property asks for it. ACPI HSCN counts are timing evidence, not capability evidence. HSCN attached to a controller whose parameters do not report high speed is contradictory input and is refused rather than guessed as either a firmware mistake or an undocumented capability.
        """#)

        DocText(#"""
        High-speed hardware still needs exact fast-mode timing. The master-code prefix is part of every transaction and is clocked with the fast-mode high and low counts. Those counts can come from explicit firmware objects, computation from the input clock, or valid counts left by firmware in the fast-mode registers. A high-speed data phase admitted without them would make the first byte of the transaction unaccounted evidence, so admission stops before a register write or bus start.
        """#)

        DocText("Two-phase programming").docHeading(1).tocID("two-phase-programming")

        DocText(#"""
        When a target and bus policy both allow the 3.4 MHz class, the driver programs fast-mode counts for the prefix, high-speed counts for the data phase, control encoding three and the target address while the controller is disabled. It then enables the controller once. Fast-mode Plus remains control encoding two because it uses the same fast-mode register pair with different timing; it is not high-speed mode and carries no master code.
        """#)

        DocText(#"""
        Every new high-speed transaction needs the master-code prefix again. A repeated start inside one write-then-read transaction does not repeat it. A stop, abort, timeout recovery, power loss or controller disable ends the transaction epoch, so the next admitted transaction must carry the prefix once more. The simulation counts these prefixes and includes their byte on the wire; this is behavioral evidence of the protocol shape, not a tuning constant.
        """#)

        DocText("Timing evidence").docHeading(1).tocID("timing-evidence")

        DocText(#"""
        High-speed SCL timing uses the high-speed spike-length register and the I2C minimum high and low periods for the 3.4 MHz class. Standard, fast and Fast-mode Plus use the fast-mode spike-length register. Explicit firmware counts win over computed counts because board and integration delays are firmware evidence the driver cannot measure. In every case the resulting clock may be slower than the nominal class; it may never be faster than the target or the firmware-described bus.
        """#)

        DocText(#"""
        A device rated below the full high-speed class does not receive a 3.4 MHz clock merely because the controller supports one. The family ranks speed classes conservatively: a target between Fast-mode Plus and full high speed remains at the fastest established class not above its own rating. This is slower than theoretically optimal bus use and intentionally avoids inventing a nonstandard intermediate device rating.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        The package tests exercise the production master against the register-level Swift model. They prove target data ordering, one master code per transaction, high-speed/fast control switching, capability fallback, contradictory HSCN refusal, missing fast-prefix timing refusal before device-visible writes, firmware-count precedence and flat register-access cost. They do not prove interoperability with a physical DW_apb_i2c block, analog rise and fall times, bus capacitance or a real high-speed peripheral; no emulator available to this workspace models the controller independently.
        """#)
    }
}
