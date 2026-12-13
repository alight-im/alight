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
  timestamps, update-interval configuration, trip points and subscribed
  platform notifications.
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
  `SCMIEventChannel` is the transport's opposite direction: one shared-memory
  area the agent publishes free and the platform uses for delayed responses
  or notifications, completed by the lane's own interrupt. A delayed
  response is accepted only when its protocol, message and token are those
  of the command in flight, its status is present and its payload fits the
  area; malformed event evidence is terminal for the command that observes
  it and is reported rather than retried as a timeout. A delayed response
  that arrives after its command already timed out is remembered by token
  and drained when it appears, so the slow platform's late completion
  cannot be mistaken for corruption of the next asynchronous command. The
  lane is interrupt-driven only because its free bit cannot distinguish
  the platform writing a message from a completed message waiting for the
  agent.
- `SCMIPlatform` is the protocols: base (what the platform is and which
  protocols it has), clock, voltage domain, reset domain, power domain,
  pin control, performance and sensors, in the versions of SCMI 1.0 to 4.1.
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
  directions of translation are indexed when the table is read. A zero
  limit selector is the wire's partial-update sentinel on a set, never a
  level or a clear request; the family's nil limit is written as the table
  boundary it is equivalent to, while initial zero or boundary evidence is
  read back as no effective limit. Limit and
  level notifications use the same translation, so the family never sees
  an indexed wire position. A domain whose attributes advertise
  fastchannels has the level, limits and version-4.1 sustained-reduction
  messages it supports described independently:
  `PROTOCOL_MESSAGE_ATTRIBUTES` is checked first, protocol version 4.0's
  two-word describe request is distinguished from 4.1's added zero
  capability selector, the exact channel size is four bytes for a level or
  sustained reduction and eight for limits, the limits memory is
  maximum then minimum, and indexed levels use the same translation as
  command payloads. A set writes its whole payload before the described
  exact-width masked doorbell write; a description without a doorbell is
  the platform's polling form. Memory the composition cannot map, a
  message without fastchannel evidence or a refused optional description
  leaves only that operation on its ordinary command form. Contradictory
  successful descriptions — reserved bits, the wrong size, a doorbell on
  a read that must always be available, or a doorbell shape its width
  cannot carry — are malformed firmware evidence. A level
  the domain's table does not hold is refused before the platform is
  asked; a repeated table entry is a benign firmware quirk only while
  both copies agree. Performance protocol 4.1's domain evidence is part
  of the same immutable description: the guaranteed pace, QoS parent
  topology, whether level zero selects autonomous platform control on the
  non-indexed wire (and is an accepted no-change request there without
  autonomous control), whether the sustained level may be reduced, and
  whether the domain is QoS-only. A nonzero guaranteed pace below the
  domain's lowest level or above its sustained ceiling is malformed
  firmware evidence. Sibling domains that disagree about the same priority
  control's advertised maximum are topology evidence of the same malformed
  kind when the second sibling is discovered. A QoS-only domain has no
  level table and level or limits
  operations are unsupported before a command is invented for it. The
  QoS inventory is the exact type-and-subtype descriptor space: architected
  priority, efficiency-defined-performance and operational-mode
  associations are validated, OEM type and subtype identities remain
  opaque, each control's attribute and short name are asked once, and
  malformed reserved bitmap or efficiency-attribute evidence is hardware
  evidence. Setting a control preserves the protocol's value semantics:
  reserved priority values and values outside an operational-mode or
  efficiency-defined-performance control's advertised range are refused
  locally, while a priority above its finite maximum is sent for the
  platform to reduce. A value the platform reports in force outside those
  same bounds is malformed firmware evidence whether it arrives through
  the command or fastchannel form. Fixed-size QoS discovery, read,
  set, reset and sustained-reduction answers are exact; extra wire
  values are malformed evidence rather than ignored padding. Operational
  level and limits answers are held to the same exactness.
  A synchronous set is complete when its command answers. When the domain
  and composition can complete the asynchronous form, the delayed response
  is accepted only with the same token, domain or platform-reset sentinel,
  descriptor and reset flags, and its value is validated as the value now
  in force; reset values are ignored exactly as the wire defines. Domain,
  sibling and platform reset scopes keep their distinct bits and topology
  reach. Version 4.1 QoS fastchannels are keyed by the exact capability
  descriptor as well as domain and message: a get rings its optional
  doorbell before reading the current value, a set carries only the value,
  8-bit efficiency-defined-performance memory is exactly one byte, other
  controls use one word, and reset scopes remain command operations
  because their flags have no fastchannel representation. Sustained-level
  reduction uses the indexed level translation and
  its own fastchannel when described. It never rewrites the immutable
  platform-specified sustained level, so a later reduction may revert
  upward as far as that ceiling but never beyond it.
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
  evidence. The clock protocol attributes' nonzero asynchronous-change
  capacity and the composition's event lane together select the protocol's
  asynchronous rate set: the immediate answer is bare acceptance, the
  delayed response of the same token is completion evidence, and its clock
  and low/high rate words are the operation's result. Without either piece
  the synchronous command remains, so a rate-set call never returns before
  the form it used has completed. Version-2 clock rate notifications keep
  completed transitions and rate-change requests distinct: the first is
  validated against the clock's immutable rate description because it is
  evidence of what the clock became, while the second is coordination
  evidence and may name a
  rate the platform has not accepted. Both preserve the exact 64-bit rate
  and causing agent, and drain from their own bounded 64-event queue.
  A voltage domain whose version-2 attributes carry the asynchronous
  level-set bit uses the same completion discipline: the immediate answer
  is bare acceptance, and the delayed response's domain and signed level
  words are the exact completion evidence. Capability, lane and event-area
  room are all required; without any one the synchronous level set is
  used. The attributes answer is immutable evidence cached separately
  from the public description, so selecting the form never depends on
  walking the level list and repeated sets do not ask for it again.
  Reset attributes bit 31 is the domain's asynchronous autonomous-reset
  capability. With the event lane and room for RESET_COMPLETE, a pulse
  uses the exact autonomous/asynchronous flags and the completion's
  domain word is checked before the call returns; explicit assertion and
  deassertion stay synchronous because the protocol's asynchronous flag
  exists only for autonomous reset. Attributes bit 30 is reset-notification
  capability. RESET_ISSUED preserves the causing agent and exact reset
  state: architectural zero is cold reset, implementation-defined states
  keep their low-bit identifier opaquely, and reserved architectural
  identifiers are malformed evidence. Resets the model itself performs
  generate the notification after the reset, including behind an
  asynchronous completion on the same lane. Reset events drain from their
  own bounded 64-event queue.
  Sensor reads preserve the version's exact scalar or per-axis shape. When
  a sensor advertises asynchronous reads and the interface composition
  supplies the agent-directed area, its interrupt and a distinct interrupt
  key, `SENSOR_READING_GET` is sent with the asynchronous flag and the
  result is the delayed response of the same token; the immediate answer
  must be bare acceptance. Without any one of those composition pieces the
  same read remains synchronous, so capability discovery never makes a
  synchronous-only interface less usable. Trip-point and continuous-update
  notification subscriptions use the protocol's exact sensor identifier and
  enable bit. Notifications arriving while a delayed read is waiting are
  routed in lane order rather than mistaken for the command answer;
  notifications outside a command are serviced from the event interrupt.
  Trip notifications preserve the agent, zero-based sensor resource,
  trip-point index and positive/negative crossing evidence. Continuous
  updates decode the same timestamped reading shape as a read. The family
  drains events from a bounded 64-event queue and reports whole dropped
  events exactly.
  Power domains carry the attributes' transition evidence: bit 29 is a
  domain the platform changes before it answers, bit 30 one it may finish
  only after answering. A domain with the synchronous bit keeps the
  synchronous state set exactly, whatever else it advertises. An
  asynchronous-only domain is turned through the agent-directed lane when
  the composition supplies one: the state set's flag bit asks for the
  asynchronous form, the immediate answer must be bare acceptance, the
  delayed response of the same token is the completion and the domain is
  in the state when the call returns, as the family contract requires.
  Without the lane the transition cannot be promised, so the domain is
  `unsupported` rather than turned early; a domain advertising neither
  form is `unsupported` before the platform is asked at all. Notifications
  interleaved with the wait are routed exactly as in a delayed sensor read.
  Completed power-state transitions and requests made by other agents are
  separate subscriptions because the wire keeps coordination evidence
  distinct from the platform's selected result. Both validate the exact
  state layout, preserve the causing agent, and drain from their own
  bounded 64-event queue.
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
  carry the exact CPL identifier. A powercap domain whose attributes
  advertise fastchannels has each supported operation described
  independently as exactly one word with the same discovery, mapping,
  doorbell and polling discipline as performance fastchannels. Version 2
  uses cap and power-averaging-interval channels. Version 3 uses the
  protocol's CPL selector: cap and CAI channels are per concurrent power
  limit, MAI and measured-power channels use CPL zero, and measured power
  is the measurement channel's only payload while the family takes MAI
  from its own channel. A measurement channel's optional doorbell is the
  request trigger and is rung before power and MAI are read.
  Cap zero disables a limit as the
  protocol defines, rather than being rejected merely because it is below
  the configurable range. When no fastchannel carries the change, a domain
  advertising asynchronous cap changes
  uses that form when the agent-directed lane can carry its completion:
  the immediate answer is bare acceptance, the delayed response of the
  same token is the completion evidence, and version 2 and version 3's
  different domain, cap and CPL payloads are checked exactly. Without the
  lane the synchronous command remains the protocol's fallback. Powercap
  notification subscriptions first use `PROTOCOL_MESSAGE_ATTRIBUTES`, then
  send the exact domain, enable-bit and threshold words. Cap subscriptions
  are domain-wide because the wire is; version 3 events carry the CAI and
  CPL identifier while version 2 events carry the one PAI and have no CPL
  word. Measurement subscriptions replace the caller's thresholds exactly,
  and version 3 measurement events carry the MAI absent from version 2's
  payload. Events are validated against the subscribed domain and the
  immutable CPL inventory, routed in lane order even when they arrive while
  an asynchronous cap change is waiting, and drained from their own bounded
  64-event queue with whole dropped events counted. Performance
  limit and level subscriptions likewise use `PROTOCOL_MESSAGE_ATTRIBUTES`
  before their exact domain and enable-bit commands; events validate the
  subscribed domain and immutable level table, reject inverted ranges or
  unknown levels, and drain independently. The system-power
  protocol controls the one system rather
  than numbered resources: power-up is evidence the platform reports,
  never a transition a running system can ask for, a state outside the
  specification's values is refused before the wire in one direction,
  reserved state evidence is malformed in the other, and vendor-defined
  state evidence is preserved opaquely. Its transition notifier uses the
  exact one-word subscription when the agent-directed lane exists. Events
  preserve the causing agent, graceful or forceful request and state;
  a graceful shutdown's nonzero platform timeout is preserved while
  timeout words outside the one case the specification makes valid are
  malformed evidence. They drain from their own bounded 64-event queue.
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
  driver's process: the command area, the doorbell (`SCMIDoorbell`: a
  mailbox, or a call into firmware), the completion interrupt, time and
  the interface's pin-control state description. Environments may also
  supply the agent-directed shared-memory area and its interrupt; the
  driver's composition admits that lane only when both exist together
  with a distinct completion key, and otherwise keeps asynchronous
  protocol forms on their synchronous fallback. Environments may also map
  fastchannel memory and doorbells by the exact platform-described address
  and size; the environment is the trust boundary for those physical
  addresses, and without the mapping the operations remain commands.
  `scmiPinControlDescription(deviceTree:path:)`
  reads the `protocol@19` node's direct `-pins` children out of a flattened
  device tree, including their phandles, string pin/group/function names
  and the generic bias, Schmitt, drive-strength, slew-rate and low-power
  configuration the family can represent. Electrical evidence the family
  cannot represent is refused rather than silently dropped.
- `SCMISimulation` is a model of a platform at the level of the channel:
  the command area, the doorbell, the interrupt, time, and a platform with
  resources behind them, with faults to inject (busy, silent, late,
  malformed answers) and an oracle (`findings`: the area written while
  the platform holds it, a doorbell with no command, a malformed
  command). Its optional agent-directed lane has its own area, ownership
  direction and interrupt line; asynchronous sensor reads are accepted
  immediately and their delayed responses are published after the modeled
  delay, including the repeated sensor identifier and exact scalar or
  per-axis reading shape. Asynchronous power-domain transitions and
  powercap cap changes complete the same way: the resource itself changes
  when the delayed response is published, and one the platform reports as
  failed never happens. A powercap or performance QoS command that
  suppresses its delayed response completes silently after the same
  modeled delay; QoS completion effects apply the exact domain, sibling
  or platform reset scope and reduce priority values as the protocol
  defines.
  Sensor trip-point, continuous-update, powercap change, system-power
  transition, power-domain state/request, performance limit/level and
  clock rate/request notifications share the same lane in FIFO order,
  back-pressured while the agent owns it, and the test side can emit their
  exact wire payloads. The model
  preserves each powercap domain's subscription state and measurement
  thresholds, and emits version-dependent cap/CPL and measurement/MAI
  payload shapes exactly. Performance and powercap fastchannels are
  separate modeled address regions, with version-3 powercap cap/CAI
  regions per CPL, MAI/measurement regions at CPL zero and version-4.1
  performance QoS regions per capability descriptor: get channels mirror
  platform state, set channels apply valid input through their exact
  doorbell write (with performance level indexing and the byte-wide EDP8
  payload preserved), a doorbell-less model applies input as a polling
  platform when time advances, and access shape or read-only-channel
  misuse is oracle evidence rather than a protocol command.
  Its delayed-response faults cover late, foreign-token, error-status,
  truncated and exactly replaced payloads; the model answers a further
  asynchronous command busy while its one outstanding asynchronous command
  is occupied.

## Evidence

`tests/SCMITests` runs the driver on the model: `FamilyTests` the original
six families, including paginated clock-parent topology, exact parent
operations, clock enable delays and restricted-control permissions, exact
duty-cycle configuration and malformed clock evidence, with a seeded run
of every operation checked against what the test keeps;
`SystemPowerCapTests` the system-power transitions and powercap domains,
their exact wire forms, version 2 power-averaging behavior, version 3
measurement/capping interval separation, paginated concurrent power
limits, system-power notification subscription, timeout evidence and
malformed notification evidence, refusals before the platform is asked and
one-command operation costs; `SensorTests` sparse sensor identifiers, exact
measurement representation, scalar and multi-axis readings, timestamps,
interrupt-driven asynchronous reads through a matching delayed response,
synchronous fallback without the event lane, fallback when the event key or
area cannot carry the form, malformed and late delayed completions,
configuration, trip points, notification subscriptions and dispatch,
interleaving with delayed reads, bounded queue overflow, suspended-event
ordering, version 2 behavior and malformed inventory evidence;
`FastChannelTests` performance level, limits, sustained reduction and
QoS configuration through shared memory without further commands,
capability-keyed and byte-wide QoS channels, reset-scope command
preservation, exact indexed translation across both transport forms,
independent command fallback for one operation, doorbell-less
polling application, malformed channel-size evidence, version-2 powercap
cap/PAI fastchannels, version-3 CPL-addressed powercap fastchannels,
measured-power mirroring, doorbell-less powercap polling and per-message
command preservation;
`PowerDomainAsyncTests` asynchronous power-domain transitions through
the event lane, synchronous-form preservation on domains that have it,
refusals before the platform is asked and malformed or failed delayed
completions; `PowercapAsyncTests` version 2 and version 3 asynchronous
cap wire forms and completions, synchronous fallback without a usable
event lane, interleaved sensor notifications, malformed or failed delayed
completions and the cap's completion-time state change;
`PowercapNotificationTests` version 2 and version 3 subscription wire
forms, capability evidence, cap/PAI and cap/CAI/CPL payloads, measurement
payloads with and without MAI, unsolicited and malformed event evidence,
queue overflow, lane capability refusals and notification interleaving
during asynchronous cap completion; `ResourceNotificationTests`
power-domain transition and request subscriptions, exact power-state
layout validation, performance limit and level subscriptions, indexed
wire translation, malformed ranges and levels, unexpected events and
bounded overflow; `ClockAsyncTests` asynchronous clock-rate capacity
discovery, exact completion payloads and fallback, failed or malformed
completions, silent ignored completions and notification interleaving;
`RegulatorAsyncTests` asynchronous voltage capability evidence, exact
signed completion payloads, version/lane/capability fallback, malformed
completions and immutable-attribute caching; `PerformanceQoSTests`
protocol 4.1 capability discovery, exact type/subtype identities, sibling
priority-range topology, QoS-only domains, exact fixed-size answers, value
clamping and refusal boundaries, synchronous and asynchronous configuration
completion, reset scopes, fastchannel publication of asynchronous reset
results, autonomous level zero, sustained reduction and version-4.0 absence;
`ResetAsyncNotificationTests` asynchronous reset completion and fallback,
automatic reset-issued events for pulses and explicit assertion,
implementation-defined state decoding, exact subscriptions and malformed
reserved-state evidence; `ClockNotificationTests`
exact clock subscription
discovery, 64-bit completed and requested rates, version and capability
refusals, invalid completed-rate evidence and bounded overflow;
`DescriptionTests`
the flattened-device-tree pin states;
`DriverTests` the lifecycle and the channel against a platform that
misbehaves; `ScaleTests` what each operation costs the platform, the same
with 2 and with 60,000 resources of each kind, pin-control operations
included (counts asserted, times printed).

    swift test --filter SCMITests

No emulator available here implements SCMI, so the model is written from
the specification (Arm DEN 0056) and nothing holds it to a real platform.

## Not here

- Other transports (virtio, OP-TEE, ACPI PCC) and per-protocol channels.
- The performance protocol's statistics region.
- A conformer of `SCMIEnvironment`, and the manager code that maps a
  device's `clocks`, `resets`, `power-domains`, `pinctrl-N` and supply
  properties onto these families: the driver runtime does not exist yet.
- Real hardware: nothing has run against a real SCMI platform.
