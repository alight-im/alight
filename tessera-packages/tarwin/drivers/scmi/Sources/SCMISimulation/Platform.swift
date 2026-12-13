// A Swift model of an SCMI platform at the level of its channel
// (DeviceKit.md section 20.3): the shared memory area as both sides see it,
// the doorbell, the completion interrupt, and behind them a platform with
// clocks, regulators, resets, power domains and pins that does what it is
// asked.
// It is also the oracle: `findings` records what a platform would not
// forgive (the area written while the platform holds it, a doorbell with
// no command, a command that is not one).

import PlatformServices
import SCMI
import Synchronization
import TarwinDeviceKit

/// The settings a simulated restricted clock lets this agent change.
public struct SimulatedSCMIClockPermissions: Equatable, Sendable {
  public var canSetEnabled: Bool
  public var canSetRate: Bool
  public var canSetParent: Bool
  public init(canSetEnabled: Bool, canSetRate: Bool, canSetParent: Bool) {
    self.canSetEnabled = canSetEnabled
    self.canSetRate = canSetRate
    self.canSetParent = canSetParent
  }
}

public struct SimulatedSCMIClock: Equatable, Sendable {
  public var name: String
  public var rates: ClockRates
  public var hertz: UInt64
  public var enabled = false
  /// The worst-case enable delay the platform reports, in microseconds;
  /// nil is reported as the protocol's no-evidence zero.
  public var enableDelayMicroseconds: UInt32?
  /// Exact restrictions when the clock has the version-3 restricted bit;
  /// nil is a clock without discoverable restriction evidence.
  public var permissions: SimulatedSCMIClockPermissions?
  /// Extra bits ORed into the attributes answer, for malformed-evidence
  /// tests of the specification's reserved fields.
  public var attributeReservedBits: UInt32 = 0
  /// Extra bits ORed into the permissions answer, for malformed-evidence
  /// tests of the specification's reserved fields.
  public var permissionReservedBits: UInt32 = 0
  /// The clocks the platform says may be this one's parent, by clock
  /// number. `nil` is a clock without the protocol's parent topology.
  public var possibleParents: [Int]?
  /// The currently selected parent, when the topology has one.
  public var parent: Int?
  /// The clock's duty cycle as a percentage; nil is a clock without the
  /// version-3 extended configuration's duty-cycle type.
  public var dutyCyclePercent: UInt32?
  /// Notification capability and this agent's subscription state. The
  /// capability bits exist from clock protocol version 2.
  public var rateChangeNotifications = false
  public var rateChangeRequestedNotifications = false
  public var rateNotificationsEnabled = false
  public var rateRequestNotificationsEnabled = false
  /// The platform keeps the clock from this system.
  public var denied = false
  /// Every rate, enable state, parent and duty cycle the clock was given,
  /// in order.
  public var history: [String] = []
  public init(name: String, rates: ClockRates, hertz: UInt64) {
    self.name = name
    self.rates = rates
    self.hertz = hertz
  }
}

public struct SimulatedSCMIRegulator: Equatable, Sendable {
  public var name: String
  public var levels: RegulatorLevels
  public var microvolts: Int64
  public var enabled = false
  /// Version-2 attributes bit 31: whether the platform accepts the
  /// asynchronous level-set form and completes it with a delayed response.
  public var asynchronousLevelSet = false
  public var history: [String] = []
  public init(name: String, levels: RegulatorLevels, microvolts: Int64) {
    self.name = name
    self.levels = levels
    self.microvolts = microvolts
  }
}

public struct SimulatedSCMIReset: Equatable, Sendable {
  public var name: String
  public var latencyMicroseconds: UInt32?
  public var asserted = false
  /// Whether the platform can complete an autonomous reset after
  /// answering, and whether reset-issued notifications exist. Notification
  /// enablement is changed only by RESET_NOTIFY.
  public var asynchronous = false
  public var notifications = false
  public var notificationsEnabled = false
  /// Whole resets the platform ran.
  public var pulses = 0
  public var history: [String] = []
  public init(name: String, latencyMicroseconds: UInt32? = nil) {
    self.name = name
    self.latencyMicroseconds = latencyMicroseconds
  }
}

public struct SimulatedSCMIPowerDomain: Equatable, Sendable {
  public var name: String
  /// The state as the protocol encodes it.
  public var state: UInt32
  /// Whether the platform changes the state before it answers. A domain
  /// without this bit refuses the synchronous form of a state set.
  public var synchronous = true
  /// Whether the platform finishes the transition after answering, the
  /// completion being the delayed response of the command's token. The
  /// state itself changes when that response is published, not when the
  /// command is accepted.
  public var asynchronous = false
  /// Notification capability and this agent's subscription state. The
  /// capabilities are immutable platform evidence; the subscriptions are
  /// changed only by the exact protocol commands.
  public var stateChangeNotifications = false
  public var stateChangeRequestedNotifications = false
  public var stateNotificationsEnabled = false
  public var stateRequestNotificationsEnabled = false
  public var history: [String] = []
  public init(name: String, state: UInt32 = 1 << 30) {
    self.name = name
    self.state = state
  }
}

public struct SimulatedSCMIPin: Equatable, Sendable {
  public var name: String
  /// The selected function number, or the protocol's no-function value.
  public var function: UInt32 = 0xffff_ffff
  /// Active configuration values by SCMI configuration type.
  public var configurations: [UInt32: UInt32] = [:]
  public var requested = false
  public var history: [String] = []
  public init(name: String) { self.name = name }
}

public struct SimulatedSCMIPinGroup: Equatable, Sendable {
  public var name: String
  public var pins: [Int]
  public var function: UInt32 = 0xffff_ffff
  public var configurations: [UInt32: UInt32] = [:]
  public var requested = false
  public var history: [String] = []
  public init(name: String, pins: [Int]) {
    self.name = name
    self.pins = pins
  }
}

public struct SimulatedSCMIPinFunction: Equatable, Sendable {
  public var name: String
  public var groups: [Int]
  public init(name: String, groups: [Int]) {
    self.name = name
    self.groups = groups
  }
}

public struct SimulatedSCMIPerformanceLevel: Equatable, Sendable {
  /// The performance level's own value.
  public var level: UInt32
  public var powerCost: UInt32
  public var transitionLatencyMicroseconds: UInt32
  /// What version 4 reports the pace as, and the table position the
  /// indexed wire carries it by.
  public var indicativeFrequencyKilohertz: UInt32 = 0
  public var index: UInt32 = 0
  public init(level: UInt32, powerCost: UInt32, transitionLatencyMicroseconds: UInt32) {
    self.level = level
    self.powerCost = powerCost
    self.transitionLatencyMicroseconds = transitionLatencyMicroseconds
  }
}

/// One quality-of-service control behind a simulated performance domain.
/// `type` and `subtype` are semantic platform-service values; the model
/// itself performs their exact bitmap encoding on the wire. `value` is the
/// configuration in force and `defaultValue` what every reset restores.
public struct SimulatedSCMIPerformanceQoS: Equatable, Sendable {
  public var type: PerformanceQoSType
  public var subtype: PerformanceQoSSubtype = .none
  public var attribute: UInt32 = 0
  public var name: String = ""
  public var value: UInt32 = 0
  public var defaultValue: UInt32 = 0
  public init(
    type: PerformanceQoSType, subtype: PerformanceQoSSubtype = .none, attribute: UInt32 = 0,
    name: String = "", value: UInt32 = 0, defaultValue: UInt32 = 0
  ) {
    self.type = type
    self.subtype = subtype
    self.attribute = attribute
    self.name = name
    self.value = value
    self.defaultValue = defaultValue
  }

  public var capability: PerformanceQoSCapability? {
    PerformanceQoSCapability(type: type, subtype: subtype)
  }
}

public struct SimulatedSCMIPerformanceDomain: Equatable, Sendable {
  public var name: String
  public var levels: [SimulatedSCMIPerformanceLevel]
  public var canSetLevel = true
  public var canSetLimits = true
  public var levelChangeNotifications = false
  public var limitsChangeNotifications = false
  public var levelNotificationsEnabled = false
  public var limitsNotificationsEnabled = false
  /// Whether the domain crosses the wire by table position; honored only
  /// when the platform's performance protocol is version 4.
  public var indexing = false
  /// Whether the domain advertises performance fastchannels. The message
  /// set is per-domain evidence used by both message attributes and
  /// DESCRIBE_FASTCHANNEL; the default is the level and limits messages
  /// plus version 4.1's sustained-reduction and QoS configuration messages.
  public var fastchannels = false
  public var fastchannelMessages: Set<UInt8> = [0x5, 0x6, 0x7, 0x8, 0xf, 0x20, 0x21]
  /// Whether the fastchannel descriptions carry a 32-bit doorbell. Without
  /// one the model acts as a polling platform when simulated time advances.
  public var fastchannelDoorbell = true
  public var rateLimitMicroseconds: UInt32 = 0
  public var sustainedFrequencyKilohertz: UInt32 = 0
  public var sustainedPerformanceLevel: UInt32 = 0
  /// The voluntarily reduced sustained level currently in force. Zero is
  /// no reduction; the attributes' platform-specified level never changes.
  public var reducedSustainedPerformanceLevel: UInt32 = 0
  public var guaranteedPerformanceLevel: UInt32 = 0
  /// The version-4.1 QoS feature evidence and control inventory.
  public var asynchronousQoS = false
  public var qosOnly = false
  public var canReduceSustainedLevel = false
  public var autonomousPerformance = false
  public var qosParentID: UInt32 = 0xffff_ffff
  public var qosCapabilities: [SimulatedSCMIPerformanceQoS] = []
  /// The pace the domain runs at, as the platform knows it: the level
  /// itself, never the wire position.
  public var currentLevel: UInt32
  /// The limits in force, as levels; zero is no limit on that side.
  public var upperLimit: UInt32 = 0
  public var lowerLimit: UInt32 = 0
  public var history: [String] = []
  public init(name: String, levels: [SimulatedSCMIPerformanceLevel], currentLevel: UInt32) {
    self.name = name
    self.levels = levels
    self.currentLevel = currentLevel
  }
}

/// One axis of a simulated platform sensor. The configuration uses the
/// same public value types as the driver so tests compare semantic values
/// rather than re-encoding expectations by hand.
public struct SimulatedSCMISensorAxis: Equatable, Sendable {
  public var identifier: UInt32
  public var type: PlatformSensorMeasurementType
  public var scale: Int
  public var name: String
  public var resolution: PlatformSensorResolution?
  public var range: PlatformSensorValueRange?
  public init(
    identifier: UInt32, type: PlatformSensorMeasurementType, scale: Int, name: String,
    resolution: PlatformSensorResolution? = nil, range: PlatformSensorValueRange? = nil
  ) {
    self.identifier = identifier
    self.type = type
    self.scale = scale
    self.name = name
    self.resolution = resolution
    self.range = range
  }
}

/// A hardware sensor behind the simulated platform. `identifier` is wire
/// evidence and need not equal the resource position, letting tests pin the
/// driver's sparse-identifier translation.
public struct SimulatedSCMISensor: Equatable, Sendable {
  public var identifier: UInt32
  public var name: String
  public var type: PlatformSensorMeasurementType
  public var scale: Int
  public var tripPointCount: Int = 0
  public var supportsAsynchronousReads = false
  public var supportsContinuousUpdateNotifications = false
  public var timestampExponent: Int?
  public var axes: [SimulatedSCMISensorAxis] = []
  public var updateIntervals: PlatformSensorUpdateIntervals?
  public var powerMicrowatts: UInt32?
  public var resolution: PlatformSensorResolution?
  public var range: PlatformSensorValueRange?
  public var enabled = false
  public var timestamped = false
  public var configuredInterval: PlatformSensorUpdateInterval?
  public var rounding: PlatformSensorRounding = .automatic
  /// Notification subscriptions made by the driver. They are platform
  /// state, independent of whether the sensor itself is enabled.
  public var tripPointNotifications = false
  public var continuousUpdateNotifications = false
  public var values: [Int64]
  public var timestamps: [UInt64]
  public var history: [String] = []

  public init(
    identifier: UInt32, name: String, type: PlatformSensorMeasurementType, scale: Int,
    values: [Int64], timestamps: [UInt64] = []
  ) {
    self.identifier = identifier
    self.name = name
    self.type = type
    self.scale = scale
    self.values = values
    self.timestamps = timestamps
  }
}

/// One concurrent power limit of a simulated powercap domain. Identifier
/// zero is the long-term limit and supplies the domain attributes' CPL0
/// bounds; larger identifiers are the shorter concurrent limits.
public struct SimulatedSCMIPowercapLimit: Equatable, Sendable {
  public var name: String
  public var canSetCap = true
  public var minimumPowerCap: UInt32 = 100_000
  public var maximumPowerCap: UInt32 = 5_000_000
  public var powerCapStep: UInt32 = 10_000
  public var minimumCai: UInt32 = 1_000
  public var maximumCai: UInt32 = 1_000_000
  public var caiStep: UInt32 = 1_000
  public var cap: UInt32
  public var cai: UInt32
  public init(name: String, cap: UInt32, cai: UInt32 = 100_000) {
    self.name = name
    self.cap = cap
    self.cai = cai
  }
}

/// A powercap domain behind the simulated platform: one engine whose draw
/// the platform caps, in the power unit the attributes publish.
public struct SimulatedSCMIPowercapDomain: Equatable, Sendable {
  public var name: String
  /// The attributes' power-unit field: 1 is microwatts, 2 milliwatts,
  /// anything else the platform's own scale.
  public var powerUnit: UInt32 = 1
  /// The domain-wide cap-configuration attribute. For a domain without
  /// CPC this is also limit zero's exact capability.
  public var canSetCap = true
  public var canMeasure = true
  /// Whether the measurement averaging interval can be set. Version 2
  /// uses the same bit and value as its one power averaging interval.
  public var canSetMai = true
  public var minimumMai: UInt32 = 1_000
  public var maximumMai: UInt32 = 1_000_000
  public var maiStep: UInt32 = 1_000
  /// Whether capping averaging intervals can be set in protocol version 3.
  /// Version 2 has no separate bit; its PAI bit controls the one interval.
  public var canSetCai = true
  /// Whether caps can be changed asynchronously, the attributes' bit 29.
  public var asynchronousCapSet = false
  /// The domain attributes' fastchannel bit. Version 2 has cap and PAI
  /// memory; version 3 adds CPL-addressed cap/CAI and zero-CPL
  /// MAI/measurement memory.
  public var fastchannels = false
  /// Which powercap operations answer their fastchannel message attributes
  /// and DESCRIBE_FASTCHANNEL. Version 2 uses 0x4...0x7; version 3 adds
  /// measurements and the CAI operations.
  public var fastchannelMessages: Set<UInt8> = [0x4, 0x5, 0x6, 0x7, 0x9, 0xe, 0xf]
  /// Whether the set fastchannels have doorbells. Without one the model
  /// is the polling form and applies written input when time advances.
  public var fastchannelDoorbell = true
  /// Notification support evidence. Version 2 encodes cap-or-PAI
  /// notification support in bit 31 and measurement-threshold support in
  /// bit 30. Version 3 splits the evidence into cap bit 21, CAI bit 19,
  /// MAI bit 31, and measurement-threshold bit 30; the model exposes those
  /// meanings directly rather than reusing the version-2 bit's name.
  public var capChangeNotifications = false
  public var cappingIntervalChangeNotifications = false
  public var measurementChangeNotifications = false
  public var measurementIntervalChangeNotifications = false
  /// The subscriptions and thresholds this agent most recently programmed.
  public var capNotificationsEnabled = false
  public var measurementNotificationsEnabled = false
  public var measurementLowerThreshold: UInt32 = 0
  public var measurementUpperThreshold: UInt32 = 0
  public var limits: [SimulatedSCMIPowercapLimit]
  public var sustainablePower: UInt32 = 0
  public var accuracy: UInt32 = 0
  /// The parent domain, or the protocol's no-parent value.
  public var parent: UInt32 = 0xffff_ffff
  /// The measurement averaging interval. On a version-2 platform this is
  /// the PAI used for both measurement and enforcement.
  public var mai: UInt32
  /// The draw measurements report.
  public var power: UInt32 = 0
  public var history: [String] = []

  /// Compatibility names of the version-2 model's one PAI and CPL0. They
  /// forward to the exact version-3 state so old fixtures remain readable.
  public var canSetPai: Bool {
    get { canSetMai }
    set { canSetMai = newValue }
  }
  public var minimumPai: UInt32 {
    get { minimumMai }
    set { minimumMai = newValue }
  }
  public var maximumPai: UInt32 {
    get { maximumMai }
    set { maximumMai = newValue }
  }
  public var paiStep: UInt32 {
    get { maiStep }
    set { maiStep = newValue }
  }
  public var pai: UInt32 {
    get { mai }
    set { mai = newValue }
  }
  public var cap: UInt32 {
    get { limits[0].cap }
    set { limits[0].cap = newValue }
  }
  public var minimumPowerCap: UInt32 {
    get { limits[0].minimumPowerCap }
    set { limits[0].minimumPowerCap = newValue }
  }
  public var maximumPowerCap: UInt32 {
    get { limits[0].maximumPowerCap }
    set { limits[0].maximumPowerCap = newValue }
  }
  public var powerCapStep: UInt32 {
    get { limits[0].powerCapStep }
    set { limits[0].powerCapStep = newValue }
  }

  public init(name: String, cap: UInt32, pai: UInt32 = 100_000) {
    self.name = name
    self.mai = pai
    self.limits = [SimulatedSCMIPowercapLimit(name: "CPL0", cap: cap, cai: pai)]
  }
}

public struct SimulatedSCMIConfiguration: Sendable {
  public var areaBytes: UInt64 = 128
  /// The platform-to-agent event area. It exists only when
  /// `hasEventChannel` is set; its wire layout is the command area's.
  public var eventAreaBytes: UInt64 = 128
  /// Whether the platform has an agent-directed channel for delayed
  /// responses. The model gives that lane its own interrupt line.
  public var hasEventChannel = false
  /// How long the platform takes with a delayed response after accepting
  /// the asynchronous command.
  public var delayedResponseNanoseconds: UInt64 = 10_000
  public var vendor = "Tessera"
  public var subVendor: String? = "Model"
  public var implementationVersion: UInt32? = 7
  public var baseVersion: UInt32 = 0x2_0000
  public var clockVersion: UInt32 = 0x3_0000
  /// The protocol-attributes count of asynchronous clock-rate changes the
  /// platform can have outstanding. Zero is the exact wire evidence that
  /// only synchronous rate changes exist.
  public var maximumPendingClockRateChanges = 0
  public var voltageVersion: UInt32 = 0x2_0000
  public var resetVersion: UInt32 = 0x3_0001
  public var powerVersion: UInt32 = 0x3_0001
  public var pinControlVersion: UInt32 = 0x1_0000
  public var performanceVersion: UInt32 = 0x3_0000
  public var sensorVersion: UInt32 = 0x3_0001
  /// The scale the protocol attributes report the domains' power costs
  /// in; both clear is the platform's own unitless scale.
  public var powerScaleMilliwatts = true
  public var powerScaleMicrowatts = false
  public var performanceDomains: [SimulatedSCMIPerformanceDomain] = []
  /// Whether DESCRIBE_FASTCHANNEL deliberately reports a channel larger
  /// than the operation's exact memory shape, or doorbell masks wider than
  /// the described 32-bit doorbell. These are malformed-evidence fault
  /// injection rather than platform configuration.
  public var malformedFastchannelSizes = false
  public var malformedFastchannelDoorbells = false
  public var malformedFastchannelRateLimits = false
  /// The preserve mask every described doorbell carries. A nonzero mask
  /// exercises the exact read-modify-write form; bit zero overlaps the
  /// model's set bit, so bit two is the ordinary fault-free fixture.
  public var fastchannelDoorbellPreserveMask: UInt64 = 0
  /// Other doorbell bits already present when the platform starts. They
  /// let the oracle prove that preserved bits survive and every other bit
  /// is cleared by the exact write.
  public var fastchannelDoorbellInitialValue: UInt64 = 0
  /// Whether GET fastchannels illegally carry doorbells. The measurement
  /// read is the one version-3 powercap exception and is not part of this
  /// fault.
  public var malformedFastchannelGetDoorbells = false
  /// Whether this composition declines to map the platform-described
  /// fastchannel memory. The platform evidence remains exact; the driver
  /// must keep the operations on commands.
  public var fastchannelsUnmapped = false
  public var sensors: [SimulatedSCMISensor] = []
  public var powercapVersion: UInt32 = 0x2_0000
  public var powercapDomains: [SimulatedSCMIPowercapDomain] = []
  /// Whether the platform implements the system-power protocol, and the
  /// state it reports the system in (power-up while it runs).
  public var systemPowerVersion: UInt32 = 0x2_0000
  public var hasSystemPower = false
  public var systemPowerState: UInt32 = 3
  /// Whether the platform performs a requested transition before it
  /// answers. One that does not refuses a synchronous request, because
  /// the answer would have to be a delayed one.
  public var synchronousSystemPower = true
  /// Every transition the platform was asked to perform, in order.
  public var systemPowerHistory: [String] = []
  /// Whether this agent most recently subscribed to transition requests.
  public var systemPowerNotificationsEnabled = false
  public var clocks: [SimulatedSCMIClock] = []
  public var regulators: [SimulatedSCMIRegulator] = []
  public var resets: [SimulatedSCMIReset] = []
  public var domains: [SimulatedSCMIPowerDomain] = []
  public var pins: [SimulatedSCMIPin] = []
  public var pinGroups: [SimulatedSCMIPinGroup] = []
  public var pinFunctions: [SimulatedSCMIPinFunction] = []
  /// Whether the platform implements the optional ownership commands.
  public var ownsPinResources = true
  /// Protocols listed besides those with resources (a protocol the driver
  /// does not know, one that is listed and not there).
  public var otherProtocols: [UInt8] = []
  /// Protocols with resources that are listed and answer nothing.
  public var brokenProtocols: [UInt8] = []
  /// Besides each protocol's current version, the versions the platform
  /// accepts in `NEGOTIATE_PROTOCOL_VERSION`, by protocol number.
  public var negotiableVersions: [UInt8: [UInt32]] = [:]
  /// How long the platform takes with a command. Zero is a platform that
  /// has answered when the doorbell returns (a call into firmware).
  public var answerNanoseconds: UInt64 = 0
  /// Whether the platform has a completion interrupt.
  public var hasInterrupt = false
  /// The most protocols one answer lists; nil is as many as fit.
  public var protocolsPerAnswer: Int?
  /// The most rates or levels one answer brings; nil is as many as fit.
  public var entriesPerAnswer: Int?
  public init() {}
}

/// What the platform does wrong with the next commands.
public enum SimulatedSCMIFault: Equatable, Sendable {
  /// Busy this many times.
  case busy(Int)
  /// Never answers the next command.
  case silent
  /// Answers the next command after this long instead.
  case late(nanoseconds: UInt64)
  /// Answers the next command with another's header.
  case otherHeader
  /// Answers the next command with this length.
  case length(UInt32)
  /// Sets the area's error flag on the next command.
  case channelError
  /// Fails the next command with this status.
  case status(Int32)
  /// The next list comes in pieces that never bring it forward.
  case endlessList
  /// Publishes the next delayed response after this long instead.
  case delayedLate(nanoseconds: UInt64)
  /// Gives the next delayed response another command's token.
  case delayedOtherToken
  /// Fails the next delayed response with this status.
  case delayedStatus(Int32)
  /// Publishes the next delayed response with only its status.
  case delayedShort
  /// Publishes the next delayed response with this length.
  case delayedLength(UInt32)
  /// Publishes exactly this payload as the next delayed response. The
  /// operation's resource effect remains the accepted one; only completion
  /// evidence is corrupted.
  case delayedPayload([UInt32])
}

public final class SimulatedSCMIPlatform: MmioRegisterBackend, SCMIDoorbell {
  struct Command: Sendable {
    let header: UInt32
    let parameters: [UInt32]?
    let interrupt: Bool
    let due: UInt64
    let fault: SimulatedSCMIFault?
  }

  /// The resource change one accepted asynchronous command completes. It
  /// happens when that command completes, and only when the completion
  /// reports success: a failed asynchronous change never happens.
  enum DelayedEffect: Sendable {
    case powerDomainTransition(domain: Int, state: UInt32)
    case powercapCap(domain: Int, limit: Int, cap: UInt32)
    case clockRate(clock: Int, hertz: UInt64)
    case regulatorLevel(regulator: Int, microvolts: Int64)
    case resetPulse(reset: Int, state: UInt32)
    case performanceQoS(domain: Int, descriptor: UInt32, flags: UInt32, value: UInt32)
  }

  struct EventCommand: Sendable {
    let header: UInt32
    let payload: [UInt32]
    let due: UInt64
    let fault: SimulatedSCMIFault?
    var effect: DelayedEffect?
    /// Whether completion is platform-initiated wire evidence. An
    /// asynchronous powercap command whose ignore-response flag is set
    /// completes silently instead.
    var publishes = true
  }

  /// One fastchannel in the model's address space. `message` is the SCMI
  /// message whose operational memory it is; powercap version 3 also keys
  /// cap and CAI memory by concurrent power limit even though the memory
  /// itself carries no domain or CPL header.
  struct FastChannelKey: Hashable, Sendable {
    var protocolID: UInt8
    var domain: Int
    var limit: Int
    var message: UInt8
  }

  struct FastChannelRegion: Sendable {
    var words: [UInt32]
    var channelAddress: UInt64
    var doorbellAddress: UInt64?
    var doorbellValue: UInt64 = 0
    var dirty = false
    /// Most operational payloads are words. Version 4.1's 8-bit EDP QoS
    /// fastchannel is exactly one byte, so these describe the payload's
    /// width and precise byte length without weakening the word model of
    /// every other channel.
    var accessWidth: MmioAccessWidth = .u32
    var explicitByteCount: Int?

    var channelBytes: UInt64 { UInt64(explicitByteCount ?? words.count * 4) }
  }

  private static func fastChannelAddress(
    protocolID: UInt8, domain: Int, limit: Int = 0, message: UInt8, doorbell: Bool
  ) -> UInt64 {
    // The message number itself is the sparse ordinal, so the set and get
    // channels of every protocol remain distinct without a direction table.
    let ordinal = UInt64(message)
    return (doorbell ? 0x1_0000_0000 : 0x8000_0000)
      + UInt64(protocolID) * 0x100_0000 + UInt64(domain) * 0x1_0000
      + UInt64(limit) * 0x1000 + ordinal * 0x20
  }

  private static func makeFastChannels(
    _ configuration: SimulatedSCMIConfiguration
  ) -> [FastChannelKey: FastChannelRegion] {
    var regions: [FastChannelKey: FastChannelRegion] = [:]
    let performanceMajor = configuration.performanceVersion >> 16
    let performanceMinor = configuration.performanceVersion & 0xffff
    let performanceQoSWire =
      performanceMajor > 4 || performanceMajor == 4 && performanceMinor >= 1
    for (domainIndex, domain) in configuration.performanceDomains.enumerated()
    where domain.fastchannels {
      for message in domain.fastchannelMessages {
        let bytes: Int
        switch message {
        case 0x5, 0x6: bytes = 8
        case 0x7, 0x8, 0xf: bytes = 4
        default: continue
        }
        let key = FastChannelKey(
          protocolID: SCMIProtocolID.performance, domain: domainIndex, limit: 0, message: message)
        regions[key] = FastChannelRegion(
          words: [UInt32](repeating: 0, count: bytes / 4),
          channelAddress: fastChannelAddress(
            protocolID: SCMIProtocolID.performance, domain: domainIndex, limit: 0, message: message,
            doorbell: false),
          doorbellAddress: (domain.fastchannelDoorbell
            && (message == 0x5 || message == 0x7 || message == 0xf))
            || (configuration.malformedFastchannelGetDoorbells && (message == 0x6 || message == 0x8))
            ? fastChannelAddress(
              protocolID: SCMIProtocolID.performance, domain: domainIndex, limit: 0, message: message,
              doorbell: true) : nil,
          doorbellValue: configuration.fastchannelDoorbellInitialValue)
      }
      if performanceQoSWire {
        for capabilityIndex in domain.qosCapabilities.indices {
          let capability = domain.qosCapabilities[capabilityIndex]
          // The key's limit field is the one-based capability position:
          // zero remains the operational level/limits channels while the
          // descriptor itself never needs to fit the model's sparse
          // address arithmetic.
          let limit = capabilityIndex + 1
          for message: UInt8 in [0x20, 0x21] where domain.fastchannelMessages.contains(message) {
            let byte = capability.subtype == .efficiencyDefinedPerformance8Bit
            let key = FastChannelKey(
              protocolID: SCMIProtocolID.performance, domain: domainIndex, limit: limit,
              message: message)
            regions[key] = FastChannelRegion(
              words: [0],
              channelAddress: fastChannelAddress(
                protocolID: SCMIProtocolID.performance, domain: domainIndex, limit: limit,
                message: message, doorbell: false),
              doorbellAddress: domain.fastchannelDoorbell
                ? fastChannelAddress(
                  protocolID: SCMIProtocolID.performance, domain: domainIndex, limit: limit,
                  message: message, doorbell: true) : nil,
              doorbellValue: configuration.fastchannelDoorbellInitialValue,
              accessWidth: byte ? .u8 : .u32, explicitByteCount: byte ? 1 : 4)
          }
        }
      }
    }
    let powercapVersion3 = configuration.powercapVersion >> 16 >= 3
    for (domainIndex, domain) in configuration.powercapDomains.enumerated()
    where domain.fastchannels {
      for message in domain.fastchannelMessages {
        let limits: [Int]
        if powercapVersion3 {
          switch message {
          case 0x4, 0x5, 0xe, 0xf:
            limits = Array(domain.limits.indices)
          case 0x6, 0x7, 0x9:
            limits = [0]
          default:
            continue
          }
        } else {
          guard message == 0x4 || message == 0x5 || message == 0x6 || message == 0x7
          else { continue }
          limits = [0]
        }
        for limit in limits {
          let key = FastChannelKey(
            protocolID: SCMIProtocolID.powercap, domain: domainIndex, limit: limit,
            message: message)
          regions[key] = FastChannelRegion(
            words: [0],
            channelAddress: fastChannelAddress(
              protocolID: SCMIProtocolID.powercap, domain: domainIndex, limit: limit,
              message: message, doorbell: false),
            doorbellAddress: (domain.fastchannelDoorbell
              && (message == 0x5 || message == 0x7 || message == 0x9 || message == 0xf))
              || (configuration.malformedFastchannelGetDoorbells
                && (message == 0x4 || message == 0x6 || message == 0xe))
              ? fastChannelAddress(
                protocolID: SCMIProtocolID.powercap, domain: domainIndex, limit: limit,
                message: message, doorbell: true) : nil,
            doorbellValue: configuration.fastchannelDoorbellInitialValue)
        }
      }
    }
    return regions
  }

  struct State: Sendable {
    var configuration: SimulatedSCMIConfiguration
    var area: [UInt32]
    var eventArea: [UInt32]
    var pending: Command?
    var pendingEvent: EventCommand?
    /// Operational fastchannel memory by protocol, domain, CPL selector
    /// and message. These regions are outside the command area and never
    /// count as commands.
    var fastChannels: [FastChannelKey: FastChannelRegion]
    /// Events back-pressured behind the one the lane is currently unable
    /// to publish. Platform notifications and delayed responses share the
    /// one agent-directed area, so their order is the platform's order.
    var queuedEvents: [EventCommand] = []
    /// Asynchronous operations whose completions the caller asked not to
    /// publish. They are not lane traffic and are never ordered behind it.
    var silentEvents: [EventCommand] = []
    /// Whether an asynchronous command's completion is outstanding. This
    /// is distinct from a queued notification occupying the shared lane,
    /// and includes a completion the caller asked the platform not to
    /// publish.
    var delayedResponseInFlight = false
    var nanoseconds: UInt64 = 0
    var interruptAsserted = false
    var interrupts = 0
    var eventInterruptAsserted = false
    var eventInterrupts = 0
    var delayedResponses = 0
    var sensorNotifications = 0
    var powercapNotifications = 0
    var systemPowerNotifications = 0
    var powerDomainNotifications = 0
    var performanceNotifications = 0
    var clockNotifications = 0
    var resetNotifications = 0
    var removed = false
    var faults: [SimulatedSCMIFault] = []
    var findings: [String] = []
    /// Every command the platform took: protocol and message. The aligned
    /// parameter list is exact wire evidence for tests that pin a form.
    var commands: [(UInt8, UInt8)] = []
    var commandParameters: [[UInt32]] = []
    var accesses = 0
    var fastChannelAccesses = 0
  }
  fileprivate let state: Mutex<State>
  public let byteCount: UInt64

  public init(_ configuration: SimulatedSCMIConfiguration) {
    byteCount = configuration.areaBytes
    var area = [UInt32](repeating: 0, count: Int(configuration.areaBytes / 4))
    if area.count > 1 { area[1] = 1 }  // The area starts out the agent's.
    let eventArea = [UInt32](repeating: 0, count: Int(configuration.eventAreaBytes / 4))
    state = Mutex(
      State(
        configuration: configuration, area: area, eventArea: eventArea,
        fastChannels: Self.makeFastChannels(configuration)))
    state.withLock { Self.synchronizeFastChannels(&$0) }
  }

  // MARK: The test's side

  public var findings: [String] { state.withLock { $0.findings } }
  public var nanoseconds: UInt64 { state.withLock { $0.nanoseconds } }
  public var interruptAsserted: Bool { state.withLock { $0.interruptAsserted } }
  /// How many times the platform raised its interrupt.
  public var interrupts: Int { state.withLock { $0.interrupts } }
  public var eventInterruptAsserted: Bool { state.withLock { $0.eventInterruptAsserted } }
  /// How many times the platform raised the agent-directed lane's interrupt.
  public var eventInterrupts: Int { state.withLock { $0.eventInterrupts } }
  /// Completed delayed responses the platform published.
  public var delayedResponses: Int { state.withLock { $0.delayedResponses } }
  /// Sensor notifications the platform published.
  public var sensorNotifications: Int { state.withLock { $0.sensorNotifications } }
  /// Powercap notifications the platform published.
  public var powercapNotifications: Int { state.withLock { $0.powercapNotifications } }
  /// System-power notifications the platform published.
  public var systemPowerNotifications: Int { state.withLock { $0.systemPowerNotifications } }
  public var powerDomainNotifications: Int { state.withLock { $0.powerDomainNotifications } }
  public var performanceNotifications: Int { state.withLock { $0.performanceNotifications } }
  public var clockNotifications: Int { state.withLock { $0.clockNotifications } }
  public var resetNotifications: Int { state.withLock { $0.resetNotifications } }
  public var hasEventChannel: Bool { state.withLock { $0.configuration.hasEventChannel } }
  /// The agent-directed shared-memory area. It is a separate object because
  /// the two sides' ownership direction is the command area's opposite.
  public var eventMemory: SimulatedSCMIEventMemory { SimulatedSCMIEventMemory(owner: self) }
  public var commandCount: Int { state.withLock { $0.commands.count } }
  /// How many times the area was read or written.
  public var accesses: Int { state.withLock { $0.accesses } }
  /// The commands taken since `index`, as (protocol, message).
  public func commands(since index: Int = 0) -> [(protocol: UInt8, message: UInt8)] {
    state.withLock { $0.commands.dropFirst(index).map { (protocol: $0.0, message: $0.1) } }
  }
  /// The parameters of the commands taken since `index`, aligned with
  /// `commands(since:)`.
  public func commandParameters(since index: Int = 0) -> [[UInt32]] {
    state.withLock { Array($0.commandParameters.dropFirst(index)) }
  }
  public var clocks: [SimulatedSCMIClock] { state.withLock { $0.configuration.clocks } }
  public var regulators: [SimulatedSCMIRegulator] {
    state.withLock { $0.configuration.regulators }
  }
  public var resets: [SimulatedSCMIReset] { state.withLock { $0.configuration.resets } }
  public var domains: [SimulatedSCMIPowerDomain] { state.withLock { $0.configuration.domains } }
  public var pins: [SimulatedSCMIPin] { state.withLock { $0.configuration.pins } }
  public var pinGroups: [SimulatedSCMIPinGroup] { state.withLock { $0.configuration.pinGroups } }
  public var pinFunctions: [SimulatedSCMIPinFunction] {
    state.withLock { $0.configuration.pinFunctions }
  }
  public var performanceDomains: [SimulatedSCMIPerformanceDomain] {
    state.withLock { $0.configuration.performanceDomains }
  }
  public var sensors: [SimulatedSCMISensor] { state.withLock { $0.configuration.sensors } }
  public var powercapDomains: [SimulatedSCMIPowercapDomain] {
    state.withLock { $0.configuration.powercapDomains }
  }
  public var systemPowerState: UInt32 { state.withLock { $0.configuration.systemPowerState } }
  public var systemPowerHistory: [String] {
    state.withLock { $0.configuration.systemPowerHistory }
  }
  public var systemPowerNotificationsEnabled: Bool {
    state.withLock { $0.configuration.systemPowerNotificationsEnabled }
  }

  /// Makes the platform emit one sensor notification exactly as supplied.
  /// The convenience emitters build correct payloads; this raw form lets a
  /// test model malformed platform evidence without changing the lane.
  public func emitSensorNotification(message: UInt8, payload: [UInt32]) {
    state.withLock { state in
      Self.queueEvent(&state, message: message, payload: payload, at: state.nanoseconds)
    }
  }

  /// Makes the platform emit a trip-point notification now. The test owns
  /// the platform, so the event may model correct subscribed delivery or a
  /// deliberately incorrect unsolicited one; the descriptor is encoded
  /// exactly as the wire carries it.
  public func emitSensorTripPoint(
    identifier: UInt32, point: UInt8, positive: Bool, agent: UInt32 = 0
  ) {
    state.withLock { state in
      guard state.configuration.sensors.contains(where: { $0.identifier == identifier }) else {
        state.findings.append("trip notification for a sensor the model does not have")
        return
      }
      var descriptor = UInt32(point)
      if positive { descriptor |= 1 << 16 }
      Self.queueEvent(
        &state, message: 0, payload: [agent, identifier, descriptor], at: state.nanoseconds)
    }
  }

  /// Makes the platform emit a continuous-update notification carrying the
  /// sensor's current version-3 reading shape.
  public func emitSensorUpdate(identifier: UInt32, agent: UInt32 = 0) {
    state.withLock { state in
      guard let sensor = state.configuration.sensors.first(where: { $0.identifier == identifier })
      else {
        state.findings.append("update notification for a sensor the model does not have")
        return
      }
      guard let reading = Self.sensorReadingWords(
        sensor, major: state.configuration.sensorVersion >> 16)
      else {
        state.findings.append("update notification for a sensor with malformed values")
        return
      }
      Self.queueEvent(
        &state, message: 1, payload: [agent, identifier] + reading, at: state.nanoseconds)
    }
  }

  /// Makes the platform emit one powercap notification exactly as
  /// supplied. The convenience emitters build correct version-dependent
  /// payloads; this raw form lets a test model malformed evidence.
  public func emitPowercapNotification(message: UInt8, payload: [UInt32]) {
    state.withLock { state in
      Self.queueEvent(
        &state, protocolID: SCMIProtocolID.powercap, message: message, payload: payload,
        at: state.nanoseconds)
    }
  }

  /// Makes the platform emit a cap-or-interval change notification using
  /// the domain's current cap and interval. Protocol version 2 omits the
  /// CPL word; version 3 carries it exactly.
  public func emitPowercapCapChange(domain: Int, limit: Int = 0, agent: UInt32 = 0) {
    state.withLock { state in
      guard state.configuration.powercapDomains.indices.contains(domain),
        state.configuration.powercapDomains[domain].limits.indices.contains(limit)
      else {
        state.findings.append("cap notification for a powercap resource the model does not have")
        return
      }
      let powercapDomain = state.configuration.powercapDomains[domain]
      let resource = powercapDomain.limits[limit]
      // Version 2's notification carries the domain's one PAI. Version 3
      // carries the CPL's own CAI; the two are separate state there.
      let interval = state.configuration.powercapVersion >> 16 >= 3 ? resource.cai : powercapDomain.mai
      var payload = [agent, UInt32(domain), resource.cap, interval]
      if state.configuration.powercapVersion >> 16 >= 3 { payload.append(UInt32(limit)) }
      Self.queueEvent(
        &state, protocolID: SCMIProtocolID.powercap, message: 0, payload: payload,
        at: state.nanoseconds)
    }
  }

  /// Makes the platform emit one system-power notification exactly as
  /// supplied. The convenience emitter builds the correct four-word shape;
  /// this raw form lets a test model malformed evidence.
  public func emitSystemPowerNotification(payload: [UInt32]) {
    state.withLock { state in
      Self.queueEvent(
        &state, protocolID: SCMIProtocolID.systemPower, message: 0, payload: payload,
        at: state.nanoseconds)
    }
  }

  /// Makes the platform emit a system-power transition notification. The
  /// timeout is zero except where the test explicitly models a graceful
  /// shutdown deadline.
  public func emitSystemPowerTransition(
    _ systemState: UInt32, graceful: Bool, agent: UInt32 = 0, timeoutMilliseconds: UInt32 = 0
  ) {
    emitSystemPowerNotification(
      payload: [agent, graceful ? 1 : 0, systemState, timeoutMilliseconds])
  }

  /// Makes the platform emit a measurement-change notification using the
  /// domain's current draw and measurement interval. Protocol version 2
  /// omits the interval word; version 3 carries it exactly.
  public func emitPowercapMeasurementChange(domain: Int, agent: UInt32 = 0) {
    state.withLock { state in
      guard state.configuration.powercapDomains.indices.contains(domain) else {
        state.findings.append("measurement notification for a powercap domain the model does not have")
        return
      }
      let resource = state.configuration.powercapDomains[domain]
      var payload = [agent, UInt32(domain), resource.power]
      if state.configuration.powercapVersion >> 16 >= 3 { payload.append(resource.mai) }
      Self.queueEvent(
        &state, protocolID: SCMIProtocolID.powercap, message: 1, payload: payload,
        at: state.nanoseconds)
    }
  }

  /// Makes the platform emit one clock notification exactly as supplied.
  /// Message zero is a completed rate change and message one a requested
  /// rate change.
  public func emitClockNotification(message: UInt8, payload: [UInt32]) {
    state.withLock { state in
      Self.queueEvent(
        &state, protocolID: SCMIProtocolID.clock, message: message, payload: payload,
        at: state.nanoseconds)
    }
  }

  /// Makes the platform emit the clock's current completed rate.
  public func emitClockRateChange(clock: Int, agent: UInt32 = 0) {
    state.withLock { state in
      guard state.configuration.clocks.indices.contains(clock) else {
        state.findings.append("clock notification for a clock the model does not have")
        return
      }
      let hertz = state.configuration.clocks[clock].hertz
      Self.queueEvent(
        &state, protocolID: SCMIProtocolID.clock, message: 0,
        payload: [agent, UInt32(clock), UInt32(truncatingIfNeeded: hertz), UInt32(hertz >> 32)],
        at: state.nanoseconds)
    }
  }

  /// Makes the platform emit another entity's requested rate. It need not
  /// be a rate the clock can synthesize: this is coordination evidence
  /// before the platform accepts or rejects the request.
  public func emitClockRateChangeRequest(clock: Int, hertz: UInt64, agent: UInt32 = 0) {
    emitClockNotification(
      message: 1,
      payload: [agent, UInt32(clock), UInt32(truncatingIfNeeded: hertz), UInt32(hertz >> 32)])
  }

  /// Makes the platform emit one reset notification exactly as supplied.
  public func emitResetNotification(payload: [UInt32]) {
    state.withLock { state in
      Self.queueEvent(
        &state, protocolID: SCMIProtocolID.reset, message: 0, payload: payload,
        at: state.nanoseconds)
    }
  }

  /// Makes the platform emit evidence that an entity reset the domain.
  public func emitResetIssued(reset: Int, state resetState: UInt32 = 0, agent: UInt32 = 0) {
    emitResetNotification(payload: [agent, UInt32(reset), resetState])
  }

  /// Makes the platform emit one power-domain notification exactly as
  /// supplied. Message zero is a completed transition and message one a
  /// request another agent made.
  public func emitPowerDomainNotification(message: UInt8, payload: [UInt32]) {
    state.withLock { state in
      Self.queueEvent(
        &state, protocolID: SCMIProtocolID.powerDomain, message: message, payload: payload,
        at: state.nanoseconds)
    }
  }

  /// Makes the platform emit the domain's completed transition evidence.
  public func emitPowerDomainStateChange(
    domain: Int, state newState: UInt32? = nil, agent: UInt32 = 0
  ) {
    state.withLock { state in
      guard state.configuration.domains.indices.contains(domain) else {
        state.findings.append("power notification for a domain the model does not have")
        return
      }
      let wireState = newState ?? state.configuration.domains[domain].state
      Self.queueEvent(
        &state, protocolID: SCMIProtocolID.powerDomain, message: 0,
        payload: [agent, UInt32(domain), wireState], at: state.nanoseconds)
    }
  }

  /// Makes the platform emit another agent's requested transition.
  public func emitPowerDomainStateChangeRequest(
    domain: Int, requestedState: UInt32, agent: UInt32 = 0
  ) {
    emitPowerDomainNotification(message: 1, payload: [agent, UInt32(domain), requestedState])
  }

  /// Makes the platform emit one performance notification exactly as
  /// supplied. Message zero is limits and message one is level.
  public func emitPerformanceNotification(message: UInt8, payload: [UInt32]) {
    state.withLock { state in
      Self.queueEvent(
        &state, protocolID: SCMIProtocolID.performance, message: message, payload: payload,
        at: state.nanoseconds)
    }
  }

  /// The performance level as the domain's negotiated wire carries it.
  /// Zero remains zero only for limit sentinel use; level zero itself is
  /// translated when it is a real indexed table entry.
  private static func performanceWireLevel(
    _ domain: SimulatedSCMIPerformanceDomain, level: UInt32, indexed: Bool,
    zeroIsSentinel: Bool = true
  ) -> UInt32 {
    guard indexed, !zeroIsSentinel || level != 0 else { return level }
    return domain.levels.first { $0.level == level }?.index ?? level
  }

  /// Publishes the model's current level and limits into the get
  /// fastchannels. Set channels are agent-owned inputs and are never
  /// overwritten by this synchronization.
  private static func synchronizePerformanceFastChannels(_ state: inout State) {
    for (key, region) in state.fastChannels {
      guard key.protocolID == SCMIProtocolID.performance,
        state.configuration.performanceDomains.indices.contains(key.domain)
      else { continue }
      let domain = state.configuration.performanceDomains[key.domain]
      let indexed = domain.indexing && state.configuration.performanceVersion >> 16 >= 4
      var region = region
      switch key.message {
      case 0x6:
        guard region.words.count == 2 else { continue }
        region.words[0] = performanceWireLevel(
          domain, level: domain.upperLimit, indexed: indexed, zeroIsSentinel: true)
        region.words[1] = performanceWireLevel(
          domain, level: domain.lowerLimit, indexed: indexed, zeroIsSentinel: true)
      case 0x8:
        guard region.words.count == 1 else { continue }
        region.words[0] = performanceWireLevel(
          domain, level: domain.currentLevel, indexed: indexed, zeroIsSentinel: false)
      case 0x21:
        let controlIndex = key.limit - 1
        guard key.limit > 0, domain.qosCapabilities.indices.contains(controlIndex),
          region.words.count == 1
        else { continue }
        let value = domain.qosCapabilities[controlIndex].value
        region.words[0] =
          region.accessWidth == .u8 ? (region.words[0] & 0xffff_ff00) | (value & 0xff) : value
      default:
        continue
      }
      state.fastChannels[key] = region
    }
  }

  /// Publishes version-2 powercap state into the get fastchannels. Set
  /// channels are agent-owned inputs and are never overwritten.
  private static func synchronizePowercapFastChannels(_ state: inout State) {
    for (key, region) in state.fastChannels {
      guard key.protocolID == SCMIProtocolID.powercap,
        state.configuration.powercapDomains.indices.contains(key.domain),
        region.words.count == 1
      else { continue }
      let domain = state.configuration.powercapDomains[key.domain]
      var region = region
      switch key.message {
      case 0x4:
        guard domain.limits.indices.contains(key.limit) else { continue }
        region.words[0] = domain.limits[key.limit].cap
      case 0x6:
        region.words[0] = domain.mai
      case 0x9:
        region.words[0] = domain.power
      case 0xe:
        guard domain.limits.indices.contains(key.limit) else { continue }
        region.words[0] = domain.limits[key.limit].cai
      default:
        continue
      }
      state.fastChannels[key] = region
    }
  }

  private static func synchronizeFastChannels(_ state: inout State) {
    synchronizePerformanceFastChannels(&state)
    synchronizePowercapFastChannels(&state)
  }

  /// The level a performance wire selector means, or nil when the domain's
  /// immutable table does not contain it. Unlike limits, a level selector
  /// of zero is an ordinary level when the table contains zero.
  private static func performanceLevel(
    fromWire wire: UInt32, domain: SimulatedSCMIPerformanceDomain, indexed: Bool
  ) -> UInt32? {
    if indexed {
      return domain.levels.first { $0.index == wire }?.level
    }
    return domain.levels.contains { $0.level == wire } ? wire : nil
  }

  /// Applies one pair of limit selectors. Zero is the protocol's
  /// partial-update sentinel on either side, never a level or table index;
  /// it is illegal on both sides at once. Internally zero remains the
  /// platform's initial no-limit state, while a nonzero written value is an
  /// exact level.
  private static func setPerformanceLimitsWire(
    _ configuration: inout SimulatedSCMIConfiguration, domain index: Int,
    upperWire: UInt32, lowerWire: UInt32
  ) -> Bool {
    guard upperWire != 0 || lowerWire != 0 else { return false }
    let domain = configuration.performanceDomains[index]
    let indexed = domain.indexing && configuration.performanceVersion >> 16 >= 4
    var upper = domain.upperLimit
    var lower = domain.lowerLimit
    if upperWire != 0 {
      guard let level = performanceLevel(fromWire: upperWire, domain: domain, indexed: indexed)
      else { return false }
      upper = level
    }
    if lowerWire != 0 {
      guard let level = performanceLevel(fromWire: lowerWire, domain: domain, indexed: indexed)
      else { return false }
      lower = level
    }
    guard upper == 0 || lower == 0 || upper >= lower else { return false }
    configuration.performanceDomains[index].upperLimit = upper
    configuration.performanceDomains[index].lowerLimit = lower
    configuration.performanceDomains[index].history.append("limits \(lower)...\(upper)")
    return true
  }

  /// Applies one performance-level selector exactly as the command and its
  /// fastchannel both define it. On the non-indexed version-4.1 wire zero
  /// is control evidence rather than a table lookup: autonomous policy or
  /// an accepted no-change request. On the indexed wire it is an ordinary
  /// table position. False is the protocol's out-of-range input.
  private static func setPerformanceLevelWire(
    _ configuration: inout SimulatedSCMIConfiguration, domain index: Int, wire: UInt32
  ) -> Bool {
    let domain = configuration.performanceDomains[index]
    let major = configuration.performanceVersion >> 16
    let minor = configuration.performanceVersion & 0xffff
    let indexing = domain.indexing && major >= 4
    let qosWire = major > 4 || major == 4 && minor >= 1
    if wire == 0, !indexing, qosWire {
      guard domain.autonomousPerformance else {
        configuration.performanceDomains[index].history.append("level zero ignored")
        return true
      }
      // Autonomous policy is implementation-defined. The model's exact
      // oracle policy is the sustained level when the table carries it,
      // otherwise the domain's highest described level.
      let sustained = domain.sustainedPerformanceLevel
      let chosen =
        sustained != 0 && domain.levels.contains(where: { $0.level == sustained })
        ? sustained : domain.levels.map(\.level).max() ?? 0
      configuration.performanceDomains[index].currentLevel = chosen
      configuration.performanceDomains[index].history.append("autonomous level \(chosen)")
      return true
    }
    let level = indexing ? domain.levels.first { $0.index == wire }?.level : wire
    guard let chosen = level, domain.levels.contains(where: { $0.level == chosen })
    else { return false }
    configuration.performanceDomains[index].currentLevel = chosen
    configuration.performanceDomains[index].history.append("level \(chosen)")
    return true
  }

  /// Applies one sustained-performance reduction selector. Unlike level
  /// set, zero has no autonomous or ignored-control meaning here; it is a
  /// level or table position exactly as indexing defines. The immutable
  /// platform-specified sustained level remains the ceiling so a later
  /// request can revert upward to it.
  private static func reduceSustainedLevelWire(
    _ configuration: inout SimulatedSCMIConfiguration, domain index: Int, wire: UInt32
  ) -> Bool {
    let domain = configuration.performanceDomains[index]
    let major = configuration.performanceVersion >> 16
    let indexing = domain.indexing && major >= 4
    let level = indexing ? domain.levels.first { $0.index == wire }?.level : wire
    guard let chosen = level, domain.levels.contains(where: { $0.level == chosen }),
      domain.sustainedPerformanceLevel == 0 || chosen <= domain.sustainedPerformanceLevel
    else { return false }
    configuration.performanceDomains[index].reducedSustainedPerformanceLevel = chosen
    configuration.performanceDomains[index].history.append("sustained \(chosen)")
    return true
  }

  private static func qosTypeBit(_ type: PerformanceQoSType) -> (bit: Int, oem: Bool)? {
    switch type {
    case .relativePriority: return (0, false)
    case .proportionalPriority: return (1, false)
    case .efficiencyDefinedPerformance: return (2, false)
    case .operationalMode: return (3, false)
    case .oem(let bit): return bit < 8 ? (Int(bit), true) : nil
    }
  }

  private static func qosSubtypeBit(_ subtype: PerformanceQoSSubtype) -> (bit: Int, oem: Bool)? {
    switch subtype {
    case .boost, .efficiencyDefinedPerformance8Bit: return (0, false)
    case .throttle: return (1, false)
    case .boostAndThrottle: return (2, false)
    case .oem(let bit): return bit < 8 ? (Int(bit), true) : nil
    case .none: return nil
    }
  }

  private static func qosTypeMap(_ capabilities: [SimulatedSCMIPerformanceQoS]) -> UInt32 {
    var map: UInt32 = 0
    for capability in capabilities {
      guard let type = qosTypeBit(capability.type) else { continue }
      map |= UInt32(1) << UInt32(type.oem ? 16 + type.bit : type.bit)
    }
    return map
  }

  private static func qosSubtypeMap(
    _ capabilities: [SimulatedSCMIPerformanceQoS], type: PerformanceQoSType
  ) -> UInt32 {
    var map: UInt32 = 0
    for capability in capabilities where capability.type == type {
      guard let subtype = qosSubtypeBit(capability.subtype) else { continue }
      map |= UInt32(1) << UInt32(subtype.oem ? 16 + subtype.bit : subtype.bit)
    }
    return map
  }

  /// Whether a QoS descriptor is malformed on the wire rather than merely
  /// naming no valid control. The protocol separates these: reserved bits,
  /// zero or multiple type bits and multiple subtype bits are invalid
  /// parameters, while a well-formed single-bit tuple that is not an
  /// implemented or architected association is not found.
  private static func malformedQoSDescriptor(_ descriptor: UInt32) -> Bool {
    guard descriptor & 0x7f00_7f00 == 0 else { return true }
    let typeBitmap = UInt8(truncatingIfNeeded: descriptor >> 16)
    let subtypeBitmap = UInt8(truncatingIfNeeded: descriptor)
    return typeBitmap == 0 || typeBitmap & (typeBitmap &- 1) != 0
      || subtypeBitmap & (subtypeBitmap &- 1) != 0
  }

  /// The QoS value the platform puts in force, or nil for one the exact
  /// architected type rules reject. Priority values above a finite maximum
  /// are reduced rather than rejected, as the protocol requires.
  private static func appliedQoSValue(
    _ control: SimulatedSCMIPerformanceQoS, value: UInt32
  ) -> UInt32? {
    switch control.type {
    case .relativePriority:
      guard value != UInt32.max else { return nil }
      return control.attribute == 0 ? value : min(value, control.attribute)
    case .proportionalPriority:
      guard value != 0, value != UInt32.max else { return nil }
      return control.attribute == 0 ? value : min(value, control.attribute)
    case .efficiencyDefinedPerformance:
      return value <= control.attribute ? value : nil
    case .operationalMode:
      return value <= control.attribute ? value : nil
    case .oem(_):
      return value
    }
  }

  /// Applies one accepted QoS configuration or reset to its exact scope.
  /// The descriptor is part of the immutable control identity, so a reset
  /// of one type never touches another control with the same numeric value.
  private static func applyQoSChange(
    _ configuration: inout SimulatedSCMIConfiguration, domain: Int, descriptor: UInt32,
    flags: UInt32, value: UInt32
  ) {
    guard configuration.performanceDomains.indices.contains(domain) else { return }
    let resetDomain = flags & (1 << 2) != 0
    let resetSiblings = flags & (1 << 3) != 0
    let resetPlatform = flags & (1 << 4) != 0
    let sourceParent = configuration.performanceDomains[domain].qosParentID
    for index in configuration.performanceDomains.indices {
      guard resetPlatform || resetDomain && index == domain
        || resetSiblings
          && (index == domain
            || (sourceParent != 0xffff_ffff
              && configuration.performanceDomains[index].qosParentID == sourceParent))
        || (flags & 0x1c) == 0 && index == domain
      else { continue }
      guard let controlIndex = configuration.performanceDomains[index].qosCapabilities.firstIndex(
        where: { $0.capability?.descriptor == descriptor })
      else { continue }
      let reset = (flags & 0x1c) != 0
      let applied =
        reset
        ? configuration.performanceDomains[index].qosCapabilities[controlIndex].defaultValue
        : value
      configuration.performanceDomains[index].qosCapabilities[controlIndex].value = applied
      configuration.performanceDomains[index].history.append(
        (reset ? "qos reset " : "qos ") + "\(applied)")
    }
  }

  /// Applies one version-2 powercap set fastchannel. The transport has no
  /// status answer, so input outside the exact immutable bounds is ignored
  /// and recorded rather than being approximated.
  private static func applyPowercapFastChannel(_ state: inout State, key: FastChannelKey) {
    guard let region = state.fastChannels[key],
      state.configuration.powercapDomains.indices.contains(key.domain),
      region.words.count == 1
    else { return }
    let domain = state.configuration.powercapDomains[key.domain]
    let value = region.words[0]
    let version3 = state.configuration.powercapVersion >> 16 >= 3
    switch key.message {
    case 0x5:
      guard domain.limits.indices.contains(key.limit) else { return }
      let limit = domain.limits[key.limit]
      let capCanBeSet = domain.limits.count == 1 ? domain.canSetCap : limit.canSetCap
      guard capCanBeSet,
        value == 0 || value >= limit.minimumPowerCap && value <= limit.maximumPowerCap
      else {
        state.findings.append("powercap cap fastchannel input the domain cannot represent")
        return
      }
      state.configuration.powercapDomains[key.domain].limits[key.limit].cap = value
      state.configuration.powercapDomains[key.domain].history.append(
        (key.limit == 0 ? "cap" : "cpl\(key.limit) cap") + " \(value)")
    case 0x7:
      guard domain.canSetMai,
        value != 0, value >= domain.minimumMai, value <= domain.maximumMai
      else {
        state.findings.append("powercap interval fastchannel input the domain cannot represent")
        return
      }
      state.configuration.powercapDomains[key.domain].mai = value
      state.configuration.powercapDomains[key.domain].history.append(
        (version3 ? "mai" : "pai") + " \(value)")
    case 0x9:
      // Measurement has no input payload. Its optional doorbell is the
      // request trigger; the model keeps measured power visible in the
      // channel, so ringing it is exactly a refresh with no extra state.
      break
    case 0xf:
      guard version3, domain.limits.indices.contains(key.limit) else { return }
      let limit = domain.limits[key.limit]
      guard domain.canSetCai,
        value != 0, value >= limit.minimumCai, value <= limit.maximumCai
      else {
        state.findings.append("powercap capping-interval fastchannel input the domain cannot represent")
        return
      }
      state.configuration.powercapDomains[key.domain].limits[key.limit].cai = value
      state.configuration.powercapDomains[key.domain].history.append(
        (key.limit == 0 ? "cai" : "cpl\(key.limit) cai") + " \(value)")
    default:
      state.findings.append("doorbell for a read-only powercap fastchannel")
      return
    }
    synchronizePowercapFastChannels(&state)
  }

  /// Applies one set fastchannel's input. The transport has no status or
  /// completion answer, so input the immutable table cannot represent is
  /// ignored and recorded as device-hostile agent behavior rather than
  /// being approximated.
  private static func applyFastChannel(_ state: inout State, key: FastChannelKey) {
    if key.protocolID == SCMIProtocolID.powercap {
      applyPowercapFastChannel(&state, key: key)
      return
    }
    guard key.protocolID == SCMIProtocolID.performance,
      let region = state.fastChannels[key],
      state.configuration.performanceDomains.indices.contains(key.domain)
    else { return }
    let domain = state.configuration.performanceDomains[key.domain]
    switch key.message {
    case 0x5:
      guard region.words.count == 2,
        setPerformanceLimitsWire(
          &state.configuration, domain: key.domain,
          upperWire: region.words[0], lowerWire: region.words[1])
      else {
        state.findings.append("performance limits fastchannel input the domain cannot represent")
        return
      }
    case 0x7:
      guard region.words.count == 1,
        setPerformanceLevelWire(
          &state.configuration, domain: key.domain, wire: region.words[0])
      else {
        state.findings.append("performance level fastchannel input the domain cannot represent")
        return
      }
    case 0xf:
      guard !domain.qosOnly, domain.canReduceSustainedLevel, region.words.count == 1,
        reduceSustainedLevelWire(
          &state.configuration, domain: key.domain, wire: region.words[0])
      else {
        state.findings.append(
          "performance sustained-reduction fastchannel input the domain cannot represent")
        return
      }
    case 0x20:
      let controlIndex = key.limit - 1
      guard key.limit > 0, domain.qosCapabilities.indices.contains(controlIndex),
        region.words.count == 1
      else { return }
      let control = domain.qosCapabilities[controlIndex]
      let input = region.accessWidth == .u8 ? region.words[0] & 0xff : region.words[0]
      guard let applied = appliedQoSValue(control, value: input) else {
        state.findings.append("performance QoS fastchannel input the control cannot represent")
        return
      }
      state.configuration.performanceDomains[key.domain].qosCapabilities[controlIndex].value =
        applied
      state.configuration.performanceDomains[key.domain].history.append("qos \(applied)")
    case 0x21:
      // A QoS get fastchannel may have a doorbell. Ringing it is a refresh
      // request; the synchronization below publishes the current value.
      break
    default:
      state.findings.append("doorbell for a read-only performance fastchannel")
      return
    }
    synchronizePerformanceFastChannels(&state)
  }

  /// Polling fastchannels are examined when platform time advances. A
  /// doorbell fastchannel has already been applied by its doorbell write.
  private static func finishFastChannels(_ state: inout State) {
    for (key, region) in state.fastChannels where region.dirty {
      state.fastChannels[key]?.dirty = false
      applyFastChannel(&state, key: key)
    }
  }

  /// Makes the platform emit the domain's current limits, translated to
  /// the indexed wire when version 4 uses one.
  public func emitPerformanceLimitsChange(domain: Int, agent: UInt32 = 0) {
    state.withLock { state in
      guard state.configuration.performanceDomains.indices.contains(domain) else {
        state.findings.append("performance limits notification for a domain the model does not have")
        return
      }
      let resource = state.configuration.performanceDomains[domain]
      let indexed = resource.indexing && state.configuration.performanceVersion >> 16 >= 4
      let upper = Self.performanceWireLevel(resource, level: resource.upperLimit, indexed: indexed)
      let lower = Self.performanceWireLevel(resource, level: resource.lowerLimit, indexed: indexed)
      Self.queueEvent(
        &state, protocolID: SCMIProtocolID.performance, message: 0,
        payload: [agent, UInt32(domain), upper, lower], at: state.nanoseconds)
    }
  }

  /// Makes the platform emit the domain's current level, translated to
  /// the indexed wire when version 4 uses one.
  public func emitPerformanceLevelChange(domain: Int, agent: UInt32 = 0) {
    state.withLock { state in
      guard state.configuration.performanceDomains.indices.contains(domain) else {
        state.findings.append("performance level notification for a domain the model does not have")
        return
      }
      let resource = state.configuration.performanceDomains[domain]
      let indexed = resource.indexing && state.configuration.performanceVersion >> 16 >= 4
      let level = Self.performanceWireLevel(
        resource, level: resource.currentLevel, indexed: indexed, zeroIsSentinel: false)
      Self.queueEvent(
        &state, protocolID: SCMIProtocolID.performance, message: 1,
        payload: [agent, UInt32(domain), level], at: state.nanoseconds)
    }
  }

  /// The platform is gone: the area and the doorbell fail.
  public func remove() { state.withLock { $0.removed = true } }
  public func inject(_ fault: SimulatedSCMIFault) { state.withLock { $0.faults.append(fault) } }
  /// The kernel unmasked the interrupt after the driver completed it.
  public func completeInterrupt() { state.withLock { $0.interruptAsserted = false } }
  /// The kernel unmasked the agent-directed lane's interrupt.
  public func completeEventInterrupt() { state.withLock { $0.eventInterruptAsserted = false } }
  /// Something other than the driver changes a resource (firmware, another
  /// agent).
  public func change(_ body: (inout SimulatedSCMIConfiguration) -> Void) {
    state.withLock { state in
      body(&state.configuration)
      Self.synchronizeFastChannels(&state)
    }
  }

  public func advance(nanoseconds: UInt64) {
    state.withLock { state in
      state.nanoseconds &+= nanoseconds
      Self.finish(&state)
    }
  }

  // MARK: Fastchannel memory

  /// The mapped memory object for one platform-described fastchannel or
  /// doorbell address. Addresses exist only when the model's domain
  /// configuration advertises the corresponding message.
  public func fastChannelMemory(
    address: UInt64, byteCount: UInt64
  ) -> (any MmioRegisterBackend)? {
    state.withLock { state in
      guard !state.configuration.fastchannelsUnmapped else { return nil }
      for (key, region) in state.fastChannels {
        if region.channelAddress == address, region.channelBytes == byteCount {
          return SimulatedSCMIFastChannelMemory(
            owner: self, key: key, doorbell: false, byteCount: byteCount)
        }
        if region.doorbellAddress == address, byteCount == 4 {
          return SimulatedSCMIFastChannelMemory(
            owner: self, key: key, doorbell: true, byteCount: byteCount)
        }
      }
      return nil
    }
  }

  /// One doorbell's current raw value, for exact mask evidence in tests.
  public func fastChannelDoorbellValue(
    protocolID: UInt8, domain: Int, limit: Int = 0, message: UInt8
  ) -> UInt64? {
    state.withLock {
      $0.fastChannels[
        FastChannelKey(protocolID: protocolID, domain: domain, limit: limit, message: message)
      ]?.doorbellValue
    }
  }

  /// Accesses of operational fastchannel memory, including doorbells.
  /// These are deliberately separate from command-area accesses: one
  /// fastchannel operation is not a protocol command.
  public var fastChannelAccesses: Int { state.withLock { $0.fastChannelAccesses } }

  fileprivate func loadFastChannel(
    key: FastChannelKey, doorbell: Bool, offset: UInt64, width: MmioAccessWidth
  ) -> Result<UInt64, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      state.fastChannelAccesses += 1
      guard let region = state.fastChannels[key] else { return .failure(.deviceRemoved) }
      if doorbell {
        guard width == .u32, offset == 0 else {
          state.findings.append("fastchannel doorbell load of \(width) at \(offset)")
          return .failure(.invalidRequest("not in the fastchannel doorbell"))
        }
        return .success(region.doorbellValue)
      }
      guard width == region.accessWidth, offset % width.rawValue == 0,
        offset + width.rawValue <= region.channelBytes
      else {
        state.findings.append("fastchannel load of \(width) at \(offset)")
        return .failure(.invalidRequest("not in the fastchannel"))
      }
      if width == .u8 {
        return .success(UInt64(region.words[0] & 0xff))
      }
      return .success(UInt64(region.words[Int(offset / 4)]))
    }
  }

  fileprivate func storeFastChannel(
    key: FastChannelKey, doorbell: Bool, offset: UInt64, width: MmioAccessWidth, value: UInt64
  ) -> Result<Void, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      state.fastChannelAccesses += 1
      guard var region = state.fastChannels[key] else { return .failure(.deviceRemoved) }
      if doorbell {
        guard width == .u32, offset == 0 else {
          state.findings.append("fastchannel doorbell store of \(width) at \(offset)")
          return .failure(.invalidRequest("not in the fastchannel doorbell"))
        }
        region.doorbellValue = value
        state.fastChannels[key] = region
        if value & 1 == 1 {
          Self.applyFastChannel(&state, key: key)
        } else {
          state.findings.append("fastchannel doorbell store without the described set bit")
        }
        return .success(())
      }
      guard width == region.accessWidth, offset % width.rawValue == 0,
        offset + width.rawValue <= region.channelBytes
      else {
        state.findings.append("fastchannel store of \(width) at \(offset)")
        return .failure(.invalidRequest("not in the fastchannel"))
      }
      let readOnly =
        key.protocolID == SCMIProtocolID.performance
        ? key.message == 0x6 || key.message == 0x8 || key.message == 0x21
        : key.protocolID == SCMIProtocolID.powercap
          && (key.message == 0x4 || key.message == 0x6 || key.message == 0x9 || key.message == 0xe)
      if readOnly {
        state.findings.append("store into a read-only fastchannel")
      }
      if width == .u8 {
        region.words[0] =
          (region.words[0] & 0xffff_ff00) | UInt32(truncatingIfNeeded: value)
      } else {
        region.words[Int(offset / 4)] = UInt32(truncatingIfNeeded: value)
      }
      if region.doorbellAddress == nil,
        key.message == 0x5 || key.message == 0x7 || key.message == 0xf || key.message == 0x20
      {
        region.dirty = true
      }
      state.fastChannels[key] = region
      return .success(())
    }
  }

  // MARK: The area

  public func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      state.accesses += 1
      guard width == .u32, offset % 4 == 0, offset < byteCount else {
        state.findings.append("load of \(width) at \(offset)")
        return .failure(.invalidRequest("not in the area"))
      }
      return .success(UInt64(state.area[Int(offset / 4)]))
    }
  }

  public func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      state.accesses += 1
      guard width == .u32, offset % 4 == 0, offset < byteCount else {
        state.findings.append("store of \(width) at \(offset)")
        return .failure(.invalidRequest("not in the area"))
      }
      if state.area[1] & 1 == 0 {
        state.findings.append("store at \(offset) while the platform holds the area")
      }
      state.area[Int(offset / 4)] = UInt32(truncatingIfNeeded: value)
      return .success(())
    }
  }

  // MARK: The agent-directed area

  fileprivate func loadEvent(
    offset: UInt64, width: MmioAccessWidth
  ) -> Result<UInt64, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      state.accesses += 1
      guard width == .u32, offset % 4 == 0, offset / 4 < UInt64(state.eventArea.count) else {
        state.findings.append("event load of \(width) at \(offset)")
        return .failure(.invalidRequest("not in the event area"))
      }
      return .success(UInt64(state.eventArea[Int(offset / 4)]))
    }
  }

  fileprivate func storeEvent(
    offset: UInt64, width: MmioAccessWidth, value: UInt64
  ) -> Result<Void, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      state.accesses += 1
      guard width == .u32, offset % 4 == 0, offset / 4 < UInt64(state.eventArea.count) else {
        state.findings.append("event store of \(width) at \(offset)")
        return .failure(.invalidRequest("not in the event area"))
      }
      // A set free bit means the platform may write the lane. The agent's
      // only write should be the release after it has consumed a message.
      if state.eventArea[1] & 1 != 0 {
        state.findings.append("event store at \(offset) while the platform owns the area")
      }
      state.eventArea[Int(offset / 4)] = UInt32(truncatingIfNeeded: value)
      if offset / 4 == 1, value & 1 != 0 { Self.finishEvent(&state) }
      return .success(())
    }
  }

  // MARK: The doorbell

  public func ring() -> Result<Void, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      guard state.area[1] & 1 == 0, state.pending == nil else {
        state.findings.append("doorbell with no command in the area")
        return .success(())
      }
      let length = Int(state.area[5])
      var parameters: [UInt32]?
      if length >= 4, length % 4 == 0, length - 4 <= (state.area.count - 7) * 4 {
        parameters = Array(state.area[7..<(7 + (length - 4) / 4)])
      } else {
        state.findings.append("command of length \(length)")
      }
      let header = state.area[6]
      if header >> 8 & 3 != 0 || header >> 28 != 0 {
        state.findings.append("command with header \(header)")
      }
      var fault: SimulatedSCMIFault?
      if !state.faults.isEmpty {
        // Shape-specific faults wait for a command of that shape: a list's
        // fault for a list, and a delayed-response fault for the one
        // asynchronous sensor read that will produce such a response.
        let message = UInt8(header & 0xff)
        let id = UInt8(header >> 10 & 0xff)
        let isList =
          (message == 0x4
            && (id == SCMIProtocolID.clock || id == SCMIProtocolID.voltage
              || id == SCMIProtocolID.pinControl || id == SCMIProtocolID.performance))
          || (message == 0xc && id == SCMIProtocolID.clock)
          || (message == 0x5 && id == SCMIProtocolID.pinControl)
          || ((message == 0x3 || message == 0x7 || message == 0x8) && id == SCMIProtocolID.sensor)
        let powercapFlags =
          parameters?.count == 3 ? parameters?[1] : parameters?.count == 4 ? parameters?[2] : nil
        let wantsAsynchronousResponse =
          (id == SCMIProtocolID.sensor && message == 0x6 && parameters?.count == 2
            && (parameters?[1] ?? 0) & 1 != 0)
          || (id == SCMIProtocolID.powerDomain && message == 0x4 && parameters?.count == 3
            && (parameters?[0] ?? 0) & 1 != 0)
          || (id == SCMIProtocolID.powercap && message == 0x5
            && (powercapFlags ?? 0) & 2 != 0 && (powercapFlags ?? 0) & 1 == 0)
          || (id == SCMIProtocolID.clock && message == 0x5
            && (parameters?.first ?? 0) & 1 != 0 && (parameters?.first ?? 0) & 2 == 0)
          || (id == SCMIProtocolID.voltage && message == 0x7
            && (parameters?.count ?? 0) > 1 && (parameters?[1] ?? 0) & 1 != 0)
          || (id == SCMIProtocolID.reset && message == 0x4
            && (parameters?.count ?? 0) > 1 && ((parameters?[1] ?? 0) & 5) == 5)
          || (id == SCMIProtocolID.performance && message == 0x20
            && (parameters?.count ?? 0) == 4 && (parameters?[2] ?? 0) & 2 != 0
            && (parameters?[2] ?? 0) & 1 == 0)
        let first = state.faults[0]
        let delayedFault: Bool
        switch first {
        case .delayedLate, .delayedOtherToken, .delayedStatus, .delayedShort, .delayedLength,
          .delayedPayload:
          delayedFault = true
        default: delayedFault = false
        }
        if delayedFault ? wantsAsynchronousResponse : first != .endlessList || isList {
          fault = state.faults.removeFirst()
          if case .busy(let times) = fault, times > 1 {
            state.faults.insert(.busy(times - 1), at: 0)
          }
        }
      }
      var due = state.nanoseconds &+ state.configuration.answerNanoseconds
      if case .late(let nanoseconds) = fault { due = state.nanoseconds &+ nanoseconds }
      state.pending = Command(
        header: header, parameters: parameters,
        interrupt: state.area[4] & 1 != 0 && state.configuration.hasInterrupt, due: due,
        fault: fault)
      Self.finish(&state)
      return .success(())
    }
  }

  /// Queues one platform-initiated notification. The lane's single
  /// shared-memory slot means FIFO back-pressure rather than overwrite.
  private static func queueEvent(
    _ state: inout State, protocolID: UInt8 = SCMIProtocolID.sensor, message: UInt8,
    payload: [UInt32], at due: UInt64
  ) {
    guard state.configuration.hasEventChannel, payload.count <= state.eventArea.count - 7 else {
      state.findings.append("the model's notification does not fit the event lane")
      return
    }
    let header = UInt32(message) | UInt32(protocolID) << 10 | UInt32(3) << 8
    let event = EventCommand(header: header, payload: payload, due: due, fault: nil, effect: nil)
    if state.pendingEvent == nil {
      state.pendingEvent = event
    } else {
      state.queuedEvents.append(event)
    }
    finishEvent(&state)
  }

  /// Applies the resource change of one completed asynchronous command.
  private static func applyDelayedEffect(
    _ state: inout State, _ effect: DelayedEffect, payload: [UInt32]
  ) {
    guard !payload.isEmpty, payload[0] == 0 else { return }
    switch effect {
    case .powerDomainTransition(let domain, let domainState):
      state.configuration.domains[domain].state = domainState
      state.configuration.domains[domain].history.append(domainState == 0 ? "on" : "off")
    case .powercapCap(let domain, let limit, let cap):
      state.configuration.powercapDomains[domain].limits[limit].cap = cap
      state.configuration.powercapDomains[domain].history.append(
        (limit == 0 ? "cap" : "cpl\(limit) cap") + " \(cap)")
    case .clockRate(let clock, let hertz):
      state.configuration.clocks[clock].hertz = hertz
      state.configuration.clocks[clock].history.append("\(hertz) Hz")
    case .regulatorLevel(let regulator, let microvolts):
      state.configuration.regulators[regulator].microvolts = microvolts
      state.configuration.regulators[regulator].history.append("\(microvolts) uV")
    case .resetPulse(let reset, let resetState):
      state.configuration.resets[reset].pulses += 1
      state.configuration.resets[reset].asserted = false
      state.configuration.resets[reset].history.append("pulse")
      if state.configuration.resets[reset].notificationsEnabled {
        queueEvent(
          &state, protocolID: SCMIProtocolID.reset, message: 0,
          payload: [0, UInt32(reset), resetState], at: state.nanoseconds)
      }
    case .performanceQoS(let domain, let descriptor, let flags, let value):
      applyQoSChange(
        &state.configuration, domain: domain, descriptor: descriptor, flags: flags, value: value)
    }
    synchronizeFastChannels(&state)
  }

  /// Completes silent asynchronous operations waiting behind lane traffic.
  /// They are not wire events, so a publishable notification or response
  /// back-pressured by the agent cannot delay their resource changes.
  private static func finishQueuedSilentEvents(_ state: inout State) {
    var index = 0
    while index < state.silentEvents.count {
      let event = state.silentEvents[index]
      guard state.nanoseconds >= event.due else {
        index += 1
        continue
      }
      state.silentEvents.remove(at: index)
      var payload = event.payload
      if case .delayedStatus(let code)? = event.fault { payload[0] = status(code) }
      if case .delayedPayload(let replacement)? = event.fault { payload = replacement }
      if let effect = event.effect { applyDelayedEffect(&state, effect, payload: payload) }
      state.delayedResponseInFlight = false
    }
  }

  /// Publishes a delayed response whose time has come. The platform may
  /// use the agent-directed area only while the agent has published it
  /// free; a consumed previous event therefore back-pressures the lane
  /// rather than being overwritten. A silent asynchronous completion needs
  /// no lane, but its resource change still waits for the operation's time.
  private static func finishEvent(_ state: inout State) {
    finishQueuedSilentEvents(&state)
    guard let event = state.pendingEvent, state.nanoseconds >= event.due else { return }
    state.pendingEvent = nil
    var length = UInt32(4 + 4 * event.payload.count)
    var header = event.header
    var payload = event.payload
    switch event.fault {
    case .delayedOtherToken?: header ^= 1 << 18
    case .delayedStatus(let code)?: payload[0] = status(code)
    case .delayedShort?: length = 8
    case .delayedLength(let other)?: length = other
    case .delayedPayload(let replacement)?:
      payload = replacement
      length = UInt32(4 + 4 * replacement.count)
    default: break
    }
    guard state.eventArea.count > 7, state.eventArea[1] & 1 != 0 else {
      state.pendingEvent = event
      return
    }
    guard payload.count <= state.eventArea.count - 7 else {
      state.findings.append("the model's event does not fit the event lane")
      return
    }
    state.eventArea[5] = length
    state.eventArea[6] = header
    for (index, value) in payload.enumerated() { state.eventArea[7 + index] = value }
    state.eventArea[1] = 0
    state.eventInterruptAsserted = true
    state.eventInterrupts += 1
    if header >> 8 & 3 == 2 {
      state.delayedResponseInFlight = false
      state.delayedResponses += 1
      if let effect = event.effect { applyDelayedEffect(&state, effect, payload: payload) }
    } else if UInt8(truncatingIfNeeded: header >> 10) == SCMIProtocolID.sensor {
      state.sensorNotifications += 1
    } else if UInt8(truncatingIfNeeded: header >> 10) == SCMIProtocolID.powercap {
      state.powercapNotifications += 1
    } else if UInt8(truncatingIfNeeded: header >> 10) == SCMIProtocolID.systemPower {
      state.systemPowerNotifications += 1
    } else if UInt8(truncatingIfNeeded: header >> 10) == SCMIProtocolID.powerDomain {
      state.powerDomainNotifications += 1
    } else if UInt8(truncatingIfNeeded: header >> 10) == SCMIProtocolID.performance {
      state.performanceNotifications += 1
    } else if UInt8(truncatingIfNeeded: header >> 10) == SCMIProtocolID.clock {
      state.clockNotifications += 1
    } else if UInt8(truncatingIfNeeded: header >> 10) == SCMIProtocolID.reset {
      state.resetNotifications += 1
    }
    if !state.queuedEvents.isEmpty {
      state.pendingEvent = state.queuedEvents.removeFirst()
    }
  }

  /// Answers the command in flight when its time has come.
  private static func finish(_ state: inout State) {
    finishFastChannels(&state)
    finishEvent(&state)
    guard let command = state.pending, command.fault != .silent,
      state.nanoseconds >= command.due
    else { return }
    state.pending = nil
    let id = UInt8(command.header >> 10 & 0xff)
    let message = UInt8(command.header & 0xff)
    state.commands.append((id, message))
    state.commandParameters.append(command.parameters ?? [])
    var answer: [UInt32]
    var delayedPayload: [UInt32]?
    var delayedEffect: DelayedEffect?
    var delayedPublishes = true
    var resetNotification: [UInt32]?
    if let parameters = command.parameters {
      let powercapFlags =
        parameters.count == 3 ? parameters[1] : parameters.count == 4 ? parameters[2] : 0
      let wantsAsynchronousCommand =
        (id == SCMIProtocolID.sensor && message == 0x6 && parameters.count == 2
          && parameters[1] & 1 != 0)
        || (id == SCMIProtocolID.powerDomain && message == 0x4 && parameters.count == 3
          && parameters[0] & 1 != 0)
        || (id == SCMIProtocolID.powercap && message == 0x5 && powercapFlags & 2 != 0)
        || (id == SCMIProtocolID.clock && message == 0x5 && parameters.count == 4
          && parameters[0] & 1 != 0)
        || (id == SCMIProtocolID.voltage && message == 0x7 && parameters.count == 3
          && parameters[1] & 1 != 0)
        || (id == SCMIProtocolID.reset && message == 0x4 && parameters.count == 3
          && (parameters[1] & 5) == 5)
        || (id == SCMIProtocolID.performance && message == 0x20 && parameters.count == 4
          && (parameters[2] & 2) != 0)
      switch command.fault {
      case .busy?: answer = [status(-6)]
      case .status(let code)?: answer = [status(code)]
      default:
        if wantsAsynchronousCommand, state.delayedResponseInFlight {
          // The model carries one outstanding asynchronous command on the
          // agent-directed lane. A retry of one the agent timed out is
          // therefore busy until the platform finishes the first, rather
          // than silently becoming two outstanding requests.
          answer = [status(-6)]
        } else {
          answer = run(
            &state.configuration, room: state.area.count - 7, findings: &state.findings, id,
            message, parameters, endless: command.fault == .endlessList, delayed: &delayedPayload,
            delayedEffect: &delayedEffect, delayedPublishes: &delayedPublishes,
            resetNotification: &resetNotification, fastChannels: state.fastChannels)
        }
      }
    } else {
      answer = [status(-10)]
    }
    if delayedPayload == nil { delayedEffect = nil }
    if id == SCMIProtocolID.performance || id == SCMIProtocolID.powercap {
      Self.synchronizeFastChannels(&state)
    }
    let room = state.area.count - 7
    if answer.count > room {
      state.findings.append("the model's answer does not fit the area")
      answer = [status(-10)]
    }
    var length = UInt32(4 + 4 * answer.count)
    var header = command.header
    var flags: UInt32 = 1
    switch command.fault {
    case .length(let other)?: length = other
    case .otherHeader?: header ^= 1 << 18
    case .channelError?: flags |= 2
    default: break
    }
    state.area[5] = length
    state.area[6] = header
    for (index, value) in answer.enumerated() { state.area[7 + index] = value }
    state.area[1] = flags
    if command.interrupt {
      state.interruptAsserted = true
      state.interrupts += 1
    }
    if let delayedPayload {
      guard !delayedPublishes
        || (state.configuration.hasEventChannel && delayedPayload.count <= state.eventArea.count - 7)
      else {
        state.findings.append("the model's delayed response does not fit the event lane")
        return
      }
      var eventDelay = state.configuration.delayedResponseNanoseconds
      if case .delayedLate(let nanoseconds)? = command.fault { eventDelay = nanoseconds }
      var event = EventCommand(
        header: (command.header & ~(UInt32(3) << 8)) | (UInt32(2) << 8), payload: delayedPayload,
        due: state.nanoseconds &+ eventDelay,
        fault: command.fault, effect: delayedEffect)
      event.publishes = delayedPublishes
      state.delayedResponseInFlight = true
      if event.publishes {
        if state.pendingEvent == nil {
          state.pendingEvent = event
        } else {
          state.queuedEvents.append(event)
        }
      } else {
        state.silentEvents.append(event)
      }
      finishEvent(&state)
    }
    if let resetNotification {
      queueEvent(
        &state, protocolID: SCMIProtocolID.reset, message: 0, payload: resetNotification,
        at: state.nanoseconds)
    }
  }

  private static func status(_ code: Int32) -> UInt32 { UInt32(bitPattern: code) }

  /// A name as the sixteen characters of an answer: cut to fifteen.
  private static func shortName(_ name: String) -> [UInt32] { words(name, count: 4) }
  private static func words(_ name: String, count: Int) -> [UInt32] {
    var values = [UInt32](repeating: 0, count: count)
    for (index, byte) in name.utf8.prefix(count * 4 - 1).enumerated() {
      values[index / 4] |= UInt32(byte) << UInt32(8 * (index % 4))
    }
    return values
  }

  private static func listed(_ configuration: SimulatedSCMIConfiguration) -> [UInt8] {
    var protocols = configuration.otherProtocols
    if !configuration.domains.isEmpty { protocols.append(SCMIProtocolID.powerDomain) }
    if !configuration.clocks.isEmpty { protocols.append(SCMIProtocolID.clock) }
    if !configuration.resets.isEmpty { protocols.append(SCMIProtocolID.reset) }
    if !configuration.regulators.isEmpty { protocols.append(SCMIProtocolID.voltage) }
    if !configuration.pins.isEmpty { protocols.append(SCMIProtocolID.pinControl) }
    if !configuration.performanceDomains.isEmpty { protocols.append(SCMIProtocolID.performance) }
    if !configuration.sensors.isEmpty { protocols.append(SCMIProtocolID.sensor) }
    if !configuration.powercapDomains.isEmpty { protocols.append(SCMIProtocolID.powercap) }
    if configuration.hasSystemPower { protocols.append(SCMIProtocolID.systemPower) }
    return protocols
  }

  /// One piece of a list starting at `skip`, `width` values an entry.
  private static func piece(
    room: Int, perAnswer: Int?, _ entries: [[UInt32]], isRange: Bool, skip: Int, endless: Bool
  ) -> [UInt32] {
    guard skip <= entries.count else { return [status(-2)] }
    let width = entries.first?.count ?? 1
    let fits = (room - 2) / width
    var count = min(entries.count - skip, fits, perAnswer ?? fits)
    if isRange { count = entries.count - skip }
    var remaining = entries.count - skip - count
    if endless {
      count = 0
      remaining = 1
    }
    let flags = UInt32(count) | (isRange ? 1 << 12 : 0) | UInt32(remaining) << 16
    return [0, flags] + entries[skip..<(skip + count)].flatMap { $0 }
  }

  /// One piece of the clock protocol's possible-parents list, whose count
  /// and remainder occupy the low and high bytes of the flags word.
  private static func clockParentPiece(
    room: Int, perAnswer: Int?, parents: [Int], skip: Int, endless: Bool
  ) -> [UInt32] {
    guard skip <= parents.count else { return [status(-2)] }
    let fits = room - 2
    var count = min(parents.count - skip, fits, perAnswer ?? fits)
    var remaining = parents.count - skip - count
    if endless {
      count = 0
      remaining = 1
    }
    let flags = UInt32(count) | UInt32(remaining) << 24
    return [0, flags] + parents[skip..<(skip + count)].map { UInt32(truncatingIfNeeded: $0) }
  }

  /// One page of powercap concurrent-limit descriptors. Their flags word
  /// uses the low and high halves for count and remainder, with no format
  /// bit of the rate/level list shape.
  private static func powercapLimitPiece(
    room: Int, perAnswer: Int?, entries: [[UInt32]], skip: Int, endless: Bool
  ) -> [UInt32] {
    guard skip <= entries.count else { return [status(-2)] }
    let width = entries.first?.count ?? 12
    let fits = (room - 2) / width
    var count = min(entries.count - skip, fits, perAnswer ?? fits)
    var remaining = entries.count - skip - count
    if endless {
      count = 0
      remaining = 1
    }
    let flags = UInt32(count) | UInt32(remaining) << 16
    return [0, flags] + entries[skip..<(skip + count)].flatMap { $0 }
  }

  /// The version-specific reading words shared by reads and continuous
  /// update notifications. Nil is malformed model configuration evidence.
  private static func sensorReadingWords(_ sensor: SimulatedSCMISensor, major: UInt32)
    -> [UInt32]?
  {
    if major < 3 {
      guard sensor.axes.isEmpty, let value = sensor.values.first else { return nil }
      return sensorParts(value)
    }
    let count = max(1, sensor.axes.count)
    guard sensor.values.count >= count else { return nil }
    var reading: [UInt32] = []
    for index in 0..<count {
      reading += sensorParts(sensor.values[index])
      let timestamp = index < sensor.timestamps.count ? sensor.timestamps[index] : 0
      reading += [
        UInt32(truncatingIfNeeded: timestamp), UInt32(truncatingIfNeeded: timestamp >> 32),
      ]
    }
    return reading
  }

  private static func sensorScale(_ exponent: Int) -> UInt32 {
    UInt32(exponent < 0 ? exponent + 0x20 : exponent) & 0x1f
  }

  private static func sensorParts(_ value: Int64) -> [UInt32] {
    let bits = UInt64(bitPattern: value)
    return [UInt32(truncatingIfNeeded: bits), UInt32(bits >> 32)]
  }

  private static func sensorRangeWords(_ range: PlatformSensorValueRange) -> [UInt32] {
    sensorParts(range.minimum) + sensorParts(range.maximum)
  }

  private static func sensorResolutionWord(_ resolution: PlatformSensorResolution) -> UInt32 {
    (resolution.value & 0x07ff_ffff) | sensorScale(resolution.exponent) << 27
  }

  private static func sensorIntervalWord(_ interval: PlatformSensorUpdateInterval) -> UInt32 {
    (interval.seconds & 0xffff) << 5 | sensorScale(interval.exponent)
  }

  /// One page of variable-width descriptor entries. `room` is the whole
  /// payload area available to the answer including the status word.
  private static func sensorPiece(
    room: Int, perAnswer: Int?, entries: [[UInt32]], skip: Int, endless: Bool,
    remainingShift: Int = 16, countMask: UInt32 = 0xffff
  ) -> [UInt32] {
    guard skip <= entries.count else { return [status(-2)] }
    var count = 0
    var words = 0
    let wordRoom = room - 2
    while skip + count < entries.count, count < (perAnswer ?? entries.count),
      words + entries[skip + count].count <= wordRoom
    {
      words += entries[skip + count].count
      count += 1
    }
    var remaining = entries.count - skip - count
    if endless {
      count = 0
      remaining = 1
      words = 0
    }
    let flags = UInt32(count) & countMask | UInt32(remaining) << remainingShift
    return [0, flags] + entries[skip..<(skip + count)].flatMap { $0 }
  }

  private static func sensorDescriptor(
    _ sensor: SimulatedSCMISensor, major: UInt32
  ) -> [UInt32] {
    var low = UInt32(sensor.tripPointCount & 0xff)
    if sensor.supportsAsynchronousReads { low |= 1 << 31 }
    if sensor.name.utf8.count > 15 { low |= 1 << 29 }
    if major >= 3 {
      if sensor.supportsContinuousUpdateNotifications { low |= 1 << 30 }
      if let exponent = sensor.timestampExponent {
        low |= 1 << 9 | sensorScale(exponent) << 10
      }
      if sensor.powerMicrowatts != nil || sensor.resolution != nil || sensor.range != nil {
        low |= 1 << 8
      }
    }
    var high = UInt32(sensor.type.rawValue) | sensorScale(sensor.scale) << 11
    if major >= 3, !sensor.axes.isEmpty {
      high |= 1 << 8 | UInt32(sensor.axes.count & 0x3f) << 16
    } else if major == 2, let intervals = sensor.updateIntervals,
      case .discrete(let values) = intervals, let first = values.first
    {
      high |= UInt32(first.seconds & 0x1f) << 27 | sensorScale(first.exponent) << 22
    }
    var entry = [sensor.identifier, low, high] + shortName(sensor.name)
    if major >= 3, low & 1 << 8 != 0 {
      entry.append(sensor.powerMicrowatts ?? 0)
      if sensor.axes.isEmpty {
        if let resolution = sensor.resolution {
          entry.append(sensorResolutionWord(resolution))
        } else {
          entry.append(0)
        }
        entry += sensor.range.map(sensorRangeWords) ?? [0, 0, 0, 0]
      }
    }
    return entry
  }

  private static func sensorAxisDescriptor(_ axis: SimulatedSCMISensorAxis) -> [UInt32] {
    var low: UInt32 = 0
    if axis.name.utf8.count > 15 { low |= 1 << 9 }
    if axis.resolution != nil || axis.range != nil { low |= 1 << 8 }
    let high = UInt32(axis.type.rawValue) | sensorScale(axis.scale) << 11
    var entry = [axis.identifier, low, high] + shortName(axis.name)
    if low & 1 << 8 != 0 {
      entry.append(axis.resolution.map(sensorResolutionWord) ?? 0)
      entry += axis.range.map(sensorRangeWords) ?? [0, 0, 0, 0]
    }
    return entry
  }

  /// Runs one command. Nothing here copies the lists of resources: a
  /// command costs the model the same however many there are.
  private static func run(
    _ configuration: inout SimulatedSCMIConfiguration, room: Int, findings: inout [String],
    _ id: UInt8, _ message: UInt8, _ parameters: [UInt32], endless: Bool,
    delayed: inout [UInt32]?, delayedEffect: inout DelayedEffect?,
    delayedPublishes: inout Bool, resetNotification: inout [UInt32]?,
    fastChannels: [FastChannelKey: FastChannelRegion]
  ) -> [UInt32] {
    let perAnswer = configuration.entriesPerAnswer
    func expects(_ count: Int) -> Bool {
      if parameters.count != count {
        findings.append(
          "command \(message) of protocol \(id) with \(parameters.count) parameters")
      }
      return parameters.count == count
    }
    guard listed(configuration).contains(id) || id == SCMIProtocolID.base,
      !configuration.brokenProtocols.contains(id)
    else { return [status(-1)] }

    if message == 0x10 {
      guard expects(1) else { return [status(-10)] }
      func version() -> UInt32? {
        switch id {
        case SCMIProtocolID.base: return configuration.baseVersion
        case SCMIProtocolID.clock: return configuration.clockVersion
        case SCMIProtocolID.voltage: return configuration.voltageVersion
        case SCMIProtocolID.reset: return configuration.resetVersion
        case SCMIProtocolID.powerDomain: return configuration.powerVersion
        case SCMIProtocolID.pinControl: return configuration.pinControlVersion
        case SCMIProtocolID.performance: return configuration.performanceVersion
        case SCMIProtocolID.sensor: return configuration.sensorVersion
        case SCMIProtocolID.powercap: return configuration.powercapVersion
        case SCMIProtocolID.systemPower:
          return configuration.hasSystemPower ? configuration.systemPowerVersion : nil
        default: return nil
        }
      }
      guard let current = version() else { return [status(-1)] }
      let wanted = parameters[0]
      guard wanted == current || configuration.negotiableVersions[id]?.contains(wanted) == true
      else { return [status(-1)] }
      switch id {
      case SCMIProtocolID.base: configuration.baseVersion = wanted
      case SCMIProtocolID.clock: configuration.clockVersion = wanted
      case SCMIProtocolID.voltage: configuration.voltageVersion = wanted
      case SCMIProtocolID.reset: configuration.resetVersion = wanted
      case SCMIProtocolID.powerDomain: configuration.powerVersion = wanted
      case SCMIProtocolID.pinControl: configuration.pinControlVersion = wanted
      case SCMIProtocolID.performance: configuration.performanceVersion = wanted
      case SCMIProtocolID.sensor: configuration.sensorVersion = wanted
      case SCMIProtocolID.powercap: configuration.powercapVersion = wanted
      case SCMIProtocolID.systemPower: configuration.systemPowerVersion = wanted
      default: break
      }
      return [0]
    }

    switch (id, message) {
    case (SCMIProtocolID.base, 0x0):
      return expects(0) ? [0, configuration.baseVersion] : [status(-10)]
    case (SCMIProtocolID.base, 0x1):
      return expects(0) ? [0, UInt32(listed(configuration).count) | 1 << 8] : [status(-10)]
    case (SCMIProtocolID.base, 0x3):
      return expects(0) ? [0] + shortName(configuration.vendor) : [status(-10)]
    case (SCMIProtocolID.base, 0x4):
      guard expects(0) else { return [status(-10)] }
      return configuration.subVendor.map { [0] + shortName($0) } ?? [status(-1)]
    case (SCMIProtocolID.base, 0x5):
      guard expects(0) else { return [status(-10)] }
      return configuration.implementationVersion.map { [0, $0] } ?? [status(-1)]
    case (SCMIProtocolID.base, 0x6):
      guard expects(1) else { return [status(-10)] }
      let all = listed(configuration)
      let skip = Int(parameters[0])
      guard skip <= all.count else { return [status(-2)] }
      let fits = (room - 2) * 4
      let count = min(all.count - skip, fits, configuration.protocolsPerAnswer ?? fits)
      var values = [UInt32](repeating: 0, count: (count + 3) / 4)
      for index in 0..<count {
        values[index / 4] |= UInt32(all[skip + index]) << UInt32(8 * (index % 4))
      }
      return [0, UInt32(count)] + values

    case (SCMIProtocolID.clock, 0x2):
      guard expects(1) else { return [status(-10)] }
      let supported: Bool
      switch parameters[0] {
      case 0x9:
        supported = configuration.clocks.contains(where: { $0.rateChangeNotifications })
      case 0xa:
        supported = configuration.clocks.contains(where: { $0.rateChangeRequestedNotifications })
      default:
        supported = false
      }
      return supported && configuration.clockVersion >> 16 >= 2 && configuration.hasEventChannel
        ? [0, 0] : [status(-4)]
    case (SCMIProtocolID.clock, 0x0):
      return expects(0) ? [0, configuration.clockVersion] : [status(-10)]
    case (SCMIProtocolID.clock, 0x1):
      return expects(0)
        ? [
          0,
          UInt32(configuration.clocks.count)
            | UInt32(configuration.maximumPendingClockRateChanges) << 16,
        ]
        : [status(-10)]
    case (SCMIProtocolID.clock, 0x3), (SCMIProtocolID.clock, 0x4), (SCMIProtocolID.clock, 0x6),
      (SCMIProtocolID.clock, 0x8):
      guard expects(message == 0x4 ? 2 : 1) else { return [status(-10)] }
      guard parameters[0] < configuration.clocks.count else { return [status(-4)] }
      let clock = configuration.clocks[Int(parameters[0])]
      guard !clock.denied else { return [status(-3)] }
      let major = configuration.clockVersion >> 16
      switch message {
      case 0x3:
        let long = clock.name.utf8.count > 15 && major >= 2
        let extended = clock.dutyCyclePercent != nil && major >= 3
        let topology = clock.possibleParents != nil && major >= 3
        let restricted = clock.permissions != nil && major >= 3
        return [
          0,
          (clock.enabled ? 1 : 0) | (restricted ? 1 << 1 : 0)
            | (extended ? 1 << 27 : 0) | (topology ? 1 << 28 : 0)
            | (long ? 1 << 29 : 0)
            | (major >= 2 && clock.rateChangeRequestedNotifications ? 1 << 30 : 0)
            | (major >= 2 && clock.rateChangeNotifications ? 1 << 31 : 0)
            | clock.attributeReservedBits,
        ] + shortName(clock.name) + (major >= 2 ? [clock.enableDelayMicroseconds ?? 0] : [])
      case 0x4:
        switch clock.rates {
        case .discrete(let rates):
          return piece(
            room: room, perAnswer: perAnswer,
            rates.map { [UInt32(truncatingIfNeeded: $0), UInt32($0 >> 32)] },
            isRange: false, skip: Int(parameters[1]), endless: endless)
        case .range(let lowest, let highest, let step):
          return piece(
            room: room, perAnswer: perAnswer,
            [lowest, highest, step].map { [UInt32(truncatingIfNeeded: $0), UInt32($0 >> 32)] },
            isRange: true, skip: Int(parameters[1]), endless: endless)
        }
      case 0x6: return [0, UInt32(truncatingIfNeeded: clock.hertz), UInt32(clock.hertz >> 32)]
      default:
        guard major >= 2 else { return [status(-1)] }
        return [0, 0] + words(clock.name, count: 16)
      }
    case (SCMIProtocolID.clock, 0x9), (SCMIProtocolID.clock, 0xa):
      guard configuration.clockVersion >> 16 >= 2 else { return [status(-1)] }
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.clocks.count else { return [status(-4)] }
      guard parameters[1] <= 1 else { return [status(-2)] }
      guard configuration.hasEventChannel else { return [status(-1)] }
      let index = Int(parameters[0])
      guard !configuration.clocks[index].denied else { return [status(-3)] }
      let enabled = parameters[1] == 1
      if message == 0x9 {
        guard configuration.clocks[index].rateChangeNotifications else { return [status(-1)] }
        configuration.clocks[index].rateNotificationsEnabled = enabled
        configuration.clocks[index].history.append(enabled ? "rate notifications on" : "rate notifications off")
      } else {
        guard configuration.clocks[index].rateChangeRequestedNotifications else { return [status(-1)] }
        configuration.clocks[index].rateRequestNotificationsEnabled = enabled
        configuration.clocks[index].history.append(
          enabled ? "request notifications on" : "request notifications off")
      }
      return [0]
    case (SCMIProtocolID.clock, 0xc):
      guard configuration.clockVersion >> 16 >= 3 else { return [status(-1)] }
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.clocks.count else { return [status(-4)] }
      let clock = configuration.clocks[Int(parameters[0])]
      guard !clock.denied else { return [status(-3)] }
      guard let possibleParents = clock.possibleParents else { return [status(-1)] }
      return clockParentPiece(
        room: room, perAnswer: perAnswer, parents: possibleParents,
        skip: Int(parameters[1]), endless: endless)
    case (SCMIProtocolID.clock, 0xd):
      guard configuration.clockVersion >> 16 >= 3 else { return [status(-1)] }
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.clocks.count else { return [status(-4)] }
      let index = Int(parameters[0])
      let clock = configuration.clocks[index]
      guard !clock.denied else { return [status(-3)] }
      guard let possibleParents = clock.possibleParents else { return [status(-1)] }
      if let permissions = clock.permissions, !permissions.canSetParent { return [status(-3)] }
      let parent = Int(parameters[1])
      guard parent < configuration.clocks.count, possibleParents.contains(parent)
      else { return [status(-2)] }
      configuration.clocks[index].parent = parent
      configuration.clocks[index].history.append("parent \(parent)")
      return [0]
    case (SCMIProtocolID.clock, 0xe):
      guard configuration.clockVersion >> 16 >= 3 else { return [status(-1)] }
      guard expects(1) else { return [status(-10)] }
      guard parameters[0] < configuration.clocks.count else { return [status(-4)] }
      let clock = configuration.clocks[Int(parameters[0])]
      guard !clock.denied else { return [status(-3)] }
      guard clock.possibleParents != nil, let parent = clock.parent else { return [status(-1)] }
      return [0, UInt32(truncatingIfNeeded: parent)]
    case (SCMIProtocolID.clock, 0xf):
      guard configuration.clockVersion >> 16 >= 3 else { return [status(-1)] }
      guard expects(1) else { return [status(-10)] }
      guard parameters[0] < configuration.clocks.count else { return [status(-4)] }
      let clock = configuration.clocks[Int(parameters[0])]
      guard !clock.denied else { return [status(-3)] }
      guard let permissions = clock.permissions else { return [status(-1)] }
      return [
        0,
        (permissions.canSetEnabled ? 1 << 31 : 0) | (permissions.canSetParent ? 1 << 30 : 0)
          | (permissions.canSetRate ? 1 << 29 : 0) | clock.permissionReservedBits,
      ]
    case (SCMIProtocolID.clock, 0x5):
      guard expects(4) else { return [status(-10)] }
      guard parameters[1] < configuration.clocks.count else { return [status(-4)] }
      let index = Int(parameters[1])
      let clock = configuration.clocks[index]
      guard !clock.denied else { return [status(-3)] }
      if let permissions = clock.permissions, !permissions.canSetRate { return [status(-3)] }
      // Bits three and two select rounding, bit one suppresses the delayed
      // response of an asynchronous change, and bit zero selects the
      // asynchronous form. Everything else is reserved.
      guard parameters[0] & 0xffff_fff0 == 0 else { return [status(-2)] }
      let wanted = UInt64(parameters[2]) | UInt64(parameters[3]) << 32
      guard let hertz = rounded(wanted, clock.rates, mode: parameters[0] >> 2 & 3) else {
        return [status(-2)]
      }
      if parameters[0] & 1 != 0 {
        guard configuration.maximumPendingClockRateChanges > 0 else { return [status(-1)] }
        let publishes = parameters[0] & 2 == 0
        guard !publishes || configuration.hasEventChannel else { return [status(-1)] }
        // The immediate answer is bare acceptance. The completion repeats
        // the clock and actual rate; the rate itself changes only then.
        delayed = [0, parameters[1], UInt32(truncatingIfNeeded: hertz), UInt32(hertz >> 32)]
        delayedEffect = .clockRate(clock: index, hertz: hertz)
        delayedPublishes = publishes
        return [0]
      }
      configuration.clocks[index].hertz = hertz
      configuration.clocks[index].history.append("\(hertz) Hz")
      return [0]
    case (SCMIProtocolID.clock, 0x7):
      let major = configuration.clockVersion >> 16
      guard expects(major >= 3 ? 3 : 2) else { return [status(-10)] }
      guard parameters[0] < configuration.clocks.count else { return [status(-4)] }
      let index = Int(parameters[0])
      guard !configuration.clocks[index].denied else { return [status(-3)] }
      if let permissions = configuration.clocks[index].permissions, !permissions.canSetEnabled,
        parameters[1] & 3 != 3
      { return [status(-3)] }
      let attributes = parameters[1]
      let wanted = attributes & 3
      let type = attributes >> 16 & 0xff
      guard attributes & 0xff00_0000 == 0, attributes & 0xfffc == 0,
        wanted != 2, wanted != 3 || type != 0
      else { return [status(-2)] }
      var dutyCycle: UInt32?
      if type != 0 {
        guard major >= 3, type == 1, configuration.clocks[index].dutyCyclePercent != nil,
          parameters[2] <= 100
        else { return [status(-2)] }
        dutyCycle = parameters[2]
      }
      if wanted <= 1 {
        configuration.clocks[index].enabled = wanted == 1
        configuration.clocks[index].history.append(wanted == 1 ? "on" : "off")
      }
      if let dutyCycle {
        configuration.clocks[index].dutyCyclePercent = dutyCycle
        configuration.clocks[index].history.append("duty \(dutyCycle)")
      }
      return [0]
    case (SCMIProtocolID.clock, 0xb):
      guard configuration.clockVersion >> 16 >= 3 else { return [status(-1)] }
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.clocks.count else { return [status(-4)] }
      let clock = configuration.clocks[Int(parameters[0])]
      guard !clock.denied else { return [status(-3)] }
      let type = parameters[1] & 0xff
      guard parameters[1] & 0xffff_ff00 == 0 else { return [status(-2)] }
      var value: UInt32 = 0
      if type != 0 {
        guard type == 1, let dutyCycle = clock.dutyCyclePercent else { return [status(-2)] }
        value = dutyCycle
      }
      return [0, 0, clock.enabled ? 1 : 0, value]

    case (SCMIProtocolID.sensor, 0x0):
      return expects(0) ? [0, configuration.sensorVersion] : [status(-10)]
    case (SCMIProtocolID.sensor, 0x1):
      // Four words follow the status in the specification's attributes
      // answer: resource count/maximum requests, then the unused fast
      // reading area address and size.
      return expects(0) ? [0, UInt32(configuration.sensors.count) | 1 << 16, 0, 0, 0] : [status(-10)]
    case (SCMIProtocolID.sensor, 0x3):
      guard expects(1) else { return [status(-10)] }
      let entries = configuration.sensors.map {
        sensorDescriptor($0, major: configuration.sensorVersion >> 16)
      }
      return sensorPiece(
        room: room, perAnswer: perAnswer, entries: entries, skip: Int(parameters[0]),
        endless: endless)
    case (SCMIProtocolID.sensor, 0x7):
      guard expects(2) else { return [status(-10)] }
      guard let sensor = configuration.sensors.first(where: { $0.identifier == parameters[0] })
      else { return [status(-4)] }
      let entries = sensor.axes.map(sensorAxisDescriptor)
      return sensorPiece(
        room: room, perAnswer: perAnswer, entries: entries, skip: Int(parameters[1]),
        endless: endless, remainingShift: 26, countMask: 0x3f)
    case (SCMIProtocolID.sensor, 0xd):
      guard expects(2) else { return [status(-10)] }
      guard configuration.sensorVersion >> 16 >= 3 else { return [status(-1)] }
      guard let sensor = configuration.sensors.first(where: { $0.identifier == parameters[0] })
      else { return [status(-4)] }
      let entries = sensor.axes.enumerated().compactMap { index, axis in
        axis.name.utf8.count > 15 ? [UInt32(index)] + words(axis.name, count: 16) : nil
      }
      return sensorPiece(
        room: room, perAnswer: perAnswer, entries: entries, skip: Int(parameters[1]),
        endless: endless, remainingShift: 26, countMask: 0x3f)
    case (SCMIProtocolID.sensor, 0xc):
      guard expects(1) else { return [status(-10)] }
      guard configuration.sensorVersion >> 16 >= 3 else { return [status(-1)] }
      guard let sensor = configuration.sensors.first(where: { $0.identifier == parameters[0] })
      else { return [status(-4)] }
      return [0, 0] + words(sensor.name, count: 16)
    case (SCMIProtocolID.sensor, 0x8):
      guard expects(2) else { return [status(-10)] }
      guard configuration.sensorVersion >> 16 >= 3 else { return [status(-1)] }
      guard let sensor = configuration.sensors.first(where: { $0.identifier == parameters[0] }),
        let intervals = sensor.updateIntervals
      else { return [status(-1)] }
      let values: [UInt32]
      let segmented: Bool
      switch intervals {
      case .discrete(let list):
        values = list.map(sensorIntervalWord)
        segmented = false
      case .segmented(let lowest, let highest, let step):
        values = [lowest, highest, step].map(sensorIntervalWord)
        segmented = true
      }
      let entries = values.map { [$0] }
      var answer = sensorPiece(
        room: room, perAnswer: perAnswer, entries: entries, skip: Int(parameters[1]),
        endless: endless)
      if segmented, answer.count > 1 { answer[1] |= 1 << 12 }
      return answer
    case (SCMIProtocolID.sensor, 0x9):
      guard expects(1) else { return [status(-10)] }
      guard configuration.sensorVersion >> 16 >= 3 else { return [status(-1)] }
      guard let sensor = configuration.sensors.first(where: { $0.identifier == parameters[0] })
      else { return [status(-4)] }
      var wire: UInt32 = (sensor.enabled ? 1 : 0) | (sensor.timestamped ? 2 : 0)
      wire |= sensor.rounding.rawValue << 9
      if let interval = sensor.configuredInterval {
        wire |= (interval.seconds & 0xffff) << 16 | sensorScale(interval.exponent) << 11
      }
      return [0, wire]
    case (SCMIProtocolID.sensor, 0xa):
      guard expects(2) else { return [status(-10)] }
      guard configuration.sensorVersion >> 16 >= 3 else { return [status(-1)] }
      guard let index = configuration.sensors.firstIndex(where: { $0.identifier == parameters[0] })
      else { return [status(-4)] }
      let wire = parameters[1]
      guard wire & 0x1fc == 0, wire >> 9 & 3 != 3 else { return [status(-2)] }
      let rounding = PlatformSensorRounding(rawValue: wire >> 9 & 3) ?? .automatic
      let seconds = wire >> 16
      let exponentBits = wire >> 11 & 0x1f
      let exponent = Int(exponentBits) - (exponentBits & 0x10 != 0 ? 0x20 : 0)
      let interval = seconds == 0 && exponentBits == 0
        ? nil : PlatformSensorUpdateInterval(seconds: seconds, exponent: exponent)
      configuration.sensors[index].enabled = wire & 1 != 0
      configuration.sensors[index].timestamped = wire & 2 != 0
      configuration.sensors[index].configuredInterval = interval
      configuration.sensors[index].rounding = rounding
      configuration.sensors[index].history.append("configuration \(wire)")
      return [0]
    case (SCMIProtocolID.sensor, 0x6):
      guard expects(2) else { return [status(-10)] }
      // Bit zero is the asynchronous-reading request; every other flag is
      // reserved rather than a platform extension the model can invent.
      guard parameters[1] & ~UInt32(1) == 0 else { return [status(-2)] }
      let asynchronous = parameters[1] & 1 != 0
      guard let sensor = configuration.sensors.first(where: { $0.identifier == parameters[0] })
      else { return [status(-4)] }
      guard !asynchronous || sensor.supportsAsynchronousReads && configuration.hasEventChannel
      else { return [status(-1)] }
      guard sensor.enabled else { return [status(-2)] }
      guard let reading = sensorReadingWords(
        sensor, major: configuration.sensorVersion >> 16)
      else { return [status(-10)] }
      if asynchronous {
        // The immediate answer is bare acceptance. The complete response
        // repeats the sensor identifier before the same reading shape.
        delayed = [0, sensor.identifier] + reading
        return [0]
      }
      return [0] + reading
    case (SCMIProtocolID.sensor, 0x5):
      guard expects(4) else { return [status(-10)] }
      guard let index = configuration.sensors.firstIndex(where: { $0.identifier == parameters[0] })
      else { return [status(-4)] }
      let control = parameters[1]
      let point = Int(control >> 4 & 0xff)
      guard control & 3 != 0, point < configuration.sensors[index].tripPointCount else {
        return [status(-2)]
      }
      let value = Int64(bitPattern: UInt64(parameters[2]) | UInt64(parameters[3]) << 32)
      configuration.sensors[index].history.append("trip \(point) \(value) direction \(control & 3)")
      return [0]
    case (SCMIProtocolID.sensor, 0x4):
      guard expects(2) else { return [status(-10)] }
      guard configuration.hasEventChannel else { return [status(-1)] }
      guard let index = configuration.sensors.firstIndex(where: { $0.identifier == parameters[0] })
      else { return [status(-4)] }
      guard parameters[1] & ~UInt32(1) == 0 else { return [status(-2)] }
      configuration.sensors[index].tripPointNotifications = parameters[1] & 1 != 0
      configuration.sensors[index].history.append("trip notifications \(parameters[1] & 1)")
      return [0]
    case (SCMIProtocolID.sensor, 0xb):
      guard expects(2) else { return [status(-10)] }
      guard configuration.sensorVersion >> 16 >= 3, configuration.hasEventChannel else {
        return [status(-1)]
      }
      guard let index = configuration.sensors.firstIndex(where: { $0.identifier == parameters[0] })
      else { return [status(-4)] }
      guard parameters[1] & ~UInt32(1) == 0 else { return [status(-2)] }
      guard configuration.sensors[index].supportsContinuousUpdateNotifications else {
        return [status(-1)]
      }
      configuration.sensors[index].continuousUpdateNotifications = parameters[1] & 1 != 0
      configuration.sensors[index].history.append("update notifications \(parameters[1] & 1)")
      return [0]

    case (SCMIProtocolID.systemPower, 0x0):
      return expects(0) ? [0, configuration.systemPowerVersion] : [status(-10)]
    case (SCMIProtocolID.systemPower, 0x1):
      return expects(0) ? [0, 0] : [status(-10)]
    case (SCMIProtocolID.systemPower, 0x4):
      return expects(0) ? [0, configuration.systemPowerState] : [status(-10)]
    case (SCMIProtocolID.systemPower, 0x3):
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] & ~UInt32(1) == 0 else { return [status(-2)] }
      let wanted = parameters[1]
      guard wanted == 0 || wanted == 1 || wanted == 2 || wanted == 4 else {
        return [status(-2)]
      }
      guard configuration.synchronousSystemPower else { return [status(-1)] }
      let names: [UInt32: String] = [0: "shutdown", 1: "cold-reset", 2: "warm-reset", 4: "suspend"]
      configuration.systemPowerState = wanted
      configuration.systemPowerHistory.append(
        (names[wanted] ?? "state \(wanted)") + (parameters[0] & 1 != 0 ? " graceful" : " forceful"))
      return [0]
    case (SCMIProtocolID.systemPower, 0x5):
      guard expects(1) else { return [status(-10)] }
      guard parameters[0] & ~UInt32(1) == 0 else { return [status(-2)] }
      guard configuration.hasEventChannel else { return [status(-1)] }
      let enabled = parameters[0] & 1 != 0
      configuration.systemPowerNotificationsEnabled = enabled
      configuration.systemPowerHistory.append("notifications " + (enabled ? "on" : "off"))
      return [0]

    case (SCMIProtocolID.powercap, 0x2):
      guard expects(1) else { return [status(-10)] }
      let major = configuration.powercapVersion >> 16
      let supported: Bool
      switch parameters[0] {
      case 0x4, 0x5, 0x6, 0x7, 0x9, 0xe, 0xf:
        let operation = UInt8(truncatingIfNeeded: parameters[0])
        let validVersion = major < 3
          ? operation == 0x4 || operation == 0x5 || operation == 0x6 || operation == 0x7
          : true
        let fast =
          validVersion
          && configuration.powercapDomains.contains {
            $0.fastchannels && $0.fastchannelMessages.contains(operation)
          }
        return [0, fast ? 1 : 0]
      case 0xa:
        supported = configuration.powercapDomains.contains {
          $0.capChangeNotifications || $0.cappingIntervalChangeNotifications
        }
      case 0xb:
        supported = configuration.powercapDomains.contains { domain in
          major >= 3
            ? domain.measurementChangeNotifications || domain.measurementIntervalChangeNotifications
            : domain.measurementChangeNotifications
        }
      default:
        supported = false
      }
      // This model's notification commands exist only when the interface
      // has the agent-directed lane that can carry their events.
      return supported && configuration.hasEventChannel ? [0, 0] : [status(-4)]
    case (SCMIProtocolID.powercap, 0x0):
      return expects(0) ? [0, configuration.powercapVersion] : [status(-10)]
    case (SCMIProtocolID.powercap, 0x1):
      return expects(0) ? [0, UInt32(configuration.powercapDomains.count)] : [status(-10)]
    case (SCMIProtocolID.powercap, 0x3), (SCMIProtocolID.powercap, 0x8):
      guard expects(1) else { return [status(-10)] }
      guard parameters[0] < configuration.powercapDomains.count else { return [status(-4)] }
      let domain = configuration.powercapDomains[Int(parameters[0])]
      if message == 0x8 {
        guard configuration.powercapVersion >> 16 >= 2 else { return [status(-1)] }
        return [0, 0] + words(domain.name, count: 16)
      }
      let major = configuration.powercapVersion >> 16
      let first = domain.limits[0]
      let long = domain.name.utf8.count > 15
      var attributes = (domain.powerUnit & 3) << 23
      if domain.canSetCap { attributes |= 1 << 27 }
      if domain.canMeasure { attributes |= 1 << 26 }
      if domain.canSetMai { attributes |= 1 << 25 }
      if domain.asynchronousCapSet { attributes |= 1 << 29 }
      if domain.fastchannels { attributes |= 1 << 22 }
      if long { attributes |= 1 << 28 }
      if major >= 3 {
        if domain.canSetCai { attributes |= 1 << 20 }
        if domain.capChangeNotifications { attributes |= 1 << 21 }
        if domain.cappingIntervalChangeNotifications { attributes |= 1 << 19 }
        if domain.measurementIntervalChangeNotifications { attributes |= 1 << 31 }
        if domain.measurementChangeNotifications { attributes |= 1 << 30 }
        attributes |= UInt32(domain.limits.count & 0xf) << 15
      } else {
        if domain.capChangeNotifications || domain.cappingIntervalChangeNotifications {
          attributes |= 1 << 31
        }
        if domain.measurementChangeNotifications { attributes |= 1 << 30 }
      }
      var answer = [0, attributes] + shortName(domain.name) + [
        domain.minimumMai, domain.maximumMai, domain.maiStep,
        first.minimumPowerCap, first.maximumPowerCap, first.powerCapStep,
        domain.sustainablePower, domain.accuracy, domain.parent,
      ]
      if major >= 3 { answer += [first.minimumCai, first.maximumCai, first.caiStep] }
      return answer
    case (SCMIProtocolID.powercap, 0xd):
      guard configuration.powercapVersion >> 16 >= 3 else { return [status(-1)] }
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.powercapDomains.count else { return [status(-4)] }
      let domain = configuration.powercapDomains[Int(parameters[0])]
      guard domain.limits.count > 1 else { return [status(-1)] }
      let entries = domain.limits.enumerated().map { index, limit in
        [UInt32(index), limit.canSetCap ? 1 : 0, limit.minimumPowerCap, limit.maximumPowerCap,
         limit.powerCapStep, limit.minimumCai, limit.maximumCai, limit.caiStep]
          + shortName(limit.name)
      }
      return powercapLimitPiece(
        room: room, perAnswer: perAnswer, entries: entries, skip: Int(parameters[1]),
        endless: endless)
    case (SCMIProtocolID.powercap, 0xc):
      let version3 = configuration.powercapVersion >> 16 >= 3
      guard expects(version3 ? 3 : 2) else { return [status(-10)] }
      guard parameters[0] < configuration.powercapDomains.count else { return [status(-4)] }
      let index = Int(parameters[0])
      let domain = configuration.powercapDomains[index]
      let messageID = UInt8(truncatingIfNeeded: parameters[1])
      let supportedMessages: Set<UInt8> = version3
        ? [0x4, 0x5, 0x6, 0x7, 0x9, 0xe, 0xf]
        : [0x4, 0x5, 0x6, 0x7]
      guard supportedMessages.contains(messageID) else { return [status(-4)] }
      let needsLimit = messageID == 0x4 || messageID == 0x5 || messageID == 0xe || messageID == 0xf
      let limit = version3 ? Int(parameters[2]) : 0
      if !needsLimit {
        guard limit == 0 else { return [status(-2)] }
      } else {
        guard domain.limits.indices.contains(limit) else { return [status(-4)] }
      }
      guard domain.fastchannels, domain.fastchannelMessages.contains(messageID),
        let region = fastChannels[
          FastChannelKey(
            protocolID: SCMIProtocolID.powercap, domain: index, limit: needsLimit ? limit : 0,
            message: messageID)]
      else { return [status(-1)] }
      let hasDoorbell = region.doorbellAddress != nil
      let attributes: UInt32 = hasDoorbell ? 1 | (2 << 1) : 0
      let doorbell = region.doorbellAddress ?? 0
      return [
        0, attributes, configuration.malformedFastchannelRateLimits ? 0x10_0000 : 0,
        UInt32(truncatingIfNeeded: region.channelAddress), UInt32(region.channelAddress >> 32),
        UInt32(region.channelBytes) + (configuration.malformedFastchannelSizes ? 4 : 0),
        UInt32(truncatingIfNeeded: doorbell), UInt32(doorbell >> 32),
        hasDoorbell ? 1 : 0, 0,
        hasDoorbell ? UInt32(truncatingIfNeeded: configuration.fastchannelDoorbellPreserveMask) : 0,
        hasDoorbell
          ? UInt32(truncatingIfNeeded: configuration.fastchannelDoorbellPreserveMask >> 32)
            | (configuration.malformedFastchannelDoorbells ? 1 : 0) : 0,
      ]
    case (SCMIProtocolID.powercap, 0x4):
      let version3 = configuration.powercapVersion >> 16 >= 3
      guard expects(version3 ? 2 : 1) else { return [status(-10)] }
      guard parameters[0] < configuration.powercapDomains.count else { return [status(-4)] }
      let domain = configuration.powercapDomains[Int(parameters[0])]
      let limit = version3 ? Int(parameters[1]) : 0
      guard limit < domain.limits.count else { return [status(-4)] }
      return [0, domain.limits[limit].cap]
    case (SCMIProtocolID.powercap, 0x5):
      let version3 = configuration.powercapVersion >> 16 >= 3
      guard expects(version3 ? 4 : 3) else { return [status(-10)] }
      guard parameters[0] < configuration.powercapDomains.count else { return [status(-4)] }
      let index = Int(parameters[0])
      let domain = configuration.powercapDomains[index]
      let limit = version3 ? Int(parameters[1]) : 0
      guard limit < domain.limits.count else { return [status(-4)] }
      let flags = version3 ? parameters[2] : parameters[1]
      let cap = version3 ? parameters[3] : parameters[2]
      let capCanBeSet =
        domain.limits.count == 1 ? domain.canSetCap : domain.limits[limit].canSetCap
      guard capCanBeSet else { return [status(-1)] }
      // Bits one and zero are the asynchronous request and suppression of
      // its delayed response; every other flag is reserved rather than a
      // platform extension the model can invent.
      guard flags & ~UInt32(3) == 0 else { return [status(-2)] }
      guard cap == 0
        || cap >= domain.limits[limit].minimumPowerCap
          && cap <= domain.limits[limit].maximumPowerCap
      else { return [status(-2)] }
      if flags & 2 != 0 {
        guard domain.asynchronousCapSet else { return [status(-1)] }
        let publishes = flags & 1 == 0
        guard !publishes || configuration.hasEventChannel else { return [status(-1)] }
        // The immediate answer is bare acceptance. The completion repeats
        // the domain and cap; protocol version 3 then names the CPL too.
        // The cap itself changes when that completion arrives, and a
        // failed completion means the change never happened.
        delayed = version3 ? [0, parameters[0], cap, UInt32(limit)] : [0, parameters[0], cap]
        delayedEffect = .powercapCap(domain: index, limit: limit, cap: cap)
        delayedPublishes = publishes
        return [0]
      }
      configuration.powercapDomains[index].limits[limit].cap = cap
      configuration.powercapDomains[index].history.append(
        (limit == 0 ? "cap" : "cpl\(limit) cap") + " \(cap)")
      return [0]
    case (SCMIProtocolID.powercap, 0x6):
      guard expects(1) else { return [status(-10)] }
      guard parameters[0] < configuration.powercapDomains.count else { return [status(-4)] }
      return [0, configuration.powercapDomains[Int(parameters[0])].mai]
    case (SCMIProtocolID.powercap, 0x7):
      guard expects(3) else { return [status(-10)] }
      guard parameters[0] < configuration.powercapDomains.count else { return [status(-4)] }
      let index = Int(parameters[0])
      let domain = configuration.powercapDomains[index]
      guard domain.canSetMai else { return [status(-1)] }
      guard parameters[1] == 0 else { return [status(-1)] }  // No delayed answers.
      guard parameters[2] != 0, parameters[2] >= domain.minimumMai,
        parameters[2] <= domain.maximumMai
      else { return [status(-2)] }
      configuration.powercapDomains[index].mai = parameters[2]
      configuration.powercapDomains[index].history.append(
        (configuration.powercapVersion >> 16 >= 3 ? "mai" : "pai") + " \(parameters[2])")
      return [0]
    case (SCMIProtocolID.powercap, 0xe):
      guard configuration.powercapVersion >> 16 >= 3 else { return [status(-1)] }
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.powercapDomains.count else { return [status(-4)] }
      let domain = configuration.powercapDomains[Int(parameters[0])]
      let limit = Int(parameters[1])
      guard limit < domain.limits.count else { return [status(-4)] }
      return [0, domain.limits[limit].cai]
    case (SCMIProtocolID.powercap, 0xf):
      guard configuration.powercapVersion >> 16 >= 3 else { return [status(-1)] }
      guard expects(4) else { return [status(-10)] }
      guard parameters[0] < configuration.powercapDomains.count else { return [status(-4)] }
      let index = Int(parameters[0])
      let domain = configuration.powercapDomains[index]
      let limit = Int(parameters[3])
      guard limit < domain.limits.count else { return [status(-4)] }
      guard domain.canSetCai else { return [status(-1)] }
      guard parameters[1] == 0 else { return [status(-2)] }
      guard parameters[2] != 0, parameters[2] >= domain.limits[limit].minimumCai,
        parameters[2] <= domain.limits[limit].maximumCai
      else { return [status(-2)] }
      configuration.powercapDomains[index].limits[limit].cai = parameters[2]
      configuration.powercapDomains[index].history.append(
        (limit == 0 ? "cai" : "cpl\(limit) cai") + " \(parameters[2])")
      return [0]
    case (SCMIProtocolID.powercap, 0x9):
      guard expects(1) else { return [status(-10)] }
      guard parameters[0] < configuration.powercapDomains.count else { return [status(-4)] }
      let domain = configuration.powercapDomains[Int(parameters[0])]
      guard domain.canMeasure else { return [status(-1)] }
      return [0, domain.power, domain.mai]
    case (SCMIProtocolID.powercap, 0xa):
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.powercapDomains.count else { return [status(-4)] }
      guard parameters[1] & ~UInt32(1) == 0 else { return [status(-2)] }
      guard configuration.hasEventChannel else { return [status(-1)] }
      let index = Int(parameters[0])
      let domain = configuration.powercapDomains[index]
      let supported = domain.capChangeNotifications || domain.cappingIntervalChangeNotifications
      guard supported else { return [status(-1)] }
      let enabled = parameters[1] & 1 != 0
      configuration.powercapDomains[index].capNotificationsEnabled = enabled
      configuration.powercapDomains[index].history.append(
        "cap notifications " + (enabled ? "on" : "off"))
      return [0]
    case (SCMIProtocolID.powercap, 0xb):
      guard expects(4) else { return [status(-10)] }
      guard parameters[0] < configuration.powercapDomains.count else { return [status(-4)] }
      guard parameters[1] & ~UInt32(1) == 0 else { return [status(-2)] }
      guard configuration.hasEventChannel else { return [status(-1)] }
      let index = Int(parameters[0])
      let domain = configuration.powercapDomains[index]
      let supported =
        configuration.powercapVersion >> 16 >= 3
        ? domain.measurementChangeNotifications || domain.measurementIntervalChangeNotifications
        : domain.measurementChangeNotifications
      guard supported else { return [status(-1)] }
      let enabled = parameters[1] & 1 != 0
      configuration.powercapDomains[index].measurementNotificationsEnabled = enabled
      configuration.powercapDomains[index].measurementLowerThreshold = parameters[2]
      configuration.powercapDomains[index].measurementUpperThreshold = parameters[3]
      configuration.powercapDomains[index].history.append(
        "measurement notifications " + (enabled ? "on" : "off")
          + " \(parameters[2])/\(parameters[3])")
      return [0]

    case (SCMIProtocolID.pinControl, 0x0):
      return expects(0) ? [0, configuration.pinControlVersion] : [status(-10)]
    case (SCMIProtocolID.pinControl, 0x1):
      guard expects(0) else { return [status(-10)] }
      let low = UInt32(configuration.pins.count) | UInt32(configuration.pinGroups.count) << 16
      return [0, low, UInt32(configuration.pinFunctions.count)]
    case (SCMIProtocolID.pinControl, 0x3), (SCMIProtocolID.pinControl, 0x9):
      guard expects(2) else { return [status(-10)] }
      let selector = parameters[1]
      let identifier = Int(parameters[0])
      let name: String?
      let elements: Int
      switch selector {
      case 0:
        name = configuration.pins.indices.contains(identifier) ? configuration.pins[identifier].name : nil
        elements = 0
      case 1:
        name = configuration.pinGroups.indices.contains(identifier)
          ? configuration.pinGroups[identifier].name : nil
        elements = configuration.pinGroups.indices.contains(identifier)
          ? configuration.pinGroups[identifier].pins.count : 0
      case 2:
        name = configuration.pinFunctions.indices.contains(identifier)
          ? configuration.pinFunctions[identifier].name : nil
        elements = configuration.pinFunctions.indices.contains(identifier)
          ? configuration.pinFunctions[identifier].groups.count : 0
      default:
        name = nil
        elements = 0
      }
      guard let name else { return [status(-4)] }
      if message == 0x9 {
        guard configuration.pinControlVersion >> 16 >= 1 else { return [status(-1)] }
        return [0, 0] + words(name, count: 16)
      }
      let long = name.utf8.count > 15 && configuration.pinControlVersion >> 16 >= 1
      return [0, UInt32(elements) | (long ? 1 << 31 : 0)] + shortName(name)
    case (SCMIProtocolID.pinControl, 0x4):
      guard expects(3) else { return [status(-10)] }
      let selector = parameters[1]
      let identifier = Int(parameters[0])
      let skip = Int(parameters[2])
      let associations: [Int]?
      switch selector {
      case 1:
        associations = configuration.pinGroups.indices.contains(identifier)
          ? configuration.pinGroups[identifier].pins : nil
      case 2:
        associations = configuration.pinFunctions.indices.contains(identifier)
          ? configuration.pinFunctions[identifier].groups : nil
      default:
        associations = nil
      }
      guard let associations, skip <= associations.count else { return [status(-4)] }
      let fits = max(0, (room - 2) * 2)
      var count = min(associations.count - skip, fits, configuration.entriesPerAnswer ?? fits)
      var remaining = associations.count - skip - count
      if endless {
        count = 0
        remaining = 1
      }
      var packed = [UInt32](repeating: 0, count: (count + 1) / 2)
      for index in 0..<count {
        let value = UInt32(associations[skip + index])
        guard value < 0x1_0000 else { return [status(-10)] }
        packed[index / 2] |= value << UInt32(16 * (index % 2))
      }
      let flags = UInt32(count) | UInt32(remaining) << 16
      return [0, flags] + packed
    case (SCMIProtocolID.pinControl, 0x5):
      guard expects(2) else { return [status(-10)] }
      let attributes = parameters[1]
      let selector = attributes >> 16 & 3
      let identifier = Int(parameters[0])
      let function: UInt32
      let configurations: [UInt32: UInt32]
      switch selector {
      case 0:
        guard configuration.pins.indices.contains(identifier) else { return [status(-4)] }
        function = configuration.pins[identifier].function
        configurations = configuration.pins[identifier].configurations
      case 1:
        guard configuration.pinGroups.indices.contains(identifier) else { return [status(-4)] }
        function = configuration.pinGroups[identifier].function
        configurations = configuration.pinGroups[identifier].configurations
      default:
        return [status(-2)]
      }
      if (attributes & (1 << 18)) != 0 {
        let all = configurations.keys.sorted()
        let skip = Int(attributes >> 8 & 0xff)
        guard skip <= all.count else { return [status(-2)] }
        let fits = max(0, (room - 3) / 2)
        var count = min(all.count - skip, fits, configuration.entriesPerAnswer ?? fits)
        var remaining = all.count - skip - count
        if endless {
          count = 0
          remaining = 1
        }
        var answer: [UInt32] = [
          0, function, UInt32(count) | UInt32(remaining) << 24,
        ]
        for type in all[skip..<skip + count] {
          answer.append(type)
          answer.append(configurations[type] ?? 0)
        }
        return answer
      }
      let type = attributes & 0xff
      guard let value = configurations[type] else { return [status(-1)] }
      return [0, function, 1, type, value]
    case (SCMIProtocolID.pinControl, 0x6):
      guard parameters.count >= 3 else {
        findings.append("pin settings configure with \(parameters.count) parameters")
        return [status(-10)]
      }
      let identifier = Int(parameters[0])
      let function = parameters[1]
      let attributes = parameters[2]
      let selector = attributes & 3
      let count = Int(attributes >> 2 & 0xff)
      guard parameters.count == 3 + count * 2 else {
        findings.append("pin settings configure length does not match its attributes")
        return [status(-10)]
      }
      guard selector != 2 else { return [status(-2)] }
      let targetExists =
        selector == 0
        ? configuration.pins.indices.contains(identifier)
        : configuration.pinGroups.indices.contains(identifier)
      guard targetExists else { return [status(-4)] }
      let selectsFunction = (attributes & (1 << 10)) != 0
      if selectsFunction {
        guard configuration.pinFunctions.indices.contains(Int(function)) else { return [status(-4)] }
      }
      var pairs: [(UInt32, UInt32)] = []
      for index in 0..<count {
        let type = parameters[3 + index * 2] & 0xff
        pairs.append((type, parameters[4 + index * 2]))
      }
      if selector == 0 {
        if selectsFunction { configuration.pins[identifier].function = function }
        for (type, value) in pairs {
          if [2, 4, 5, 6].contains(type) {
            for bias in [UInt32(2), 4, 5, 6] {
              configuration.pins[identifier].configurations.removeValue(forKey: bias)
            }
          }
          configuration.pins[identifier].configurations[type] = value
        }
        configuration.pins[identifier].history.append(
          selectsFunction ? "function \(function)" : "configure \(count)")
      } else {
        if selectsFunction { configuration.pinGroups[identifier].function = function }
        for (type, value) in pairs {
          if [2, 4, 5, 6].contains(type) {
            for bias in [UInt32(2), 4, 5, 6] {
              configuration.pinGroups[identifier].configurations.removeValue(forKey: bias)
            }
          }
          configuration.pinGroups[identifier].configurations[type] = value
        }
        configuration.pinGroups[identifier].history.append(
          selectsFunction ? "function \(function)" : "configure \(count)")
      }
      return [0]
    case (SCMIProtocolID.pinControl, 0x7), (SCMIProtocolID.pinControl, 0x8):
      guard expects(2) else { return [status(-10)] }
      guard configuration.ownsPinResources else { return [status(-1)] }
      let selector = parameters[1]
      let identifier = Int(parameters[0])
      let requesting = message == 0x7
      func pinIsHeld(_ pin: Int, ignoringGroup group: Int? = nil) -> Bool {
        if configuration.pins[pin].requested { return true }
        for index in configuration.pinGroups.indices where index != group {
          if configuration.pinGroups[index].requested && configuration.pinGroups[index].pins.contains(pin) {
            return true
          }
        }
        return false
      }
      switch selector {
      case 0:
        guard configuration.pins.indices.contains(identifier) else { return [status(-4)] }
        if requesting {
          guard !pinIsHeld(identifier) else { return [status(-3)] }
          configuration.pins[identifier].requested = true
        } else {
          guard configuration.pins[identifier].requested else { return [status(-2)] }
          configuration.pins[identifier].requested = false
        }
        configuration.pins[identifier].history.append(requesting ? "request" : "release")
      case 1:
        guard configuration.pinGroups.indices.contains(identifier) else { return [status(-4)] }
        if requesting {
          guard !configuration.pinGroups[identifier].requested,
            configuration.pinGroups[identifier].pins.allSatisfy({
              !pinIsHeld($0, ignoringGroup: identifier)
            })
          else { return [status(-3)] }
          configuration.pinGroups[identifier].requested = true
        } else {
          guard configuration.pinGroups[identifier].requested else { return [status(-2)] }
          configuration.pinGroups[identifier].requested = false
        }
        configuration.pinGroups[identifier].history.append(requesting ? "request" : "release")
      default:
        return [status(-2)]
      }
      return [0]

    case (SCMIProtocolID.voltage, 0x0):
      return expects(0) ? [0, configuration.voltageVersion] : [status(-10)]
    case (SCMIProtocolID.voltage, 0x1):
      return expects(0) ? [0, UInt32(configuration.regulators.count)] : [status(-10)]
    case (SCMIProtocolID.voltage, 0x3...0x9):
      let counts: [UInt8: Int] = [0x3: 1, 0x4: 2, 0x5: 2, 0x6: 1, 0x7: 3, 0x8: 1, 0x9: 1]
      guard expects(counts[message]!) else { return [status(-10)] }
      guard parameters[0] < configuration.regulators.count else { return [status(-4)] }
      let index = Int(parameters[0])
      let regulator = configuration.regulators[index]
      let major = configuration.voltageVersion >> 16
      switch message {
      case 0x3:
        let long = regulator.name.utf8.count > 15 && major >= 2
        return [
          0,
          (major >= 2 && regulator.asynchronousLevelSet ? 1 << 31 : 0)
            | (long ? 1 << 30 : 0),
        ] + shortName(regulator.name)
      case 0x4:
        func word(_ level: Int64) -> [UInt32] { [UInt32(bitPattern: Int32(clamping: level))] }
        switch regulator.levels {
        case .discrete(let levels):
          return piece(
            room: room, perAnswer: perAnswer, levels.map(word), isRange: false,
            skip: Int(parameters[1]), endless: endless)
        case .range(let lowest, let highest, let step):
          return piece(
            room: room, perAnswer: perAnswer, [lowest, highest, step].map(word), isRange: true,
            skip: Int(parameters[1]),
            endless: endless)
        }
      case 0x5:
        let mode = parameters[1] & 0xf
        guard mode == 0 || mode == 7 else { return [status(-2)] }
        configuration.regulators[index].enabled = mode == 7
        configuration.regulators[index].history.append(mode == 7 ? "on" : "off")
        return [0]
      case 0x6: return [0, regulator.enabled ? 7 : 0]
      case 0x7:
        // Bit zero is the version-2 asynchronous request; every other
        // flag is reserved rather than a platform extension the model can
        // invent.
        guard parameters[1] & ~UInt32(1) == 0 else { return [status(-2)] }
        let level = Int64(Int32(bitPattern: parameters[2]))
        let reachable: Bool
        switch regulator.levels {
        case .discrete(let levels): reachable = levels.contains(level)
        case .range(let lowest, let highest, let step):
          reachable =
            level >= lowest && level <= highest && (step == 0 || (level - lowest) % step == 0)
        }
        guard reachable else { return [status(-2)] }
        if parameters[1] & 1 != 0 {
          guard major >= 2, regulator.asynchronousLevelSet, configuration.hasEventChannel
          else { return [status(-1)] }
          // The immediate answer is bare acceptance. The completion names
          // the domain and exact signed level; the level itself changes
          // when that completion arrives.
          delayed = [0, parameters[0], parameters[2]]
          delayedEffect = .regulatorLevel(regulator: index, microvolts: level)
          return [0]
        }
        configuration.regulators[index].microvolts = level
        configuration.regulators[index].history.append("\(level) uV")
        return [0]
      case 0x8: return [0, UInt32(bitPattern: Int32(clamping: regulator.microvolts))]
      default:
        guard major >= 2 else { return [status(-1)] }
        return [0, 0] + words(regulator.name, count: 16)
      }

    case (SCMIProtocolID.reset, 0x2):
      guard expects(1) else { return [status(-10)] }
      return parameters[0] == 0x5
        && configuration.resets.contains(where: { $0.notifications })
        && configuration.hasEventChannel ? [0, 0] : [status(-4)]
    case (SCMIProtocolID.reset, 0x0):
      return expects(0) ? [0, configuration.resetVersion] : [status(-10)]
    case (SCMIProtocolID.reset, 0x1):
      return expects(0) ? [0, UInt32(configuration.resets.count)] : [status(-10)]
    case (SCMIProtocolID.reset, 0x3), (SCMIProtocolID.reset, 0x4), (SCMIProtocolID.reset, 0x6):
      guard expects(message == 0x4 ? 3 : 1) else { return [status(-10)] }
      guard parameters[0] < configuration.resets.count else { return [status(-4)] }
      let index = Int(parameters[0])
      let reset = configuration.resets[index]
      let major = configuration.resetVersion >> 16
      switch message {
      case 0x3:
        let long = reset.name.utf8.count > 15 && major >= 3
        return [
          0,
          (reset.asynchronous ? 1 << 31 : 0) | (reset.notifications ? 1 << 30 : 0)
            | (long ? 1 << 29 : 0),
          reset.latencyMicroseconds ?? 0xffff_ffff,
        ] + shortName(reset.name)
      case 0x4:
        let flags = parameters[1]
        let resetState = parameters[2]
        // Bits two through zero are asynchronous/autonomous/explicit. Bit
        // two is valid only with autonomous reset; bit one is ignored in
        // that form. Architectural reset-state identifiers above zero are
        // reserved, while implementation-defined states are opaque.
        guard flags & ~UInt32(7) == 0, flags & 1 != 0 || flags & 4 == 0,
          resetState == 0 || resetState & 0x8000_0000 != 0
        else { return [status(-2)] }
        if flags & 1 != 0 {
          if flags & 4 != 0 {
            guard reset.asynchronous, configuration.hasEventChannel else { return [status(-1)] }
            delayed = [0, parameters[0]]
            delayedEffect = .resetPulse(reset: index, state: resetState)
            return [0]
          }
          configuration.resets[index].pulses += 1
          configuration.resets[index].asserted = false
          configuration.resets[index].history.append("pulse")
          if configuration.resets[index].notificationsEnabled {
            resetNotification = [0, parameters[0], resetState]
          }
        } else {
          let asserted = flags & 2 != 0
          configuration.resets[index].asserted = asserted
          configuration.resets[index].history.append(asserted ? "assert" : "release")
          if asserted, configuration.resets[index].notificationsEnabled {
            resetNotification = [0, parameters[0], resetState]
          }
        }
        return [0]
      default:
        guard major >= 3 else { return [status(-1)] }
        return [0, 0] + words(reset.name, count: 16)
      }

    case (SCMIProtocolID.reset, 0x5):
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.resets.count else { return [status(-4)] }
      guard parameters[1] <= 1 else { return [status(-2)] }
      guard configuration.hasEventChannel else { return [status(-1)] }
      let index = Int(parameters[0])
      guard configuration.resets[index].notifications else { return [status(-1)] }
      configuration.resets[index].notificationsEnabled = parameters[1] == 1
      configuration.resets[index].history.append(
        parameters[1] == 1 ? "notifications on" : "notifications off")
      return [0]

    case (SCMIProtocolID.powerDomain, 0x2):
      guard expects(1) else { return [status(-10)] }
      let supported: Bool
      switch parameters[0] {
      case 0x6:
        supported = configuration.domains.contains(where: { $0.stateChangeNotifications })
      case 0x7:
        supported = configuration.domains.contains(where: { $0.stateChangeRequestedNotifications })
      default:
        supported = false
      }
      return supported && configuration.hasEventChannel ? [0, 0] : [status(-4)]
    case (SCMIProtocolID.powerDomain, 0x0):
      return expects(0) ? [0, configuration.powerVersion] : [status(-10)]
    case (SCMIProtocolID.powerDomain, 0x1):
      return expects(0) ? [0, UInt32(configuration.domains.count), 0, 0, 0] : [status(-10)]
    case (SCMIProtocolID.powerDomain, 0x3), (SCMIProtocolID.powerDomain, 0x5),
      (SCMIProtocolID.powerDomain, 0x8):
      guard expects(1) else { return [status(-10)] }
      guard parameters[0] < configuration.domains.count else { return [status(-4)] }
      let domain = configuration.domains[Int(parameters[0])]
      let major = configuration.powerVersion >> 16
      switch message {
      case 0x3:
        let long = domain.name.utf8.count > 15 && major >= 3
        return [
          0,
          (domain.synchronous ? 1 << 29 : 0) | (domain.asynchronous ? 1 << 30 : 0)
            | (domain.stateChangeNotifications ? 1 << 31 : 0)
            | (domain.stateChangeRequestedNotifications ? 1 << 28 : 0)
            | (long ? 1 << 27 : 0),
        ] + shortName(domain.name)
      case 0x5: return [0, domain.state]
      default:
        guard major >= 3 else { return [status(-1)] }
        return [0, 0] + words(domain.name, count: 16)
      }
    case (SCMIProtocolID.powerDomain, 0x4):
      guard expects(3) else { return [status(-10)] }
      guard parameters[1] < configuration.domains.count else { return [status(-4)] }
      let index = Int(parameters[1])
      // Bit zero is the asynchronous request; every other flag is
      // reserved rather than a platform extension the model can invent.
      guard parameters[0] & ~UInt32(1) == 0 else { return [status(-2)] }
      guard parameters[2] == 0 || parameters[2] == 1 << 30 else { return [status(-2)] }
      let domain = configuration.domains[index]
      if parameters[0] & 1 != 0 {
        guard domain.asynchronous, configuration.hasEventChannel else { return [status(-1)] }
        // The immediate answer is bare acceptance. The transition itself
        // completes when the delayed response is published; one the
        // platform reports as failed never happens.
        delayed = [0]
        delayedEffect = .powerDomainTransition(domain: index, state: parameters[2])
        return [0]
      }
      guard domain.synchronous else { return [status(-1)] }
      configuration.domains[index].state = parameters[2]
      configuration.domains[index].history.append(parameters[2] == 0 ? "on" : "off")
      return [0]
    case (SCMIProtocolID.powerDomain, 0x6), (SCMIProtocolID.powerDomain, 0x7):
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.domains.count else { return [status(-4)] }
      guard parameters[1] <= 1 else { return [status(-2)] }
      guard configuration.hasEventChannel else { return [status(-1)] }
      let index = Int(parameters[0])
      let enabled = parameters[1] == 1
      if message == 0x6 {
        guard configuration.domains[index].stateChangeNotifications else { return [status(-1)] }
        configuration.domains[index].stateNotificationsEnabled = enabled
        configuration.domains[index].history.append(enabled ? "state notifications on" : "state notifications off")
      } else {
        guard configuration.domains[index].stateChangeRequestedNotifications else { return [status(-1)] }
        configuration.domains[index].stateRequestNotificationsEnabled = enabled
        configuration.domains[index].history.append(
          enabled ? "request notifications on" : "request notifications off")
      }
      return [0]

    case (SCMIProtocolID.performance, 0x0):
      return expects(0) ? [0, configuration.performanceVersion] : [status(-10)]
    case (SCMIProtocolID.performance, 0x1):
      guard expects(0) else { return [status(-10)] }
      let major = configuration.performanceVersion >> 16
      var flags = UInt32(configuration.performanceDomains.count)
      if configuration.powerScaleMilliwatts { flags |= 1 << 16 }
      if configuration.powerScaleMicrowatts, major >= 3 { flags |= 2 << 16 }
      // No statistics region: address and size zero.
      return [0, flags, 0, 0, 0]
    case (SCMIProtocolID.performance, 0x2):
      guard expects(1) else { return [status(-10)] }
      switch parameters[0] {
      case 0x5, 0x6, 0x7, 0x8, 0xf, 0x20, 0x21:
        let message = UInt8(truncatingIfNeeded: parameters[0])
        let major = configuration.performanceVersion >> 16
        let minor = configuration.performanceVersion & 0xffff
        let qosWire = major > 4 || major == 4 && minor >= 1
        guard message == 0x5 || message == 0x6 || message == 0x7 || message == 0x8 || qosWire
        else { return [status(-4)] }
        // Message implementation is protocol-wide evidence, while the
        // attribute bit is only whether that implemented message has a
        // fastchannel. Commands whose domain feature is absent everywhere
        // are omitted rather than success-without-fastchannel evidence.
        let implemented = configuration.performanceDomains.contains {
          switch message {
          case 0x5: return !$0.qosOnly && $0.canSetLimits
          case 0x6: return !$0.qosOnly
          case 0x7: return !$0.qosOnly && $0.canSetLevel
          case 0x8: return !$0.qosOnly
          case 0xf: return !$0.qosOnly && $0.canReduceSustainedLevel
          default: return !$0.qosCapabilities.isEmpty
          }
        }
        guard implemented else { return [status(-4)] }
        let fast = configuration.performanceDomains.contains {
          $0.fastchannels && $0.fastchannelMessages.contains(message)
            && (message != 0xf || !$0.qosOnly && $0.canReduceSustainedLevel)
            && (message != 0x20 && message != 0x21 || !$0.qosCapabilities.isEmpty)
            && (message != 0x5 || !$0.qosOnly && $0.canSetLimits)
            && (message != 0x7 || !$0.qosOnly && $0.canSetLevel)
            && (message != 0x6 && message != 0x8 || !$0.qosOnly)
        }
        return [0, fast ? 1 : 0]
      case 0x9:
        guard configuration.performanceDomains.contains(where: { $0.limitsChangeNotifications }),
          configuration.hasEventChannel
        else { return [status(-4)] }
        return [0, 0]
      case 0xa:
        guard configuration.performanceDomains.contains(where: { $0.levelChangeNotifications }),
          configuration.hasEventChannel
        else { return [status(-4)] }
        return [0, 0]
      default:
        return [status(-4)]
      }
    case (SCMIProtocolID.performance, 0xb):
      let performanceMajor = configuration.performanceVersion >> 16
      let performanceMinor = configuration.performanceVersion & 0xffff
      let performanceCapabilitySelector =
        performanceMajor > 4 || performanceMajor == 4 && performanceMinor >= 1
      guard expects(performanceCapabilitySelector ? 3 : 2) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      let index = Int(parameters[0])
      let domain = configuration.performanceDomains[index]
      let messageID = UInt8(truncatingIfNeeded: parameters[1])
      var limit = 0
      if performanceCapabilitySelector {
        let capabilitySelector = parameters[2]
        if messageID == 0x20 || messageID == 0x21 {
          guard !malformedQoSDescriptor(capabilitySelector) else { return [status(-2)] }
          guard let capability = PerformanceQoSCapability(descriptor: capabilitySelector),
            let capabilityIndex = domain.qosCapabilities.firstIndex(where: {
              $0.capability == capability
            })
          else { return [status(-4)] }
          limit = capabilityIndex + 1
        } else {
          guard capabilitySelector == 0 else { return [status(-2)] }
        }
      }
      if messageID == 0xf {
        guard performanceCapabilitySelector, domain.canReduceSustainedLevel, !domain.qosOnly
        else { return [status(-1)] }
      }
      guard domain.fastchannels, domain.fastchannelMessages.contains(messageID),
        let region = fastChannels[
          FastChannelKey(
            protocolID: SCMIProtocolID.performance, domain: index, limit: limit,
            message: messageID)]
      else { return [status(-1)] }
      let hasDoorbell = region.doorbellAddress != nil
      // A 32-bit doorbell is width exponent two in bits 2...1. The model's
      // set mask is bit zero and no existing bits need preservation.
      let attributes: UInt32 = hasDoorbell ? 1 | (2 << 1) : 0
      let doorbell = region.doorbellAddress ?? 0
      return [
        0, attributes,
        (domain.rateLimitMicroseconds & 0x000f_ffff)
          | (configuration.malformedFastchannelRateLimits ? 0x10_0000 : 0),
        UInt32(truncatingIfNeeded: region.channelAddress), UInt32(region.channelAddress >> 32),
        UInt32(region.channelBytes) + (configuration.malformedFastchannelSizes ? 4 : 0),
        UInt32(truncatingIfNeeded: doorbell), UInt32(doorbell >> 32),
        hasDoorbell ? 1 : 0, 0,
        hasDoorbell ? UInt32(truncatingIfNeeded: configuration.fastchannelDoorbellPreserveMask) : 0,
        hasDoorbell
          ? UInt32(truncatingIfNeeded: configuration.fastchannelDoorbellPreserveMask >> 32)
            | (configuration.malformedFastchannelDoorbells ? 1 : 0) : 0,
      ]
    case (SCMIProtocolID.performance, 0x3), (SCMIProtocolID.performance, 0xc):
      guard expects(1) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      let domain = configuration.performanceDomains[Int(parameters[0])]
      let major = configuration.performanceVersion >> 16
      if message == 0xc {
        guard major >= 3 else { return [status(-1)] }
        return [0, 0] + words(domain.name, count: 16)
      }
      var flags: UInt32 = 0
      if domain.canSetLimits, !domain.qosOnly { flags |= 1 << 31 }
      if domain.canSetLevel, !domain.qosOnly { flags |= 1 << 30 }
      if domain.limitsChangeNotifications, !domain.qosOnly { flags |= 1 << 29 }
      if domain.levelChangeNotifications, !domain.qosOnly { flags |= 1 << 28 }
      if domain.fastchannels { flags |= 1 << 27 }
      if domain.name.utf8.count > 15, major >= 3 { flags |= 1 << 26 }
      let indexing = domain.indexing && major >= 4
      if indexing { flags |= 1 << 25 }
      let minor = configuration.performanceVersion & 0xffff
      let qosWire = major > 4 || major == 4 && minor >= 1
      if qosWire {
        if domain.asynchronousQoS { flags |= 1 << 24 }
        if domain.qosOnly { flags |= 1 << 23 }
        if domain.canReduceSustainedLevel, !domain.qosOnly { flags |= 1 << 22 }
        if domain.autonomousPerformance { flags |= 1 << 21 }
      }
      var answer: [UInt32] = [
        0, flags, domain.rateLimitMicroseconds & 0x000f_ffff,
        domain.sustainedFrequencyKilohertz, domain.sustainedPerformanceLevel,
      ] + shortName(domain.name)
      if qosWire {
        answer += [
          domain.guaranteedPerformanceLevel, qosTypeMap(domain.qosCapabilities), domain.qosParentID,
        ]
      }
      return answer
    case (SCMIProtocolID.performance, 0xd):
      let major = configuration.performanceVersion >> 16
      let minor = configuration.performanceVersion & 0xffff
      guard major > 4 || major == 4 && minor >= 1 else { return [status(-1)] }
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      let requestedType = parameters[1]
      guard requestedType & ~UInt32(0x80ff) == 0 else { return [status(-2)] }
      let typeBitmap = UInt8(truncatingIfNeeded: requestedType)
      guard typeBitmap != 0, typeBitmap & (typeBitmap &- 1) == 0 else { return [status(-2)] }
      let typeBit = Int(typeBitmap.trailingZeroBitCount)
      let type: PerformanceQoSType
      if requestedType & (1 << 15) != 0 {
        type = .oem(UInt8(typeBit))
      } else {
        switch typeBit {
        case 0: type = .relativePriority
        case 1: type = .proportionalPriority
        case 2: type = .efficiencyDefinedPerformance
        case 3: type = .operationalMode
        default: return [status(-2)]
        }
      }
      let domain = configuration.performanceDomains[Int(parameters[0])]
      guard domain.qosCapabilities.contains(where: { $0.type == type }) else { return [status(-4)] }
      return [0, qosSubtypeMap(domain.qosCapabilities, type: type)]
    case (SCMIProtocolID.performance, 0xe):
      let major = configuration.performanceVersion >> 16
      let minor = configuration.performanceVersion & 0xffff
      guard major > 4 || major == 4 && minor >= 1 else { return [status(-1)] }
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      guard !malformedQoSDescriptor(parameters[1]) else { return [status(-2)] }
      guard let capability = PerformanceQoSCapability(descriptor: parameters[1]),
        let control = configuration.performanceDomains[Int(parameters[0])].qosCapabilities
          .first(where: { $0.capability == capability })
      else { return [status(-4)] }
      return [0, control.attribute] + shortName(control.name)
    case (SCMIProtocolID.performance, 0x4):
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      let domain = configuration.performanceDomains[Int(parameters[0])]
      guard !domain.qosOnly else { return [status(-1)] }
      let major = configuration.performanceVersion >> 16
      let entries: [[UInt32]] = domain.levels.map { level in
        var entry: [UInt32] = [
          level.level, level.powerCost, level.transitionLatencyMicroseconds & 0xffff,
        ]
        if major >= 4 {
          entry.append(level.indicativeFrequencyKilohertz)
          entry.append(level.index)
        }
        return entry
      }
      return piece(
        room: room, perAnswer: perAnswer, entries, isRange: false,
        skip: Int(parameters[1]), endless: endless)
    case (SCMIProtocolID.performance, 0x5):
      guard expects(3) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      let index = Int(parameters[0])
      let domain = configuration.performanceDomains[index]
      guard !domain.qosOnly, domain.canSetLimits else { return [status(-1)] }
      guard setPerformanceLimitsWire(
        &configuration, domain: index, upperWire: parameters[1], lowerWire: parameters[2])
      else { return [status(-5)] }
      return [0]
    case (SCMIProtocolID.performance, 0x6):
      guard expects(1) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      let domain = configuration.performanceDomains[Int(parameters[0])]
      guard !domain.qosOnly else { return [status(-1)] }
      let major = configuration.performanceVersion >> 16
      let indexing = domain.indexing && major >= 4
      func levelToWire(_ level: UInt32) -> UInt32 {
        guard level != 0, indexing else { return level }
        return domain.levels.first { $0.level == level }?.index ?? level
      }
      return [0, levelToWire(domain.upperLimit), levelToWire(domain.lowerLimit)]
    case (SCMIProtocolID.performance, 0x7):
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      let index = Int(parameters[0])
      let domain = configuration.performanceDomains[index]
      guard !domain.qosOnly, domain.canSetLevel else { return [status(-1)] }
      guard setPerformanceLevelWire(&configuration, domain: index, wire: parameters[1])
      else { return [status(-5)] }
      return [0]
    case (SCMIProtocolID.performance, 0x8):
      guard expects(1) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      let domain = configuration.performanceDomains[Int(parameters[0])]
      guard !domain.qosOnly else { return [status(-1)] }
      let major = configuration.performanceVersion >> 16
      let indexing = domain.indexing && major >= 4
      var wire = domain.currentLevel
      if indexing {
        wire = domain.levels.first { $0.level == domain.currentLevel }?.index ?? wire
      }
      return [0, wire]
    case (SCMIProtocolID.performance, 0xf):
      let major = configuration.performanceVersion >> 16
      let minor = configuration.performanceVersion & 0xffff
      guard major > 4 || major == 4 && minor >= 1 else { return [status(-1)] }
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      let index = Int(parameters[0])
      let domain = configuration.performanceDomains[index]
      guard !domain.qosOnly, domain.canReduceSustainedLevel else { return [status(-1)] }
      guard reduceSustainedLevelWire(&configuration, domain: index, wire: parameters[1])
      else { return [status(-5)] }
      return [0]
    case (SCMIProtocolID.performance, 0x21):
      let major = configuration.performanceVersion >> 16
      let minor = configuration.performanceVersion & 0xffff
      guard major > 4 || major == 4 && minor >= 1 else { return [status(-1)] }
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      guard !malformedQoSDescriptor(parameters[1]) else { return [status(-2)] }
      guard let capability = PerformanceQoSCapability(descriptor: parameters[1]),
        let control = configuration.performanceDomains[Int(parameters[0])].qosCapabilities
          .first(where: { $0.capability == capability })
      else { return [status(-4)] }
      return [0, control.value]
    case (SCMIProtocolID.performance, 0x20):
      let major = configuration.performanceVersion >> 16
      let minor = configuration.performanceVersion & 0xffff
      guard major > 4 || major == 4 && minor >= 1 else { return [status(-1)] }
      guard expects(4) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      let index = Int(parameters[0])
      let domain = configuration.performanceDomains[index]
      let descriptor = parameters[1]
      guard !malformedQoSDescriptor(descriptor) else { return [status(-2)] }
      guard let capability = PerformanceQoSCapability(descriptor: descriptor),
        let control = domain.qosCapabilities.first(where: { $0.capability == capability })
      else { return [status(-4)] }
      let flags = parameters[2]
      guard flags & ~UInt32(0x1f) == 0 else { return [status(-2)] }
      let resetScopes = [flags & 4 != 0, flags & 8 != 0, flags & 0x10 != 0].filter { $0 }.count
      guard resetScopes <= 1 else { return [status(-2)] }
      let reset = (flags & 0x1c) != 0
      var applied: UInt32 = 0
      if !reset {
        guard let reduced = appliedQoSValue(control, value: parameters[3]) else {
          return [status(-2)]
        }
        applied = reduced
      }
      let asynchronous = (flags & 2) != 0
      guard !asynchronous || domain.asynchronousQoS && configuration.hasEventChannel else {
        return [status(-1)]
      }
      if asynchronous {
        let completedDomain = (flags & 0x10) != 0 ? UInt32(0xffff_ffff) : parameters[0]
        delayed = [0, completedDomain, descriptor, flags & 0x1c, reset ? 0 : applied]
        delayedEffect = .performanceQoS(
          domain: index, descriptor: descriptor, flags: flags, value: applied)
        delayedPublishes = (flags & 1) == 0
      } else {
        applyQoSChange(
          &configuration, domain: index, descriptor: descriptor, flags: flags, value: applied)
      }
      return [0]
    case (SCMIProtocolID.performance, 0x9), (SCMIProtocolID.performance, 0xa):
      guard expects(2) else { return [status(-10)] }
      guard parameters[0] < configuration.performanceDomains.count else { return [status(-4)] }
      guard parameters[1] <= 1 else { return [status(-2)] }
      guard configuration.hasEventChannel else { return [status(-1)] }
      let index = Int(parameters[0])
      let enabled = parameters[1] == 1
      if message == 0x9 {
        guard configuration.performanceDomains[index].limitsChangeNotifications else {
          return [status(-1)]
        }
        configuration.performanceDomains[index].limitsNotificationsEnabled = enabled
        configuration.performanceDomains[index].history.append(
          enabled ? "limits notifications on" : "limits notifications off")
      } else {
        guard configuration.performanceDomains[index].levelChangeNotifications else {
          return [status(-1)]
        }
        configuration.performanceDomains[index].levelNotificationsEnabled = enabled
        configuration.performanceDomains[index].history.append(
          enabled ? "level notifications on" : "level notifications off")
      }
      return [0]
    default:
      return [status(-1)]
    }
  }

  /// The rate a clock takes when asked for `wanted`.
  private static func rounded(_ wanted: UInt64, _ rates: ClockRates, mode: UInt32) -> UInt64? {
    let below: UInt64?
    let above: UInt64?
    switch rates {
    case .discrete(let rates):
      below = rates.last { $0 <= wanted }
      above = rates.first { $0 >= wanted }
    case .range(let lowest, let highest, let step):
      guard step > 0 else { return wanted == lowest ? lowest : nil }
      below = wanted < lowest ? nil : min(lowest + (wanted - lowest) / step * step, highest)
      if wanted > highest {
        above = nil
      } else if wanted <= lowest {
        above = lowest
      } else {
        let up = lowest + (wanted - lowest + step - 1) / step * step
        above = up <= highest ? up : nil
      }
    }
    switch mode {
    case 0: return below
    case 1: return above
    case 2:
      guard let below else { return above }
      guard let above else { return below }
      return wanted - below <= above - wanted ? below : above
    default: return nil
    }
  }
}

/// One simulated fastchannel memory area or doorbell. The backend performs
/// no batching or reinterpretation: every access is exactly the access the
/// driver asked for, with set-channel doorbell writes applying the input.
struct SimulatedSCMIFastChannelMemory: MmioRegisterBackend {
  let owner: SimulatedSCMIPlatform
  let key: SimulatedSCMIPlatform.FastChannelKey
  let doorbell: Bool
  let byteCount: UInt64

  func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    owner.loadFastChannel(key: key, doorbell: doorbell, offset: offset, width: width)
  }

  func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    owner.storeFastChannel(
      key: key, doorbell: doorbell, offset: offset, width: width, value: value)
  }
}

/// The simulated platform-to-agent shared-memory area. It is separate
/// from the command-area backend because the sender and receiver exchange
/// roles on this lane while using the same wire layout.
public final class SimulatedSCMIEventMemory: MmioRegisterBackend {
  private let owner: SimulatedSCMIPlatform
  public let byteCount: UInt64

  init(owner: SimulatedSCMIPlatform) {
    self.owner = owner
    byteCount = owner.state.withLock { UInt64($0.eventArea.count * 4) }
  }

  public func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    owner.loadEvent(offset: offset, width: width)
  }

  public func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    owner.storeEvent(offset: offset, width: width, value: value)
  }
}
