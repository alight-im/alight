import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/acpi-ec/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "ACPI embedded controller", path: "tarwin/drivers/acpi-ec/operator-contract")
enum TarwinDriversAcpiEcOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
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
            is attached.
        - `EmbeddedControllerSimulation` is a register-level Swift model of a
          controller, with virtual time, a latency between a byte arriving and the
          controller taking it, ways to misbehave, and an oracle (`findings`: a
          command sent in the middle of another, a byte written over one not yet
          taken, an answer read that was never given, and the like).
        """#)

        DocText("Events").docHeading(1).tocID("events")

        DocMarkdown(#"""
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
        """#)

        DocText("Evidence").docHeading(1).tocID("evidence")

        DocMarkdown(#"""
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
        - Benchmarks (`testByteCostStaysFlat`, `testEventCostStaysFlat`,
          `testInterruptCostStaysFlat`,
          `testServingAnEventCostsTheSameHoweverManyCameBefore`) hold the port
          accesses per byte and per event constant over tens of thousands of
          operations.

        Run them with `swift test --filter EmbeddedControllerTests`.

        Nothing here has run against a real embedded controller, and QEMU models
        none: the model was written from the ACPI specification's description of
        the interface.
        """#)

        DocText("Not implemented").docHeading(1).tocID("not-implemented")

        DocMarkdown(#"""
        - The SMBus host controller some embedded controllers carry (`ACPI0001`,
          `_EC` offsets): smart batteries behind it are not reached.
        - Using the controller before its driver starts still requires the boot
          process to map the ECDT registers and finish `ECBootController` before
          driver startup; no driver runtime performs that handoff yet.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
