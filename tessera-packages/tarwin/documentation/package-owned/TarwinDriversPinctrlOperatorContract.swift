import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/pinctrl/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "Pin control", path: "tarwin/drivers/pinctrl/operator-contract")
enum TarwinDriversPinctrlOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The driver of the generic device-tree pin controller (`pinctrl-single`,
        `pinconf-single`): a block of registers, one per pin or one bit field per
        pin, in which a field selects what the pin is connected to. It provides
        the `PinControl` family (DeviceKit.md 14.3, Tarwin.md 19.2), which
        `drivers/scmi`'s `PlatformServices` defines. A device whose pins firmware
        describes by a state below such a controller (`pinctrl-0 = <&uart0_pins>`)
        gets them muxed through this family, by way of the manager.

        - `PinController` is the family's interface. Its unit is a state: a set of
          pins with a function each, and optionally a configuration. States are
          numbered on the controller and found by firmware's handle. A selected
          state holds its pins; a state that needs a held pin is refused and
          nothing is written. `select(state:replacing:)` moves a device between
          its own states in one step.
        - `PinctrlSinglePins` is the controller. Selecting costs one read and one
          write per pin of the state, whatever the number of pins and states of
          the controller, and changes only the function bits and, on a
          configurable controller, the bits the state says something about. A
          released pin goes to the controller's off function when it has one.
          A pin's bias, input Schmitt trigger, drive strength, slew rate and low
          power mode are read and changed through the encodings of the state that
          holds it.
        - `PinGPIOController` is the pin controller's GPIO-muxing surface. A GPIO
          line's pin is requested before the manager hands that line to a consumer:
          the first firmware range covering the pin selects its GPIO function, the
          pin is owned independently of states, state selection and duplicate GPIO
          requests conflict atomically, and release applies the same unused-pin
          parking rule as a released state. Overlapping ranges resolve in firmware
          order and malformed ranges are diagnostics rather than partial evidence.
        - `PinctrlSingleDriver` is the DeviceKit `Driver`. Starting and stopping
          touch no register, so pins firmware set up keep working until the
          manager selects. States the registers cannot hold are not offered and
          are reported. Suspending to `off` saves every register and resuming
          writes back those that changed; lighter states touch nothing.
          `PinctrlSingleEnvironment` is what it needs from the driver's process.
        - `pinctrlSingleDescription(deviceTree:path:)` reads the binding from a
          flattened device tree in one pass: the controller's properties, its
          `pinctrl-single,gpio-range` tuples and every node below it with
          `pinctrl-single,pins` or `pinctrl-single,bits`. Each GPIO range keeps the
          phandle and name of its range node, its first pin and count, and the
          function value that muxes those pins as GPIO; malformed ranges refuse the
          controller rather than being guessed. A damaged tree is refused.
        - `PinctrlSingleSimulation` is a register-level model with an oracle
          (`findings`: accesses of the wrong width or outside the block), power
          loss and removal, and a writer of flattened device trees.
        """#)

        DocText("Evidence").docHeading(1).tocID("evidence")

        DocMarkdown(#"""
        `tests/PinctrlSingleTests/DriverTests.swift` runs the driver on the model,
        including a seeded random run held to a reference written from the
        binding's rules. `DescriptionTests.swift` reads trees, damaged ones
        included. `ScaleTests.swift` shows each operation costs the same register
        accesses on 8 pins and on 60,000, and prints its time.

        No emulator available here has a `pinctrl-single` controller, so the model
        is written from the binding and nothing holds it to real hardware.
        """#)

        DocText("Not here").docHeading(1).tocID("not-here")

        DocMarkdown(#"""
        - The binding's interrupt-controller part and vendor compatibles with
          their quirks.
        - A production conformer of `PinctrlSingleEnvironment`. The platform
          composition layer already joins standard `gpio-ranges` to
          `PinGPIOController` and resolves a consumer's `pinctrl-N` state nodes;
          what remains here is the driver-runtime environment that gives
          `PinctrlSingleDriver` its register block and lifecycle services.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
