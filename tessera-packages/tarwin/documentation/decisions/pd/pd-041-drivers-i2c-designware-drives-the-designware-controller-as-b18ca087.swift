import DocKit

/// DocKit conversion of `PD-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-041 — drivers/i2c-designware drives the DesignWare controller as a master only, in standard…", path: "tarwin/decisions/pd/pd-041-drivers-i2c-designware-drives-the-designware-controller-as-b18ca087")
enum DecisionPD041DriversI2cDesignwareDrivesTheDesignwareB18CA087 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `drivers/i2c-designware` drives the DesignWare controller as a master only, in standard, fast and fast-plus mode, and requires the stop and restart bits in the command register. SCL counts come, in order, from firmware's per-class counts, from the input clock's rate (computed to meet the I2C minimum high and low periods without exceeding the nominal rate), or from the counts found in the registers; with none the driver refuses to start. A device is clocked at the fastest class not above its own rate, the bus's and the controller's; a rate below 100 kHz needs the clock's rate. A transaction may take twice its length on the wire plus 50 ms, then it is aborted and reported as `deviceNotResponding`. A held data line is clocked free only on controllers that keep the bus-clear control bit and only when the clock's rate is known (the stuck timeouts are 35 ms). Suspend disables the controller and resume sets it up from nothing. Intel chipset functions are matched by PCI ID with the clock the chip fixes (120 MHz for Sunrise Point, 216 MHz from Cannon Lake on) unless firmware gives one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit names the family but no controller. These are the conservative choices: never clock a device faster than firmware says it takes, never guess timing, bound every wait, and keep nothing in the controller across a power loss. The PCI IDs and clocks were written from memory of public driver sources and were checked against neither those sources nor hardware; a wrong match fails closed at the component-type check.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2455, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
