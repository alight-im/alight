# GPIO

The `GPIO` family (DeviceKit.md 10.3) and the driver of the ARM PrimeCell
PL061, the eight-line controller of ARM server and virtual platforms
(QEMU's `virt` machine wires its power key to one). A device whose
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

## Evidence

`tests/PL061GPIOTests/PL061Tests.swift` runs the driver on the model.
`QEMUTests.swift` runs it on QEMU's PL061 (the `virt` machine, stopped,
through the qtest protocol: registers, pins, and the interrupt as the
interrupt controller sees it), and holds the model to the emulator: the
same seeded run of operations has to show the driver the same thing on
both at every step. Those tests skip where `qemu-system-aarch64` is not
on `PATH` (or named by `TARWIN_QEMU_AARCH64`).

    swift test --filter PL061GPIOTests

## Not here

- Other controllers (DesignWare, Intel and AMD pad controllers, I2C
  expanders), pin multiplexing, pull resistors, debounce and wake
  configuration.
- A conformer of `PL061Environment`, and the manager code that builds a
  `GPIOScopedLine` from a node's GPIO resource: the driver runtime does
  not exist yet.
- Real hardware: nothing has run on a physical PL061.
