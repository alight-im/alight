import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/scmi/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "SCMI", path: "tarwin/drivers/scmi/operator-contract")
enum TarwinDriversScmiOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The platform service families of the power plane (DeviceKit.md 14.3) and
        the driver of Arm's System Control and Management Interface, the firmware
        interface through which ARM SoCs give an operating system its clocks,
        supplies, resets and power domains. A device whose clock, supply, reset or
        domain firmware names by a number on the SCMI node gets it through these
        families, by way of the manager and `PowerControl` (DeviceKit.md 9.2).

        - `PlatformServices` is the families: `Clock` (`ClockController`),
          `Regulator` (`RegulatorController`), `Reset` (`ResetController`) and
          `PowerDomain` (`PowerDomainController`). A controller's driver registers
          one implementation per family on its node, and each resource is a number
          on that controller. The manager is the only client.
          `PinControl` (`PinController`) is here too: pin states selected,
          replaced and released, and pins configured. This driver provides it when
          the platform has SCMI's pin-control protocol. `Performance`
          (`PerformanceController`) is the pace of the platform's performance
          domains: the levels each can run at with what they cost, the level it
          runs at and the limits it is kept inside. `PlatformSensor`
          (`PlatformSensorController`) is the platform's sensor resources: exact
          measurement type and decimal scale, scalar or multi-axis samples,
          timestamps, update-interval configuration and trip points.
        - `SCMIChannel` is one channel to the platform over the shared memory
          transport: a command is written into the area, the area is handed over,
          the doorbell is rung, and the answer is read when the platform hands the
          area back. It waits on the platform's completion interrupt when there is
          one and polls otherwise; every wait is bounded. An answer has to be the
          answer to the command sent (its header, a length inside the area). A
          busy platform is asked again a few times. After a command the platform
          never answered, nothing is written until the platform gives the area
          back, so a late answer is never taken for another command's and a
          command is never written over one the platform still holds.
        - `SCMIPlatform` is the protocols: base (what the platform is and which
          protocols it has), clock, voltage domain, reset domain, power domain,
          pin control, performance and sensors, in the versions of SCMI 1.0 to 4.0.
          Operations are small,
          bounded command sequences rather than scans of every resource. What a
          resource is (its name, long names included, its rates, levels or pin
          associations, which may come in several answers) is asked when first
          wanted and kept; pin-group membership is inverted once for per-pin
          answers, and a state's firmware handle is indexed rather than found by
          scanning the states. Device-tree pin states name pins, groups and
          functions by string while the protocol numbers them and has no reverse
          lookup, so each resource kind a state uses is enumerated once at startup
          and indexed by name; later states and operations never scan it.
          Ownership is requested pin by pin even for a state
          made of groups, so replacing a state can carry a pin across the boundary
          between one state that names a group and another that names the pin
          directly without dropping it.
          Performance levels cross the channel as the level itself, or (from
          protocol version 4, on a domain the platform marks) as the level's
          position in its own table; the family never sees the positions, both
          directions of translation are indexed when the table is read, and zero
          on the limits wire is no limit on that side, never a level. A level
          the domain's table does not hold is refused before the platform is
          asked; a repeated table entry is a benign firmware quirk only while
          both copies agree.
          Statuses become
          `DriverError`s: not supported is `unsupported`; not found, denied and
          bad parameters are `invalidRequest`; the rest is `hardware`.
        - `SCMIDriver` is the DeviceKit `Driver`: it matches `arm,scmi` and
          `arm,scmi-smc`, asks the platform what it is, registers a family for
          each of the seven protocols the platform has, refuses commands while
          suspended (the platform keeps what it was asked) and ends the families
          on stop and removal. `SCMIEnvironment` is what it needs from the
          driver's process: the area, the doorbell (`SCMIDoorbell`: a mailbox, or
          a call into firmware), the interrupt, time and the interface's
          pin-control state description. `scmiPinControlDescription(deviceTree:path:)`
          reads the `protocol@19` node's direct `-pins` children out of a flattened
          device tree, including their phandles, string pin/group/function names
          and the generic bias, Schmitt, drive-strength, slew-rate and low-power
          configuration the family can represent. Electrical evidence the family
          cannot represent is refused rather than silently dropped.
        - `SCMISimulation` is a model of a platform at the level of the channel:
          the area, the doorbell, the interrupt, time, and a platform with
          resources behind them, with faults to inject (busy, silent, late,
          malformed answers) and an oracle (`findings`: the area written while
          the platform holds it, a doorbell with no command, a malformed
          command).
        """#)

        DocText("Evidence").docHeading(1).tocID("evidence")

        DocMarkdown(#"""
        `tests/SCMITests` runs the driver on the model: `FamilyTests` the original
        six families, with a seeded run of every operation checked against what the
        test keeps; `SensorTests` sparse sensor identifiers, exact measurement
        representation, scalar and multi-axis readings, timestamps, configuration,
        trip points, version 2 behavior and malformed inventory evidence;
        `DescriptionTests` the flattened-device-tree pin states;
        `DriverTests` the lifecycle and the channel against a platform that
        misbehaves; `ScaleTests` what each operation costs the platform, the same
        with 2 and with 60,000 resources of each kind, pin-control operations
        included (counts asserted, times printed).

            swift test --filter SCMITests

        No emulator available here implements SCMI, so the model is written from
        the specification (Arm DEN 0056) and nothing holds it to a real platform.
        """#)

        DocText("Not here").docHeading(1).tocID("not-here")

        DocMarkdown(#"""
        - Delayed responses and notifications, which need the platform's own
          channel to the agent: commands are the synchronous ones, and a power
          domain the platform only changes after answering is `unsupported`.
        - The other protocols (system power and powercap), other
          transports (virtio, OP-TEE, ACPI PCC), per-protocol channels, and a
          clock's parents and duty cycle. The performance protocol's fastchannels,
          its statistics region and its change notifications: levels and limits
          cross the channel as commands.
        - A conformer of `SCMIEnvironment`, and the manager code that maps a
          device's `clocks`, `resets`, `power-domains`, `pinctrl-N` and supply
          properties onto these families: the driver runtime does not exist yet.
        - Real hardware: nothing has run against a real SCMI platform.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
