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
    exactly the driver's lifetime, and routes each alarm taken while events
    are served to the consumer registered for its exact host and address.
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
  runtime `_EC` evaluation and region attachment, and the DeviceKit child
  driver's provider connection and lifecycle.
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

- SMBus alarm events can be taken through `serveEmbeddedControllerEvents`
  and routed by `EmbeddedControllerACPIRuntime`, but nothing yet interprets
  a smart-battery alarm's device-specific data or turns one into the
  battery client's notification.
- Using the controller before its driver starts still requires the boot
  process to map the ECDT registers and construct `ECBootController`;
  `EmbeddedControllerBootRuntime` performs the ownership handoff after
  that, but no system boot or driver runtime invokes the composition yet.
