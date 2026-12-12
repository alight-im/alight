# ACPI embedded controller

The driver of the ACPI embedded controller (`PNP0C09`), the microcontroller
of a laptop that firmware talks to for the battery, the lid, the fans, the
hot keys and the keyboard backlight. Firmware reaches it through fields of
`EmbeddedControl` operation regions and hears from it through `_Qxx`
methods; without a driver those methods cannot run and the battery, lid and
thermal devices firmware describes answer nothing.

- `EmbeddedController` holds the driver.
  - `EmbeddedControllerPorts` is the controller's protocol on its data and
    command byte registers (ACPI 6.4, 12.2 and 12.3): reading and writing its 256
    byte address space, burst mode around a run of bytes, and the query
    that names an event. Every wait on the controller is bounded and backs
    off; a controller that refuses burst mode is not asked again.
  - `EmbeddedControllerFamily` is what the driver offers on the
    controller's node: read, write, and take the events raised since the
    last take.
  - `EmbeddedControllerDriver` is the DeviceKit `Driver`. It matches
    `acpi.hid` or `acpi.cid` `PNP0C09`, clears what an earlier owner left
    (burst mode, an unread byte), reads events on the controller's
    interrupt and wakes whoever runs their methods
    (`ECDriverEnvironment.signalQueries`), and marks the node able to wake
    the system. `ECDriverEnvironment` is what it needs from its process:
    the byte registers, the interrupt, a delay, and firmware's global lock when
    `_GLK` says the controller is shared with firmware.
- `EmbeddedControllerFirmware` joins the driver to `drivers/platform`'s AML
  interpreter.
  - `ECRegionHost` is an `AMLHost` that gives fields of `EmbeddedControl`
    regions to the controller they are declared under and everything else
    to the machine's own host. A region whose controller has no driver
    attached refuses access.
  - `ACPIPlatform.embeddedControllers` finds the controllers firmware
    describes; `connectEmbeddedController` runs `_REG` so firmware knows it
    may use the region; `serveEmbeddedController` takes the events and runs
    each one's `_Qxx`, returning what the methods notified (lid, battery,
    and so on) as `PlatformChange`s.
  - `ECBootResources` reads the `ECDT`, which says where the controller is
    before the namespace exists. `ECBootController` is the bounded early
    owner those resources describe: the same byte protocol over system-I/O
    ports or memory-mapped byte registers, events polled when they are
    taken, and an explicit `finish()` before the real driver starts so the
    two owners can never interleave a command. `ECRegionHost`
    canonicalizes the table's unpadded namespace path when the boot owner
    is attached. `EmbeddedControllerBootRuntime` composes that handoff:
    the boot owner serves firmware until the single-shot transition, is
    finished before driver startup is invoked, and only a successfully
    started driver's endpoint replaces it in the region host.
  - The EC-based SMBus host controller (`ACPI0001` or `ACPI0005`) is
    carried too. `EmbeddedControllerSMBus` is the register protocol of
    ACPI 6.4 section 12.9: the flat forty-byte block at the `_EC` offset,
    serialized quick, byte, word, block and process-call transactions with
    their packet-error-checking bit, completion waited for within a bounded
    time, the specification's status codes, and the alarm registers.
    `EmbeddedControllerSMBusDriver` matches the child host node, reads the
    `_EC` attributes through its environment, connects to the provider
    controller's family and offers the serialized endpoint as
    `EmbeddedControllerSMBusFamily`. `EmbeddedControllerFirmware` finds
    those nodes, decodes `_EC`, and translates the thirty-four-byte SMBus
    operation-region buffer of ACPI 6.4 section 13 into that endpoint.
    `EmbeddedControllerACPIRuntime` is the platform-process composition:
    it binds a published host node's slot to its namespace path, evaluates
    `_EC` for the driver, attaches the endpoint to `ECRegionHost` for
    exactly the driver's lifetime, and exposes that currently attached
    endpoint by host path for serialized machine-composition inventory.
    `observeSMBusAttachments` is the exact lifecycle composition point:
    registration replays already attached hosts in namespace-path order and
    later carries the endpoint itself on attachment, the host path on
    detachment, replacement as detachment before the newer attachment, and
    binding removal or rebinding as the same detachment evidence. Alarms
    taken while events are served route to the consumer registered for
    their exact host and address.
    `SmartBatteryAlarmEvidence` decodes alarms from the reserved Smart
    Battery charger, manager or selector, and battery addresses into the
    source-specific ChargerStatus, BatterySystemState or SelectorState, and
    BatteryStatus words ACPI says the alarm carries, without deciding power
    policy in the host driver. `SmartBatterySMBusClient` is the typed
    command channel over that host: exact Smart Battery, charger,
    system-manager and selector command numbers, low-byte-first word order,
    block commands, signed current and AtRate words, BatteryMode,
    SpecificationInfo, ManufactureDate and ChargerMode decoding, optional
    packet error checking, and nonzero SMBus statuses preserved as device
    answers rather than transport failures. ChargerMode, ChargingCurrent,
    ChargingVoltage and AlarmWarning are write-only charger slave functions
    and have no typed read operation; a combined charger/selector's optional
    SelectorState, SelectorPresets and SelectorInfo commands are reachable at
    command numbers 0x21, 0x22 and 0x24 exactly as the charger specification
    defines. The common manager/selector
    state word is decoded as raw presence, charging, powering and SMB
    selection nibbles; command 0x02 is deliberately split into the manager's
    BatterySystemStateCont and the selector's SelectorPresets, and command
    0x04 into their different scale/revision fields. Selection operations
    write the exact one-hot or composite manager SMB nibble, or the
    selector's all-ones do-not-modify nibbles when changing only
    communication, power or charging connections. The same communication,
    power and charging connection operations are available through a
    combined charger/selector's command 0x21 register.
    `SmartBatteryProbe` reads the slow identity command set — both
    RemainingCapacityAlarm and RemainingTimeAlarm thresholds, mode, capacity
    and cycle evidence, ManufactureDate, SpecificationInfo scaling, serial
    number and identity blocks — and the seven-measurement present-state
    command set as separate all-or-nothing samples, reads the charger,
    common manager/selector, manager-specific and selector-specific command
    sets the same way, carries SpecificationInfo's decimal voltage/current
    scaling beside the raw words and names the exact command whose failure
    discards a sample. `SmartBatteryInventoryProbe` probes the three reserved subsystem
    addresses independently: a complete charger or manager/selector sample,
    the identity of the battery presently selected behind the shared battery
    address, address-not-acknowledged as that exact SMBus evidence, and any
    other partial or failed sample with the exact command failure. The
    inventory never treats an unreadable endpoint as absent and never claims
    that the shared battery address enumerates unselected slots.
    `SmartBatterySlotInventoryProbe` performs that slot enumeration only
    after command 0x04's revision evidence identifies a system manager or a
    selector at the manager/selector address, or after ChargerSpecInfo's
    selector-support bit admits a combined charger/selector and command
    0x24 carries selector revision 1.0. It selects each supported slot whose
    presence bit is set for host communication only, reads the complete
    battery identity presented at the shared battery address, and restores
    the selection found before probing. Manager restoration preserves even
    the composite all-ones SMB nibble exactly. Selector operations use the
    all-ones do-not-modify nibbles for presence, charging and power
    connections, whether the register is command 0x01 at the selector
    address or command 0x21 of a combined charger/selector; a selector
    whose original SMB nibble is neither zero nor one-hot cannot be restored
    through that defined interface, so its slots are not touched. Empty and
    unsupported slots produce no battery-address traffic, a charger whose
    selector-support bit is clear is never probed as a selector, a failed
    selection is kept distinct from a failed identity sample, and a restore
    failure is reported rather than leaving the selection state ambiguous.
    `serveEmbeddedControllerEvents` serves the host query's two independent
    halves: it takes a pending host alarm and runs firmware's `_Qxx` method
    when one exists, while completion-only queries are consumed without
    being reported upward.
- `EmbeddedControllerSimulation` is a register-level Swift model of a
  controller, with virtual time, a latency between a byte arriving and the
  controller taking it, ways to misbehave, and an oracle (`findings`: a
  command sent in the middle of another, a byte written over one not yet
  taken, an answer read that was never given, and the like). The model also
  carries EC-based SMBus host blocks and the devices behind them, including
  host completion latency in virtual time, so a test sees the same register
  writes, completion query and status an EC host controller would produce.

## Events

The controller's line is level: it holds while the controller has an event
to name. On each interrupt the driver asks until the controller has no
more, then completes the interrupt. It holds a bounded number of events;
when whoever takes them falls behind, the rest stay in the controller and
the interrupt stays uncompleted (so masked) until events are taken, which
is when the driver goes back for more. Nothing is dropped and nothing
spins. A controller that keeps claiming an event and names none loses its
line (left masked, reported in the log and the `state` diagnostics) and
keeps its address space.

A controller whose slot grants no event line (a hardware-reduced platform
that wires none) is polled instead: the process's timer runs `poll()`
twenty milliseconds after the last ask, through the environment's one-shot
`schedulePoll`. Events are read exactly as on an interrupt — paced by
whoever takes them, nothing dropped — and twenty milliseconds keeps the
lid, the keys and the charger within human perception for one short
exchange per poll. Suspending cancels the ask and a timer already armed
fires to no effect; resume reads what was raised meanwhile and arms again.

Across suspend the controller stays as it is, since it is what wakes the
system on lid, key and battery events. The address space is refused while
suspended; an interrupt that arrives then is completed after resume has
read its events.

## Evidence

`tests/EmbeddedControllerTests`:

- `ProtocolTests` runs the protocol on the model, including controllers
  that never take a byte, never answer, refuse burst mode, claim events
  they do not name, or are gone.
- `DriverTests` runs the driver through a `DriverContext` with the manager
  and the kernel's interrupt masking modelled.
- `FirmwareTests` runs a definition block compiled by ACPICA's `iasl`
  (source in `Laptop.swift`) on the platform's interpreter with the driver
  and the model behind it: `_REG`, byte, bit, multi-byte and sub-byte
  fields, and `_Qxx` methods that notify the lid and the battery.
- `FuzzTests` is the device-response campaign (DeviceKit.md 20.4): a
  truthful controller must deliver every byte and every event once and in
  order with nothing for the model to object to; a lying one must never
  hold the driver beyond its bounds or be touched once it is gone.
- `SMBusTests` runs every SMBus transfer shape through the model, the
  operation-region buffer translation, bus errors as status answers rather
  than endpoint failures, bounded waiting when a host never completes,
  alarm taking and clearing, query-event alarm service, exact alarm routing,
  runtime `_EC` evaluation, host-path endpoint lookup, region attachment for
  exactly the driver lifetime, attachment-observation replay and replacement,
  detach, unbind, rebind and exact observer removal, and the DeviceKit child
  driver's provider connection and lifecycle.
- `SmartBatteryCommandTests` runs the typed Smart Battery, charger and
  manager/selector command channel through the same host model: exact
  command numbers and word byte order, bit-field decoding, block commands,
  writes, packet error checking, identity/present-state probing with exact
  decimal scaling, and missing devices and missing commands as distinct
  SMBus statuses. `SmartBatteryInventoryTests` checks the fixed-address
  inventory's independent endpoint evidence, especially the distinction
  between address-not-acknowledged and a present endpoint whose sample is
  unreadable. `SmartBatterySlotInventoryTests` drives a multiplexed
  command-boundary model through manager and selector slot enumeration:
  exact one-hot and do-not-modify selection words, no traffic for empty or
  unsupported slots, partial identity evidence remaining unreadable rather
  than absent, reserved control revisions causing no selection writes,
  exact missing-versus-unreadable control evidence, a failed selection kept
  distinct from both identity failure and absence without preventing later
  slots or restoration, combined charger/selector command numbers and
  support-bit admission, and restoration of zero and one-hot selector
  selections and raw manager selection nibbles.
- Benchmarks (`testByteCostStaysFlat`, `testEventCostStaysFlat`,
  `testInterruptCostStaysFlat`,
  `testServingAnEventCostsTheSameHoweverManyCameBefore`) hold the port
  accesses per byte and per event constant over tens of thousands of
  operations.

Run them with `swift test --filter EmbeddedControllerTests`.

Nothing here has run against a real embedded controller, and QEMU models
none: the model was written from the ACPI specification's description of
the interface.

## Not implemented

- Smart-battery devices behind the SMBus host have their command channel,
  fixed subsystem inventory, manager or selector slot enumeration, alarm
  decoding, control-method power routing and driver-runtime lifecycle
  composition. `SmartBatteryMachineRuntime` follows this runtime's endpoint
  attachment events in `drivers/acpi-power`; a system boot still has to
  construct it with the machine's host-to-namespace topology for smart
  batteries to appear on a physical machine end to end.
- Using the controller before its driver starts still requires the boot
  process to map the ECDT registers and construct `ECBootController`;
  `EmbeddedControllerBootRuntime` performs the ownership handoff after
  that, but no system boot or driver runtime invokes the composition yet.
