import TarwinDeviceKit

// Link power management (DeviceKit.md section 10.2 item 1): the light sleep
// states a link enters by itself between transfers, without the device
// being suspended. USB 3 links have U1 and U2; a USB 2 link has L1, which
// the controller requests in hardware (xHCI 1.2 section 4.23.5.1.1.1).
//
// Nothing here is needed for a device to work, so nothing here fails an
// enumeration: a device that does not describe its exit latencies, a port
// that does not hold the setting or a request the device refuses leaves
// that state off, and `UsbLinkPower` says what is on.

/// What a device says about link power management in its binary object
/// store (USB 3.2 section 9.6.2).
public struct UsbLinkCapabilities: Equatable, Sendable {
  /// USB 2.0 Extension: the device takes L1.
  public var l1 = false
  /// The device understands the BESL encoding of the L1 exit time.
  public var besl = false
  /// The device's recommended BESL values, when it gives them.
  public var baselineBESL: UInt8?
  public var deepBESL: UInt8?
  /// SuperSpeed: what the device needs to leave U1 and U2, in microseconds.
  public var u1ExitMicroseconds: UInt32?
  public var u2ExitMicroseconds: UInt32?

  public init() {}

  /// Reads a whole BOS descriptor. Nil when it is not sound: capabilities
  /// that cannot be trusted are not acted on.
  public init?(bos bytes: [UInt8]) {
    guard bytes.count >= 5, bytes[0] == 5, bytes[1] == 0x0f,
      Int(bytes[2]) | Int(bytes[3]) << 8 == bytes.count
    else { return nil }
    var offset = 5
    var seen = 0
    while offset < bytes.count {
      guard offset + 3 <= bytes.count, bytes[offset] >= 3, bytes[offset + 1] == 0x10,
        offset + Int(bytes[offset]) <= bytes.count
      else { return nil }
      let length = Int(bytes[offset])
      switch bytes[offset + 2] {
      case 2:
        guard length >= 7 else { return nil }
        let attributes = UInt32(bytes[offset + 3]) | UInt32(bytes[offset + 4]) << 8
        l1 = attributes & 1 << 1 != 0
        besl = l1 && attributes & 1 << 2 != 0
        if besl, attributes & 1 << 3 != 0 { baselineBESL = UInt8(attributes >> 8 & 0xf) }
        if besl, attributes & 1 << 4 != 0 { deepBESL = UInt8(attributes >> 12 & 0xf) }
      case 3:
        guard length >= 10 else { return nil }
        let u1 = UInt32(bytes[offset + 7])
        let u2 = UInt32(bytes[offset + 8]) | UInt32(bytes[offset + 9]) << 8
        // Larger values are reserved (USB 3.2 table 9-15); a device that
        // sends one has not said what it needs.
        guard u1 <= 0x0a, u2 <= 0x07ff else { return nil }
        u1ExitMicroseconds = u1
        u2ExitMicroseconds = u2
      default: break
      }
      offset += length
      seen += 1
    }
    guard seen == Int(bytes[4]) else { return nil }
  }
}

/// The link power management in force for one device.
public struct UsbLinkPower: Equatable, Sendable {
  /// USB 2: the controller puts the link in L1 when the device is idle.
  public var l1 = false
  /// USB 3: the link drops to U1, and to U2, after the port's timeouts.
  public var u1 = false
  public var u2 = false
  /// The device may ask for U1 or U2 itself.
  public var deviceInitiated = false
  /// The longest the device can take to answer because its links sleep.
  public var maxExitLatencyMicroseconds: UInt32 = 0

  public init() {}
  public var isEnabled: Bool { l1 || u1 || u2 }
}

/// What it costs to bring a path out of one sleep state, in nanoseconds
/// (USB 3.2 appendix C.1.5).
public struct UsbLinkLatency: Equatable, Sendable {
  /// Worst case for every link on the path to wake, one after another.
  public var maxExit: UInt64 = 0
  /// Time until the whole path is awake once the device starts waking it.
  public var pathExit: UInt64 = 0
  /// Time until the device can hear the host's answer: the path exit time
  /// plus the hubs' and the host's forwarding delays.
  public var systemExit: UInt64 = 0
  public init() {}
}

/// The latencies of a device's path for U1 and U2. A hub's are the starting
/// point for the devices below it; the root's are zero.
public struct Usb3LinkParameters: Equatable, Sendable {
  public var u1 = UsbLinkLatency()
  public var u2 = UsbLinkLatency()
  public init() {}

  /// The parameters of a device from its own exit latencies and those of
  /// the hub (or root port) it hangs from, in microseconds. `hubsAbove`
  /// counts the external hubs between the device and the root.
  public init(
    device: (u1: UInt32, u2: UInt32), hub: (u1: UInt32, u2: UInt32),
    hubParameters: Usb3LinkParameters, hubsAbove: Int
  ) {
    func state(_ own: UInt32, _ above: UInt32, _ parent: UsbLinkLatency, portToPort: UInt32)
      -> UsbLinkLatency
    {
      // The link between the device and its hub wakes as slowly as its
      // slower end.
      let firstLink = UInt64(max(own, above)) * 1000
      var latency = UsbLinkLatency()
      latency.maxExit = parent.maxExit + firstLink
      // Waking spreads upwards while the first link is still waking, so
      // the path is awake when the slower of the two is done.
      latency.pathExit = max(firstLink, UInt64(portToPort) * 1000 + parent.pathExit)
      var forwarding: UInt64 = 0
      if hubsAbove > 0 { forwarding = 2100 + 250 * UInt64(hubsAbove - 1) + 250 * UInt64(hubsAbove) }
      latency.systemExit = latency.pathExit + forwarding
      return latency
    }
    u1 = state(device.u1, hub.u1, hubParameters.u1, portToPort: 1)
    // A hub leaving U2 takes its U2 exit time, less what it had already
    // spent leaving U1, to pass the wake on.
    u2 = state(
      device.u2, hub.u2, hubParameters.u2,
      portToPort: hub.u2 > hub.u1 ? 1 + hub.u2 - hub.u1 : 1 + hub.u1)
  }
}

/// What is written to switch U1 and U2 on for one device.
public struct Usb3LinkPlan: Equatable, Sendable {
  /// The port's inactivity timeouts: U1 in microseconds, U2 in units of
  /// 256 microseconds; zero leaves the state off.
  public let u1Timeout: UInt8
  public let u2Timeout: UInt8
  /// For the slot context: how long the device may take to answer.
  public let maxExitLatencyMicroseconds: UInt32
  /// The data of SET_SEL: U1 system and path exit latency, one byte each,
  /// then U2's, two bytes each, in microseconds.
  public let exitLatencies: [UInt8]

  /// Nil when neither state can be used. A state is left off when the
  /// device has no exit latency for it (it does not implement the state),
  /// when a periodic endpoint is served at least as often as the path
  /// takes to wake, or when a value does not fit where it has to be
  /// written. `serviceIntervals` are those of the device's periodic
  /// endpoints, in nanoseconds.
  public init?(
    parameters: Usb3LinkParameters, device: (u1: UInt32, u2: UInt32), serviceIntervals: [UInt64]
  ) {
    func microseconds(_ nanoseconds: UInt64) -> UInt64 { (nanoseconds + 999) / 1000 }
    let u1 = parameters.u1, u2 = parameters.u2
    let sel1 = microseconds(u1.systemExit), pel1 = microseconds(u1.pathExit)
    let sel2 = microseconds(u2.systemExit), pel2 = microseconds(u2.pathExit)
    // SET_SEL carries both states' values; a device told nonsense about
    // one cannot be trusted with the other.
    guard sel1 <= 0xff, pel1 <= 0xff, sel2 <= 0xffff, pel2 <= 0xffff else { return nil }
    var timeout1: UInt64 = 0
    var timeout2: UInt64 = 0
    if device.u1 != 0, serviceIntervals.allSatisfy({ $0 > u1.maxExit }) {
      timeout1 = max(1, microseconds(max(u1.systemExit, u1.pathExit)))
      if timeout1 > 127 { timeout1 = 0 }
    }
    if device.u2 != 0, serviceIntervals.allSatisfy({ $0 > u2.maxExit }) {
      timeout2 = max(1, (max(u2.systemExit, u2.pathExit) + 255_999) / 256_000)
      if timeout2 > 254 { timeout2 = 0 }
    }
    let exit = microseconds(timeout2 != 0 ? max(u1.maxExit, u2.maxExit) : u1.maxExit)
    guard timeout1 != 0 || timeout2 != 0, exit <= 0xffff else { return nil }
    u1Timeout = UInt8(timeout1)
    u2Timeout = UInt8(timeout2)
    maxExitLatencyMicroseconds = UInt32(timeout1 != 0 || timeout2 != 0 ? exit : 0)
    exitLatencies = [
      UInt8(sel1), UInt8(pel1), UInt8(sel2 & 0xff), UInt8(sel2 >> 8), UInt8(pel2 & 0xff),
      UInt8(pel2 >> 8),
    ]
  }

  /// The plan with one state taken out, or nil when nothing is left.
  func keeping(u1: Bool, u2: Bool, parameters: Usb3LinkParameters) -> Usb3LinkPlan? {
    let first = u1 ? u1Timeout : 0
    let second = u2 ? u2Timeout : 0
    guard first != 0 || second != 0 else { return nil }
    let exit = second != 0 ? max(parameters.u1.maxExit, parameters.u2.maxExit) : parameters.u1.maxExit
    return Usb3LinkPlan(
      u1Timeout: first, u2Timeout: second,
      maxExitLatencyMicroseconds: UInt32((exit + 999) / 1000), exitLatencies: exitLatencies)
  }
  private init(
    u1Timeout: UInt8, u2Timeout: UInt8, maxExitLatencyMicroseconds: UInt32, exitLatencies: [UInt8]
  ) {
    self.u1Timeout = u1Timeout
    self.u2Timeout = u2Timeout
    self.maxExitLatencyMicroseconds = maxExitLatencyMicroseconds
    self.exitLatencies = exitLatencies
  }
}

/// What is written to switch hardware L1 on for one device on a root port.
public struct Usb2LinkPlan: Equatable, Sendable {
  /// The exit time the device is told with each L1 request, as the port
  /// encodes it: BESL on a port that speaks it, HIRD otherwise.
  public let exitEncoding: UInt8
  public let usesBESL: Bool
  /// On a BESL port: how long the device may take to answer, for the slot
  /// context, and the deeper exit time the controller may use instead once
  /// the link has idled past the L1 timeout.
  public let maxExitLatencyMicroseconds: UInt32
  public let deepBESL: UInt8?

  /// What each BESL value stands for, in microseconds (USB 2.0 link power
  /// management errata, best effort service latency).
  public static let beslMicroseconds: [UInt32] = [
    125, 150, 200, 300, 400, 500, 1000, 2000, 3000, 4000, 5000, 6000, 7000, 8000, 9000, 10000,
  ]
  /// How long the link idles in L1 before the controller may go deeper.
  static let l1TimeoutMicroseconds: UInt32 = 512
  /// The exit time used with a device that recommends none: it is long
  /// enough for devices that read the field as HIRD and for those that
  /// read it as BESL.
  static let defaultBESL: UInt8 = 4

  /// Nil when the device does not take L1. `portExitMicroseconds` is what
  /// the root port itself needs to resume (HCSPARAMS3, U2 device exit
  /// latency).
  public init?(device: UsbLinkCapabilities, portSpeaksBESL: Bool, portExitMicroseconds: UInt32) {
    guard device.l1 else { return nil }
    usesBESL = portSpeaksBESL
    if portSpeaksBESL {
      let value = device.baselineBESL ?? Self.defaultBESL
      exitEncoding = value
      maxExitLatencyMicroseconds = Self.beslMicroseconds[Int(value)]
      deepBESL = device.deepBESL
      return
    }
    // The port's own need comes first; what the device recommends is
    // added to it.
    var host: UInt32
    var own: UInt32 = 0
    if device.besl {
      host = UInt32(Self.beslMicroseconds.firstIndex { $0 >= portExitMicroseconds } ?? 15)
      own = UInt32(device.baselineBESL ?? device.deepBESL ?? 0)
    } else {
      // HIRD counts 75 microsecond steps above 50.
      host = portExitMicroseconds <= 50 ? 0 : (portExitMicroseconds - 51) / 75 + 1
    }
    host = min(host, 15)
    exitEncoding = UInt8(min(host + own, 15))
    maxExitLatencyMicroseconds = 0
    deepBESL = nil
  }

  /// PORTPMSC without the enable bit: remote wake, the exit time and the
  /// slot the L1 requests are for.
  func powerManagement(slot: UInt8) -> UInt32 {
    1 << 3 | UInt32(exitEncoding) << 4 | UInt32(slot) << 8
  }
  /// PORTHLPMC, on a BESL port.
  var hardwareControl: UInt32 {
    let timeout = Self.l1TimeoutMicroseconds / 256
    guard let deepBESL else { return timeout << 2 }
    return 1 | timeout << 2 | UInt32(deepBESL) << 10
  }
}

/// A slot's link power management.
struct LinkState {
  var capabilities = UsbLinkCapabilities()
  /// Path latencies, kept for the devices below a hub.
  var parameters: Usb3LinkParameters?
  var usb2: Usb2LinkPlan?
  /// The USB 3 plan in force.
  var usb3: Usb3LinkPlan?
  var enabled = UsbLinkPower()
  var deviceU1 = false
  var deviceU2 = false
  /// Switched off for a suspend; switched on again by the resume.
  var paused = false
  /// Switched off by `setLinkPowerManagement`.
  var declined = false
  var capabilitiesAllowAny: Bool {
    capabilities.l1 || capabilities.u1ExitMicroseconds != nil
  }
}

extension XHCIController {
  /// The link power management in force for a device; nil when there is no
  /// such device.
  public func linkPower(slot: UInt8) -> UsbLinkPower? { slots[slot]?.link.enabled }

  /// Switches a device's link power management off, for a class driver
  /// that cannot afford the exit latency, or on again. Returns what is in
  /// force afterwards; switching on a device that cannot do it changes
  /// nothing and is not an error.
  public func setLinkPowerManagement(slot id: UInt8, enabled: Bool)
    -> Result<UsbLinkPower, DriverError>
  {
    guard let slot = slots[id] else { return .failure(.deviceRemoved) }
    guard !asleep else { return .failure(.invalidRequest("host controller is suspended")) }
    do throws(DriverError) {
      slot.link.declined = !enabled
      if slot.suspended {
        // Off already; the resume looks at `declined`.
        slot.link.paused = enabled && slot.link.capabilitiesAllowAny
      } else if enabled {
        if !slot.link.enabled.isEnabled { try enableLinkPower(slot) }
      } else {
        try disableLinkPower(slot)
      }
      return .success(slot.link.enabled)
    } catch { return .failure(error) }
  }

  // MARK: Enumeration

  /// Learns what a freshly configured device can do and switches on what
  /// its path allows. Only a failing controller is an error.
  func startLinkPower(_ slot: Slot, _ descriptor: UsbDeviceDescriptor) throws(DriverError) {
    // Devices older than USB 2.0 with the LPM addendum have no BOS.
    guard descriptor.usbVersion >= 0x0201 else { return }
    do throws(DriverError) {
      let setup = UsbSetup(requestType: 0x80, request: 6, value: 0x0f00, index: 0)
      let head = try control(slot: slot.id, setup, .input(length: 5)).get()
      guard head.status == .completed, head.data.count == 5 else { return }
      let total = Int(head.data[2]) | Int(head.data[3]) << 8
      guard total >= 5, total <= 4096 else { return }
      let whole = try control(slot: slot.id, setup, .input(length: total)).get()
      guard whole.status == .completed, let capabilities = UsbLinkCapabilities(bos: whole.data)
      else { return }
      slot.link.capabilities = capabilities
      try enableLinkPower(slot)
    } catch {
      guard !dead else { throw error }
    }
  }

  /// The plan for a USB 3 device from its path as it is now.
  private func usb3Plan(_ slot: Slot) -> (Usb3LinkParameters, Usb3LinkPlan?)? {
    guard slot.speed.usesSuperSpeedEndpointCompanions,
      let u1 = slot.link.capabilities.u1ExitMicroseconds,
      let u2 = slot.link.capabilities.u2ExitMicroseconds
    else { return nil }
    var above = rootExitLatency
    var aboveParameters = Usb3LinkParameters()
    if let parent = slot.parent {
      // Every hub on the way has to describe itself too.
      guard let hub = slots[parent], let parameters = hub.link.parameters,
        let hubU1 = hub.link.capabilities.u1ExitMicroseconds,
        let hubU2 = hub.link.capabilities.u2ExitMicroseconds
      else { return nil }
      above = (hubU1, hubU2)
      aboveParameters = parameters
    }
    let parameters = Usb3LinkParameters(
      device: (u1, u2), hub: above, hubParameters: aboveParameters, hubsAbove: slot.path.count - 1)
    var intervals: [UInt64] = []
    for endpoint in slot.endpoints.values where endpoint.transferType != .bulk {
      intervals.append(125_000 << UInt64(min(max(endpoint.interval, 1), 16) - 1))
    }
    return (
      parameters,
      Usb3LinkPlan(parameters: parameters, device: (u1, u2), serviceIntervals: intervals)
    )
  }

  /// Tells the controller how long the device may take to answer.
  private func setMaxExitLatency(_ slot: Slot, _ microseconds: UInt32) throws(DriverError) {
    let words = slot.slotWords
    guard words.count == 4, words[1] & 0xffff != microseconds else { return }
    slot.slotWords[1] = words[1] & ~0xffff | microseconds & 0xffff
    do throws(DriverError) {
      try writeInput(slot, add: 1, endpoints: [:])
      try run(
        TRB(parameter: slot.input, type: TRBType.evaluateContext, flags: UInt32(slot.id) << 24))
    } catch {
      slot.slotWords = words
      throw error
    }
  }

  private func deviceFeature(_ slot: Slot, _ feature: UInt16, set: Bool) throws(DriverError)
    -> Bool
  {
    let done = try control(
      slot: slot.id, UsbSetup(requestType: 0, request: set ? 3 : 1, value: feature, index: 0)
    ).get()
    return done.status == .completed
  }

  /// Writes a USB 3 port's U1 and U2 timeouts and says which were taken.
  private func setTimeouts(_ slot: Slot, u1: UInt8, u2: UInt8) throws(DriverError)
    -> (u1: Bool, u2: Bool)
  {
    guard let parent = slot.parent else {
      let register = portRegister(slot.rootPort) + 0x04
      let value = try read32(register)
      try write32(register, value & ~0xffff | UInt32(u1) | UInt32(u2) << 8)
      // A controller that does not implement the timeouts reads back zero.
      let held = try read32(register)
      return (held & 0xff == UInt32(u1), held >> 8 & 0xff == UInt32(u2))
    }
    guard let hub = slots[parent], let port = slot.path.last else { throw .deviceRemoved }
    // PORT_U1_TIMEOUT and PORT_U2_TIMEOUT, with the timeout in the high
    // byte of wIndex (USB 3.2 section 10.16.2.10).
    var taken = (u1: false, u2: false)
    for (feature, timeout) in [(23, u1), (24, u2)] as [(UInt16, UInt8)] {
      let done = try control(
        slot: hub.id,
        UsbSetup(
          requestType: 0x23, request: 3, value: feature, index: UInt16(timeout) << 8 | UInt16(port))
      ).get()
      if feature == 23 { taken.u1 = done.status == .completed } else {
        taken.u2 = done.status == .completed
      }
    }
    return taken
  }

  /// Switches on what the device and its path allow. Whatever is refused
  /// on the way is left off; errors are the controller's or a removal.
  func enableLinkPower(_ slot: Slot) throws(DriverError) {
    guard !slot.link.declined, !slot.link.enabled.isEnabled else { return }
    if slot.speed.usesSuperSpeedEndpointCompanions {
      try enableUsb3(slot)
    } else {
      try enableUsb2(slot)
    }
  }

  private func enableUsb3(_ slot: Slot) throws(DriverError) {
    guard let (parameters, planned) = usb3Plan(slot) else { return }
    // A hub's path latencies stand whether or not its own link sleeps.
    slot.link.parameters = parameters
    guard var plan = planned else { return }
    // The device first: it has to know the latencies before its link may
    // sleep (USB 3.2 section 9.4.12).
    let told = try control(
      slot: slot.id, UsbSetup(requestType: 0, request: 48, value: 0, index: 0),
      .output(plan.exitLatencies)
    ).get()
    guard told.status == .completed else { return }
    // The controller next: it schedules around the latency from now on.
    try setMaxExitLatency(slot, plan.maxExitLatencyMicroseconds)
    let taken = try setTimeouts(slot, u1: plan.u1Timeout, u2: plan.u2Timeout)
    let wantU1 = plan.u1Timeout != 0, wantU2 = plan.u2Timeout != 0
    guard
      let kept = plan.keeping(
        u1: wantU1 && taken.u1, u2: wantU2 && taken.u2, parameters: parameters)
    else {
      _ = try setTimeouts(slot, u1: 0, u2: 0)
      try setMaxExitLatency(slot, 0)
      return
    }
    if kept != plan {
      _ = try setTimeouts(slot, u1: kept.u1Timeout, u2: kept.u2Timeout)
      try setMaxExitLatency(slot, kept.maxExitLatencyMicroseconds)
      plan = kept
    }
    slot.link.usb3 = plan
    slot.link.enabled.u1 = plan.u1Timeout != 0
    slot.link.enabled.u2 = plan.u2Timeout != 0
    slot.link.enabled.maxExitLatencyMicroseconds = plan.maxExitLatencyMicroseconds
    // The device may ask for the states too; one that will not is fine.
    if plan.u1Timeout != 0 { slot.link.deviceU1 = try deviceFeature(slot, 48, set: true) }
    if plan.u2Timeout != 0 { slot.link.deviceU2 = try deviceFeature(slot, 49, set: true) }
    slot.link.enabled.deviceInitiated = slot.link.deviceU1 || slot.link.deviceU2
  }

  private func enableUsb2(_ slot: Slot) throws(DriverError) {
    // Hardware L1 is a root port's doing, and a hub's link carries
    // everything below it.
    guard slot.parent == nil, slot.hub == nil, slot.speed == .high || slot.speed == .full,
      portHardwareLPM[Int(slot.rootPort) - 1],
      let plan = Usb2LinkPlan(
        device: slot.link.capabilities, portSpeaksBESL: portBESL[Int(slot.rootPort) - 1],
        portExitMicroseconds: rootExitLatency.u2)
    else { return }
    let register = portRegister(slot.rootPort)
    if plan.usesBESL {
      try setMaxExitLatency(slot, plan.maxExitLatencyMicroseconds)
      try write32(register + 0x0c, plan.hardwareControl)
    }
    let keep = try read32(register + 0x04) & ~0x1_ffff
    try write32(register + 0x04, keep | plan.powerManagement(slot: slot.id))
    try write32(register + 0x04, keep | plan.powerManagement(slot: slot.id) | 1 << 16)
    guard try read32(register + 0x04) & 0x1_fff8 == plan.powerManagement(slot: slot.id) | 1 << 16
    else {
      // The port did not take it.
      try write32(register + 0x04, keep)
      if plan.usesBESL { try setMaxExitLatency(slot, 0) }
      return
    }
    slot.link.usb2 = plan
    slot.link.enabled.l1 = true
    slot.link.enabled.maxExitLatencyMicroseconds = plan.maxExitLatencyMicroseconds
  }

  /// Switches everything off and brings the link to U0.
  func disableLinkPower(_ slot: Slot) throws(DriverError) {
    guard slot.link.enabled.isEnabled else { return }
    if slot.link.enabled.l1 {
      let register = portRegister(slot.rootPort)
      try write32(register + 0x04, try read32(register + 0x04) & ~0x1_ffff)
      slot.link.enabled.l1 = false
      // A link caught in L1 is brought back by the port.
      let value = try read32(register)
      if value & 1 != 0, value >> 5 & 0xf == 2 {
        try write32(register, value & Self.portPreserve | 1 << 16)
        try awaitRegister(register, mask: 0xf << 5, equals: 0, timeout: 100_000)
      }
    } else {
      // The port stops asking first, then the device.
      _ = try setTimeouts(slot, u1: 0, u2: 0)
      slot.link.enabled.u1 = false
      slot.link.enabled.u2 = false
      if slot.link.deviceU1 { _ = try deviceFeature(slot, 48, set: false) }
      if slot.link.deviceU2 { _ = try deviceFeature(slot, 49, set: false) }
      slot.link.deviceU1 = false
      slot.link.deviceU2 = false
      slot.link.enabled.deviceInitiated = false
    }
    slot.link.usb2 = nil
    slot.link.usb3 = nil
    slot.link.enabled.maxExitLatencyMicroseconds = 0
    try setMaxExitLatency(slot, 0)
  }

  // MARK: Suspend, resume and change

  /// Before a suspend: the link is taken out of U1, U2 and L1 for good.
  func pauseLinkPower(_ slot: Slot) throws(DriverError) {
    guard slot.link.enabled.isEnabled else { return }
    try disableLinkPower(slot)
    slot.link.paused = true
  }

  /// After a resume, or a suspend that did not happen. A device that will
  /// not take it again simply runs without.
  func resumeLinkPower(_ slot: Slot) {
    guard slot.link.paused else { return }
    slot.link.paused = false
    do throws(DriverError) {
      try enableLinkPower(slot)
    } catch {}
  }

  /// After the device's endpoints changed: a periodic endpoint served more
  /// often than the path can wake takes its sleep states away, and one
  /// that left gives them back.
  func replanLinkPower(_ slot: Slot) {
    guard slot.speed.usesSuperSpeedEndpointCompanions, !slot.link.declined, !slot.suspended,
      let (_, plan) = usb3Plan(slot), plan != slot.link.usb3
    else { return }
    do throws(DriverError) {
      try disableLinkPower(slot)
      try enableLinkPower(slot)
    } catch {}
  }

  /// The device is gone or going: its root port keeps nothing of it.
  func forgetLinkPower(_ slot: Slot) {
    guard !dead, slot.parent == nil, slot.link.enabled.isEnabled else { return }
    let register = portRegister(slot.rootPort) + 0x04
    do throws(DriverError) {
      let value = try read32(register)
      try write32(register, value & ~(slot.link.enabled.l1 ? 0x1_ffff : 0xffff))
    } catch {}
    slot.link.enabled = UsbLinkPower()
  }
}
