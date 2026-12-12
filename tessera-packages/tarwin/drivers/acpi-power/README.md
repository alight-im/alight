# ACPI power devices

The drivers of the standard power devices ACPI firmware describes
(DeviceKit.md 6.4 and 14.1): the control-method battery (`PNP0C0A`), the
power adapter (`ACPI0003`), the power meter (`ACPI000D`), the Wireless
Power Calibration device (`ACPI0014`), the lid (`PNP0C0D`), and the power
and sleep buttons (`PNP0C0C`, `PNP0C0E`). They have no registers of their
own: each is a few control methods firmware evaluates, usually against the
embedded controller (`drivers/acpi-ec`), and a notification when something
changed.

- `ACPIPowerDevices` holds the drivers.
  - `ACPIDeviceMethods` is how a driver evaluates its device's control
    methods, and `ACPIPowerEnvironment` what it needs from its process:
    the methods of its slot's device, the time, and a way to wake the
    family's clients.
  - `ACPIPowerDriver<Unit>` is the DeviceKit `Driver` they all share:
    matching on `acpi.hid` or `acpi.cid`, start, stop, suspend and resume.
    `notified(_:)` is where the process hands it what firmware notified.
  - `ACPIBattery` offers the `Battery` family (`BatteryEndpoint`). It reads
    `_BIX`, or `_BIF` where firmware has only that or its `_BIX` is
    malformed, when it starts and when firmware says the information
    changed, and `_BST` on every status notification.
    `BatteryReading` is the result in units that do not depend on the
    firmware: percent, milliwatt-hours, milliwatts, milliamperes, health,
    seconds to empty or to full, exact charge-limiting state, and the charge
    state as `PowerInfo` numbers it (LibTessera.md 18.1). Static information
    also preserves the exact revision, capacity granularity, measurement
    accuracy, sampling and averaging bounds, and battery-swapping capability
    ACPI reports. What firmware says it does not know
    stays unknown. `setAlert(atPercent:)` is `_BTP`, armed again on each
    reading. The endpoint also carries ACPI's runtime battery controls:
    exact charge-time and runtime DWORD queries (`_BCT`, `_BTM`), averaging
    and sampling interval controls (`_BMA`, `_BMS`), maintenance data and
    control (`_BMD`, `_BMC`), peak-power characteristics, state and change
    thresholds (`_BPC`, `_BPS`, `_BPT`), thermal charge throttling (`_BTH`),
    and the raw capacity trip point (`_BTP`). Input domains are checked
    before AML runs; firmware's result and status DWORDs are returned
    exactly, while malformed package evidence and non-void answers to void
    methods fail closed. Before those information objects are read the
    driver evaluates the battery's `_OSC` when present, first as a query and
    then as an activation for the revised granularity definition and power
    delivery threshold notifications. The exact negotiation status is on the
    endpoint; a capabilities notification or resume repeats it before the
    battery is read again.
  - `ACPIAdapter` offers the `Charger` family as far as an ACPI adapter
    goes: whether external power is connected (`_PSR`), exact optional static
    ratings and topology (`_PIF`, `_PCL`, `_PRL`), the exact current rated
    output `_PCS`, and revision-one output status thresholds `_PST` bounded
    by `_PIF` whose out-of-range input is refused before AML runs.
  - `ACPIPowerMeter` offers the `PowerMeter` family. Valid `_PMC`
    capabilities are required before the device is offered, with a present
    `_PMD` preserved as exact nonempty namespace references; `_PMM`, `_GAI`
    and `_GHL` preserve exact DWORDs including unavailable markers, while
    `_PTP`, `_PAI` and `_SHL` validate inverted or capability-bounded input
    before AML runs and return exact status DWORDs. Runtime notifications
    wake clients even when a measurement itself is unchanged, with their
    exact kind and sequence preserved and events received while suspended
    delivered on resume.
  - `ACPIWirelessPowerCalibration` offers exact `_WPC` operational state and
    `_WPP` polling evidence, with absent or zero polling meaning asynchronous
    operation. Defined notification values become exact action-family events
    with a sequence, while reserved values are ignored rather than guessed.
  - `ACPILid` offers the lid switch (`_LID`) under the `Sensors` family.
  - `ACPIButton` offers the `Input` family: a press is a HID System Control
    report (System Power Down or System Sleep, pressed then released) on
    the ring to the input service. A button notified while suspended
    reports System Wake Up after resume.
  - `PowerSupplySummary` is the arithmetic from every battery's and
    adapter's reading to the machine's figures: one percentage weighted by
    capacity, one state, external power, time left and draw.
  - `BatteryReading(smartBatteryIdentity:state:)` translates Smart Battery
    identity and present-state samples into the same family units. Charge
    capacities become energy at design voltage, measured voltage turns
    current magnitude into power, full and terminate-discharge status bits
    preserve their exact state evidence, health divides the unscaled full
    and design capacity words because their common scale cancels, and times
    divide raw capacity and rate counts after the same cancellation; power
    mode applies measured voltage at full rational precision before the one
    integer conversion to seconds. A relative state of charge above the
    specification's 0-to-100 range and arithmetic that cannot fit the
    family's integers are unknown rather than clamped.
    `ChargerReading(smartBatteryChargerStatus:)`
    carries the smart charger's exact AC-presence bit without turning its
    charging-operation or regulation bits into power-source facts.
  - `SmartBatteryAlarmBridge` translates SMBus alarms from the reserved
    Smart Battery charger, system manager or selector, and battery
    addresses into the notifications control-method power devices already
    understand. It tracks the previous status word for each alarm source:
    manager presence-bit transitions become battery-information
    notifications for exactly the slots whose bits changed, selector
    transitions require static identity to be reread, charger battery-present
    transitions are insertion or removal evidence, charger AC and power-fail
    transitions become charger-status notifications, and battery alarms are
    dynamic status. The bridge can be seeded with the exact charger and
    manager or selector words a fixed-address inventory probe read before
    routing. Without such a word the first alarm from that source has no
    prior evidence to compare, and ambiguous manager operating bits have no
    portable battery-versus-input distinction; both conservatively use
    ACPI's device check rather than a falsely precise notification.
- `ACPIPowerFirmware` joins the drivers to `drivers/platform`.
  - `ACPINamespaceMethods` evaluates a device's methods with the platform's
    AML interpreter; `ACPIPlatform.powerDevices` lists the devices.
  - `ACPINotificationRoutes` carries the `PlatformChange`s of an event to
    the driver of the device each names and returns the rest. Drivers of
    other ACPI objects (`drivers/acpi-thermal`) attach to it by path and
    read their firmware through the same `ACPIDeviceMethods`.
  - `SmartBatteryPowerTargets` maps subsystem slots one through four and
    the smart charger to the machine's control-method namespace devices and
    makes the bridge that delivers notifications to exactly those paths.
    `EmbeddedControllerACPIRuntime.routeSmartBatteryAlarms` is the
    composition glue that registers one such bridge for the charger,
    manager or selector, and battery addresses of one EC SMBus host. SMBus
    addressing alone does not name the control-method devices, so the
    machine composition supplies the topology explicitly.
    `SmartBatteryAlarmService` is the live routing for one host: at most
    one service per host at a time, exact removal of only its three routes
    on `detach()` or deinitialization, so a torn-down machine composition
    never leaves its notify closure registered for devices without
    drivers. The service accepts the same optional pre-routing charger and
    manager or selector status words and passes them unchanged into the
    bridge it routes; given a `SmartBatterySubsystemInventory`, it seeds
    exactly the complete charger and manager or selector samples and does
    not invent words for endpoints that were missing or unreadable.
    `SmartBatteryPowerComposition` is the next composition step for one
    attached host: it enumerates the supported and present slots through
    the manager, selector or combined charger/selector control evidence,
    probes the fixed subsystem inventory, and only then starts alarm routing
    seeded with that later fixed inventory. It refuses a host whose endpoint
    is not attached; absent, unreadable and reserved subsystem evidence remains
    exact in the two inventories rather than becoming an empty machine or
    an inference about namespace topology.
    `SmartBatteryMachineComposition` is the machine-level half: the
    topology decision of which EC SMBus hosts carry smart-battery power
    devices at all, how each host's slots map to namespace devices, and
    where its slot control registers live, and one composition per host
    keyed exactly by host path. Hosts the topology does not map attach as
    no composition rather than an error; re-attaching a host retires its
    previous composition before the replacement routes so the retired
    service never removes the replacement's routes. A re-attach whose
    endpoint is already unavailable leaves the live routing untouched; one
    lost between attachment evidence and construction retires the old
    composition because the host no longer has an endpoint either way.
    Detaching an unattached host is a no-op, and `detachAll`
    retires every composition in path order when the machine is torn down.
    `SmartBatteryMachineRuntime` is the driver-runtime invocation of that
    machine composition. It observes `EmbeddedControllerACPIRuntime`'s exact
    endpoint lifecycle: hosts already attached when it is constructed are
    replayed in namespace-path order, each later attachment is inventoried
    through the endpoint the event itself carries rather than a second lookup,
    and detachment, replacement, rebinding or unbinding removes exactly the
    host's composition. The object is the invocation's lifetime owner;
    deinitializing it removes the observation before retiring every route.
    The remaining machine-specific input is the topology closure: SMBus
    evidence never names namespace battery and charger devices by itself.

A reading is held by the driver and changes only when firmware notifies,
when the device resumes, or when a client asks (`refresh`). A reading that
did not change keeps its generation and wakes nobody. A device whose
firmware fails reads as unknown, never as it last was, and is read in full
the next time.

## Evidence

Nothing here has run against hardware. The tests run firmware compiled by
ACPICA's `iasl` (the source is in `tests/ACPIPowerDevicesTests/Laptop.swift`)
on the platform's interpreter, with the drivers started on the nodes the
platform enumerates from it, and decode generated malformed answers.
`ScaleTests` measures a status notification (the same method evaluations
the first time and the twenty-thousandth), a notification finding its
driver among 4,096, and the summary per battery. `SmartBatteryAlarmTests`
decodes alarm word order and source-specific status fields and checks the
exact conservative notification transitions of the alarm bridge, precise
first-alarm transitions from seeded inventory words, plus the service
composition's exact host routing, notification delivery into the machine's
slot mapping and exactly-once detach. `SmartBatteryPowerCompositionTests`
checks refusal before endpoint attachment, fixed and slot inventory probing
in command order, packet-error-checking propagation, absence-driven
avoidance of selection traffic, seeded first-alarm precision and
exactly-once composition detach.
`SmartBatteryMachineCompositionTests` checks the machine-level keying:
unmapped hosts attaching as no composition, endpoint refusal before any
routing is touched, exact replacement order on re-attach, live routing
surviving a failed re-attach, exact retirement when the endpoint is lost
during that re-attach, exactly-once and no-op detachment,
independence of two hosts, path-ordered `detachAll` retirement, and
per-host packet-error-checking propagation. `SmartBatteryRuntimeTests`
drives the real runtime lifecycle: construction after attachment replays and
inventories the live host, driver attach inventories the event's exact
endpoint, detach and unbind remove the composition, and tearing down the
invocation ends both routing and later observation.
`SmartBatteryReadingTests` checks charge-mode and power-mode unit
conversion, health rounding, raw-ratio and exact-rational time conversion
including a denominator wider than UInt64, full and critical status
evidence, out-of-range percentages, zero-voltage power evidence, failed
energy conversion and exact smart-charger AC presence.

    nice -n 10 swift test -j 2 --filter ACPIPowerDevicesTests
