# Platform devices

Regular Swift user-space driver code. It turns the machine's firmware
description into DeviceKit platform nodes (DeviceKit.md section 10.4): a
flattened device tree, or the ACPI namespace, becomes one inventory of nodes
with `dt.*` or `acpi.*` properties and the resources each device was given.

| Piece | What it does |
|---|---|
| `deviceTreePlatformNodes` | Reads a flattened device tree: every enabled node with a `compatible`, its register blocks translated through each ancestor's `ranges` to CPU addresses, its interrupt specifiers split by the controller's `#interrupt-cells` |
| `AMLNamespace` | Loads DSDT and SSDT definition blocks and evaluates objects: an AML interpreter with operation-region, index and buffer fields |
| `acpiPlatformNodes` | Walks the namespace as ACPI initialization does (`_INI`, `_STA`) and describes each present device from `_HID`, `_CID`, `_UID`, `_ADR`, `_CRS` and `_PRW` |
| `acpiResources` | Decodes a resource template into memory blocks, port blocks and interrupts |
| `platformInventory` | Composes either source into a `PlatformInventory`, indexed by path, parent and identity |

A node's identities are ordered most specific first (each `compatible`
string; `_HID`, then each `_CID`). `PlatformNode.matchRank` and
`PlatformInventory.candidates(for:)` try a DeviceKit match dictionary against
each identity in turn and report which one matched.

Firmware is not trusted. A malformed tree is refused whole. AML runs under a
step budget, a nesting bound and size bounds, and reaches hardware only
through the `AMLHost` it is given; `AMLIsolatedHost` refuses every access.
What could not be evaluated is listed in `PlatformInventory.diagnostics`
instead of being guessed.

Not carried out by the interpreter: `Load` and `Unload`, bank fields, data
table regions, fields behind a GPIO or serial-bus connection, and the `Match`
of non-integer elements. A table using one of these stops loading at that
point and the failure is reported. `Sleep`, `Stall` and mutexes do not wait.
The inventory is built once; ACPI `Notify` (hot add and removal) is not
followed. Device-tree nodes the kernel drives itself (CPUs, interrupt
controllers, timers) are listed like any other; the registry decides what a
driver may bind.

## Registry binding

The kernel enumerates firmware devices itself and its registry is where their
slots come from, but a registry record carries no `compatible` list, `_CID`
or `_UID`. `PlatformInventory.bind(_:stableIdentity:)` says which registry
node each description belongs to, so the manager can set the node's `dt.*` or
`acpi.*` properties from it. The two are joined by stable identifier, derived
from the firmware path as the kernel writes it (`PlatformNode.busPath`). A
description is withheld and reported when the registry's record gives the
device registers or interrupts firmware does not describe for it, or when the
identifier does not single out one device (decision PD-030).

## Tests

`swift test --filter PlatformDevicesTests` (run suites individually).
`MachineTests` take QEMU's own device trees and ACPI tables as input and then
drive the real-time clock found through them; they need
`qemu-system-aarch64`, `qemu-system-riscv64` and `qemu-system-x86_64` on
`PATH` (or `TARWIN_QEMU_AARCH64`, `TARWIN_QEMU_RV64`, `TARWIN_QEMU_X64`)
built with the qtest accelerator, and skip without them.
`RegistryTests` bind this package's inventory to the kernel's own enumeration
(`TarwinFirmware`) of the same firmware and require the two to name the same
devices; `testBindingCostPerDeviceStaysFlat` is the binding's benchmark.
