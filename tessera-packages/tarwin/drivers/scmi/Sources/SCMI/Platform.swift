// The platform behind a channel: what it says it is, the protocols it
// implements, and the commands of the protocols the power plane's families
// are made of (clock, voltage, reset, power domain and pin control). Every
// operation after startup is a fixed number of commands whatever the number
// of resources; what a resource is (its name, its rates, levels or
// associations) is asked for once, when somebody first wants it, and kept.
// Startup indexes the resource names device-tree pin states use because the
// pin-control protocol has no reverse name lookup.

import PlatformServices
import TarwinDeviceKit

/// The protocols' numbers.
public enum SCMIProtocolID {
  public static let base: UInt8 = 0x10
  public static let powerDomain: UInt8 = 0x11
  public static let systemPower: UInt8 = 0x12
  public static let clock: UInt8 = 0x14
  public static let reset: UInt8 = 0x16
  public static let voltage: UInt8 = 0x17
  public static let performance: UInt8 = 0x13
  public static let sensor: UInt8 = 0x15
  public static let powercap: UInt8 = 0x18
  public static let pinControl: UInt8 = 0x19
}

/// What the platform says it is.
public struct SCMIIdentity: Equatable, Sendable {
  public let vendor: String
  public let subVendor: String
  public let implementationVersion: UInt32
  /// The protocols it implements besides the base protocol, lowest first.
  public let protocols: [UInt8]
}

struct SCMIPlatform: Sendable {
  /// The commands every protocol has.
  enum Common {
    static let version: UInt8 = 0x0
    static let attributes: UInt8 = 0x1
    static let negotiate: UInt8 = 0x10
  }
  enum Base {
    static let vendor: UInt8 = 0x3
    static let subVendor: UInt8 = 0x4
    static let implementationVersion: UInt8 = 0x5
    static let listProtocols: UInt8 = 0x6
  }
  enum Power {
    static let attributes: UInt8 = 0x3
    static let stateSet: UInt8 = 0x4
    static let stateGet: UInt8 = 0x5
    static let stateNotify: UInt8 = 0x6
    static let stateChangeRequestedNotify: UInt8 = 0x7
    static let nameGet: UInt8 = 0x8
    static let stateChangeNotifications: UInt32 = 1 << 31
    static let stateChangeRequestedNotifications: UInt32 = 1 << 28
    static let extendedName: UInt32 = 1 << 27
    /// The attributes word's transition evidence: bit 29 is a domain the
    /// platform changes before it answers, bit 30 one it may only finish
    /// after answering through a delayed response. They are attributes of
    /// the domain, never of one transition, so both may be set.
    static let synchronousTransitions: UInt32 = 1 << 29
    static let asynchronousTransitions: UInt32 = 1 << 30
    static let off: UInt32 = 1 << 30
    static let lost: UInt32 = 1 << 30
    static let identifier: UInt32 = 0x0fff_ffff
    /// The state-set flags: bit zero asks for the asynchronous form.
    static let asynchronousSet: UInt32 = 1 << 0
  }
  enum Clock {
    static let attributes: UInt8 = 0x3
    static let describeRates: UInt8 = 0x4
    static let rateSet: UInt8 = 0x5
    static let rateGet: UInt8 = 0x6
    static let configSet: UInt8 = 0x7
    static let nameGet: UInt8 = 0x8
    static let rateNotify: UInt8 = 0x9
    static let rateChangeRequestedNotify: UInt8 = 0xa
    static let configGet: UInt8 = 0xb
    static let possibleParentsGet: UInt8 = 0xc
    static let parentSet: UInt8 = 0xd
    static let parentGet: UInt8 = 0xe
    static let permissionsGet: UInt8 = 0xf
    static let enabled: UInt32 = 1 << 0
    static let restricted: UInt32 = 1 << 1
    static let extendedConfiguration: UInt32 = 1 << 27
    static let parentClock: UInt32 = 1 << 28
    static let extendedName: UInt32 = 1 << 29
    static let rateChangeRequestedNotifications: UInt32 = 1 << 30
    static let rateChangeNotifications: UInt32 = 1 << 31
    static let unchanged: UInt32 = 3
    static let dutyCycleType: UInt32 = 1
    static let permissionState: UInt32 = 1 << 31
    static let permissionParent: UInt32 = 1 << 30
    static let permissionRate: UInt32 = 1 << 29
    static let permissionMask: UInt32 = 0xe000_0000
    static let attributesReserved: UInt32 = 0x07ff_fffc
  }
  enum Reset {
    static let attributes: UInt8 = 0x3
    static let reset: UInt8 = 0x4
    static let notify: UInt8 = 0x5
    static let nameGet: UInt8 = 0x6
    static let extendedName: UInt32 = 1 << 29
    static let notifications: UInt32 = 1 << 30
    static let asynchronous: UInt32 = 1 << 31
    static let autonomous: UInt32 = 1 << 0
    static let assert: UInt32 = 1 << 1
    static let asynchronousReset: UInt32 = 1 << 2
    static let noLatency: UInt32 = 0xffff_ffff
  }
  enum Voltage {
    static let attributes: UInt8 = 0x3
    static let describeLevels: UInt8 = 0x4
    static let configSet: UInt8 = 0x5
    static let configGet: UInt8 = 0x6
    static let levelSet: UInt8 = 0x7
    static let levelGet: UInt8 = 0x8
    static let nameGet: UInt8 = 0x9
    static let extendedName: UInt32 = 1 << 30
    static let asynchronousLevelSet: UInt32 = 1 << 31
    static let mode: UInt32 = 0xf
    static let on: UInt32 = 0x7
    static let off: UInt32 = 0x0
  }
  enum Performance {
    static let domainAttributes: UInt8 = 0x3
    static let describeLevels: UInt8 = 0x4
    static let limitsSet: UInt8 = 0x5
    static let limitsGet: UInt8 = 0x6
    static let levelSet: UInt8 = 0x7
    static let levelGet: UInt8 = 0x8
    static let limitsNotify: UInt8 = 0x9
    static let levelNotify: UInt8 = 0xa
    static let describeFastChannel: UInt8 = 0xb
    static let nameGet: UInt8 = 0xc
    static let qosCapabilitySubtypes: UInt8 = 0xd
    static let qosCapabilityAttributes: UInt8 = 0xe
    static let reduceSustainedLevel: UInt8 = 0xf
    static let qosConfigSet: UInt8 = 0x20
    static let qosConfigGet: UInt8 = 0x21
    static let setLimits: UInt32 = 1 << 31
    static let setLevel: UInt32 = 1 << 30
    static let limitsChangeNotifications: UInt32 = 1 << 29
    static let levelChangeNotifications: UInt32 = 1 << 28
    static let fastchannels: UInt32 = 1 << 27
    static let extendedName: UInt32 = 1 << 26
    static let levelIndexing: UInt32 = 1 << 25
    static let asynchronousQoS: UInt32 = 1 << 24
    static let qosOnly: UInt32 = 1 << 23
    static let canReduceSustainedLevel: UInt32 = 1 << 22
    static let autonomousPerformance: UInt32 = 1 << 21
    static let noParent: UInt32 = 0xffff_ffff
    static let qosAsynchronous: UInt32 = 1 << 1
    static let qosResetDomain: UInt32 = 1 << 2
    static let qosResetSiblings: UInt32 = 1 << 3
    static let qosResetPlatform: UInt32 = 1 << 4
  }
  enum PinWire {
    static let attributes: UInt8 = 0x3
    static let listAssociations: UInt8 = 0x4
    static let settingsGet: UInt8 = 0x5
    static let settingsConfigure: UInt8 = 0x6
    static let request: UInt8 = 0x7
    static let release: UInt8 = 0x8
    static let nameGet: UInt8 = 0x9
    static let extendedName: UInt32 = 1 << 31
    static let pin: UInt32 = 0
    static let group: UInt32 = 1
    static let function: UInt32 = 2
    static let noFunction: UInt32 = 0xffff_ffff
    static let allConfigurations: UInt32 = 1 << 18
    static let functionValid: UInt32 = 1 << 10

    static let biasDisable: UInt32 = 2
    static let biasPullUp: UInt32 = 4
    static let biasPullDefault: UInt32 = 5
    static let biasPullDown: UInt32 = 6
    static let driveStrength: UInt32 = 10
    static let inputSchmitt: UInt32 = 15
    static let lowPowerMode: UInt32 = 16
    static let slewRate: UInt32 = 20
  }
  /// A list that comes in pieces (rates, levels): how many values this
  /// piece has, whether they are a range, and how many are left.
  enum Pieces {
    static func count(_ flags: UInt32) -> Int { Int(flags & 0xfff) }
    static func isRange(_ flags: UInt32) -> Bool { flags & 1 << 12 != 0 }
    static func remaining(_ flags: UInt32) -> Int { Int(flags >> 16) }
  }

  /// One protocol the platform implements, with how many resources it has.
  struct Family: Sendable {
    let major: UInt16
    let count: Int
    /// Protocol-wide asynchronous operations the platform can have
    /// outstanding, where its attributes encode such a limit. Zero means
    /// either no asynchronous form or no published limit.
    let maximumPendingAsynchronous: Int

    init(major: UInt16, count: Int, maximumPendingAsynchronous: Int = 0) {
      self.major = major
      self.count = count
      self.maximumPendingAsynchronous = maximumPendingAsynchronous
    }
  }

  /// Pin control has three resource spaces rather than one count: pins,
  /// groups of pins, and the functions a group or pin can be multiplexed to.
  struct PinResources: Sendable {
    let major: UInt16
    let pinCount: Int
    let groupCount: Int
    let functionCount: Int
  }

  struct PinGroupDescription: Equatable, Sendable {
    var name: String
    var pins: [Int]
  }

  struct PinFunctionDescription: Equatable, Sendable {
    var name: String
    var groups: [Int]
  }

  /// The immutable attributes evidence of one voltage domain. It is kept
  /// apart from the public description because choosing the synchronous or
  /// asynchronous level-set form must not depend on walking the level list.
  struct RegulatorWireDescription: Sendable {
    var shortName: [UInt32]
    var extendedName: Bool
    var asynchronousLevelSet: Bool
  }

  /// The immutable attributes evidence of one reset domain. Reset
  /// completion and notification forms are needed independently of the
  /// public name and latency description.
  struct ResetWireDescription: Sendable {
    var shortName: [UInt32]
    var latency: UInt32
    var extendedName: Bool
    var asynchronous: Bool
    var notifications: Bool
  }

  /// One performance domain the platform implements. `indexing` is the
  /// version-4 wire on which levels cross the channel as their index in
  /// the domain's table rather than as the performance level itself.
  struct PerformanceResources: Sendable {
    let major: UInt16
    let minor: UInt16
    let count: Int
    let powerScale: PerformancePowerScale
  }

  /// The control restrictions discovered for one clock. `permissions` is
  /// nil when the wire gives no restriction evidence; the struct itself is
  /// still cached so the absence is not asked for again.
  struct ClockControlEvidence: Sendable {
    var permissions: ClockPermissions?
  }

  /// The immutable wire evidence of one power domain. The transition
  /// forms are the attributes' own evidence; the name is resolved only
  /// when the family asks for it, because turning a domain must never
  /// depend on a long-name answer the channel may be too small to carry.
  /// A domain with neither form bit is one the platform never changes;
  /// turning it is `unsupported` before the platform is asked rather
  /// than a guess at either form.
  struct PowerDomainWireDescription: Equatable, Sendable {
    var shortName: [UInt32]
    var extendedName: Bool
    var synchronous: Bool
    var asynchronous: Bool
    var stateChangeNotifications: Bool
    var stateChangeRequestedNotifications: Bool
    var name: String?
  }

  /// One sibling group's immutable priority-range evidence. The descriptor
  /// is part of the key because boost, throttle and their combined control
  /// are distinct capabilities even when they share a type.
  struct PerformanceQoSMaximumKey: Hashable, Sendable {
    var parent: Int
    var descriptor: UInt32
  }

  struct PerformanceDomainWireDescription: Equatable, Sendable {
    var indexing: Bool
    var canSetLevel: Bool
    var canSetLimits: Bool
    var levelChangeNotifications: Bool
    var limitsChangeNotifications: Bool
    var fastchannels: Bool
    var asynchronousQoS: Bool
    var qosOnly: Bool
    var canReduceSustainedLevel: Bool
    var autonomousPerformance: Bool
    /// Version 4.1's non-indexed zero command when autonomous control is
    /// absent: acceptance that leaves the level unchanged. On the indexed
    /// wire zero is instead an ordinary table-position selector.
    var zeroLevelIsIgnored: Bool
    var qosParent: Int?
    var qosCapabilities: [PerformanceQoSCapabilityDescription]
    var name: String
    var sustainedLevel: UInt32?
    var sustainedFrequencyKilohertz: UInt32?
    var guaranteedLevel: UInt32?
    var levels: [PerformanceLevel]
    /// The indexed wire's translation in both directions: the table
    /// position a level crosses the channel as, and the level a position
    /// means. Both are empty when the wire carries the levels themselves.
    var indicesByLevel: [UInt32: UInt32] = [:]
    var levelsByIndex: [UInt32: UInt32] = [:]
  }

  var channel: SCMIChannel
  /// The platform-to-agent lane used for commands whose protocol form is
  /// asynchronous. Nil means only synchronous commands exist; capability
  /// bits remain discovery evidence and the synchronous form is used.
  var events: SCMIEventChannel?
  /// The composition's mapping surface for platform-described fastchannel
  /// memory. Nil is a synchronous command-only composition.
  let fastChannelMapping: SCMIFastChannelMemoryMapping?
  let identity: SCMIIdentity
  let baseVersion: UInt32
  let clocks: Family?
  let regulators: Family?
  let resets: Family?
  let domains: Family?
  let pinControl: PinResources?
  let performance: PerformanceResources?
  let sensors: Family?
  /// The system-power protocol when the platform has it. It controls one
  /// system rather than numbered resources, so its count is zero.
  let systemPower: Family?
  /// The powercap protocol's domains, when the platform has them.
  let powercap: Family?
  /// The states firmware gives the pin controller, after the device-tree
  /// resource names have been resolved to the platform's numbers. The
  /// protocol itself does not know device-tree state nodes.
  var pinStates: [SCMIResolvedPinControlStateDescription] = []
  /// Protocols the platform lists and then would not describe.
  let unusable: [UInt8]
  /// Clock discovery is immutable for the platform epoch. It is internal
  /// rather than private because notification validation is split into the
  /// resource-notification source file.
  var clockDescriptions: [Int: ClockDescription] = [:]
  /// Immutable per-clock notification capability evidence from the
  /// attributes word, indexed with the description it was discovered with.
  var clockRateChangeNotificationSupport: [Int: Bool] = [:]
  var clockRateChangeRequestedNotificationSupport: [Int: Bool] = [:]
  /// Whether each clock's immutable attributes carry the version-3 extended
  /// configuration bit. The bit means the configuration commands exist, not
  /// necessarily that their duty-cycle type does.
  private var clockExtendedConfigurations: [Int: Bool] = [:]
  private var clockControlEvidence: [Int: ClockControlEvidence] = [:]
  private var regulatorWireDescriptions: [Int: RegulatorWireDescription] = [:]
  private var regulatorDescriptions: [Int: RegulatorDescription] = [:]
  private var resetWireDescriptions: [Int: ResetWireDescription] = [:]
  private var resetDescriptions: [Int: ResetDescription] = [:]
  private var domainDescriptions: [Int: PowerDomainWireDescription] = [:]
  private var pinDescriptions: [Int: PinDescription] = [:]
  private var pinGroupDescriptions: [Int: PinGroupDescription] = [:]
  private var pinFunctionDescriptions: [Int: PinFunctionDescription] = [:]
  /// Performance discovery is immutable for the platform epoch. It is
  /// internal rather than private because notification validation is split
  /// into the resource-notification source file.
  var performanceDescriptions: [Int: PerformanceDomainWireDescription] = [:]
  /// Sibling priority maxima already observed, indexed rather than scanned
  /// so validating one domain never costs the platform's domain count.
  private var performanceQoSPriorityMaximums: [PerformanceQoSMaximumKey: UInt32] = [:]
  /// Fastchannels are immutable transport evidence for the same epoch.
  /// `performanceFastChannelsComplete` distinguishes a domain already found
  /// to have no usable channels from one never described, while keeping the
  /// ordinary command form available in either case.
  private var performanceFastChannelCache: [Int: SCMIPerformanceFastChannels] = [:]
  private var performanceFastChannelsComplete: Set<Int> = []
  /// Lazily discovered per-capability QoS channels. Completion is separate
  /// from the channel because absence is immutable evidence too: an
  /// operation whose key is complete but has no channel keeps its command
  /// form without asking the platform again.
  private var performanceQoSFastChannelCache:
    [SCMIPerformanceQoSFastChannelKey: SCMIFastChannel] = [:]
  private var performanceQoSFastChannelsComplete: Set<SCMIPerformanceQoSFastChannelKey> = []
  /// Powercap fastchannels are the same immutable transport evidence.
  /// Version 2 is per-domain; version 3 additionally keys cap and CAI
  /// discovery by concurrent power limit while MAI and measurements use
  /// the protocol's zero selector.
  var powercapFastChannelCache: [Int: [Int: SCMIPowercapFastChannels]] = [:]
  var powercapFastChannelsComplete: [Int: Set<Int>] = [:]
  /// Sensor discovery is immutable for the platform epoch. It is internal
  /// rather than private because the wire implementation is split into the
  /// sensor source file; only that extension mutates it.
  var sensorDescriptions: [Int: PlatformSensorDescription] = [:]
  var sensorDescriptionsComplete = false
  /// Sensor notification subscriptions this agent successfully made. The
  /// keys are resource numbers, so notification routing does not depend on
  /// the platform's sparse wire identifiers.
  var tripPointNotificationSensors: Set<Int> = []
  var continuousUpdateNotificationSensors: Set<Int> = []
  /// Platform-initiated sensor events not yet taken by the family client.
  /// The bound keeps a nonstop platform from converting its own event rate
  /// into unbounded driver memory; overflow discards whole events and is
  /// reported exactly on the next drain.
  var pendingSensorEvents: [PlatformSensorEvent] = []
  var droppedSensorEvents: UInt64 = 0
  static let maximumPendingSensorEvents = 64
  /// Powercap notification subscriptions this agent successfully made.
  /// The keys are resource numbers, matching the sensor subscription
  /// state; the cap subscription is domain-wide even though each event
  /// names one concurrent power limit.
  var capNotificationPowercapDomains: Set<Int> = []
  var measurementNotificationPowercapDomains: Set<Int> = []
  /// Platform-initiated powercap events not yet taken by the composition.
  /// Their bound is independent of the sensor queue because neither
  /// protocol's evidence may starve the other's behind an event storm.
  var pendingPowercapEvents: [PowercapEvent] = []
  var droppedPowercapEvents: UInt64 = 0
  static let maximumPendingPowercapEvents = 64
  /// Whether this agent successfully subscribed to system-power transition
  /// notifications, and their bounded local queue. The system-power
  /// protocol has one system rather than numbered resources.
  var systemPowerNotificationsEnabled = false
  var pendingSystemPowerEvents: [SCMISystemPowerEvent] = []
  var droppedSystemPowerEvents: UInt64 = 0
  static let maximumPendingSystemPowerEvents = 64
  /// Power-domain and performance notification subscriptions and queues.
  /// As with every resource protocol, keys are family resource numbers,
  /// not the wire identifiers those numbers happen to equal today.
  var stateNotificationPowerDomains: Set<Int> = []
  var stateRequestNotificationPowerDomains: Set<Int> = []
  var pendingPowerDomainEvents: [SCMIPowerDomainEvent] = []
  var droppedPowerDomainEvents: UInt64 = 0
  static let maximumPendingPowerDomainEvents = 64
  var limitsNotificationPerformanceDomains: Set<Int> = []
  var levelNotificationPerformanceDomains: Set<Int> = []
  var pendingPerformanceEvents: [SCMIPerformanceEvent] = []
  var droppedPerformanceEvents: UInt64 = 0
  static let maximumPendingPerformanceEvents = 64
  var rateNotificationClocks: Set<Int> = []
  var rateRequestNotificationClocks: Set<Int> = []
  var pendingClockEvents: [SCMIClockEvent] = []
  var droppedClockEvents: UInt64 = 0
  static let maximumPendingClockEvents = 64
  /// Reset-notification subscriptions and their independent bounded local
  /// queue. Reset events can concern domains a caller never itself resets.
  var notificationResets: Set<Int> = []
  var pendingResetEvents: [SCMIResetEvent] = []
  var droppedResetEvents: UInt64 = 0
  static let maximumPendingResetEvents = 64
  /// Powercap domain evidence is immutable for the platform epoch, asked
  /// for once when first wanted. It is internal rather than private
  /// because the wire implementation is split into the powercap source
  /// file; only that extension mutates it.
  var powercapDescriptions: [Int: PowercapDomainWireDescription] = [:]
  /// Reverse resource-name indexes. Device-tree states name resources by
  /// string while the protocol has no name lookup command, so the first state
  /// that uses a kind enumerates that kind once and later states use the
  /// index. Names are immutable for the lifetime of the discovery.
  private var pinNumbersByName: [String: Int]?
  private var pinGroupNumbersByName: [String: Int]?
  private var pinFunctionNumbersByName: [String: Int]?
  /// Group membership inverted once, the first time a per-pin answer needs
  /// it. Associations are immutable, so later pin operations do not scan.
  private var groupsByPin: [Int: [Int]]?
  /// Firmware handles are lookup keys, not ordering evidence: resolving a
  /// consumer's state is an index lookup rather than a scan of every state.
  private var pinStatesByFirmwareHandle: [UInt32: Int] = [:]
  /// Selected pin-control state by held pin. The manager's family contract
  /// is enforced locally even when a platform has no ownership commands.
  private var pinHolders: [Int: Int] = [:]
  private var selectedPinStates: Set<Int> = []

  /// The protocol version commands after this point comply with. A
  /// platform at the same or an older major is already speaking a wire the
  /// driver knows. One at a newer major is asked to negotiate down to the
  /// newest version implemented here; without that successful negotiation
  /// its possibly incompatible wire is not used.
  private static func negotiatedVersion(
    _ channel: inout SCMIChannel, _ id: UInt8, reported: UInt32, newestMajor: UInt16,
    newestMinor: UInt16 = 0
  ) throws(DriverError) -> UInt32 {
    let major = UInt16(reported >> 16)
    guard major != 0 else { throw .hardware(reported, "the platform's protocol version is zero") }
    guard major > newestMajor else { return reported }
    let version = UInt32(newestMajor) << 16 | UInt32(newestMinor)
    _ = try channel.call(id, Common.negotiate, [version], "negotiating a protocol's version")
    return version
  }

  /// Asks the platform what it is. A platform whose base protocol is not
  /// one this driver knows is `unsupported`.
  init(
    channel: SCMIChannel, events: SCMIEventChannel? = nil,
    fastChannelMapping: SCMIFastChannelMemoryMapping? = nil
  ) throws(DriverError) {
    self.events = events
    self.fastChannelMapping = fastChannelMapping
    var channel = channel
    let base = SCMIProtocolID.base
    let reportedBaseVersion = try channel.call(
      base, Common.version, atLeast: 1, "the base protocol")[0]
    baseVersion = try SCMIPlatform.negotiatedVersion(
      &channel, base, reported: reportedBaseVersion, newestMajor: 2)
    let attributes = try channel.call(base, Common.attributes, atLeast: 1, "the base protocol")[0]
    let listed = Int(attributes & 0xff)
    let vendor = scmiName(
      try channel.call(base, Base.vendor, atLeast: 1, "the vendor's name").prefix(4))
    // A platform need not have a sub-vendor or tell its version; one that
    // is not there is another matter.
    func optional(_ message: UInt8) throws(DriverError) -> [UInt32]? {
      do throws(DriverError) {
        return try channel.call(base, message, atLeast: 1, "an optional answer")
      } catch {
        if error == .deviceRemoved || error == .deviceNotResponding { throw error }
        return nil
      }
    }
    let subVendor = try optional(Base.subVendor).map { scmiName($0.prefix(4)) } ?? ""
    let implementation = try optional(Base.implementationVersion)?[0] ?? 0

    var protocols: [UInt8] = []
    while protocols.count < listed {
      let answer = try channel.call(
        base, Base.listProtocols, [UInt32(protocols.count)], atLeast: 1, "the list of protocols")
      let count = Int(answer[0])
      // Each answer has to bring the list forward, and to hold what it
      // says it holds.
      guard count > 0, count <= listed - protocols.count, answer.count - 1 >= (count + 3) / 4
      else { throw .hardware(answer[0], "the platform's list of protocols does not add up") }
      for index in 0..<count {
        protocols.append(
          UInt8(truncatingIfNeeded: answer[1 + index / 4] >> UInt32(8 * (index % 4))))
      }
    }
    protocols = Array(Set(protocols)).sorted()
    identity = SCMIIdentity(
      vendor: vendor, subVendor: subVendor, implementationVersion: implementation,
      protocols: protocols)

    var unusable: [UInt8] = []
    func family(
      _ id: UInt8, newestMajor: UInt16, asynchronousMaximumMask: UInt32? = nil,
      reservedMask: UInt32 = 0
    ) throws(DriverError) -> Family? {
      guard protocols.contains(id) else { return nil }
      do throws(DriverError) {
        let reported = try channel.call(id, Common.version, atLeast: 1, "a protocol's version")[0]
        let version = try SCMIPlatform.negotiatedVersion(
          &channel, id, reported: reported, newestMajor: newestMajor)
        let attributes = try channel.call(
          id, Common.attributes, atLeast: 1, "a protocol's attributes")[0]
        guard attributes & reservedMask == 0 else {
          throw .hardware(attributes, "a protocol's attributes use reserved bits")
        }
        let maximumPending = asynchronousMaximumMask.map {
          Int((attributes & $0) >> UInt32($0.trailingZeroBitCount))
        } ?? 0
        return Family(
          major: UInt16(version >> 16), count: Int(attributes & 0xffff),
          maximumPendingAsynchronous: maximumPending)
      } catch {
        // A platform that is not there fails the start; one that only will
        // not describe a protocol goes without it.
        if error == .deviceRemoved || error == .deviceNotResponding { throw error }
        unusable.append(id)
        return nil
      }
    }
    clocks = try family(
      SCMIProtocolID.clock, newestMajor: 3, asynchronousMaximumMask: 0x00ff_0000,
      reservedMask: 0xff00_0000)
    regulators = try family(SCMIProtocolID.voltage, newestMajor: 2)
    resets = try family(SCMIProtocolID.reset, newestMajor: 3)
    domains = try family(SCMIProtocolID.powerDomain, newestMajor: 3)
    if protocols.contains(SCMIProtocolID.pinControl) {
      do throws(DriverError) {
        let reported = try channel.call(
          SCMIProtocolID.pinControl, Common.version, atLeast: 1, "a protocol's version")[0]
        let version = try SCMIPlatform.negotiatedVersion(
          &channel, SCMIProtocolID.pinControl, reported: reported, newestMajor: 1)
        let major = UInt16(version >> 16)
        let attributes = try channel.call(
          SCMIProtocolID.pinControl, Common.attributes, atLeast: 2,
          "the pin-control protocol's attributes")
        let pinCount = Int(attributes[0] & 0xffff)
        guard pinCount > 0 else {
          throw .hardware(attributes[0], "the platform describes no pins")
        }
        pinControl = PinResources(
          major: major, pinCount: pinCount,
          groupCount: Int(attributes[0] >> 16), functionCount: Int(attributes[1] & 0xffff))
      } catch {
        if error == .deviceRemoved || error == .deviceNotResponding { throw error }
        if case .hardware = error { throw error }
        unusable.append(SCMIProtocolID.pinControl)
        pinControl = nil
      }
    } else {
      pinControl = nil
    }
    if protocols.contains(SCMIProtocolID.performance) {
      do throws(DriverError) {
        let reported = try channel.call(
          SCMIProtocolID.performance, Common.version, atLeast: 1, "a protocol's version")[0]
        let version = try SCMIPlatform.negotiatedVersion(
          &channel, SCMIProtocolID.performance, reported: reported, newestMajor: 4, newestMinor: 1)
        let major = UInt16(version >> 16)
        let attributes = try channel.call(
          SCMIProtocolID.performance, Common.attributes, atLeast: 1,
          "the performance protocol's attributes")
        let count = Int(attributes[0] & 0xffff)
        guard count > 0 else {
          throw .hardware(attributes[0], "the platform describes no performance domains")
        }
        // The scale is milliwatts or microwatts only while the platform
        // says so (the microwatt bit exists from version 3); otherwise the
        // costs order the levels without measuring anything.
        let flags = attributes[0] >> 16
        let powerScale: PerformancePowerScale
        if flags & 1 != 0 {
          powerScale = .milliwatts
        } else if major >= 3, flags & 2 != 0 {
          powerScale = .microwatts
        } else {
          powerScale = .unitless
        }
        performance = PerformanceResources(
          major: major, minor: UInt16(version & 0xffff), count: count, powerScale: powerScale)
      } catch {
        if error == .deviceRemoved || error == .deviceNotResponding { throw error }
        if case .hardware = error { throw error }
        unusable.append(SCMIProtocolID.performance)
        performance = nil
      }
    } else {
      performance = nil
    }
    sensors = try family(SCMIProtocolID.sensor, newestMajor: 3)
    powercap = try family(SCMIProtocolID.powercap, newestMajor: 3)
    // The system-power protocol controls the one system rather than
    // numbered resources: its attributes answer is reserved, so only the
    // version is evidence.
    if protocols.contains(SCMIProtocolID.systemPower) {
      do throws(DriverError) {
        let reported = try channel.call(
          SCMIProtocolID.systemPower, Common.version, atLeast: 1, "a protocol's version")[0]
        let version = try SCMIPlatform.negotiatedVersion(
          &channel, SCMIProtocolID.systemPower, reported: reported, newestMajor: 2)
        systemPower = Family(major: UInt16(version >> 16), count: 0)
      } catch {
        if error == .deviceRemoved || error == .deviceNotResponding { throw error }
        unusable.append(SCMIProtocolID.systemPower)
        systemPower = nil
      }
    } else {
      systemPower = nil
    }
    self.unusable = unusable
    self.channel = channel
  }

  /// The family's resource `index`, as the platform numbers it.
  func resource(_ family: Family?, _ index: Int, _ kind: String) throws(DriverError)
    -> UInt32
  {
    guard let family else { throw .unsupported("the platform has no " + kind + "s") }
    guard index >= 0, index < family.count else {
      throw .invalidRequest("the platform has no such " + kind)
    }
    return UInt32(index)
  }

  /// A resource's name: the long one when the platform says there is one
  /// and gives it, the sixteen characters of its attributes otherwise.
  mutating func name(
    _ protocolID: UInt8, _ id: UInt32, short: ArraySlice<UInt32>, extended: Bool, command: UInt8,
    extraParameters: [UInt32] = []
  ) throws(DriverError) -> String {
    if extended {
      do throws(DriverError) {
        let answer = try channel.call(
          protocolID, command, [id] + extraParameters, atLeast: 2, "a name")
        let long = scmiName(answer.dropFirst().prefix(16))
        if !long.isEmpty { return long }
      } catch {
        if error == .deviceRemoved || error == .deviceNotResponding { throw error }
      }
    }
    return scmiName(short)
  }

  /// A list the platform gives in pieces: every value of every piece, and
  /// whether they are the three of a range. `width` is how many 32-bit
  /// values one entry takes.
  private mutating func pieces(
    _ protocolID: UInt8, _ command: UInt8, _ id: UInt32, width: Int, _ what: String
  ) throws(DriverError) -> (entries: [ArraySlice<UInt32>], isRange: Bool) {
    var entries: [ArraySlice<UInt32>] = []
    var isRange = false
    // How many entries the platform said were left after the last piece.
    var left: Int?
    while true {
      let answer = try channel.call(
        protocolID, command, [id, UInt32(entries.count)], atLeast: 1, what)
      let flags = answer[0]
      let count = Pieces.count(flags)
      let remaining = Pieces.remaining(flags)
      guard answer.count - 1 >= count * width else {
        throw .hardware(flags, "the platform's answer to " + what + " is short")
      }
      // Each piece has to bring the list forward by what it holds, so the
      // list ends.
      if let left, count == 0 || remaining != left - count {
        throw .hardware(flags, "the platform's " + what + " do not add up")
      }
      if entries.isEmpty { isRange = Pieces.isRange(flags) }
      for index in 0..<count {
        entries.append(answer[(1 + index * width)..<(1 + (index + 1) * width)])
      }
      if remaining == 0 || isRange { break }
      guard count > 0 else { throw .hardware(flags, "the platform's " + what + " never end") }
      left = remaining
    }
    if isRange, entries.count != 3 {
      throw .hardware(UInt32(entries.count), "the platform's " + what + " are not a range")
    }
    return (entries, isRange)
  }

  // MARK: Clocks

  /// The platform's list of parents a clock may be given. The clock
  /// protocol's pagination is not the rates and levels list's: the count
  /// is the low byte and the remainder the high one.
  private mutating func clockPossibleParents(
    _ id: UInt32, clockCount: UInt32
  ) throws(DriverError) -> [Int] {
    var parents: [Int] = []
    var left: Int?
    while true {
      let answer = try channel.call(
        SCMIProtocolID.clock, Clock.possibleParentsGet, [id, UInt32(parents.count)],
        atLeast: 1, "a clock's possible parents")
      let flags = answer[0]
      let count = Int(flags & 0xff)
      let remaining = Int(flags >> 24)
      guard flags & 0x00ff_ff00 == 0 else {
        throw .hardware(flags, "the platform's possible-parent flags are reserved")
      }
      guard answer.count - 1 >= count else {
        throw .hardware(flags, "the platform's answer to a clock's possible parents is short")
      }
      if let left, count == 0 || remaining != left - count {
        throw .hardware(flags, "the platform's possible clock parents do not add up")
      }
      for word in answer[1...].prefix(count) {
        guard word < clockCount else {
          throw .hardware(word, "the platform's possible clock parent is not a clock")
        }
        parents.append(Int(word))
      }
      if remaining == 0 { break }
      guard count > 0 else {
        throw .hardware(flags, "the platform's possible clock parents never end")
      }
      left = remaining
    }
    // The protocol orders the identifiers; a platform that does not is a
    // benign firmware quirk because ordering carries no meaning of its own.
    return parents.sorted()
  }

  /// The control restrictions the platform publishes for a clock, asked
  /// once because they are immutable. A clock without the restricted bit is
  /// deliberately not shown as unrestricted: the specification uses that
  /// state for restrictions that cannot be discovered too.
  private mutating func clockPermissions(
    _ clock: Int, id: UInt32, attributes: UInt32? = nil
  ) throws(DriverError) -> ClockPermissions? {
    if let known = clockControlEvidence[clock] { return known.permissions }
    let wire: UInt32
    if let attributes {
      wire = attributes
    } else {
      wire = try channel.call(
        SCMIProtocolID.clock, Clock.attributes, [id], atLeast: 1, "a clock")[0]
    }
    var permissions: ClockPermissions?
    if clocks!.major >= 3, wire & Clock.restricted != 0 {
      let answer = try channel.call(
        SCMIProtocolID.clock, Clock.permissionsGet, [id], atLeast: 1,
        "a clock's permissions")
      guard answer[0] & ~Clock.permissionMask == 0 else {
        throw .hardware(answer[0], "the platform's clock permissions are reserved")
      }
      permissions = ClockPermissions(
        canSetEnabled: answer[0] & Clock.permissionState != 0,
        canSetRate: answer[0] & Clock.permissionRate != 0,
        canSetParent: answer[0] & Clock.permissionParent != 0)
    }
    clockControlEvidence[clock] = ClockControlEvidence(permissions: permissions)
    return permissions
  }

  mutating func describe(clock: Int) throws(DriverError) -> ClockDescription {
    let id = try resource(clocks, clock, "clock")
    if let known = clockDescriptions[clock] { return known }
    let protocolID = SCMIProtocolID.clock
    let answer = try channel.call(
      protocolID, Clock.attributes, [id], atLeast: clocks!.major >= 2 ? 6 : 5, "a clock")
    if clocks!.major >= 3 {
      guard answer[0] & Clock.attributesReserved == 0 else {
        throw .hardware(answer[0], "the platform's clock attributes are reserved")
      }
    }
    let name = try name(
      protocolID, id, short: answer[1..<5],
      extended: answer[0] & Clock.extendedName != 0 && clocks!.major >= 2, command: Clock.nameGet)
    let (entries, isRange) = try pieces(
      protocolID, Clock.describeRates, id, width: 2, "a clock's rates")
    let values = entries.map { UInt64($0[$0.startIndex]) | UInt64($0[$0.startIndex + 1]) << 32 }
    let rates: ClockRates
    if isRange {
      guard values[0] <= values[1] else {
        throw .hardware(0, "the platform's range of rates ends before it starts")
      }
      rates = .range(lowest: values[0], highest: values[1], step: values[2])
    } else {
      rates = .discrete(Array(Set(values)).sorted())
    }
    clockExtendedConfigurations[clock] =
      answer[0] & Clock.extendedConfiguration != 0 && clocks!.major >= 3
    clockRateChangeNotificationSupport[clock] =
      answer[0] & Clock.rateChangeNotifications != 0 && clocks!.major >= 2
    clockRateChangeRequestedNotificationSupport[clock] =
      answer[0] & Clock.rateChangeRequestedNotifications != 0 && clocks!.major >= 2
    var possibleParents: [Int]?
    if answer[0] & Clock.parentClock != 0, clocks!.major >= 3 {
      possibleParents = try clockPossibleParents(id, clockCount: UInt32(clocks!.count))
    }
    let permissions = try clockPermissions(clock, id: id, attributes: answer[0])
    let enableDelay = clocks!.major >= 2 && answer[5] != 0 ? answer[5] : nil
    let description = ClockDescription(
      name: name, rates: rates, enableDelayMicroseconds: enableDelay,
      possibleParents: possibleParents, permissions: permissions)
    clockDescriptions[clock] = description
    return description
  }

  mutating func isEnabled(clock: Int) throws(DriverError) -> Bool {
    let id = try resource(clocks, clock, "clock")
    let answer = try channel.call(
      SCMIProtocolID.clock, Clock.attributes, [id], atLeast: 1, "a clock")
    return answer[0] & Clock.enabled != 0
  }

  mutating func setEnabled(clock: Int, _ enabled: Bool) throws(DriverError) {
    let id = try resource(clocks, clock, "clock")
    if let permissions = try clockPermissions(clock, id: id), !permissions.canSetEnabled {
      throw .unsupported("the clock's enable state cannot be set")
    }
    // From version 3 the command also carries a vendor's setting, which
    // is left alone.
    let parameters: [UInt32] =
      clocks!.major >= 3 ? [id, enabled ? 1 : 0, 0] : [id, enabled ? 1 : 0]
    _ = try channel.call(
      SCMIProtocolID.clock, Clock.configSet, parameters,
      enabled ? "enabling a clock" : "disabling a clock")
  }

  mutating func rate(clock: Int) throws(DriverError) -> UInt64 {
    let id = try resource(clocks, clock, "clock")
    let answer = try channel.call(
      SCMIProtocolID.clock, Clock.rateGet, [id], atLeast: 2, "a clock's rate")
    return UInt64(answer[0]) | UInt64(answer[1]) << 32
  }

  mutating func setRate(
    clock: Int, hertz: UInt64, rounding: ClockRounding
  ) throws(DriverError) -> UInt64 {
    let id = try resource(clocks, clock, "clock")
    if let permissions = try clockPermissions(clock, id: id), !permissions.canSetRate {
      throw .unsupported("the clock's rate cannot be set")
    }
    let round: UInt32
    switch rounding {
    case .down: round = 0
    case .up: round = 1
    case .closest: round = 2
    }
    let parameters = [
      round << 2, id, UInt32(truncatingIfNeeded: hertz), UInt32(truncatingIfNeeded: hertz >> 32),
    ]
    // The protocol publishes how many asynchronous rate changes it can
    // queue. When it publishes a nonzero capacity and the composition has
    // the agent-directed lane, use that completion rather than blocking the
    // command lane for the transition. The delayed response carries the
    // exact clock and resulting rate, so no follow-up read is needed.
    if clocks!.maximumPendingAsynchronous > 0, let eventChannel = events,
      eventChannel.capacity >= 4
    {
      var asynchronous = parameters
      asynchronous[0] |= 1
      let answer = try callWithDelayedResponse(
        SCMIProtocolID.clock, Clock.rateSet, asynchronous, atLeast: 3,
        "setting a clock's rate")
      guard answer[0] == id else {
        throw .hardware(answer[0], "the platform's clock completion names another clock")
      }
      return UInt64(answer[1]) | UInt64(answer[2]) << 32
    }
    _ = try channel.call(SCMIProtocolID.clock, Clock.rateSet, parameters, "setting a clock's rate")
    return try rate(clock: clock)
  }

  mutating func parent(clock: Int) throws(DriverError) -> Int {
    let id = try resource(clocks, clock, "clock")
    let description = try describe(clock: clock)
    guard let possibleParents = description.possibleParents else {
      throw .unsupported("the platform exposes no parent topology for the clock")
    }
    guard !possibleParents.isEmpty else { throw .unsupported("the clock has no possible parent") }
    let answer = try channel.call(
      SCMIProtocolID.clock, Clock.parentGet, [id], atLeast: 1, "a clock's parent")
    guard answer[0] < UInt32(clocks!.count) else {
      throw .hardware(answer[0], "the platform's clock parent is not a clock")
    }
    let parent = Int(answer[0])
    guard possibleParents.contains(parent) else {
      throw .hardware(answer[0], "the platform's clock parent is not one it describes")
    }
    return parent
  }

  mutating func setParent(clock: Int, parent: Int) throws(DriverError) {
    let id = try resource(clocks, clock, "clock")
    let description = try describe(clock: clock)
    guard let possibleParents = description.possibleParents else {
      throw .unsupported("the platform exposes no parent topology for the clock")
    }
    guard !possibleParents.isEmpty else { throw .unsupported("the clock has no possible parent") }
    if let permissions = try clockPermissions(clock, id: id), !permissions.canSetParent {
      throw .unsupported("the clock's parent cannot be set")
    }
    guard parent >= 0, parent < clocks!.count, possibleParents.contains(parent) else {
      throw .invalidRequest("the clock cannot have that parent")
    }
    _ = try channel.call(
      SCMIProtocolID.clock, Clock.parentSet, [id, UInt32(parent)], "setting a clock's parent")
  }

  mutating func dutyCycle(clock: Int) throws(DriverError) -> UInt32 {
    let id = try resource(clocks, clock, "clock")
    _ = try describe(clock: clock)
    guard clockExtendedConfigurations[clock] == true else {
      throw .unsupported("the clock has no extended configuration")
    }
    let answer: [UInt32]
    do throws(DriverError) {
      answer = try channel.call(
        SCMIProtocolID.clock, Clock.configGet, [id, Clock.dutyCycleType], atLeast: 3,
        "a clock's duty cycle")
    } catch {
      // The type is the only variable part of the request, so refusing the
      // request means this clock has no duty-cycle configuration.
      if case .invalidRequest = error {
        throw .unsupported("the clock has no duty-cycle configuration")
      }
      throw error
    }
    guard answer[0] == 0 else {
      throw .hardware(answer[0], "the platform's duty-cycle attributes are reserved")
    }
    guard answer[1] & ~Clock.enabled == 0 else {
      throw .hardware(answer[1], "the platform's clock configuration is reserved")
    }
    guard answer[2] <= 100 else {
      throw .hardware(answer[2], "the platform's clock duty cycle is not a percentage")
    }
    return answer[2]
  }

  mutating func setDutyCycle(clock: Int, percent: UInt32) throws(DriverError) {
    let id = try resource(clocks, clock, "clock")
    guard percent <= 100 else { throw .invalidRequest("a duty cycle is a percentage") }
    _ = try describe(clock: clock)
    guard clockExtendedConfigurations[clock] == true else {
      throw .unsupported("the clock has no extended configuration")
    }
    do throws(DriverError) {
      _ = try channel.call(
        SCMIProtocolID.clock, Clock.configSet,
        [id, Clock.dutyCycleType << 16 | Clock.unchanged, percent], "setting a clock's duty cycle")
    } catch {
      // Every integer percentage is a valid value for the protocol's duty
      // type, so refusing one means the clock has no such configuration.
      if case .invalidRequest = error {
        throw .unsupported("the clock has no duty-cycle configuration")
      }
      throw error
    }
  }

  // MARK: Regulators

  /// The regulator attributes that determine the level-set form. They are
  /// immutable platform evidence and are asked for once even when the
  /// caller never asks for the regulator's public description.
  mutating func regulatorWireDescription(
    regulator: Int
  ) throws(DriverError) -> RegulatorWireDescription {
    let id = try resource(regulators, regulator, "regulator")
    if let known = regulatorWireDescriptions[regulator] { return known }
    let answer = try channel.call(
      SCMIProtocolID.voltage, Voltage.attributes, [id], atLeast: 5, "a regulator")
    let description = RegulatorWireDescription(
      shortName: Array(answer[1..<5]),
      extendedName: answer[0] & Voltage.extendedName != 0 && regulators!.major >= 2,
      asynchronousLevelSet: answer[0] & Voltage.asynchronousLevelSet != 0 && regulators!.major >= 2)
    regulatorWireDescriptions[regulator] = description
    return description
  }

  mutating func describe(regulator: Int) throws(DriverError) -> RegulatorDescription {
    let id = try resource(regulators, regulator, "regulator")
    if let known = regulatorDescriptions[regulator] { return known }
    let protocolID = SCMIProtocolID.voltage
    let wire = try regulatorWireDescription(regulator: regulator)
    let name = try name(
      protocolID, id, short: wire.shortName[...],
      extended: wire.extendedName, command: Voltage.nameGet)
    let (entries, isRange) = try pieces(
      protocolID, Voltage.describeLevels, id, width: 1, "a regulator's levels")
    let values = entries.map { Int64(Int32(bitPattern: $0[$0.startIndex])) }
    let levels: RegulatorLevels
    if isRange {
      guard values[0] <= values[1], values[2] >= 0 else {
        throw .hardware(0, "the platform's range of levels ends before it starts")
      }
      levels = .range(lowest: values[0], highest: values[1], step: values[2])
    } else {
      levels = .discrete(Array(Set(values)).sorted())
    }
    let description = RegulatorDescription(name: name, levels: levels)
    regulatorDescriptions[regulator] = description
    return description
  }

  mutating func isEnabled(regulator: Int) throws(DriverError) -> Bool {
    let id = try resource(regulators, regulator, "regulator")
    let answer = try channel.call(
      SCMIProtocolID.voltage, Voltage.configGet, [id], atLeast: 1, "a regulator's state")
    // Anything but off supplies, a vendor's modes included.
    return answer[0] & Voltage.mode != Voltage.off
  }

  mutating func setEnabled(regulator: Int, _ enabled: Bool) throws(DriverError) {
    let id = try resource(regulators, regulator, "regulator")
    _ = try channel.call(
      SCMIProtocolID.voltage, Voltage.configSet, [id, enabled ? Voltage.on : Voltage.off],
      enabled ? "enabling a regulator" : "disabling a regulator")
  }

  mutating func voltage(regulator: Int) throws(DriverError) -> Int64 {
    let id = try resource(regulators, regulator, "regulator")
    let answer = try channel.call(
      SCMIProtocolID.voltage, Voltage.levelGet, [id], atLeast: 1, "a regulator's level")
    return Int64(Int32(bitPattern: answer[0]))
  }

  mutating func setVoltage(regulator: Int, microvolts: Int64) throws(DriverError) {
    let id = try resource(regulators, regulator, "regulator")
    guard let level = Int32(exactly: microvolts) else {
      throw .invalidRequest("no regulator of the platform reaches that level")
    }
    let wire = try regulatorWireDescription(regulator: regulator)
    let word = UInt32(bitPattern: level)
    // Version 2's asynchronous level set completes with the domain and
    // level on the agent-directed lane. The response is three payload
    // words including its status; without that room only the synchronous
    // form can prove completion.
    if wire.asynchronousLevelSet, let eventChannel = events, eventChannel.capacity >= 3 {
      let completion = try callWithDelayedResponse(
        SCMIProtocolID.voltage, Voltage.levelSet, [id, 1, word], atLeast: 2,
        "setting a regulator's level")
      guard completion.count == 2, completion[0] == id, completion[1] == word else {
        throw .hardware(
          completion.first ?? UInt32(completion.count),
          "the platform's regulator completion names another domain or level")
      }
      return
    }
    _ = try channel.call(
      SCMIProtocolID.voltage, Voltage.levelSet, [id, 0, word], "setting a regulator's level")
  }

  // MARK: Resets

  /// The reset attributes that determine completion and notification
  /// forms. They are immutable platform evidence and are asked for once
  /// even when the caller never asks for the public description.
  mutating func resetWireDescription(reset: Int) throws(DriverError) -> ResetWireDescription {
    let id = try resource(resets, reset, "reset")
    if let known = resetWireDescriptions[reset] { return known }
    let answer = try channel.call(
      SCMIProtocolID.reset, Reset.attributes, [id], atLeast: 6, "a reset")
    let description = ResetWireDescription(
      shortName: Array(answer[2..<6]), latency: answer[1],
      extendedName: answer[0] & Reset.extendedName != 0 && resets!.major >= 3,
      asynchronous: answer[0] & Reset.asynchronous != 0,
      notifications: answer[0] & Reset.notifications != 0)
    resetWireDescriptions[reset] = description
    return description
  }

  mutating func describe(reset: Int) throws(DriverError) -> ResetDescription {
    let id = try resource(resets, reset, "reset")
    if let known = resetDescriptions[reset] { return known }
    let wire = try resetWireDescription(reset: reset)
    let name = try name(
      SCMIProtocolID.reset, id, short: wire.shortName[...],
      extended: wire.extendedName, command: Reset.nameGet)
    let description = ResetDescription(
      name: name, latencyMicroseconds: wire.latency == Reset.noLatency ? nil : wire.latency)
    resetDescriptions[reset] = description
    return description
  }

  mutating func setAsserted(reset: Int, _ asserted: Bool) throws(DriverError) {
    let id = try resource(resets, reset, "reset")
    _ = try channel.call(
      SCMIProtocolID.reset, Reset.reset, [id, asserted ? Reset.assert : 0, 0],
      asserted ? "asserting a reset" : "letting a reset go")
  }

  mutating func pulse(reset: Int) throws(DriverError) {
    let id = try resource(resets, reset, "reset")
    let wire = try resetWireDescription(reset: reset)
    // The asynchronous form exists only for an autonomous reset. Its
    // completion is the domain word of RESET_COMPLETE; two payload words
    // including the status must fit the event area.
    if wire.asynchronous, let eventChannel = events, eventChannel.capacity >= 2 {
      let completion = try callWithDelayedResponse(
        SCMIProtocolID.reset, Reset.reset,
        [id, Reset.autonomous | Reset.asynchronousReset, 0], atLeast: 1, "a reset")
      guard completion.count == 1, completion[0] == id else {
        throw .hardware(
          completion.first ?? UInt32(completion.count),
          "the platform's reset completion names another domain")
      }
      return
    }
    _ = try channel.call(
      SCMIProtocolID.reset, Reset.reset, [id, Reset.autonomous, 0], "a reset")
  }

  // MARK: Power domains

  /// The domain's immutable attributes evidence, asked for once: the
  /// transition forms the platform implements for it, with the short
  /// name and extended-name bit kept for the family's description.
  mutating func powerDomainWireDescription(
    domain: Int
  ) throws(DriverError) -> PowerDomainWireDescription {
    let id = try resource(domains, domain, "power domain")
    if let known = domainDescriptions[domain] { return known }
    let answer = try channel.call(
      SCMIProtocolID.powerDomain, Power.attributes, [id], atLeast: 5, "a power domain")
    let description = PowerDomainWireDescription(
      shortName: Array(answer[1..<5]),
      extendedName: answer[0] & Power.extendedName != 0 && domains!.major >= 3,
      synchronous: answer[0] & Power.synchronousTransitions != 0,
      asynchronous: answer[0] & Power.asynchronousTransitions != 0,
      stateChangeNotifications: answer[0] & Power.stateChangeNotifications != 0,
      stateChangeRequestedNotifications: answer[0] & Power.stateChangeRequestedNotifications != 0,
      name: nil)
    domainDescriptions[domain] = description
    return description
  }

  mutating func describe(domain: Int) throws(DriverError) -> PowerDomainDescription {
    let id = try resource(domains, domain, "power domain")
    var wire = try powerDomainWireDescription(domain: domain)
    if let name = wire.name { return PowerDomainDescription(name: name) }
    let name = try name(
      SCMIProtocolID.powerDomain, id, short: wire.shortName[...],
      extended: wire.extendedName, command: Power.nameGet)
    wire.name = name
    domainDescriptions[domain] = wire
    return PowerDomainDescription(name: name)
  }

  mutating func state(domain: Int) throws(DriverError) -> PowerDomainState {
    let id = try resource(domains, domain, "power domain")
    let state = try channel.call(
      SCMIProtocolID.powerDomain, Power.stateGet, [id], atLeast: 1, "a power domain's state")[0]
    return try Self.powerDomainState(wire: state)
  }

  /// Routes one platform notification to the protocol implementation that
  /// subscribed to it. False means no current subscription claims it; the
  /// caller counts that as unexpected evidence. Malformed evidence of a
  /// claimed protocol is terminal for the observer, never silently treated
  /// as another protocol's traffic.
  mutating func acceptPlatformNotification(_ event: SCMIEventMessage) throws(DriverError) -> Bool {
    if try acceptSensorNotification(event) { return true }
    if try acceptPowercapNotification(event) { return true }
    if try acceptSystemPowerNotification(event) { return true }
    if try acceptPowerDomainNotification(event) { return true }
    if try acceptPerformanceNotification(event) { return true }
    if try acceptClockNotification(event) { return true }
    return try acceptResetNotification(event)
  }

  /// Runs one asynchronous command whose completion is a delayed response
  /// on the agent-directed lane. Notifications interleaved with the wait
  /// remain evidence in their own right and are routed before the command's
  /// outcome surfaces, exactly as in a delayed sensor read.
  mutating func callWithDelayedResponse(
    _ protocolID: UInt8, _ message: UInt8, _ parameters: [UInt32], atLeast: Int, _ what: String
  ) throws(DriverError) -> [UInt32] {
    guard var eventChannel = events else {
      throw .unsupported("the platform interface has no event lane for a delayed response")
    }
    var notifications: [SCMIEventMessage] = []
    var commandError: DriverError?
    var answer: [UInt32] = []
    do throws(DriverError) {
      answer = try channel.callWithDelayedResponse(
        protocolID, message, parameters, events: &eventChannel,
        notification: { notifications.append($0) }, atLeast: atLeast, what)
    } catch {
      commandError = error
    }
    events = eventChannel
    var notificationError: DriverError?
    for event in notifications {
      do throws(DriverError) {
        if try !acceptPlatformNotification(event) { channel.noteUnexpectedEvent() }
      } catch {
        if notificationError == nil { notificationError = error }
      }
    }
    if let notificationError { throw notificationError }
    if let commandError { throw commandError }
    return answer
  }

  /// Turns the domain on or off; it is in that state when this returns.
  /// A domain the platform changes before it answers uses the synchronous
  /// form, as before. One the platform only finishes after answering is
  /// the protocol's asynchronous form: the state-set command's flag bit,
  /// bare acceptance as the immediate answer, and the delayed response of
  /// the same token as the completion evidence. Without the agent-directed
  /// lane that completion cannot exist, so the domain stays `unsupported`
  /// rather than being promised early.
  mutating func setOn(domain: Int, _ on: Bool) throws(DriverError) {
    let id = try resource(domains, domain, "power domain")
    let wire = try powerDomainWireDescription(domain: domain)
    let state = on ? UInt32(0) : Power.off
    let what = on ? "turning a power domain on" : "turning a power domain off"
    if wire.synchronous {
      // Flags zero: the platform answers when the domain is in the state.
      _ = try channel.call(
        SCMIProtocolID.powerDomain, Power.stateSet, [0, id, state], what)
      return
    }
    guard wire.asynchronous else {
      throw .unsupported("the platform never changes the power domain")
    }
    guard events != nil else {
      throw .unsupported("the platform only changes the power domain after answering")
    }
    _ = try callWithDelayedResponse(
      SCMIProtocolID.powerDomain, Power.stateSet, [Power.asynchronousSet, id, state], atLeast: 0,
      what)
  }

  // MARK: Performance domains

  func performanceResource(_ domain: Int) throws(DriverError) -> UInt32 {
    guard let performance else {
      throw .unsupported("the platform has no performance domains")
    }
    guard domain >= 0, domain < performance.count else {
      throw .invalidRequest("the platform has no such performance domain")
    }
    return UInt32(domain)
  }

  /// The domain's immutable evidence: its levels as the platform numbers
  /// them, with the indexed wire's translation tables when the protocol
  /// carries positions rather than levels. Every level list the platform
  /// gives is sorted lowest first and checked before it is kept: a level
  /// the list repeats is a benign firmware quirk only while both copies
  /// say the same thing.
  mutating func performanceWireDescription(
    _ domain: Int
  ) throws(DriverError) -> PerformanceDomainWireDescription {
    if let known = performanceDescriptions[domain] { return known }
    let id = try performanceResource(domain)
    let protocolID = SCMIProtocolID.performance
    guard let performance else { throw .unsupported("the platform has no performance domains") }
    let qosWire =
      performance.major > 4 || performance.major == 4 && performance.minor >= 1
    let attributeWords = qosWire ? 11 : 8
    let answer = try channel.call(
      protocolID, Performance.domainAttributes, [id], atLeast: attributeWords,
      "a performance domain")
    guard answer.count == attributeWords else {
      throw .hardware(UInt32(answer.count), "the platform's performance attributes are not exact")
    }
    let attributes = answer[0]
    // Through version 4.1 bits 31 through 21 are the domain's feature
    // evidence; the remainder is reserved. Version 4.0 stops at indexing.
    let featureMask: UInt32 = qosWire ? 0xffe0_0000 : 0xfe00_0000
    guard attributes & ~featureMask == 0 else {
      throw .hardware(attributes, "the platform's performance attributes use reserved bits")
    }
    let indexing = attributes & Performance.levelIndexing != 0 && performance.major >= 4
    let qosOnly = attributes & Performance.qosOnly != 0 && qosWire
    if qosOnly {
      guard attributes & (Performance.setLimits | Performance.setLevel
        | Performance.limitsChangeNotifications | Performance.levelChangeNotifications
        | Performance.canReduceSustainedLevel) == 0
      else {
        throw .hardware(attributes, "a QoS-only performance domain claims pace operations")
      }
    }
    guard answer[1] & 0xfff0_0000 == 0 else {
      throw .hardware(answer[1], "the platform's performance rate limit uses reserved bits")
    }
    let parentWord = qosWire ? answer[10] : Performance.noParent
    // The topology word is valid only for QoS capabilities; when the type
    // bitmap is empty the specification explicitly lets the agent ignore it.
    guard !qosWire || answer[9] == 0 || parentWord == Performance.noParent
      || parentWord < UInt32(performance.count)
    else {
      throw .hardware(parentWord, "the platform's QoS parent is not a performance domain")
    }

    // From version 4 the levels' answer carries two more words an entry:
    // the pace's indicative frequency and the table position the indexed
    // wire knows it by. A QoS-only domain has no level table to ask for.
    let width = performance.major >= 4 ? 5 : 3
    var entries: [ArraySlice<UInt32>] = []
    if !qosOnly {
      let described = try pieces(
        protocolID, Performance.describeLevels, id, width: width,
        "a performance domain's levels")
      guard !described.isRange, !described.entries.isEmpty else {
        throw .hardware(
          UInt32(described.entries.count), "the platform's performance levels are not a table")
      }
      entries = described.entries
    }
    var levels: [PerformanceLevel] = []
    var indicesByLevel: [UInt32: UInt32] = [:]
    var levelsByIndex: [UInt32: UInt32] = [:]
    for entry in entries {
      let base = entry.startIndex
      let value = entry[base]
      let power = entry[base + 1]
      let latency = entry[base + 2] & 0xffff
      let frequency = width == 5 ? entry[base + 3] : nil
      let index = width == 5 ? entry[base + 4] : nil
      if let earlier = levels.firstIndex(where: { $0.level == value }) {
        let known = levels[earlier]
        guard known.powerCost == power, known.transitionLatencyMicroseconds == latency else {
          throw .hardware(value, "the platform's performance levels disagree about one level")
        }
        continue
      }
      levels.append(
        PerformanceLevel(
          level: value, powerCost: power, transitionLatencyMicroseconds: latency,
          indicativeFrequencyKilohertz: frequency))
      if indexing, let index {
        guard levelsByIndex[index] == nil else {
          throw .hardware(index, "the platform gives two performance levels one index")
        }
        indicesByLevel[value] = index
        levelsByIndex[index] = value
      }
    }
    levels.sort { $0.level < $1.level }
    // A published guaranteed pace is bounded by the domain's own table
    // and sustained ceiling. Zero is the specification's absence value,
    // not evidence of a zero-performance guarantee.
    if qosWire, answer[8] != 0, let lowest = levels.first?.level {
      guard answer[8] >= lowest else {
        throw .hardware(answer[8], "the platform's guaranteed performance is below every level")
      }
      if answer[3] != 0 {
        guard answer[8] <= answer[3] else {
          throw .hardware(
            answer[8], "the platform's guaranteed performance exceeds its sustained pace")
        }
      }
    }
    let name = try name(
      protocolID, id, short: answer[4..<8],
      extended: attributes & Performance.extendedName != 0 && performance.major >= 3,
      command: Performance.nameGet)

    // Version 4.1's QoS inventory is immutable evidence: each advertised
    // type is asked for its subtypes once, each advertised subtype for its
    // attribute and name once, and the exact tuples are then kept with the
    // domain. Bits four through seven of the architected type range and
    // three through seven of its subtype range are reserved, while every
    // OEM-range bit is a platform-defined identity.
    var qosCapabilities: [PerformanceQoSCapabilityDescription] = []
    if qosWire {
      let typeMap = answer[9]
      guard typeMap & ~UInt32(0x00ff_000f) == 0 else {
        throw .hardware(typeMap, "the platform's QoS type bitmap uses reserved bits")
      }

      func architectedSubtype(
        _ type: PerformanceQoSType, _ bit: UInt8
      ) -> PerformanceQoSSubtype? {
        switch type {
        case .relativePriority, .proportionalPriority:
          switch bit {
          case 0: return .boost
          case 1: return .throttle
          case 2: return .boostAndThrottle
          default: return nil
          }
        case .efficiencyDefinedPerformance:
          return bit == 0 ? .efficiencyDefinedPerformance8Bit : nil
        case .operationalMode, .oem(_):
          return nil
        }
      }

      for typeBit in 0..<8 {
        for oemType in [false, true] {
          guard typeMap & UInt32(1) << UInt32(oemType ? 16 + typeBit : typeBit) != 0 else {
            continue
          }
          let type: PerformanceQoSType
          if oemType {
            type = .oem(UInt8(typeBit))
          } else {
            switch typeBit {
            case 0: type = .relativePriority
            case 1: type = .proportionalPriority
            case 2: type = .efficiencyDefinedPerformance
            default: type = .operationalMode
            }
          }
          let typeRequest = UInt32(oemType ? 1 << 15 : 0) | UInt32(1) << UInt32(typeBit)
          let subtypeAnswer = try channel.call(
            protocolID, Performance.qosCapabilitySubtypes, [id, typeRequest], atLeast: 1,
            "a QoS capability's subtypes")
          guard subtypeAnswer.count == 1 else {
            throw .hardware(
              UInt32(subtypeAnswer.count), "the platform's QoS subtype answer is not exact")
          }
          let subtypeMap = subtypeAnswer[0]
          guard subtypeMap & ~UInt32(0x00ff_0007) == 0 else {
            throw .hardware(subtypeMap, "the platform's QoS subtype bitmap uses reserved bits")
          }
          var subtypes: [PerformanceQoSSubtype] = []
          for subtypeBit in 0..<8 {
            if subtypeMap & UInt32(1) << UInt32(subtypeBit) != 0 {
              guard let subtype = architectedSubtype(type, UInt8(subtypeBit)) else {
                throw .hardware(subtypeMap, "the platform's QoS subtype does not fit its type")
              }
              subtypes.append(subtype)
            }
            if subtypeMap & UInt32(1) << UInt32(16 + subtypeBit) != 0 {
              subtypes.append(.oem(UInt8(subtypeBit)))
            }
          }
          if subtypes.isEmpty { subtypes.append(.none) }
          for subtype in subtypes {
            guard let capability = PerformanceQoSCapability(type: type, subtype: subtype) else {
              throw .hardware(subtypeMap, "the platform's QoS capability is malformed")
            }
            let capabilityAnswer = try channel.call(
              protocolID, Performance.qosCapabilityAttributes, [id, capability.descriptor],
              atLeast: 5, "a QoS capability's attributes")
            guard capabilityAnswer.count == 5 else {
              throw .hardware(
                UInt32(capabilityAnswer.count), "the platform's QoS attribute answer is not exact")
            }
            let attribute = capabilityAnswer[0]
            if capability.subtype == .efficiencyDefinedPerformance8Bit, attribute != 255 {
              throw .hardware(
                attribute, "an 8-bit efficiency-defined-performance ceiling is not 255")
            }
            qosCapabilities.append(
              PerformanceQoSCapabilityDescription(
                capability: capability, attribute: attribute,
                name: scmiName(capabilityAnswer[1..<5])))
          }
        }
      }
    }

    // Priority ranges are topology evidence too: the specification requires
    // one maximum across sibling domains. The first observed sibling seeds
    // the indexed evidence and every later one is held to it, so validation
    // is proportional to this domain's own control inventory rather than to
    // the number of domains already discovered.
    if qosWire, answer[9] != 0, parentWord != Performance.noParent {
      let parent = Int(parentWord)
      for control in qosCapabilities {
        switch control.capability.type {
        case .relativePriority, .proportionalPriority:
          let key = PerformanceQoSMaximumKey(
            parent: parent, descriptor: control.capability.descriptor)
          if let siblingMaximum = performanceQoSPriorityMaximums[key] {
            guard siblingMaximum == control.attribute else {
              throw .hardware(
                control.attribute,
                "sibling performance domains disagree about a QoS priority maximum")
            }
          } else {
            performanceQoSPriorityMaximums[key] = control.attribute
          }
        case .efficiencyDefinedPerformance, .operationalMode, .oem(_):
          continue
        }
      }
    }

    // The sustained pace is evidence only when both of its halves are:
    // the frequency of level zero is nothing, as is a level without one.
    let description = PerformanceDomainWireDescription(
      indexing: indexing, canSetLevel: attributes & Performance.setLevel != 0,
      canSetLimits: attributes & Performance.setLimits != 0,
      levelChangeNotifications: attributes & Performance.levelChangeNotifications != 0,
      limitsChangeNotifications: attributes & Performance.limitsChangeNotifications != 0,
      fastchannels: attributes & Performance.fastchannels != 0,
      asynchronousQoS: attributes & Performance.asynchronousQoS != 0 && qosWire,
      qosOnly: qosOnly,
      canReduceSustainedLevel: attributes & Performance.canReduceSustainedLevel != 0 && qosWire,
      autonomousPerformance: attributes & Performance.autonomousPerformance != 0 && qosWire,
      zeroLevelIsIgnored:
        qosWire && !indexing && attributes & Performance.autonomousPerformance == 0,
      qosParent:
        qosWire && answer[9] != 0 && parentWord != Performance.noParent ? Int(parentWord) : nil,
      qosCapabilities: qosCapabilities, name: name,
      sustainedLevel: answer[3] == 0 ? nil : answer[3],
      sustainedFrequencyKilohertz: answer[2] == 0 ? nil : answer[2],
      guaranteedLevel: qosWire && answer[8] != 0 ? answer[8] : nil, levels: levels,
      indicesByLevel: indicesByLevel, levelsByIndex: levelsByIndex)
    performanceDescriptions[domain] = description
    return description
  }

  mutating func describePerformance(domain: Int) throws(DriverError)
    -> PerformanceDomainDescription
  {
    _ = try performanceResource(domain)
    let wire = try performanceWireDescription(domain)
    return PerformanceDomainDescription(
      name: wire.name, levels: wire.levels, sustainedPerformanceLevel: wire.sustainedLevel,
      sustainedFrequencyKilohertz: wire.sustainedFrequencyKilohertz,
      guaranteedPerformanceLevel: wire.guaranteedLevel, qosCapabilities: wire.qosCapabilities,
      qosParent: wire.qosParent, qosOnly: wire.qosOnly,
      autonomousPerformance: wire.autonomousPerformance,
      canReduceSustainedPerformance: wire.canReduceSustainedLevel)
  }

  /// The wire selector of a level the domain's table holds: the level
  /// itself, or its table position on the indexed wire. Anything else is
  /// refused before the platform is asked.
  private mutating func performanceWireSelector(
    _ domain: Int, level: UInt32, levelSet: Bool = false
  ) throws(DriverError) -> UInt32 {
    let description = try performanceWireDescription(domain)
    if levelSet, level == 0, !description.indexing,
      description.autonomousPerformance || description.zeroLevelIsIgnored
    { return 0 }
    guard description.levels.contains(where: { $0.level == level }) else {
      throw .invalidRequest("the performance domain has no such level")
    }
    if description.indexing {
      guard let index = description.indicesByLevel[level] else {
        throw .hardware(level, "the platform's performance level has no index")
      }
      return index
    }
    return level
  }

  /// Describes and maps the domain's performance fastchannels once. Every
  /// operation keeps its command form independently: a message without
  /// fastchannel evidence, memory this composition cannot map or an optional
  /// description the platform refuses simply leaves that operation's channel
  /// nil. Successful contradictory descriptions remain hardware evidence.
  mutating func performanceFastChannels(
    domain: Int
  ) throws(DriverError) -> SCMIPerformanceFastChannels {
    if performanceFastChannelsComplete.contains(domain) {
      return performanceFastChannelCache[domain] ?? SCMIPerformanceFastChannels()
    }
    var channels = SCMIPerformanceFastChannels()
    let id = try performanceResource(domain)
    guard let performance, let mapping = fastChannelMapping,
      try performanceWireDescription(domain).fastchannels
    else {
      performanceFastChannelCache[domain] = channels
      performanceFastChannelsComplete.insert(domain)
      return channels
    }
    // The capability selector arrives in performance protocol 4.1. The
    // operational level/limits messages have no QoS capability, so their
    // selector is exactly zero where that word exists. Version 4.0
    // already has indexing and fastchannels but still uses
    // the two-word describe request.
    let capability: UInt32? =
      performance.major > 4 || performance.major == 4 && performance.minor >= 1 ? 0 : nil
    channels.levelGet = try describeFastChannel(
      protocolID: SCMIProtocolID.performance,
      describeMessage: Performance.describeFastChannel, domain: id,
      message: Performance.levelGet, selector: capability, expectedBytes: 4, mapping: mapping,
      allowsDoorbell: false, what: "a performance level-get fastchannel")
    channels.limitsGet = try describeFastChannel(
      protocolID: SCMIProtocolID.performance,
      describeMessage: Performance.describeFastChannel, domain: id,
      message: Performance.limitsGet, selector: capability, expectedBytes: 8, mapping: mapping,
      allowsDoorbell: false, what: "a performance limits-get fastchannel")
    if try performanceWireDescription(domain).canSetLevel {
      channels.levelSet = try describeFastChannel(
        protocolID: SCMIProtocolID.performance,
        describeMessage: Performance.describeFastChannel, domain: id,
        message: Performance.levelSet, selector: capability, expectedBytes: 4, mapping: mapping,
        allowsDoorbell: true, what: "a performance level-set fastchannel")
    }
    if try performanceWireDescription(domain).canSetLimits {
      channels.limitsSet = try describeFastChannel(
        protocolID: SCMIProtocolID.performance,
        describeMessage: Performance.describeFastChannel, domain: id,
        message: Performance.limitsSet, selector: capability, expectedBytes: 8, mapping: mapping,
        allowsDoorbell: true, what: "a performance limits-set fastchannel")
    }
    if try performanceWireDescription(domain).canReduceSustainedLevel {
      channels.sustainedLevelReduce = try describeFastChannel(
        protocolID: SCMIProtocolID.performance,
        describeMessage: Performance.describeFastChannel, domain: id,
        message: Performance.reduceSustainedLevel, selector: capability, expectedBytes: 4,
        mapping: mapping, allowsDoorbell: true,
        what: "a performance sustained-reduction fastchannel")
    }
    performanceFastChannelCache[domain] = channels
    performanceFastChannelsComplete.insert(domain)
    return channels
  }

  /// The immutable fastchannel for one exact QoS capability and operation,
  /// or nil when the platform keeps that operation in command form.
  /// Version 4.1 makes the capability descriptor part of discovery: two
  /// controls of one domain and message do not share a channel. EDP8 is
  /// the protocol's one byte-wide payload; every other QoS value is one
  /// thirty-two-bit word.
  private mutating func performanceQoSFastChannel(
    domain: Int, capability: PerformanceQoSCapability, message: UInt8, oneByte: Bool,
    what: String
  ) throws(DriverError) -> SCMIFastChannel? {
    let key = SCMIPerformanceQoSFastChannelKey(
      domain: domain, descriptor: capability.descriptor, message: message)
    if performanceQoSFastChannelsComplete.contains(key) {
      return performanceQoSFastChannelCache[key]
    }
    guard let performance, let mapping = fastChannelMapping,
      performance.major > 4 || performance.major == 4 && performance.minor >= 1,
      try performanceWireDescription(domain).fastchannels
    else {
      performanceQoSFastChannelsComplete.insert(key)
      return nil
    }
    let channel = try describeFastChannel(
      protocolID: SCMIProtocolID.performance,
      describeMessage: Performance.describeFastChannel,
      domain: try performanceResource(domain), message: message,
      selector: capability.descriptor, expectedBytes: oneByte ? 1 : 4, mapping: mapping,
      allowsDoorbell: true, alignment: oneByte ? 1 : 4, what: what)
    if let channel { performanceQoSFastChannelCache[key] = channel }
    performanceQoSFastChannelsComplete.insert(key)
    return channel
  }

  func performanceLevel(wire selector: UInt32, in description: PerformanceDomainWireDescription)
    throws(DriverError) -> UInt32
  {
    guard description.indexing else { return selector }
    guard let level = description.levelsByIndex[selector] else {
      throw .hardware(selector, "the platform answers with an unindexed performance level")
    }
    return level
  }

  mutating func performanceLevel(domain: Int) throws(DriverError) -> UInt32 {
    let id = try performanceResource(domain)
    let wire = try performanceWireDescription(domain)
    guard !wire.qosOnly else { throw .unsupported("a QoS-only performance domain has no level") }
    let selector: UInt32
    if let fastchannel = try performanceFastChannels(domain: domain).levelGet {
      selector = try fastchannel.loadWord(0)
    } else {
      let answer = try channel.call(
        SCMIProtocolID.performance, Performance.levelGet, [id], atLeast: 1,
        "a performance domain's level")
      guard answer.count == 1 else {
        throw .hardware(
          UInt32(answer.count), "the platform's performance level answer is not exact")
      }
      selector = answer[0]
    }
    return try performanceLevel(wire: selector, in: wire)
  }

  mutating func setPerformanceLevel(domain: Int, level: UInt32) throws(DriverError) {
    let id = try performanceResource(domain)
    let wire = try performanceWireDescription(domain)
    guard !wire.qosOnly, wire.canSetLevel else {
      throw .unsupported("the performance domain's level cannot be set")
    }
    let selector = try performanceWireSelector(domain, level: level, levelSet: true)
    if let fastchannel = try performanceFastChannels(domain: domain).levelSet {
      try fastchannel.storeWord(0, selector)
      try fastchannel.ringDoorbell()
    } else {
      let answer = try channel.call(
        SCMIProtocolID.performance, Performance.levelSet, [id, selector],
        "setting a performance domain's level")
      guard answer.isEmpty else {
        throw .hardware(
          UInt32(answer.count), "the platform's performance level-set answer has unexpected values")
      }
    }
  }

  /// Reads the effective limits. Platforms can publish zero as their
  /// initial no-limit evidence, while the family's nil means the same
  /// effective range as the table's own ends: a boundary value is
  /// canonically no limit because it excludes nothing.
  mutating func performanceLimits(domain: Int) throws(DriverError) -> PerformanceLimits {
    let id = try performanceResource(domain)
    let wire = try performanceWireDescription(domain)
    guard !wire.qosOnly else { throw .unsupported("a QoS-only performance domain has no limits") }
    let upperSelector: UInt32
    let lowerSelector: UInt32
    if let fastchannel = try performanceFastChannels(domain: domain).limitsGet {
      upperSelector = try fastchannel.loadWord(0)
      lowerSelector = try fastchannel.loadWord(4)
    } else {
      let answer = try channel.call(
        SCMIProtocolID.performance, Performance.limitsGet, [id], atLeast: 2,
        "a performance domain's limits")
      guard answer.count == 2 else {
        throw .hardware(
          UInt32(answer.count), "the platform's performance limits answer is not exact")
      }
      upperSelector = answer[0]
      lowerSelector = answer[1]
    }
    var upper = upperSelector == 0 ? nil : try performanceLevel(wire: upperSelector, in: wire)
    var lower = lowerSelector == 0 ? nil : try performanceLevel(wire: lowerSelector, in: wire)
    if upper == wire.levels.last?.level { upper = nil }
    if lower == wire.levels.first?.level { lower = nil }
    return PerformanceLimits(lower: lower, upper: upper)
  }

  mutating func setPerformanceLimits(domain: Int, limits: PerformanceLimits) throws(DriverError) {
    let id = try performanceResource(domain)
    let wire = try performanceWireDescription(domain)
    guard !wire.qosOnly, wire.canSetLimits else {
      throw .unsupported("the performance domain's limits cannot be set")
    }
    // Wire zero means leave that side unchanged, not clear it. The family
    // operation has no partial-update meaning: nil removes the limit, which
    // is exactly the table's own boundary. Sending the boundary also keeps
    // the wire's both-zero refusal unreachable.
    guard let lowest = wire.levels.first?.level, let highest = wire.levels.last?.level else {
      throw .hardware(0, "a performance domain with limits has no level table")
    }
    let upper = try performanceWireSelector(domain, level: limits.upper ?? highest)
    let lower = try performanceWireSelector(domain, level: limits.lower ?? lowest)
    if let fastchannel = try performanceFastChannels(domain: domain).limitsSet {
      // The fastchannel's memory shape is maximum first, minimum second,
      // matching the command payload after its domain word.
      try fastchannel.storeWord(0, upper)
      try fastchannel.storeWord(4, lower)
      try fastchannel.ringDoorbell()
    } else {
      let answer = try channel.call(
        SCMIProtocolID.performance, Performance.limitsSet, [id, upper, lower],
        "setting a performance domain's limits")
      guard answer.isEmpty else {
        throw .hardware(
          UInt32(answer.count),
          "the platform's performance limits-set answer has unexpected values")
      }
    }
  }

  /// The immutable description of one QoS control the caller names. An
  /// identity the platform never advertised is refused here rather than
  /// becoming a platform command: discovery already enumerated every type
  /// and subtype the domain implements.
  private mutating func performanceQoSControl(
    domain: Int, capability: PerformanceQoSCapability
  ) throws(DriverError) -> (
    id: UInt32, wire: PerformanceDomainWireDescription,
    control: PerformanceQoSCapabilityDescription
  ) {
    let id = try performanceResource(domain)
    let wire = try performanceWireDescription(domain)
    guard let control = wire.qosCapabilities.first(where: { $0.capability == capability }) else {
      throw .invalidRequest("the performance domain has no such QoS capability")
    }
    return (id, wire, control)
  }

  /// Whether a value is inside the architected control's representable
  /// range. Priority values above a finite advertised maximum still count:
  /// the protocol says the platform reduces them rather than rejecting
  /// them. OEM meanings are opaque to this family.
  private func performanceQoSValueIsValid(
    _ control: PerformanceQoSCapabilityDescription, value: UInt32
  ) -> Bool {
    switch control.capability.type {
    case .relativePriority:
      return value != UInt32.max
    case .proportionalPriority:
      return value != 0 && value != UInt32.max
    case .efficiencyDefinedPerformance, .operationalMode:
      return value <= control.attribute
    case .oem(_):
      return true
    }
  }

  /// Refuses a reserved or out-of-range architected value before the
  /// platform is asked.
  private func validatePerformanceQoSValue(
    _ control: PerformanceQoSCapabilityDescription, value: UInt32
  ) throws(DriverError) {
    guard performanceQoSValueIsValid(control, value: value) else {
      throw .invalidRequest("the QoS value is reserved or outside its control's range")
    }
  }

  /// Validates a value the platform reports in force, whether through a
  /// read or an asynchronous completion. Unlike the requested value, an
  /// in-force priority cannot exceed the control's finite maximum because
  /// reduction is part of the operation.
  private func validatePerformanceQoSInForceValue(
    _ control: PerformanceQoSCapabilityDescription, value: UInt32
  ) throws(DriverError) {
    guard performanceQoSValueIsValid(control, value: value) else {
      throw .hardware(value, "the platform's in-force QoS value is reserved or outside its range")
    }
    switch control.capability.type {
    case .relativePriority, .proportionalPriority:
      guard control.attribute == 0 || value <= control.attribute else {
        throw .hardware(value, "the platform's in-force QoS value exceeds the control's maximum")
      }
    case .efficiencyDefinedPerformance, .operationalMode, .oem(_):
      break
    }
  }

  mutating func performanceQoSConfiguration(
    domain: Int, capability: PerformanceQoSCapability
  ) throws(DriverError) -> UInt32 {
    let (id, _, control) = try performanceQoSControl(domain: domain, capability: capability)
    let oneByte = control.capability.subtype == .efficiencyDefinedPerformance8Bit
    if let fastchannel = try performanceQoSFastChannel(
      domain: domain, capability: capability, message: Performance.qosConfigGet,
      oneByte: oneByte, what: "a performance QoS-get fastchannel")
    {
      // Unlike level and limits, QoS discovery permits a doorbell on the
      // get channel. Ringing it is the platform's refresh trigger when one
      // exists; without one the memory is simply the current value.
      try fastchannel.ringDoorbell()
      let value = oneByte ? UInt32(try fastchannel.loadByte(0)) : try fastchannel.loadWord(0)
      try validatePerformanceQoSInForceValue(control, value: value)
      return value
    }
    let answer = try channel.call(
      SCMIProtocolID.performance, Performance.qosConfigGet, [id, capability.descriptor],
      atLeast: 1, "a QoS configuration")
    guard answer.count == 1 else {
      throw .hardware(UInt32(answer.count), "the platform's QoS configuration answer is not exact")
    }
    try validatePerformanceQoSInForceValue(control, value: answer[0])
    return answer[0]
  }

  /// Sends one QoS configuration. The synchronous command is the operation's
  /// ordinary completion; when the domain advertises the asynchronous form
  /// and this composition has the agent-directed lane, completion instead is
  /// the delayed response whose domain, descriptor, flags and value exactly
  /// repeat the accepted operation. The response is the only completion
  /// evidence either way: no follow-up read can prove the same write.
  mutating func setPerformanceQoSConfiguration(
    domain: Int, capability: PerformanceQoSCapability, value: UInt32
  ) throws(DriverError) {
    let (id, wire, control) = try performanceQoSControl(domain: domain, capability: capability)
    try validatePerformanceQoSValue(control, value: value)
    let oneByte = control.capability.subtype == .efficiencyDefinedPerformance8Bit
    if let fastchannel = try performanceQoSFastChannel(
      domain: domain, capability: capability, message: Performance.qosConfigSet,
      oneByte: oneByte, what: "a performance QoS-set fastchannel")
    {
      if oneByte {
        try fastchannel.storeByte(0, UInt8(truncatingIfNeeded: value))
      } else {
        try fastchannel.storeWord(0, value)
      }
      try fastchannel.ringDoorbell()
      return
    }
    let asynchronous = wire.asynchronousQoS && (events?.capacity ?? 0) >= 5
    let flags = asynchronous ? Performance.qosAsynchronous : 0
    let parameters = [id, capability.descriptor, flags, value]
    if asynchronous {
      let completion = try callWithDelayedResponse(
        SCMIProtocolID.performance, Performance.qosConfigSet, parameters, atLeast: 4,
        "setting a QoS configuration")
      guard completion.count == 4, completion[0] == id, completion[1] == capability.descriptor,
        completion[2] == 0
      else {
        throw .hardware(
          completion.first ?? UInt32(completion.count),
          "the platform's QoS completion names another configuration")
      }
      try validatePerformanceQoSInForceValue(control, value: completion[3])
    } else {
      let answer = try channel.call(
        SCMIProtocolID.performance, Performance.qosConfigSet, parameters,
        "setting a QoS configuration")
      guard answer.isEmpty else {
        throw .hardware(
          UInt32(answer.count), "the platform's QoS set answer has unexpected values")
      }
    }
  }

  mutating func resetPerformanceQoSConfiguration(
    domain: Int, capability: PerformanceQoSCapability, scope: PerformanceQoSResetScope
  ) throws(DriverError) {
    let (id, wire, _) = try performanceQoSControl(domain: domain, capability: capability)
    let scopeFlag: UInt32
    switch scope {
    case .domain: scopeFlag = Performance.qosResetDomain
    case .siblings: scopeFlag = Performance.qosResetSiblings
    case .platform: scopeFlag = Performance.qosResetPlatform
    }
    let asynchronous = wire.asynchronousQoS && (events?.capacity ?? 0) >= 5
    let flags = scopeFlag | (asynchronous ? Performance.qosAsynchronous : 0)
    let parameters = [id, capability.descriptor, flags, 0]
    if asynchronous {
      let completion = try callWithDelayedResponse(
        SCMIProtocolID.performance, Performance.qosConfigSet, parameters, atLeast: 4,
        "resetting a QoS configuration")
      let completedDomain = scope == .platform ? Performance.noParent : id
      guard completion.count == 4, completion[0] == completedDomain,
        completion[1] == capability.descriptor, completion[2] == scopeFlag
      else {
        throw .hardware(
          completion.first ?? UInt32(completion.count),
          "the platform's QoS reset completion names another configuration")
      }
    } else {
      let answer = try channel.call(
        SCMIProtocolID.performance, Performance.qosConfigSet, parameters,
        "resetting a QoS configuration")
      guard answer.isEmpty else {
        throw .hardware(
          UInt32(answer.count), "the platform's QoS reset answer has unexpected values")
      }
    }
  }

  mutating func reducePerformanceSustainedLevel(domain: Int, level: UInt32) throws(DriverError) {
    let id = try performanceResource(domain)
    let wire = try performanceWireDescription(domain)
    guard !wire.qosOnly, wire.canReduceSustainedLevel else {
      throw .unsupported("the performance domain's sustained level cannot be reduced")
    }
    guard wire.levels.contains(where: { $0.level == level }) else {
      throw .invalidRequest("the performance domain has no such level")
    }
    if let sustained = wire.sustainedLevel, level > sustained {
      throw .invalidRequest("a sustained performance level cannot be reduced upward")
    }
    let selector = try performanceWireSelector(domain, level: level)
    if let fastchannel = try performanceFastChannels(domain: domain).sustainedLevelReduce {
      try fastchannel.storeWord(0, selector)
      try fastchannel.ringDoorbell()
    } else {
      let answer = try channel.call(
        SCMIProtocolID.performance, Performance.reduceSustainedLevel, [id, selector],
        "reducing a sustained performance level")
      guard answer.isEmpty else {
        throw .hardware(
          UInt32(answer.count), "the platform's sustained-reduction answer has unexpected values")
      }
    }
  }

  // MARK: Pin control

  private func pinResource(_ index: Int, _ selector: UInt32, _ kind: String) throws(DriverError)
    -> UInt32
  {
    guard let pinControl else { throw .unsupported("the platform has no pin control") }
    let count: Int
    switch selector {
    case PinWire.pin: count = pinControl.pinCount
    case PinWire.group: count = pinControl.groupCount
    default: count = pinControl.functionCount
    }
    guard index >= 0, index < count else {
      throw .invalidRequest("the platform has no such " + kind)
    }
    return UInt32(index)
  }

  /// A pin, group or function association list. Associations are sixteen-bit
  /// values packed two to a little-endian word, unlike the thirty-two-bit
  /// entries of clock rates and regulator levels.
  private mutating func pinAssociations(
    _ identifier: UInt32, _ selector: UInt32, _ what: String
  ) throws(DriverError) -> [Int] {
    var values: [Int] = []
    var expectedRemaining: Int?
    while true {
      let answer = try channel.call(
        SCMIProtocolID.pinControl, PinWire.listAssociations,
        [identifier, selector, UInt32(values.count)], atLeast: 1, what)
      let flags = answer[0]
      let count = Int(flags & 0xfff)
      let remaining = Int(flags >> 16)
      guard answer.count - 1 >= (count + 1) / 2 else {
        throw .hardware(flags, "the platform's answer to " + what + " is short")
      }
      if let expectedRemaining {
        guard count > 0, remaining == expectedRemaining - count else {
          throw .hardware(flags, "the platform's " + what + " do not add up")
        }
      }
      for index in 0..<count {
        let word = answer[1 + index / 2]
        values.append(Int(word >> UInt32(16 * (index % 2)) & 0xffff))
      }
      if remaining == 0 { break }
      guard count > 0 else { throw .hardware(flags, "the platform's " + what + " never end") }
      expectedRemaining = remaining
    }
    return values
  }

  mutating func describe(pin: Int) throws(DriverError) -> PinDescription {
    let id = try pinResource(pin, PinWire.pin, "pin")
    if let known = pinDescriptions[pin] { return known }
    let answer = try channel.call(
      SCMIProtocolID.pinControl, PinWire.attributes, [id, PinWire.pin], atLeast: 5, "a pin")
    let extended = answer[0] & PinWire.extendedName != 0 && (pinControl?.major ?? 0) >= 1
    let name = try name(
      SCMIProtocolID.pinControl, id, short: answer[1..<5], extended: extended,
      command: PinWire.nameGet, extraParameters: [PinWire.pin])
    let description = PinDescription(name: name)
    pinDescriptions[pin] = description
    return description
  }

  mutating func describePinGroup(_ group: Int) throws(DriverError) -> PinGroupDescription {
    let id = try pinResource(group, PinWire.group, "pin group")
    if let known = pinGroupDescriptions[group] { return known }
    let answer = try channel.call(
      SCMIProtocolID.pinControl, PinWire.attributes, [id, PinWire.group], atLeast: 5,
      "a pin group")
    let count = Int(answer[0] & 0xffff)
    guard count > 0 else { throw .hardware(answer[0], "a pin group has no pins") }
    let pins = try pinAssociations(id, PinWire.group, "a pin group's pins")
    guard pins.count == count, pins.allSatisfy({ $0 >= 0 && $0 < (pinControl?.pinCount ?? 0) }),
      Set(pins).count == pins.count
    else { throw .hardware(UInt32(pins.count), "a pin group's pins are malformed") }
    let extended = answer[0] & PinWire.extendedName != 0 && (pinControl?.major ?? 0) >= 1
    let name = try name(
      SCMIProtocolID.pinControl, id, short: answer[1..<5], extended: extended,
      command: PinWire.nameGet, extraParameters: [PinWire.group])
    let description = PinGroupDescription(name: name, pins: pins)
    pinGroupDescriptions[group] = description
    return description
  }

  mutating func describePinFunction(_ function: Int) throws(DriverError) -> PinFunctionDescription {
    let id = try pinResource(function, PinWire.function, "pin function")
    if let known = pinFunctionDescriptions[function] { return known }
    let answer = try channel.call(
      SCMIProtocolID.pinControl, PinWire.attributes, [id, PinWire.function], atLeast: 5,
      "a pin function")
    let count = Int(answer[0] & 0xffff)
    guard count > 0 else { throw .hardware(answer[0], "a pin function has no groups") }
    let groups = try pinAssociations(id, PinWire.function, "a pin function's groups")
    guard groups.count == count,
      groups.allSatisfy({ $0 >= 0 && $0 < (pinControl?.groupCount ?? 0) }),
      Set(groups).count == groups.count
    else { throw .hardware(UInt32(groups.count), "a pin function's groups are malformed") }
    let extended = answer[0] & PinWire.extendedName != 0 && (pinControl?.major ?? 0) >= 1
    let name = try name(
      SCMIProtocolID.pinControl, id, short: answer[1..<5], extended: extended,
      command: PinWire.nameGet, extraParameters: [PinWire.function])
    let description = PinFunctionDescription(name: name, groups: groups)
    pinFunctionDescriptions[function] = description
    return description
  }

  private struct PinSetting: Sendable {
    var type: UInt32
    var value: UInt32
  }

  private struct PinSettings: Sendable {
    var function: UInt32
    var configurations: [PinSetting]
  }

  /// Every configuration of one pin or group, with the function currently
  /// selected for it. The protocol paginates the configuration pairs.
  private mutating func pinSettings(
    _ identifier: UInt32, _ selector: UInt32
  ) throws(DriverError) -> PinSettings {
    var settings: [PinSetting] = []
    var function: UInt32?
    var expectedRemaining: Int?
    while true {
      let attributes = selector << 16 | PinWire.allConfigurations | UInt32(settings.count) << 8
      let answer = try channel.call(
        SCMIProtocolID.pinControl, PinWire.settingsGet, [identifier, attributes], atLeast: 2,
        "pin settings")
      let reported = answer[1]
      let count = Int(reported & 0xff)
      let remaining = Int(reported >> 24)
      guard answer.count - 2 >= count * 2 else {
        throw .hardware(reported, "the platform's pin settings answer is short")
      }
      if let expectedRemaining {
        guard count > 0, remaining == expectedRemaining - count else {
          throw .hardware(reported, "the platform's pin settings do not add up")
        }
      }
      if function == nil { function = answer[0] }
      guard function == answer[0] else {
        throw .hardware(answer[0], "the platform's selected function changes inside one answer")
      }
      for index in 0..<count {
        let type = answer[2 + index * 2] & 0xff
        let value = answer[3 + index * 2]
        guard !settings.contains(where: { $0.type == type }) else {
          throw .hardware(type, "the platform repeats one pin setting")
        }
        settings.append(PinSetting(type: type, value: value))
      }
      if remaining == 0 { break }
      guard count > 0 else { throw .hardware(reported, "the platform's pin settings never end") }
      expectedRemaining = remaining
    }
    return PinSettings(function: function ?? PinWire.noFunction, configurations: settings)
  }

  /// Sends configuration pairs in the largest whole commands the channel
  /// holds. `function` is the protocol's no-function value for a pure
  /// configuration change.
  private mutating func configurePinSettings(
    _ identifier: UInt32, _ selector: UInt32, function: UInt32, configurations: [PinSetting],
    _ what: String
  ) throws(DriverError) {
    let selectsFunction = function != PinWire.noFunction
    guard selectsFunction || !configurations.isEmpty else { return }
    // The count is eight bits in the attributes word, however large the
    // channel's memory area is.
    let room = min(255, (channel.capacity - 3) / 2)
    guard room > 0 else { throw .invalidRequest("the channel cannot hold one pin setting") }
    var offset = 0
    repeat {
      let count = min(room, max(1, configurations.count - offset))
      var parameters = [identifier, function, 0]
      parameters.reserveCapacity(3 + count * 2)
      if offset < configurations.count {
        for setting in configurations[offset..<offset + count] {
          parameters.append(setting.type)
          parameters.append(setting.value)
        }
      }
      parameters[2] = selector | UInt32(offset < configurations.count ? count : 0) << 2
        | (selectsFunction ? PinWire.functionValid : 0)
      _ = try channel.call(
        SCMIProtocolID.pinControl, PinWire.settingsConfigure, parameters, what)
      offset += count
    } while offset < configurations.count
  }

  private mutating func requestOrReleasePinResource(
    _ identifier: UInt32, _ selector: UInt32, request: Bool
  ) throws(DriverError) {
    do throws(DriverError) {
      _ = try channel.call(
        SCMIProtocolID.pinControl, request ? PinWire.request : PinWire.release,
        [identifier, selector], request ? "requesting a pin resource" : "releasing a pin resource")
    } catch {
      // Ownership commands are optional in the protocol. The family still
      // enforces ownership locally for this agent.
      if case .unsupported = error { return }
      throw error
    }
  }

  private mutating func groupsContaining(pin: Int) throws(DriverError) -> [Int] {
    guard let pinControl else { throw .unsupported("the platform has no pin control") }
    if groupsByPin == nil {
      var inverse: [Int: [Int]] = [:]
      for group in 0..<pinControl.groupCount {
        for pin in try describePinGroup(group).pins {
          inverse[pin, default: []].append(group)
        }
      }
      groupsByPin = inverse
    }
    return groupsByPin?[pin] ?? []
  }

  mutating func pinMultiplexer(pin: Int) throws(DriverError) -> UInt32 {
    let id = try pinResource(pin, PinWire.pin, "pin")
    let own = try pinSettings(id, PinWire.pin).function
    guard own == PinWire.noFunction else { return own }
    // The protocol normally multiplexes a group, while the family asks for
    // one pin. A pin-specific selection wins; otherwise the first group the
    // pin belongs to gives its effective function.
    for group in try groupsContaining(pin: pin) {
      let id = try pinResource(group, PinWire.group, "pin group")
      let function = try pinSettings(id, PinWire.group).function
      if function != PinWire.noFunction { return function }
    }
    return PinWire.noFunction
  }

  mutating func pinConfiguration(pin: Int) throws(DriverError) -> PinConfiguration {
    let id = try pinResource(pin, PinWire.pin, "pin")
    // Group settings are the electrical settings of every pin in the group;
    // a setting made for the pin itself replaces the group's value.
    var values: [UInt32: UInt32] = [:]
    for group in try groupsContaining(pin: pin) {
      let id = try pinResource(group, PinWire.group, "pin group")
      for setting in try pinSettings(id, PinWire.group).configurations {
        values[setting.type] = setting.value
      }
    }
    for setting in try pinSettings(id, PinWire.pin).configurations {
      values[setting.type] = setting.value
    }
    let settings = values.keys.sorted().map { PinSetting(type: $0, value: values[$0] ?? 0) }
    var configuration = PinConfiguration()
    var bias: PinBias?
    for setting in settings {
      switch setting.type {
      case PinWire.biasDisable, PinWire.biasPullUp, PinWire.biasPullDown:
        // The bias types are active flags: zero is no bias of that kind,
        // while zero is a real value for strength, rate and mode settings.
        guard setting.value != 0 else { continue }
        let value: PinBias
        switch setting.type {
        case PinWire.biasDisable: value = .none
        case PinWire.biasPullUp: value = .pullUp
        default: value = .pullDown
        }
        guard bias == nil || bias == value else {
          throw .hardware(setting.type, "the platform reports conflicting pin bias")
        }
        bias = value
      case PinWire.biasPullDefault:
        // Zero is an inactive flag here as it is for the other bias types.
        guard setting.value != 0 else { continue }
        throw .unsupported("the platform's default pin bias has no family representation")
      case PinWire.inputSchmitt:
        configuration.inputSchmitt = setting.value != 0
      case PinWire.driveStrength:
        configuration.driveStrength = setting.value
      case PinWire.lowPowerMode:
        configuration.lowPowerMode = setting.value
      case PinWire.slewRate:
        configuration.slewRate = setting.value
      default: break
      }
    }
    configuration.bias = bias
    return configuration
  }

  private func pinConfigurationPairs(_ change: PinConfiguration) -> [PinSetting] {
    var settings: [PinSetting] = []
    if let bias = change.bias {
      let type: UInt32
      switch bias {
      case .none: type = PinWire.biasDisable
      case .pullUp: type = PinWire.biasPullUp
      case .pullDown: type = PinWire.biasPullDown
      }
      settings.append(PinSetting(type: type, value: 1))
    }
    if let schmitt = change.inputSchmitt {
      settings.append(PinSetting(type: PinWire.inputSchmitt, value: schmitt ? 1 : 0))
    }
    if let strength = change.driveStrength {
      settings.append(PinSetting(type: PinWire.driveStrength, value: strength))
    }
    if let slew = change.slewRate {
      settings.append(PinSetting(type: PinWire.slewRate, value: slew))
    }
    if let lowPower = change.lowPowerMode {
      settings.append(PinSetting(type: PinWire.lowPowerMode, value: lowPower))
    }
    return settings
  }

  mutating func configurePin(pin: Int, _ change: PinConfiguration) throws(DriverError) {
    let id = try pinResource(pin, PinWire.pin, "pin")
    try configurePinSettings(
      id, PinWire.pin, function: PinWire.noFunction,
      configurations: pinConfigurationPairs(change), "configuring a pin")
  }

  private mutating func pinNumber(named name: String) throws(DriverError) -> Int {
    guard let pinControl else { throw .unsupported("the platform has no pin control") }
    if pinNumbersByName == nil {
      var indexed: [String: Int] = [:]
      indexed.reserveCapacity(pinControl.pinCount)
      for number in 0..<pinControl.pinCount {
        let description = try describe(pin: number)
        guard !description.name.isEmpty else {
          throw .hardware(UInt32(number), "the platform gives a pin no name")
        }
        guard indexed[description.name] == nil else {
          throw .hardware(UInt32(number), "the platform gives two pins one name")
        }
        indexed[description.name] = number
      }
      pinNumbersByName = indexed
    }
    guard let number = pinNumbersByName?[name] else {
      throw .invalidRequest("firmware names a pin the platform does not have")
    }
    return number
  }

  private mutating func pinGroupNumber(named name: String) throws(DriverError) -> Int {
    guard let pinControl else { throw .unsupported("the platform has no pin control") }
    if pinGroupNumbersByName == nil {
      var indexed: [String: Int] = [:]
      indexed.reserveCapacity(pinControl.groupCount)
      for number in 0..<pinControl.groupCount {
        let description = try describePinGroup(number)
        guard !description.name.isEmpty else {
          throw .hardware(UInt32(number), "the platform gives a pin group no name")
        }
        guard indexed[description.name] == nil else {
          throw .hardware(UInt32(number), "the platform gives two pin groups one name")
        }
        indexed[description.name] = number
      }
      pinGroupNumbersByName = indexed
    }
    guard let number = pinGroupNumbersByName?[name] else {
      throw .invalidRequest("firmware names a pin group the platform does not have")
    }
    return number
  }

  private mutating func pinFunctionNumber(named name: String) throws(DriverError) -> Int {
    guard let pinControl else { throw .unsupported("the platform has no pin control") }
    if pinFunctionNumbersByName == nil {
      var indexed: [String: Int] = [:]
      indexed.reserveCapacity(pinControl.functionCount)
      for number in 0..<pinControl.functionCount {
        let description = try describePinFunction(number)
        guard !description.name.isEmpty else {
          throw .hardware(UInt32(number), "the platform gives a pin function no name")
        }
        guard indexed[description.name] == nil else {
          throw .hardware(UInt32(number), "the platform gives two pin functions one name")
        }
        indexed[description.name] = number
      }
      pinFunctionNumbersByName = indexed
    }
    guard let number = pinFunctionNumbersByName?[name] else {
      throw .invalidRequest("firmware names a pin function the platform does not have")
    }
    return number
  }

  /// Validates, resolves and installs the firmware states the driver
  /// environment read. Each resource kind is enumerated at most once because
  /// the protocol has no reverse name lookup; the resulting indexes make the
  /// states themselves and every later lookup independent of machine size.
  mutating func installPinStates(_ states: [SCMIPinControlStateDescription]) throws(DriverError) {
    guard pinControl != nil else { throw .unsupported("the platform has no pin control") }
    var handles: Set<UInt32> = []
    var indexed: [UInt32: Int] = [:]
    var resolvedStates: [SCMIResolvedPinControlStateDescription] = []
    resolvedStates.reserveCapacity(states.count)
    for (index, state) in states.enumerated() {
      guard !state.pins.isEmpty || !state.groups.isEmpty else {
        throw .invalidRequest("a pin-control state names no pins or groups")
      }
      guard Set(state.pins).count == state.pins.count,
        Set(state.groups).count == state.groups.count
      else { throw .invalidRequest("a pin-control state repeats a pin or group") }
      var pins: [Int] = []
      pins.reserveCapacity(state.pins.count)
      for name in state.pins { pins.append(try pinNumber(named: name)) }
      var groups: [Int] = []
      groups.reserveCapacity(state.groups.count)
      for name in state.groups { groups.append(try pinGroupNumber(named: name)) }
      var function: Int?
      if let functionName = state.function {
        function = try pinFunctionNumber(named: functionName)
      }
      if let handle = state.firmwareHandle {
        guard handles.insert(handle).inserted else {
          throw .invalidRequest("two pin-control states use one firmware handle")
        }
        indexed[handle] = index
      }
      resolvedStates.append(
        SCMIResolvedPinControlStateDescription(
          name: state.name, firmwareHandle: state.firmwareHandle, pins: pins, groups: groups,
          function: function, configuration: state.configuration))
    }
    pinStates = resolvedStates
    pinStatesByFirmwareHandle = indexed
  }

  mutating func describePinState(state: Int) throws(DriverError) -> PinStateDescription {
    guard state >= 0, state < pinStates.count else {
      throw .invalidRequest("the controller has no such pin-control state")
    }
    let description = pinStates[state]
    return PinStateDescription(
      name: description.name, firmwareHandle: description.firmwareHandle,
      pins: try pinsOfPinState(state), configuration: description.configuration)
  }

  func pinState(firmwareHandle: UInt32) throws(DriverError) -> Int {
    guard let state = pinStatesByFirmwareHandle[firmwareHandle] else {
      throw .invalidRequest("the controller has no such pin-control state")
    }
    return state
  }

  private mutating func layoutOfPinState(
    _ state: Int
  ) throws(DriverError) -> (pins: [Int], groupPins: Set<Int>, directPins: Set<Int>) {
    let description = pinStates[state]
    var groupPins = Set<Int>()
    for group in description.groups {
      groupPins.formUnion(try describePinGroup(group).pins)
    }
    // A pin named both directly and through one of the state's groups is
    // owned through the group: requesting it twice is not another ownership.
    let directPins = Set(description.pins).subtracting(groupPins)
    let pins = groupPins.union(directPins)
    for pin in pins { _ = try pinResource(pin, PinWire.pin, "pin") }
    return (pins.sorted(), groupPins, directPins)
  }

  private mutating func pinsOfPinState(_ state: Int) throws(DriverError) -> [Int] {
    try layoutOfPinState(state).pins
  }

  func pinHolder(pin: Int) throws(DriverError) -> Int? {
    _ = try pinResource(pin, PinWire.pin, "pin")
    return pinHolders[pin]
  }

  /// The state transition the family promises: conflicts are decided before
  /// the platform is asked for anything. Ownership commands are rolled back
  /// when a later command fails; a hardware failure after a mux or config
  /// write is device evidence, never silently continued.
  mutating func selectPinState(state: Int, replacing: Int?) throws(DriverError) {
    guard state >= 0, state < pinStates.count else {
      throw .invalidRequest("the controller has no such pin-control state")
    }
    if selectedPinStates.contains(state) { return }
    if let replacing {
      guard replacing >= 0, replacing < pinStates.count, replacing != state,
        selectedPinStates.contains(replacing)
      else { throw .invalidRequest("the pin-control state being replaced is not selected") }
    }
    let layout = try layoutOfPinState(state)
    let pins = layout.pins
    for pin in pins {
      if let holder = pinHolders[pin], holder != replacing {
        throw .invalidRequest("a pin of the pin-control state is already held")
      }
    }
    let description = pinStates[state]
    if let function = description.function {
      // Function associations are firmware evidence too: the state may name
      // a group the function cannot select. Resolve everything before the
      // first hardware-visible command.
      let groups = try describePinFunction(function).groups
      for group in description.groups where !groups.contains(group) {
        throw .invalidRequest("the pin-control state's function does not use one of its groups")
      }
    }
    let directPins = layout.directPins
    let newPins = Set(pins)
    // Ownership is always of the pins themselves, even when the state names
    // a group. A replacement can cross the boundary (a group of the old
    // state against one pin of the new, or the other way around); only
    // pin-granularity ownership lets the pins present in both states stay
    // owned while the pins only in the new state are added. Groups are still
    // used for the multiplexing and configuration commands they describe.
    var replacedPins = Set<Int>()
    if let replacing {
      replacedPins = Set(try pinsOfPinState(replacing))
    }
    var requested: [UInt32] = []
    do throws(DriverError) {
      for pin in newPins.subtracting(replacedPins).sorted() {
        let id = try pinResource(pin, PinWire.pin, "pin")
        try requestOrReleasePinResource(id, PinWire.pin, request: true)
        requested.append(id)
      }
      if let function = description.function {
        let functionID = try pinResource(function, PinWire.function, "pin function")
        for group in description.groups {
          let id = try pinResource(group, PinWire.group, "pin group")
          try configurePinSettings(
            id, PinWire.group, function: functionID, configurations: [],
            "selecting a pin function")
        }
        for pin in directPins.sorted() {
          let id = try pinResource(pin, PinWire.pin, "pin")
          try configurePinSettings(
            id, PinWire.pin, function: functionID, configurations: [],
            "selecting a pin function")
        }
      }
      let configurations = pinConfigurationPairs(description.configuration)
      if !configurations.isEmpty {
        for group in description.groups {
          let id = try pinResource(group, PinWire.group, "pin group")
          try configurePinSettings(
            id, PinWire.group, function: PinWire.noFunction, configurations: configurations,
            "configuring a pin group")
        }
        for pin in directPins.sorted() {
          let id = try pinResource(pin, PinWire.pin, "pin")
          try configurePinSettings(
            id, PinWire.pin, function: PinWire.noFunction, configurations: configurations,
            "configuring a pin")
        }
      }
    } catch {
      for id in requested.reversed() {
        try? requestOrReleasePinResource(id, PinWire.pin, request: false)
      }
      throw error
    }
    if let replacing {
      for pin in replacedPins.subtracting(newPins).sorted() {
        let id = try pinResource(pin, PinWire.pin, "pin")
        try requestOrReleasePinResource(id, PinWire.pin, request: false)
      }
      for pin in replacedPins where pinHolders[pin] == replacing {
        pinHolders.removeValue(forKey: pin)
      }
      selectedPinStates.remove(replacing)
    }
    for pin in pins { pinHolders[pin] = state }
    selectedPinStates.insert(state)
  }

  /// Selects the simultaneous states of one firmware position as one
  /// ownership transition. The union of their pins is validated before the
  /// first platform command; two target states may not own one pin because
  /// the family has no representation for two simultaneous owners. States
  /// present in both the target and replacement sets are kept without being
  /// rewritten, which is what lets a consumer move between positions sharing
  /// part of their firmware state list.
  mutating func selectPinStates(states wantedList: [Int], replacing leavingList: [Int]) throws(
    DriverError
  ) {
    var wanted: [Int] = []
    var wantedSet = Set<Int>()
    for state in wantedList {
      guard state >= 0, state < pinStates.count else {
        throw .invalidRequest("the controller has no such pin-control state")
      }
      guard wantedSet.insert(state).inserted else {
        throw .invalidRequest("a pin-control state is repeated")
      }
      wanted.append(state)
    }
    var leaving: [Int] = []
    var leavingSet = Set<Int>()
    for state in leavingList {
      guard state >= 0, state < pinStates.count else {
        throw .invalidRequest("the controller has no such pin-control state")
      }
      guard leavingSet.insert(state).inserted else {
        throw .invalidRequest("a pin-control state being replaced is repeated")
      }
      guard selectedPinStates.contains(state) else {
        throw .invalidRequest("the pin-control state being replaced is not selected")
      }
      leaving.append(state)
    }
    guard wantedSet != leavingSet else { return }
    for state in wanted where selectedPinStates.contains(state) && !leavingSet.contains(state) {
      throw .invalidRequest("a pin-control state is selected outside the replacement set")
    }

    var layouts: [Int: (pins: [Int], groupPins: Set<Int>, directPins: Set<Int>)] = [:]
    var targetByPin: [Int: Int] = [:]
    for state in wanted {
      let layout = try layoutOfPinState(state)
      layouts[state] = layout
      for pin in layout.pins {
        guard targetByPin[pin] == nil else {
          throw .invalidRequest("two target pin-control states use one pin")
        }
        targetByPin[pin] = state
      }
    }
    for pin in targetByPin.keys {
      if let holder = pinHolders[pin], !leavingSet.contains(holder) {
        throw .invalidRequest("a pin of the pin-control position is already held")
      }
    }

    // Resolve every function association before ownership or muxing starts.
    // As in the singular transition, firmware evidence that contradicts
    // itself is never discovered by a partial hardware write.
    for state in wanted {
      let description = pinStates[state]
      if let function = description.function {
        let groups = try describePinFunction(function).groups
        for group in description.groups where !groups.contains(group) {
          throw .invalidRequest("the pin-control state's function does not use one of its groups")
        }
      }
    }

    let newPins = Set(targetByPin.keys)
    var replacedPins = Set<Int>()
    var replacedLayouts: [Int: (pins: [Int], groupPins: Set<Int>, directPins: Set<Int>)] = [:]
    for state in leaving {
      let layout = try layoutOfPinState(state)
      replacedLayouts[state] = layout
      replacedPins.formUnion(layout.pins)
    }

    var requested: [UInt32] = []
    do throws(DriverError) {
      for pin in newPins.subtracting(replacedPins).sorted() {
        let id = try pinResource(pin, PinWire.pin, "pin")
        try requestOrReleasePinResource(id, PinWire.pin, request: true)
        requested.append(id)
      }
      for state in wanted where !selectedPinStates.contains(state) {
        let description = pinStates[state]
        guard let layout = layouts[state] else {
          throw .hardware(UInt32(state), "a resolved pin-control state layout is missing")
        }
        if let function = description.function {
          let functionID = try pinResource(function, PinWire.function, "pin function")
          for group in description.groups {
            let id = try pinResource(group, PinWire.group, "pin group")
            try configurePinSettings(
              id, PinWire.group, function: functionID, configurations: [],
              "selecting a pin function")
          }
          for pin in layout.directPins.sorted() {
            let id = try pinResource(pin, PinWire.pin, "pin")
            try configurePinSettings(
              id, PinWire.pin, function: functionID, configurations: [],
              "selecting a pin function")
          }
        }
        let configurations = pinConfigurationPairs(description.configuration)
        if !configurations.isEmpty {
          for group in description.groups {
            let id = try pinResource(group, PinWire.group, "pin group")
            try configurePinSettings(
              id, PinWire.group, function: PinWire.noFunction, configurations: configurations,
              "configuring a pin group")
          }
          for pin in layout.directPins.sorted() {
            let id = try pinResource(pin, PinWire.pin, "pin")
            try configurePinSettings(
              id, PinWire.pin, function: PinWire.noFunction, configurations: configurations,
              "configuring a pin")
          }
        }
      }
    } catch {
      for id in requested.reversed() {
        try? requestOrReleasePinResource(id, PinWire.pin, request: false)
      }
      throw error
    }

    for pin in replacedPins.subtracting(newPins).sorted() {
      let id = try pinResource(pin, PinWire.pin, "pin")
      try requestOrReleasePinResource(id, PinWire.pin, request: false)
    }
    for state in leaving where !wantedSet.contains(state) {
      guard let layout = replacedLayouts[state] else {
        throw .hardware(UInt32(state), "a replaced pin-control state layout is missing")
      }
      for pin in layout.pins where pinHolders[pin] == state {
        pinHolders.removeValue(forKey: pin)
      }
      selectedPinStates.remove(state)
    }
    for state in wanted {
      guard let layout = layouts[state] else {
        throw .hardware(UInt32(state), "a target pin-control state layout is missing")
      }
      for pin in layout.pins { pinHolders[pin] = state }
      selectedPinStates.insert(state)
    }
  }

  mutating func releasePinState(state: Int) throws(DriverError) {
    guard state >= 0, state < pinStates.count else {
      throw .invalidRequest("the controller has no such pin-control state")
    }
    guard selectedPinStates.contains(state) else {
      throw .invalidRequest("the pin-control state is not selected")
    }
    let layout = try layoutOfPinState(state)
    let pins = layout.pins
    for pin in pins {
      let id = try pinResource(pin, PinWire.pin, "pin")
      try requestOrReleasePinResource(id, PinWire.pin, request: false)
    }
    for pin in pins where pinHolders[pin] == state { pinHolders.removeValue(forKey: pin) }
    selectedPinStates.remove(state)
  }
}
