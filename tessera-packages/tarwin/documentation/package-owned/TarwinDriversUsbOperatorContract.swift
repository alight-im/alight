import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/usb/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "USB host: xHCI and the USB core", path: "tarwin/drivers/usb/operator-contract")
enum TarwinDriversUsbOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Regular Swift user-space driver. `UsbHost` is the generic xHCI driver, the
        `UsbHost` family, and DeviceKit's USB core (DeviceKit.md section 10.2);
        `UsbHID` binds USB HID interfaces to the bus-independent HID input driver
        in `../input`, and those that are sensor hubs to the HID sensor hub driver
        in `../hid-sensors`.
        """#)

        DocText("UsbHost").docHeading(1).tocID("usbhost")

        DocMarkdown(#"""
        `XHCIController` takes the controller's register block, a DMA allocator and
        a delay source. It takes the controller from firmware, resets and starts it,
        and from then on `service()` (called on the controller's interrupt) returns

        - bus events: a device `attached` with its validated descriptors, selected
          configuration, raw configuration bytes and the device and interface node
          descriptions (`usb.*` properties and stable identity from TarwinDeviceKit),
          a slot `detached`, or a connection `refused` with the reason;
        - completions of submitted transfers, stamped with the controller's
          microframe counter.

        The USB core resets ports (USB 2 reset, USB 3 warm reset when a link did not
        train), addresses devices, reads and validates descriptors, picks the
        lowest-valued configuration that fits the port's power budget and whose
        endpoints the controller can schedule, configures endpoints and runs hubs:
        hub descriptor, port power, status-change endpoint,
        per-port reset, route strings, and transaction translators for low- and
        full-speed devices below high-speed hubs. A bus-powered hub's upstream
        budget is live aggregate state: the hub's own configuration draw and every
        configured descendant below it are charged through each bus-powered hub they
        pass, while each downstream port keeps its USB 2 or USB 3 unit-load cap. A
        self-powered hub supplies its own downstream ports, so power below it is not
        charged upstream. Removing a device releases its charge; removing a hub
        retracts everything below it first. Over-current is a port condition rather
        than an enumeration refusal: while it lasts the device on that port is
        retracted and nothing is reset or enumerated there; when its own change
        reports recovery the port is powered again and what returns is enumerated
        as electrically new, without waiting for a physical unplug.

        Class drivers use the `UsbDevice` operations: `control`, `transfer` (waited
        for), `submit` and `submitControl` (completed through `service()`),
        `submitIsochronous`, `cancel`, `clearHalt`, `setInterface`. Transfers are
        bounded (`UsbHostLimits.transferBytes`) and refused before the wire when
        the endpoint cannot carry them. A queued control request the device does
        not answer in the host's time limit is taken back by `service()` and
        completes `timedOut` (PD-078). A stall, transaction error or babble halts
        the endpoint until `clearHalt`; the default control endpoint recovers on
        its own, and a refused control request does not disturb the ones queued
        behind it. A waited transfer that times out is taken back from the
        controller.

        `setInterface` selects an alternate setting: the controller drops the old
        setting's endpoints and admits the new one's in one command, then the
        device is told; if either refuses, the interface stays where it was.

        An isochronous transfer is a run of packets, one per service interval.
        Each packet has its own result in `UsbCompletion.packets` (`completed`
        with a byte count, `missed` when its interval passed, an error, or
        `cancelled`); nothing is retried and the endpoint never halts.

        The controller and its event ring are untrusted: an event that names a
        slot, endpoint or TRB the driver did not hand out is ignored, and every
        offset the capability registers give is checked against the register block.

        Power (DeviceKit.md 16). `suspend(slot:remoteWakeup:)` puts one device's
        link in U3: its queued transfers complete as `cancelled`, new ones are
        refused, and it is armed to wake itself when asked and able. A hub goes
        after everything below it and is armed whenever something below it is.
        `resume(slot:)` brings a device back; one that wakes itself is brought
        back by `service()`, which reports `wokeUp` (the hub first when the
        wakeup came through one). The class driver then asks for its transfers
        again (`UsbHIDDriver.resumed()`).

        For system sleep, `suspendController(wake:)` suspends every running
        device deepest first, arms the root ports for the wake events the policy
        names, stops the controller and has it save its state;
        `resumeController()` restores it, reports what left, arrived or woke
        while asleep, and resumes the devices it had suspended. A controller
        that did not keep its state is brought up from reset: every device is
        reported `detached` and the next `service()` enumerates the bus again.

        Link power management (`LinkPower.swift`) is the light sleep a link takes
        by itself between transfers. At enumeration the core reads the BOS
        descriptor of a device that has one (`UsbLinkCapabilities`). A SuperSpeed
        device whose path can afford it gets U1 and U2: the path's exit latencies
        are worked out through every hub above it (`Usb3LinkParameters`), the
        device is told them (SET_SEL), the controller is told the longest the
        device may take to answer, the port (root or hub) gets its inactivity
        timeouts, and the device is allowed to ask for the states itself
        (`Usb3LinkPlan`). A state is left off when the device or a hub above it
        gives no exit latency for it, or when a periodic endpoint is served as
        often as the path takes to wake. A USB 2 device that takes L1, directly
        on a root port with hardware LPM, gets hardware L1 with the exit time in
        the encoding the port speaks (`Usb2LinkPlan`). What a root port does not
        hold when read back is not claimed: `UsbDeviceInfo.linkPower` and
        `linkPower(slot:)` say what is in force, and `setLinkPowerManagement`
        lets a class driver that cannot afford the latency switch it off. It is
        off while a device is suspended, comes back with the resume, and is
        planned again when `setInterface` changes the endpoints (PD-032).

        Bulk streams (`Streams.swift`) let a SuperSpeed bulk endpoint carry several
        transfers at once, which USB Attached SCSI needs. A class driver asks per
        endpoint with `enableStreams(slot:endpoint:count:)` and is told how many
        streams it has (`streamLimit` says beforehand); from then on every
        `transfer` and `submit` on the endpoint names its stream, and
        `disableStreams` switches it back. Each stream has a transfer ring of its
        own, found by the controller through a one-level stream context array.
        Cancelling, a halt and a suspend take back what is queued on every stream
        of the endpoint and point the controller at each such ring afresh;
        `setInterface`, removal and a controller restart give the rings back.
        """#)

        DocText("UsbDeviceRing").docHeading(1).tocID("usbdevicering")

        DocMarkdown(#"""
        The `UsbDevice` family for class drivers in other processes. A driver
        shares an A.4 ring pair and a transfer region with the host;
        `UsbDeviceRingClient` writes request records (control, bulk or interrupt
        transfer, isochronous transfer, cancel, clear-halt, set-interface, and
        suspend and resume for the session bound to the device itself) naming
        ranges of the region, and reads completion records. `UsbDeviceRingHost`
        holds the sessions of one controller. The driver's loop is

            let serviced = try controller.service().get()
            let mine = host.deliver(serviced.completions)   // the rest go to their rings
            for session in sessions { _ = host.pump(session) }

        A session is opened for a device node or for some of its interface nodes
        and can reach only what that node covers; requests that would change what
        the USB core tracks (address, configuration, interface setting, endpoint
        halt) go through their own operations or are refused. Offsets and lengths
        are checked against the region, a session has a bounded number of requests
        on the bus, completions wait in order when the client's ring is full, and
        a client that corrupts its ring is cut off with its transfers cancelled.

        `reset` resets the device's port (PD-105). The request completes when the
        host has taken it; the next `service()` takes the device off the bus as if
        it were unplugged (its sessions end, its nodes go) and enumerates what
        answers the reset as a new device. The device's own session may ask, and
        the session of a device firmware upgrade interface, whose class has the
        host reset the device to change its mode.
        `Wire.swift` documents the record layout.
        """#)

        DocText("UsbHID").docHeading(1).tocID("usbhid")

        DocMarkdown(#"""
        `UsbHIDInterface` finds an interface's HID class descriptor in the raw
        configuration bytes. `UsbHIDTransport` implements `HIDTransport` with the
        HID class requests, sending output reports through the interrupt-OUT
        endpoint when the interface has one. `UsbHIDDriver` keeps one interrupt-IN
        transfer outstanding and delivers each report to the Input ring with the
        controller's frame time.
        `UsbHIDSensorDriver` does the same for a sensor hub: each report is one
        sample, which `HIDSensorHub` (`../hid-sensors`) checks, scales and puts on
        the sensor service's ring.
        """#)

        DocText("UsbHostDriver").docHeading(1).tocID("usbhostdriver")

        DocMarkdown(#"""
        `XHCIHostDriver` is the DeviceKit driver (`Driver`, DeviceKit.md section
        8.2) for an xHCI controller's node. `start` takes the registers, DMA memory
        and interrupt from `UsbHostEnvironment` (the driver runtime's side), brings
        the controller up and publishes what is on the bus: a node per device and
        per interface, all under the controller's node. It registers `UsbHost` on
        its own node (`UsbHostEndpoint`: the device list, suspend and resume of one
        device), `UsbDevice` on interface and device nodes (`UsbDeviceEndpoint`:
        open a `UsbDeviceRing` session, say that requests wait on its ring, close
        it) and, for HID interfaces, which it binds itself, `Input`.
        `interruptDelivered()` brings the bus up to date, moves completions to
        their sessions and reports to their input rings, wakes the peers that
        sleep, and then completes the interrupt; it pumps only sessions with news.
        An unplugged device loses its nodes and sessions, and its endpoints answer
        `deviceRemoved` from then on.

        A HID interface whose report descriptor is a sensor hub's (every
        application collection of the Sensors page) gets `Sensors`
        (`UsbSensorsEndpoint`, DeviceKit.md 13.3) instead of `Input`, on a ring
        from `UsbHostEnvironment.sensorStream` (decision PD-072). Its sensors are
        off until the sensor service asks. Before the bus sleeps they go to their
        suspended states: a sensor asked to wake keeps reporting and wakes the
        system by remote wakeup, the rest are switched off; after waking the
        requests are written again. Stopping switches every sensor off first. A
        hub that returns after being unplugged, or after the controller lost its
        state, is a new hub with nothing asked of it.

        `suspend` puts the controller to sleep with
        the wake sources `armWake` allows, and `resume` restores it, asks HID
        devices for reports again and completes the interrupt that woke the
        system. Stopping halts the controller (`XHCIController.halt()`) and
        withdraws the nodes; a removed controller is not touched.
        `manifestEntry` is the driver's manifest entry.
        """#)

        DocText("NativeUsbHost").docHeading(1).tocID("nativeusbhost")

        DocMarkdown(#"""
        `NativeUsbHost` is the native driver-runtime implementation of
        `UsbHostEnvironment`. The portable `XHCIHostDriver` still sees only register,
        DMA, interrupt, clock and peer-ring abstractions; this target binds them to a
        driver process's kernel gate. Its constructor takes the exact register-aperture
        length from the DeviceRoot record that created the slot (DV-123) because the
        slot wire carries handles, not aperture geometry.

        The adapter maps the slot's single MMIO range with device-register attributes,
        acquires the slot's own IOMMU domain, and either uses its single wired interrupt
        or allocates one message-signalled vector when the slot exposes no wired lines.
        A USB DMA allocation is one device-shareable Memory object, mapped
        read/write in the driver and pinned once bidirectionally in the domain. Its
        contiguity is in IOVA space, which the IOMMU mapping supplies; scarce physical
        contiguity is not required. Interior
        reads and writes are bounded to that live allocation and releasing it closes the
        DMA buffer before unmapping and closing the Memory object, so §19.4's
        synchronous IOTLB/ATC invalidation completes before reuse. Input, sensor and
        client ring creation and wakeups are delegated to `NativeUsbPeers`, the
        family/session transport that owns service discovery; the kernel-resource
        adapter does not invent a second peer contract (PD-133).
        """#)

        DocText("Tests").docHeading(1).tocID("tests")

        DocMarkdown(#"""
        `swift test --filter NativeUsbHostTests` covers the native runtime adapter's
        exact kernel-call composition and DMA-access scaling. `swift test --filter
        UsbHostTests`. `SimulationTests` and
        `SimulationFuzzTests` run on the Swift model described below. `ControllerTests` drive QEMU's own xHCI
        controller and USB device models (hub, keyboard, mouse, tablet, mass
        storage) under the qtest accelerator, plugging devices and injecting input
        through QMP; they need `qemu-system-x86_64` on `PATH` or named by
        `TARWIN_QEMU_X64`, and skip when it is missing or built without qtest.
        `IsochronousTests` stream to QEMU's USB audio device and compare what was
        sent with what QEMU's WAV backend recorded; `DeviceRingTests` run the same
        devices through the ring transport, with clients that overreach, stop
        reading or corrupt the ring. The benchmarks are
        `testTransferCostStaysFlatAcrossRingWraps`,
        `testStreamCostStaysFlatAcrossRingWraps`, `testRingRequestCostStaysFlat`
        and `testInterruptCostStaysFlat`. `DriverTests` run `XHCIHostDriver` through
        a `DriverContext` on the same machine: publication, a class driver's
        session, unplugging, sleep and wake, stop and removal.
        `HostileControllerTests` feed bring-up arbitrary registers and memory.
        `SensorHubTests` run `XHCIHostDriver` on the Swift model with a simulated
        sensor hub: which service gets it, samples, unplugging, sleep with and
        without a wake sensor, a controller that lost power, stop, and a hub whose
        answers are damaged; the benchmark is `testSampleCostStaysFlat`.

        `StreamTests` run QEMU's USB Attached SCSI device: commands side by side
        on their own streams, data out on a stream, what an endpoint refuses, and
        streams across a cancel, a suspend and a switch back; the benchmark is
        `testStreamTransferCostStaysFlat`. QEMU's controller has no secondary
        stream arrays, and the driver uses none.

        `LinkPowerTests` check the plans against worked paths and, on QEMU, that a
        SuperSpeed disk gets its sleep states, loses them while suspended or when
        asked, and leaves nothing on its port; the benchmark is
        `testSwitchingCostStaysFlat`. QEMU's controller holds no port timeouts and
        reports no exit latency, so that test puts a register wrapper in front of
        it that does both, and another test checks that on QEMU as it is nothing
        is claimed.
        """#)

        DocText("UsbSimulation").docHeading(1).tocID("usbsimulation")

        DocMarkdown(#"""
        A register-level model of an xHCI controller and of USB devices, in Swift
        (DeviceKit.md section 20.3). `SimulatedXHCI` is the driver's register
        block, DMA memory and clock at once: capability, operational, runtime and
        doorbell registers, root ports with their reset, link and LPM state,
        command and transfer rings walked out of the driver's own memory, an event
        ring, bandwidth, save and restore, and power loss. Devices answer at the
        level of USB transactions: `SimulatedHub` (USB 2 with a transaction
        translator, or SuperSpeed with depth, route and port U1/U2 timeouts),
        `SimulatedKeyboard` (boot HID, remote wake) and `SimulatedLoopback` (bulk
        echo with streams, isochronous in and out behind an alternate setting,
        USB 2 LPM). Subclass `SimulatedUsbDevice` for another device.

        The model also judges the driver. `findings` lists what real hardware
        would have punished silently: memory touched that the driver does not
        hold, a device addressed without a reset, a slot context naming the wrong
        speed, route or translator, an endpoint context that disagrees with the
        descriptor, link sleep enabled before `SET_SEL`. `live` is the DMA memory
        still allocated and `accesses` the register and memory accesses so far,
        for leak checks and benchmarks. `tamperRegister`, `tamperEvent` and each
        device's `tamper` let a test make the hardware lie.

        `SimulationTests` cover what QEMU has no model for: low and full speed
        devices behind a high speed hub's transaction translator, SuperSpeed hubs
        (depth, route strings, port timeouts, suspend and resume through the hub),
        isochronous input with short packets and missed service intervals, USB 2
        hardware LPM (L1) and where it must stay off, U1/U2 on a root port, warm
        reset of a link that did not train, a bandwidth refusal, root and hub port
        over-current with recovery, remote wake through a hub, sleep with and
        without controller state, wide contexts, and a controller that stops on its
        own. The benchmark is
        `testTransferCostBelowHubsStaysFlat`. These tests need no QEMU and run
        everywhere.

        `SimulationFuzzTests` fuzz both sides (DeviceKit.md section 20.4) with
        DeviceKit's campaign runner. Device responses: fuzz input drives plugging,
        transfers, sleep and time while registers, events and device answers are
        tampered with; the driver must not trap, spin, touch memory it does not
        hold, or complete a transfer twice or for another device, and a driver
        whose controller told the truth owes every transfer a completion and every
        unplugged device a retraction. Family messages: three class drivers write
        arbitrary records into their rings (and into the rings' own words) with
        sessions on two devices; no completion may reach another session, nothing
        may be written outside a transfer region, devices without a session and
        what only the device's own session may do stay untouched, and every
        request a sound ring took is answered.
        """#)

        DocText("UsbDebug").docHeading(1).tocID("usbdebug")

        DocMarkdown(#"""
        `UsbDebug` is the xHCI debug capability (xHCI section 7.6) as a polled
        byte pump, dependency-free and allocation-free so the kernel debug image
        can compose it as a transport the way it composes the 16550: nothing
        takes an interrupt, waits on a thread, or touches memory outside the one
        fixed block the composition hands it. The capability is independent of
        the host controller driver — the xHC enumerates the debug device and
        runs endpoint zero in hardware — so the engine outlives the rest of the
        USB stack and works with every processor stopped.

        - `UsbDebugRegisters` is the byte-offset access to the controller's
          register space, and `UsbDebugCapability.offset` finds the capability
          in the extended capability list (identification 0x0a). The register
          block, control and port bits, doorbell targets (out 0, in 1) and
          endpoint identifiers (out 2, in 3) are the specification's.
        - `UsbDebugMemory` is the one fixed carve: the debug capability context
          (info context with the string descriptor pointers, then the bulk out
          and in endpoint contexts in their own 64-byte slots), the single-entry
          event ring segment table, a 64-entry event ring, two 64-entry transfer
          rings whose last entry links to the start, the four string descriptors,
          four 1024-byte receive slots and a 4 KiB transmit run — 12,608 bytes,
          64-byte aligned, physically contiguous, device addresses the composition
          knows.
        - `PolledUsbDebug` programs the context, identity (the vendor, product,
          revision and protocol the debug host enumerates) and rings, enables the
          capability, and then runs one bounded turn per `poll`: the cable state
          machine (waiting for a connect, enumerating until the hardware raises
          its own run bit at configuration, ready), the event ring, and the
          transmit offer. Receive offers stay posted so a host write always has
          a buffer; completions come back in ring order, which is the wire's
          byte order, and consumption follows completion order across the slots.
          At most one transmit transfer is in flight; bytes are the composition's
          until their transfer completes. A cable pull or port reset restarts
          the rings and loses what was in flight — the debug wire protocol above
          already proves and retransmits what matters — and the enable bit going
          away underneath the engine (a controller reset) fails it, because
          nothing written to the port since is reliable.

        `UsbDebugSimulation` is the register-level model of the capability and
        of the debug host on the cable: enumeration takes a few turns of bus
        time, transfer TRBs complete in ring order as transfer events, a chunk
        of host bytes ending short of its buffer completes as a short packet,
        and connect, disconnect and port reset report through the port status
        and control register and port status events. `UsbDebugTests` covers
        discovery, enumeration, byte order in both directions past every slot
        and ring wrap, cable pull with reconnection, port reset re-enumeration,
        and enable loss; every test ends with the model asked what the engine
        did that the specification does not allow. These tests need no QEMU and
        no host controller driver.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
