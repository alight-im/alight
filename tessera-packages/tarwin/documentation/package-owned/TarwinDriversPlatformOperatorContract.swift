import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/platform/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "Platform devices", path: "tarwin/drivers/platform/operator-contract")
enum TarwinDriversPlatformOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Regular Swift user-space driver code. It turns the machine's firmware
        description into DeviceKit platform nodes (DeviceKit.md section 10.4): a
        flattened device tree, or the ACPI namespace, becomes one inventory of nodes
        with `dt.*` or `acpi.*` properties and the resources each device was given.

        | Piece | What it does |
        |---|---|
        | `deviceTreePlatformNodes` | Reads a flattened device tree: every enabled node with a `compatible`, its register blocks translated through each ancestor's `ranges` to CPU addresses, its interrupt specifiers split by the controller's `#interrupt-cells` and translated through `interrupt-map` nexus nodes, and the power-plane services and lines firmware points at |
        | `AMLNamespace` | Loads DSDT and SSDT definition blocks and evaluates objects: an AML interpreter with operation-region, index and buffer fields |
        | `acpiPlatformNodes` | Walks the namespace as ACPI initialization does (`_INI`, `_STA`) and describes each present device from `_HID`, `_CID`, `_UID`, `_ADR`, `_CRS` and `_PRW` |
        | `acpiResources` | Decodes a resource template into memory blocks, port blocks, interrupts, I2C, SPI and UART serial-bus connections (`I2cSerialBus`, `SpiSerialBus`, `UartSerialBus`), interrupts that are a GPIO controller's pin (`GpioInt`) and general-purpose pins a device owns (`GpioIo`) |
        | `acpiDeviceProperties` | Decodes the Device Properties pairs of `_DSD` into ordered typed values, keeping key bytes and namespace references exact while leaving other well-formed device-data UUIDs to their owners |
        | `designWareGPIODescription(acpi:controller:)` | Reads a DesignWare GPIO controller's port indexes and widths from the `_DSD` device properties of its child devices, including children too data-like to become platform nodes themselves |
        | `PlatformGPIORegistry` | Joins a consumer node's GPIO interrupt and owned-line resources to the controller's registry node and validates the scoped line a manager hands back; device-tree interrupts resolved to a GPIO controller are carried in the same `gpioInterrupt` form as ACPI `GpioInt`, and an owned ACPI `GpioIo` line keeps its direction restriction on the endpoint |
        | `PlatformI2CRegistry` | Joins a consumer node's I2C bus connection to the controller's registry node and scopes the controller implementation to exactly the address and speed firmware assigned, refusing absent, ambiguous or unbound controller evidence |
        | `PlatformSPIRegistry` | Joins a consumer node's SPI bus connection to the controller's registry node and scopes the controller implementation to exactly the chip-select number and polarity, frame width, clock mode and maximum clock firmware assigned; three-wire evidence is refused because the full-duplex family cannot represent it |
        | `PlatformPowerRegistry` | Joins a consumer node's power-plane dependencies — clocks, resets, power domains, interconnect paths and supplies — to the registry nodes of the controllers firmware names, so the manager learns exactly which dependencies the implementation it connects answers for; GPIO lines and pin-control states are dependencies of their own families, not of this index |
        | `PlatformPinControlRegistry` | Joins every state a consumer's `pinctrl-N` properties list to the registry node of the pin controller below which the state is described, preserving the property position, name, firmware handle and state path so the manager can select exactly the states one controller implementation answers for |
        | `platformInventory` | Composes either source into a `PlatformInventory`, indexed by path, parent and identity |

        A node's identities are ordered most specific first (each `compatible`
        string; `_HID`, then each `_CID`). `PlatformNode.matchRank` and
        `PlatformInventory.candidates(for:)` try a DeviceKit match dictionary against
        each identity in turn and report which one matched.

        Device-tree interrupts are carried in the domain of the controller they
        reach. When the parent firmware names is an interrupt nexus, the device's
        specifier is looked up in its `interrupt-map` with `interrupt-map-mask`
        applied, following the row's parent unit address and specifier through any
        further nexus (decision PD-123). A malformed row or one that does not match
        means no interrupt resource, never the untranslated child-domain number;
        rows are indexed so unrelated rows do not cost a lookup anything.

        A device on an I2C bus carries `.i2c`: its controller's firmware path, its
        address and the bus speed (ACPI `I2cSerialBus`; in a device tree, `reg`
        under a node named `i2c`, with the controller's `clock-frequency`). For a
        HID over I2C device (`PNP0C50`, `hid-over-i2c`),
        `PlatformNode.hidDescriptorRegister` is the register its HID descriptor is
        read from: function 1 of the device's `_DSM`, or `hid-descr-addr`
        (decision PD-039). This is what `drivers/i2c-hid` needs from firmware.

        `PlatformI2C`'s `PlatformI2CRegistry` is the indexed family-connection view
        of that resource. `devices(of:)` answers every I2C connection of a consumer
        in resource order, each joined to its controller's registry node;
        `device(of:on:)` selects the one connection an undiscriminated family
        connection can mean, refusing zero or several on that controller. Evidence
        of a controller firmware names but the binding does not hold is refused
        rather than dropped, and `scopedDevice(for:controller:)` narrows the
        implementation the manager connected to the exact `I2CTarget`, so the
        consumer can name no other address or speed.

        A device behind a SPI or UART controller carries `.spi` or `.uart` the same
        way: the controller's firmware path and everything the driver needs to speak
        to it — chip select, wire mode, signaling and clock for SPI (ACPI
        `SpiSerialBus`; in a device tree, `reg` under a node named `spi` with the
        `spi-*` properties), line settings for UART (decision PD-134).

        `PlatformSPI`'s `PlatformSPIRegistry` is the indexed family-connection view
        of the SPI resource, built as `PlatformI2CRegistry` is. `devices(of:)`
        answers every connection in resource order, `device(of:on:)` selects the one
        connection an undiscriminated family connection can mean, and
        `scopedDevice(for:controller:)` narrows the implementation the manager
        connected to exactly the target firmware assigned. Chip-select polarity is
        carried through the `SPI` family rather than normalised away; a controller
        that cannot drive it refuses before touching hardware. Three-wire evidence
        is refused at the boundary because the family's present contract is full
        duplex.

        A pin of an ACPI `GpioIo` descriptor becomes one `.gpioLine` resource for
        each pin, in pin-table order. The controller path, pin number and exact
        input/output restriction are firmware evidence. `PlatformGPIORegistry`
        joins every line to its controller once: `lines(of:)` answers all of a
        consumer's assignments in resource order, `lines(of:on:)` selects the ones
        one controller implementation answers for without dropping an unknown
        controller elsewhere, and `line(of:on:)` is the fail-closed singular form
        for the common undiscriminated family connection. `scopedLine` checks the
        pin against the implementation and returns an endpoint that refuses input
        or output use firmware did not permit, so a device cannot silently turn an
        input-only sense pin into a driven output or sample an output-only pin.
        Multiple pins remain ordered by resource position; choosing among them is
        the consumer driver's own firmware-order contract, never an arbitrary
        registry choice.

        A device-tree node also carries `dependencies`: clocks, resets, power
        domains, interconnect paths, regulator supplies, GPIO lines and pin-control
        states. Each is the controller's firmware path and the unchanged cells (or,
        for a supply, the regulator node's path and phandle) firmware wrote; the
        platform-service implementation on that controller decides what the cells
        select, and `PowerControl` never reinterprets them. For a clock, reset or
        supply, `powerControlName` is the exact opaque spelling the device driver
        passes to `PowerControl`; differently spelled names never mean the same
        resource, and two supply names for one regulator spell one regulator.
        Entries of the firmware name lists (`clock-names` and the
        others) are carried where firmware gave one, as are the pin-control state
        nodes a `pinctrl-N` property lists. A reference to an unknown or ambiguous
        phandle resolves to nothing; references already whole before it are kept
        (decision PD-118).

        `PlatformPower`'s `PlatformPowerRegistry` is the indexed power-plane view of
        a binding, built as `PlatformGPIORegistry` is: one entry per bound node at
        construction, lookups that never walk unrelated devices. `dependencies(of:)`
        answers every power-plane dependency of a consumer in dependency order,
        each joined to its controller's registry node; `dependencies(of:on:)`
        selects exactly those one controller implementation answers for, which is
        what a family connection carries no discriminator for. A controller path
        that joins to no bound node refuses the whole list rather than silently
        dropping firmware evidence, and a controller node the registry does not
        hold is refused rather than guessed. GPIO lines and pin-control states are
        carried in the same `dependencies` list but are not power-plane services:
        the GPIO and PinControl families resolve them, so this index never answers
        them.

        `PlatformPins`'s `PlatformPinControlRegistry` is the corresponding indexed
        view of pin-control states. State nodes are data rather than devices, so a
        state is joined to the nearest described proper ancestor of its node: in a
        well-formed tree that ancestor is the pin controller, including when a
        grouping node without a device description sits between them. `states(of:)`
        answers every state a consumer lists, in dependency order and in the order
        of each `pinctrl-N` property; `states(of:on:)` selects those of one
        controller implementation. A state with no bound controller ancestor, or a
        controller registry node the binding does not hold, is refused rather than
        guessed. `stateNumber(for:controller:)` resolves the state's firmware
        handle through the implementation the manager connected, leaving selection
        and replacement policy to that manager.

        Firmware is not trusted. A malformed tree is refused whole. AML runs under a
        step budget, a nesting bound and size bounds, and reaches hardware only
        through the `AMLHost` it is given; `AMLIsolatedHost` refuses every access.
        What could not be evaluated is listed in `PlatformInventory.diagnostics`
        instead of being guessed.

        `power.wakeCapable` records that ACPI `_PRW` or a wake interrupt of `_CRS`,
        or a device-tree `wakeup-source`, says the device can wake. A well-formed
        `_PRW` also publishes the facts power management needs:
        `power.wakeSleepState` is the deepest system sleep the device says it wakes
        from, `acpi.wakeGpe` and `acpi.wakeGpeBlock` name the event, and
        `acpi.wakePowerResources` lists power resources by namespace path. A
        malformed `_PRW` is a diagnostic and none of those detail properties is
        invented.

        `Timer` reads the machine host's monotonic 100 ns clock; a host with no
        trustworthy clock refuses the operator rather than inventing time.

        `Load` and `LoadTable` add a definition block while firmware runs, from a
        buffer, a field, an operation region or a table the host holds
        (`AMLHost.table`), and tell firmware whether it loaded. `Load` stores the
        block's `DdbHandle`; `Unload` removes exactly the objects that block
        introduced, and a stale handle or any other value is a type error rather
        than a reference to another table. A data table region reads such a table
        and refuses writes; bank fields select their bank before every access;
        `Match` compares integers, strings and buffers as ACPICA does. `Stall` and
        `Sleep` wait through the machine host (`AMLHost.wait`), never disappear as a
        zero-length pause, and together have a bounded budget in one evaluation so
        firmware cannot suspend enumeration forever. Events are counting objects:
        `Signal` adds a pending wakeup, `Reset` discards them, and `Wait` consumes one
        or times out after real time; because no other AML thread runs inside an
        evaluation, an infinite wait on an unsignaled event is refused instead of
        hanging. Mutexes count recursive acquisition by that one evaluation context,
        enforce ACPI's sync-level ordering even for recursive acquisition, preserve
        ordering when same-level mutexes are released out of order, and are
        force-released when the public evaluation or table load leaves the
        interpreter. Releasing an unheld or wrongly ordered mutex is an error.

        Fields behind a `Connection` reach their hardware through the host (decision
        PD-092). A field of a `GeneralPurposeIo` region is pins: its bits are the
        pins of the connection's `GpioIo` descriptor counted from the `Connection`,
        read with `AMLHost.readPins` and driven with `writePins`. A field of a
        buffer-protocol region (`GenericSerialBus`, and `SMBus`, `IPMI`,
        `PlatformRtMechanism`, `FFixedHW`) is not storage: reading it, or storing a
        buffer to it, is one `AMLHost.transact` with the field's offset as the
        command, the access attribute of `AccessAs`, and the status, length and data
        buffer; a store's value is the buffer the host answered. `acpiConnection`
        decodes the descriptor a host is handed into the GPIO controller and pins,
        or the I2C controller, address and speed. A host that implements none of
        these refuses, the evaluation that touched the field fails, and the rest of
        the table still loads.
        Device-tree nodes the kernel drives itself (CPUs, interrupt controllers,
        timers) are listed like any other; the registry decides what a driver may
        bind.
        """#)

        DocText("Firmware's clock").docHeading(1).tocID("firmware-s-clock")

        DocMarkdown(#"""
        `PlatformClocks` gives `drivers/rtc` the control methods of an ACPI Time and
        Alarm device (`ACPI000E`): `ACPIPlatform.firmwareClocks` lists them,
        `clockFirmware(of:)` is the `ClockFirmware` of one, and
        `ACPINamespaceClockFirmware.notification(in:)` picks the device's
        notifications out of the platform's changes for the clock driver.
        """#)

        DocText("Firmware's pins and buses").docHeading(1).tocID("firmware-s-pins-and-buses")

        DocMarkdown(#"""
        `PlatformBuses` serves AML fields behind a `Connection` from the drivers
        that own the hardware (decision PD-093). `BusRegionHost` wraps the machine's
        `AMLHost`; a GPIO controller's driver attaches its `GPIOController` under the
        controller's namespace path, an I2C controller's driver its `I2CController`,
        and each detaches when it stops. A pin field then reads and drives the lines
        its `GpioIo` descriptor lists (a line firmware drives becomes an output at
        that level; pins declared input-only are never driven, and pins declared
        output-only are never sampled), and a
        GenericSerialBus field over an `I2cSerialBus` connection runs the SMBus
        protocol its `AccessAs` names as one I2C transfer: send and receive byte,
        byte, word, block, byte count, process call, block process call and raw
        bytes. A transfer the bus fails is not an AML error: firmware reads the
        reason in the buffer's status byte. Quick, and raw process call, have no
        plain I2C form and answer "unsupported protocol" without touching the bus.
        Fields of a controller that is not attached refuse, as do pins the
        controller does not have; other address spaces and other bus types go to
        the wrapped host. `ACPIPlatform.connectBus(_:space:connected:)` runs the
        controller's `_REG` so firmware knows when it may use them.
        """#)

        DocText("Changes after boot").docHeading(1).tocID("changes-after-boot")

        DocMarkdown(#"""
        `ACPIPlatform` keeps the namespace and its inventory together and follows
        what firmware says changed (decision PD-034):

        | Call | What it does |
        | --- | --- |
        | `eventHandler(_:)` | The `\_GPE` method that serves a general-purpose event, level before edge |
        | `run(_:arguments:)` | Runs an event or query method, then follows the notifications it raised |
        | `follow()` | Follows notifications raised by anything else evaluated on the namespace |
        | `rescan(_:)` | Looks again at one device and what is below it |
        | `eject(_:)` | Runs the device's `_EJ0`, then looks at it again |

        Each returns the `PlatformChange`s that resulted, in the order a registry
        applies them: removals deepest first, then arrivals parent first. A device
        check or bus check re-enumerates only the notified device's subtree and
        costs the same in a machine of any size; a device that reappears has its
        `_INI` run again. Eject requests, wake and device-specific notifications are
        passed on for the device's driver or the power policy. When more
        notifications were raised than are kept, everything is looked at once.
        The kernel's registry still owns the devices: `PlatformNode.description(for:
        stableIdentity:)` gives the description of an arrival to the registry record
        that stands for it, under the rules of `bind`.
        """#)

        DocText("Registry binding").docHeading(1).tocID("registry-binding")

        DocMarkdown(#"""
        The kernel enumerates firmware devices itself and its registry is where their
        slots come from, but a registry record carries no `compatible` list, `_CID`
        or `_UID`. `PlatformInventory.bind(_:stableIdentity:)` says which registry
        node each description belongs to, so the manager can set the node's `dt.*` or
        `acpi.*` properties from it. The two are joined by stable identifier, derived
        from the firmware path as the kernel writes it (`PlatformNode.busPath`). A
        description is withheld and reported when the registry's record gives the
        device registers or interrupts firmware does not describe for it, or when the
        identifier does not single out one device (decision PD-030).
        """#)

        DocText("Tests").docHeading(1).tocID("tests")

        DocMarkdown(#"""
        `swift test --filter PlatformDevicesTests` (run suites individually).
        `MachineTests` take QEMU's own device trees and ACPI tables as input and then
        drive the real-time clock found through them; they need
        `qemu-system-aarch64`, `qemu-system-riscv64` and `qemu-system-x86_64` on
        `PATH` (or `TARWIN_QEMU_AARCH64`, `TARWIN_QEMU_RV64`, `TARWIN_QEMU_X64`)
        built with the qtest accelerator, and skip without them.
        `RegistryTests` bind this package's inventory to the kernel's own enumeration
        (`TarwinFirmware`) of the same firmware and require the two to name the same
        devices; `testBindingCostPerDeviceStaysFlat` is the binding's benchmark.
        `FirmwareTableTests` cover table loading, data table regions, bank fields and
        `Match`; `testEvaluationAgreesWithACPICA` compiles ASL with `iasl` and
        requires the same results as ACPICA's `acpiexec`, and skips when the two are
        not on `PATH`. `HotPlugTests` cover arrivals, removals and ejection;
        `testFollowingAnArrivalCostsTheSameHoweverLargeTheMachine` is their
        benchmark.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
