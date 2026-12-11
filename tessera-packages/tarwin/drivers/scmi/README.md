# SCMI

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
  A protocol whose major version is newer than the specification version
  implemented here is first asked to negotiate down to the implemented
  major; without that successful negotiation it is left out rather than
  used best-effort, because a different major may have changed even
  long-standing commands. Operations are small,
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
  A clock whose attributes carry the version-3 parent-topology bit has its
  possible-parent list read once with the rates, however many answers the
  list takes. A parent outside the platform's clocks, a current parent the
  list does not contain or a list that does not make progress is malformed
  firmware evidence. The family answers the current parent and changes it
  through the parent commands; a parent the discovered list does not hold
  is refused before the platform is asked. The version-2 enable-delay word
  is published when nonzero, and version-3 restricted clocks have their
  exact control permissions read once; a setting the platform says this
  system may not control is refused before the platform is asked. The
  absence of the restricted bit is kept as no evidence because the wire
  uses it both for unrestricted clocks and for restrictions that cannot
  be discovered. A clock whose attributes carry the version-3
  extended-configuration bit may have the specification's duty-cycle
  type; the family reads and sets it as a percentage while the clock's
  enable state is left unchanged. A percentage above 100 is refused
  before the platform is asked, and one the platform reports is malformed
  evidence.
  Powercap domains cross the channel as their attributes publish them:
  the cap bounds, measurement-interval bounds, power unit and parent are
  immutable discovery evidence asked once, a cap or interval outside the
  described bounds is refused before the platform is asked, and a domain
  without the monitoring bit is never measured because its answer would
  be noise. Protocol version 2's one power averaging interval is reported
  as both the measurement interval and the enforcement interval because
  that is what the wire means. Version 3 separates the measurement
  averaging interval from each limit's capping averaging interval. A
  domain with concurrent power capping has its CPL descriptors walked
  however many answers they take; their identifiers, count, bounds and
  CPL0 agreement with the domain attributes are checked, and operations
  carry the exact CPL identifier. Cap zero disables a limit as the
  protocol defines, rather than being rejected merely because it is below
  the configurable range. The system-power protocol controls the one system rather
  than numbered resources: power-up is evidence the platform reports,
  never a transition a running system can ask for, and a state outside
  the specification's values is refused before the wire in one direction
  and malformed evidence in the other. Both protocols use only the
  synchronous commands: an asynchronous cap change is never requested
  because the channel carries no delayed answers, and the change
  notifications and the system-power transition notification need the
  platform's own channel to the agent, which this transport composition
  does not have.
  Statuses become
  `DriverError`s: not supported is `unsupported`; not found, denied and
  bad parameters are `invalidRequest`; the rest is `hardware`.
- `SCMIDriver` is the DeviceKit `Driver`: it matches `arm,scmi` and
  `arm,scmi-smc`, asks the platform what it is, registers a family for
  each of the seven protocols the platform has, refuses commands while
  suspended (the platform keeps what it was asked) and ends the families
  on stop and removal. Two more protocols have no power-plane family:
  `systemPower` is the composition's surface for the platform power-off,
  restart and suspend primitive (Tarwin.md section 26.1) and `powercaps`
  the power ceilings of the powercap domains, each in its own published
  power scale; the driver vends both once started on a platform that
  implements the protocols rather than registering them as families. `SCMIEnvironment` is what it needs from the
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

## Evidence

`tests/SCMITests` runs the driver on the model: `FamilyTests` the original
six families, including paginated clock-parent topology, exact parent
operations, clock enable delays and restricted-control permissions, exact
duty-cycle configuration and malformed clock evidence, with a seeded run
of every operation checked against what the test keeps;
`SystemPowerCapTests` the system-power transitions and powercap domains,
their exact wire forms, version 2 power-averaging behavior, version 3
measurement/capping interval separation, paginated concurrent power
limits, refusals before the platform is asked and one-command operation
costs; `SensorTests` sparse sensor identifiers, exact
measurement representation, scalar and multi-axis readings, timestamps,
configuration, trip points, version 2 behavior and malformed inventory
evidence;
`DescriptionTests` the flattened-device-tree pin states;
`DriverTests` the lifecycle and the channel against a platform that
misbehaves; `ScaleTests` what each operation costs the platform, the same
with 2 and with 60,000 resources of each kind, pin-control operations
included (counts asserted, times printed).

    swift test --filter SCMITests

No emulator available here implements SCMI, so the model is written from
the specification (Arm DEN 0056) and nothing holds it to a real platform.

## Not here

- Delayed responses and notifications, which need the platform's own
  channel to the agent: commands are the synchronous ones, and a power
  domain the platform only changes after answering is `unsupported`.
- Other transports (virtio, OP-TEE, ACPI PCC) and per-protocol channels.
- The performance protocol's fastchannels, its statistics region and its
  change notifications, and the powercap protocol's fastchannels and change
  notifications: levels, limits, caps and intervals cross the channel as
  commands.
- A conformer of `SCMIEnvironment`, and the manager code that maps a
  device's `clocks`, `resets`, `power-domains`, `pinctrl-N` and supply
  properties onto these families: the driver runtime does not exist yet.
- Real hardware: nothing has run against a real SCMI platform.
