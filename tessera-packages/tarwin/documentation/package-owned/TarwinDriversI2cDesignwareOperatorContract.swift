import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/i2c-designware/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "DesignWareI2C", path: "tarwin/drivers/i2c-designware/operator-contract")
enum TarwinDriversI2cDesignwareOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The driver of the Synopsys DesignWare I2C controller (DW_apb_i2c) as a bus
        master: the I2C controller of Intel and AMD laptops (where the touchpad and
        touch screen hang off it) and of many ARM and RISC-V systems on a chip. It
        provides the `I2C` family (DeviceKit.md 10.3) that `drivers/i2c-hid` and any
        other driver of a device on the bus connects to.

        - `DesignWareI2CMaster` is the controller: it identifies the block, sizes
          its FIFOs (from the parameter register, or by measuring when the block was
          built without one), works out SCL timing, and carries one transaction at a
          time: a write, a repeated start and a read, as `I2CBus` defines it. It
          keeps the command FIFO fed and the receive FIFO drained, sleeping on the
          controller's interrupt in between, or polling when the controller has no
          interrupt. Every wait is bounded by the transaction's length on the wire.
        - Timing (`DesignWareI2CTiming`) comes from, in order: counts firmware gives
          for a speed class (ACPI `SSCN`, `FMCN`, `FPCN`, `HSCN`), the input clock's
          rate (the counts are then computed to meet the I2C minimum high and low
          periods and never exceed the nominal rate), or the counts firmware left in
          the registers. With none of them the driver refuses to start. Each device
          is clocked at the fastest class that neither it, the bus, nor the
          controller exceeds: standard (100 kHz), fast (400 kHz), fast-plus (1 MHz)
          or, on a controller whose parameter register proves the mode, high-speed
          (3.4 MHz). A high-speed transaction carries its master-code prefix at the
          exact fast-mode timing before the data phase switches to the high-speed
          counts; without both timings the transaction is refused before the wire.
          Firmware high-speed counts never widen a controller built without the
          mode. A rate below 100 kHz is met exactly when the clock is known.
        - Errors follow the family's contract: an address nobody acknowledges, a
          bus that times out and a held data line are `deviceNotResponding`; a
          device that stops acknowledging, a bus lost to another master and a
          transaction the controller cut short are `hardware`. After each the
          controller is aborted or disabled as needed, so the next transaction
          starts clean. Where the controller was built to (and the clock is known),
          a data line a device holds low is clocked free.
        - `DesignWareI2CDriver` is the DeviceKit `Driver`: it matches the ACPI IDs,
          the `snps,designware-i2c` device-tree binding and the Intel chipset PCI
          functions (which sit in a wrapper with its own reset lines and a clock the
          chip fixes), registers a `DesignWareI2CBus` (`I2CController`) on its node,
          disables the controller for every suspended state and sets it up from
          nothing on resume, and ends the bus on stop and removal.
          `DesignWareI2CEnvironment` is what it needs from the driver's process.
        - `DesignWareI2CSimulation` is a register-level Swift model of the
          controller with devices on its wire (`SimulatedI2CTarget`,
          `SimulatedI2CMemory`), on its own clock. It is the oracle too: `findings`
          records what hardware would not forgive (a register written while enabled,
          a FIFO overrun, SCL periods below the I2C minimum, a device clocked faster
          than it takes). It can hold the clock or the data line, lose arbitration,
          lose power and disappear.

        Evidence: `tests/DesignWareI2CTests` runs the master and the driver against
        the model, including the `I2CHID` class driver bringing up and reading a
        keyboard through the controller, random transactions and random faults,
        high-speed mode's single fast-mode master-code prefix per transaction and
        its capability/firmware-timing refusals, and `testTransactionCostStaysFlat`
        (register accesses per transaction do not grow with history, nor per byte
        with length). No emulator here models this controller, so nothing has run
        against one, nor against hardware.

            nice -n 10 swift test -j 2 --filter DesignWareI2CTests

        Not here: the controller as a bus slave, SMBus alert and block transfers
        with a length the device chooses, DMA, the AMD and Baikal variants whose
        registers differ, and controllers that have no stop bit in their command
        register (blocks older than version 1.20).
        `DesignWareI2CEnvironment` has no conformer outside the tests, because the
        driver runtime that would supply it does not exist; the same holds for the
        manager's side that scopes an `I2CScopedDevice` to a device's address.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
