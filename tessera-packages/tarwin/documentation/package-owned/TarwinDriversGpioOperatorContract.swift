import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/gpio/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "GPIO", path: "tarwin/drivers/gpio/operator-contract")
enum TarwinDriversGpioOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The `GPIO` family (DeviceKit.md 10.3) and the drivers of two controllers:
        the ARM PrimeCell PL061, the eight-line controller of ARM server and
        virtual platforms (QEMU's `virt` machine wires its power key to one), and
        the Synopsys DesignWare APB GPIO, up to four ports of 32 lines, found in
        ARM and RISC-V systems-on-chip and some x86 ones. A device whose
        interrupt is a line of such a controller (a touchpad on I2C, a button, a
        card-detect switch) gets it through this family.

        - `GPIOBus` is the family. A controller's driver registers a
          `GPIOController`: lines numbered from zero, each made an input or an
          output, read, driven, and given an interrupt. A device's driver gets a
          `GPIOLineEndpoint`, which is the same narrowed to its one line
          (`GPIOScopedLine`, made by the manager from the node's GPIO resource).
        - A line's interrupt is an `InterruptSourceBackend`, so the device's driver
          wraps it in the same `InterruptSource` it would use for an interrupt of
          its own (DeviceKit.md 9.2): bound once to a port and key, masked from the
          notification until `complete`, and notified again when a level still
          holds. Triggers are either edge, both edges, and either level.
        - `PL061Lines` is the controller. It keeps what it programmed, so changing
          one line reads no register and everything can be programmed again after
          power loss. Serving the controller's interrupt masks every line that
          asks, so the controller's own interrupt can be completed at once and one
          slow device driver never holds up the other seven lines. An edge that
          arrives while its line is masked is kept and notified after `complete`.
        - `PL061Driver` is the DeviceKit `Driver`: it matches `arm,pl061` and ACPI
          `ARMH0061`, leaves lines firmware drives as they are, registers a
          `PL061Bus` on its node, turns the lines' interrupts off for every
          suspended state and restores directions, levels, triggers and enables on
          resume, and ends the family on stop and removal. A line whose driver's
          port is gone loses its interrupt instead of storming.
          `PL061Environment` is what it needs from the driver's process.
        - `PL061Simulation` is a register-level Swift model with the pins' other
          side, and an oracle (`findings`: registers that do not exist, a line
          driven from both sides).

        - `DesignWareGPIOLines` is the DesignWare controller (decision PD-094),
          built the same way. Lines are numbered `port * 32 + pin`; only port A's
          lines interrupt. It knows both register layouts (the standard one and
          the relocated interrupt block of `APMC0D81`). Where the build has no
          both-edge detection, a both-edge line is followed: its polarity is
          pointed away from the level it has, after the latch is cleared, and
          the level is read again so a move between two register accesses is
          never left unseen. A followed line that moved while the controller was
          suspended, with or without power, is notified once on resume.
        - `DesignWareGPIODriver` matches `snps,dw-apb-gpio`, `apm,dw-apb-gpio` and
          ACPI `APMC0D07`, `HISI0181`, `FUJI200A` and `APMC0D81`, with one
          interrupt for port A or one per line, and otherwise behaves as
          `PL061Driver` does. `designWareGPIODescription(deviceTree:path:)` reads
          the ports and their widths from a device tree;
          `designWareGPIODescription(acpiPorts:)` validates the same properties
          after ACPI `_DSD` decoding (`drivers/platform` performs that decoding);
          `DesignWareGPIOEnvironment` is what the driver needs from its process.
        - `DesignWareGPIOSimulation` is the register-level model of both layouts,
          with and without both-edge detection, with the pins' other side, moves
          scheduled between two register accesses, power loss, and an oracle.
        """#)

        DocText("Evidence").docHeading(1).tocID("evidence")

        DocMarkdown(#"""
        `tests/DesignWareGPIOTests` runs the DesignWare driver on its model only:
        QEMU does not model the controller, so nothing holds the model to an
        emulator, and the register behavior is the databook's as Linux's
        `gpio-dwapb` uses it. `InterruptTests.testOperationCostStaysFlat` is the
        cost proof: register accesses per operation do not grow with the number
        of lines claimed or with history.

            swift test --filter DesignWareGPIOTests

        `tests/PL061GPIOTests/PL061Tests.swift` runs the driver on the model.
        `QEMUTests.swift` runs it on QEMU's PL061 (the `virt` machine, stopped,
        through the qtest protocol: registers, pins, and the interrupt as the
        interrupt controller sees it), and holds the model to the emulator: the
        same seeded run of operations has to show the driver the same thing on
        both at every step. Those tests skip where `qemu-system-aarch64` is not
        on `PATH` (or named by `TARWIN_QEMU_AARCH64`).

            swift test --filter PL061GPIOTests
        """#)

        DocText("Not here").docHeading(1).tocID("not-here")

        DocMarkdown(#"""
        - Other controllers (Intel and AMD pad controllers, I2C expanders), pin
          multiplexing, pull resistors, debounce and wake configuration.
        - A conformer of `PL061Environment` or `DesignWareGPIOEnvironment`, and the
          driver runtime that calls `drivers/platform`'s `PlatformGPIORegistry` while
          answering `connect`: that runtime does not exist yet.
        - Real hardware: nothing has run on a physical PL061 or DesignWare
          controller.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
