import TarwinDeviceKit

// Device models for the simulated xHCI controller (DeviceKit.md section
// 20.3: register-level models written in Swift). A model answers the
// transactions a real device would: standard requests from its descriptors,
// class requests and data from the subclass.

/// What a device does with one transaction.
public enum SimulatedResponse: Equatable, Sendable {
  /// IN data, or the data stage of a control read.
  case data([UInt8])
  /// OUT data or a request without data was taken.
  case ack
  /// Nothing yet: the host asks again later.
  case nak
  case stall
  /// No handshake at all; the host sees a transaction error.
  case silent
}

public struct SimulatedSetup: Equatable, Sendable {
  public let requestType: UInt8
  public let request: UInt8
  public let value: UInt16
  public let index: UInt16
  public let length: UInt16
}

/// Virtual time shared by the controller and every device on its bus.
public final class SimulatedClock {
  public internal(set) var microseconds: UInt64 = 0
  public init() {}
}

public struct SimulatedEndpoint: Sendable {
  public var address: UInt8
  /// bmAttributes: transfer type in bits 0 and 1.
  public var attributes: UInt8
  /// wMaxPacketSize as on the wire (high-speed additional transactions in bits 11 and 12).
  public var maxPacket: UInt16
  public var interval: UInt8
  /// SuperSpeed companion: bMaxBurst, bmAttributes, wBytesPerInterval.
  public var companion: (burst: UInt8, attributes: UInt8, bytesPerInterval: UInt16)?
  /// The two bytes an audio class endpoint descriptor adds (bRefresh,
  /// bSynchAddress); with them the descriptor is nine bytes long.
  public var audio: (refresh: UInt8, synchAddress: UInt8)?
  /// Class-specific descriptors that follow the endpoint descriptor.
  public var extra: [UInt8] = []
  public init(
    address: UInt8, attributes: UInt8, maxPacket: UInt16, interval: UInt8,
    companion: (burst: UInt8, attributes: UInt8, bytesPerInterval: UInt16)? = nil
  ) {
    self.address = address
    self.attributes = attributes
    self.maxPacket = maxPacket
    self.interval = interval
    self.companion = companion
  }
}

public struct SimulatedInterface: Sendable {
  public var number: UInt8
  public var alternate: UInt8
  public var classCode: UInt8
  public var subclass: UInt8
  public var interfaceProtocol: UInt8
  public var endpoints: [SimulatedEndpoint]
  /// Class-specific descriptors that follow the interface descriptor.
  public var extra: [UInt8]
  public init(
    number: UInt8, alternate: UInt8 = 0, classCode: UInt8, subclass: UInt8 = 0,
    interfaceProtocol: UInt8 = 0, endpoints: [SimulatedEndpoint], extra: [UInt8] = []
  ) {
    self.number = number
    self.alternate = alternate
    self.classCode = classCode
    self.subclass = subclass
    self.interfaceProtocol = interfaceProtocol
    self.endpoints = endpoints
    self.extra = extra
  }
}

public struct SimulatedConfiguration: Sendable {
  public var value: UInt8
  /// bmAttributes: bit 6 self-powered, bit 5 remote wakeup.
  public var attributes: UInt8
  /// bMaxPower as on the wire (2 mA units, 8 mA at SuperSpeed).
  public var maxPower: UInt8
  public var interfaces: [SimulatedInterface]
  public init(value: UInt8 = 1, attributes: UInt8 = 0x80, maxPower: UInt8 = 50, interfaces: [SimulatedInterface]) {
    self.value = value
    self.attributes = attributes
    self.maxPower = maxPower
    self.interfaces = interfaces
  }

  func bytes(superSpeed: Bool) -> [UInt8] {
    var body: [UInt8] = []
    for interface in interfaces {
      body += [
        9, 4, interface.number, interface.alternate, UInt8(interface.endpoints.count),
        interface.classCode, interface.subclass, interface.interfaceProtocol, 0,
      ]
      body += interface.extra
      for endpoint in interface.endpoints {
        body += [
          endpoint.audio == nil ? 7 : 9, 5, endpoint.address, endpoint.attributes,
          UInt8(endpoint.maxPacket & 0xff), UInt8(endpoint.maxPacket >> 8), endpoint.interval,
        ]
        if let audio = endpoint.audio { body += [audio.refresh, audio.synchAddress] }
        if superSpeed {
          let companion = endpoint.companion ?? (0, 0, endpoint.attributes & 3 == 2 ? 0 : endpoint.maxPacket)
          body += [
            6, 0x30, companion.burst, companion.attributes,
            UInt8(companion.bytesPerInterval & 0xff), UInt8(companion.bytesPerInterval >> 8),
          ]
        }
        body += endpoint.extra
      }
    }
    let total = 9 + body.count
    let numbers = Set(interfaces.map(\.number))
    return [9, 2, UInt8(total & 0xff), UInt8(total >> 8), UInt8(numbers.count), value, 0, attributes, maxPower]
      + body
  }
}

/// A BOS descriptor with the USB 2.0 extension (LPM) and SuperSpeed
/// capabilities a device declares.
public func simulatedBOS(
  lpm: (besl: Bool, baseline: UInt8?, deep: UInt8?)?, exitLatency: (u1: UInt8, u2: UInt16)?
) -> [UInt8] {
  var capabilities: [[UInt8]] = []
  if let lpm {
    var attributes: UInt32 = 1 << 1
    if lpm.besl { attributes |= 1 << 2 }
    if let baseline = lpm.baseline { attributes |= 1 << 3 | UInt32(baseline) << 8 }
    if let deep = lpm.deep { attributes |= 1 << 4 | UInt32(deep) << 12 }
    capabilities.append([
      7, 0x10, 2, UInt8(attributes & 0xff), UInt8(attributes >> 8 & 0xff), 0, 0,
    ])
  }
  if let exitLatency {
    capabilities.append([
      10, 0x10, 3, 0, 0x0e, 0, 1, exitLatency.u1, UInt8(exitLatency.u2 & 0xff),
      UInt8(exitLatency.u2 >> 8),
    ])
  }
  let total = 5 + capabilities.reduce(0) { $0 + $1.count }
  return [5, 0x0f, UInt8(total & 0xff), UInt8(total >> 8), UInt8(capabilities.count)]
    + capabilities.flatMap { $0 }
}

/// A device on the simulated bus. The base class answers the standard
/// requests of chapter 9 from the descriptors it was given; subclasses add
/// class requests and data.
open class SimulatedUsbDevice {
  public let speed: UsbSpeed
  public var usbVersion: UInt16
  public var deviceClass: UInt8 = 0
  public var vendor: UInt16 = 0x1209
  public var product: UInt16 = 0x0001
  public var serial: String?
  /// Further string descriptors by index, for class descriptors that name
  /// one (index 3 is the serial number when the device has one).
  public var strings: [UInt8: String] = [:]
  public var configurations: [SimulatedConfiguration]
  public var bos: [UInt8]?
  public var selfPowered = false

  public internal(set) var address: UInt8 = 0
  public internal(set) var configuration: UInt8 = 0
  public internal(set) var alternates: [UInt8: UInt8] = [:]
  public internal(set) var remoteWakeArmed = false
  public internal(set) var functionWake: Set<UInt8> = []
  public internal(set) var u1Enabled = false
  public internal(set) var u2Enabled = false
  /// What SET_SEL told the device, six bytes.
  public internal(set) var exitLatencies: [UInt8]?
  public internal(set) var suspended = false
  public internal(set) var halted: Set<UInt8> = []
  /// Bus resets the device has seen.
  public internal(set) var resets = 0
  /// Requests the device refused because the host broke the protocol.
  public internal(set) var protocolErrors: [String] = []
  /// Set by the port the device is plugged into.
  var wake: (() -> Void)?
  public internal(set) var clock = SimulatedClock()
  /// When set, the device answers nothing (a hung device).
  public var unresponsive = false
  /// Called with every answer the device gives before the host sees it:
  /// fuzzing makes the device misbehave here.
  public var tamper: ((SimulatedResponse) -> SimulatedResponse)?
  func answered(_ response: SimulatedResponse) -> SimulatedResponse { tamper?(response) ?? response }

  public init(speed: UsbSpeed, configurations: [SimulatedConfiguration], usbVersion: UInt16? = nil) {
    self.speed = speed
    self.configurations = configurations
    self.usbVersion = usbVersion ?? (speed.usesSuperSpeedEndpointCompanions ? 0x0320 : 0x0200)
  }

  var isSuperSpeed: Bool { speed.usesSuperSpeedEndpointCompanions }
  open var controlPacketBytes: UInt8 { isSuperSpeed ? 9 : speed == .low ? 8 : 64 }

  open func deviceDescriptor() -> [UInt8] {
    [
      18, 1, UInt8(usbVersion & 0xff), UInt8(usbVersion >> 8), deviceClass, 0,
      deviceClass == 9 ? (isSuperSpeed ? 3 : speed == .high ? 1 : 0) : 0, controlPacketBytes,
      UInt8(vendor & 0xff), UInt8(vendor >> 8), UInt8(product & 0xff), UInt8(product >> 8), 0, 1,
      0, 0, serial == nil ? 0 : 3, UInt8(configurations.count),
    ]
  }

  /// The endpoints of the selected configuration's current settings.
  public var activeEndpoints: [SimulatedEndpoint] {
    guard let selected = configurations.first(where: { $0.value == configuration }) else { return [] }
    return selected.interfaces.filter { $0.alternate == alternates[$0.number] ?? 0 }.flatMap(\.endpoints)
  }
  public func endpoint(_ address: UInt8) -> SimulatedEndpoint? {
    activeEndpoints.first { $0.address == address }
  }

  /// A bus reset: back to the default state.
  open func reset() {
    address = 0
    configuration = 0
    alternates = [:]
    remoteWakeArmed = false
    functionWake = []
    u1Enabled = false
    u2Enabled = false
    exitLatencies = nil
    suspended = false
    halted = []
    resets += 1
  }

  /// Signals remote wakeup; returns whether the device was suspended and
  /// allowed to.
  @discardableResult public func signalWake() -> Bool {
    guard suspended, remoteWakeArmed || !functionWake.isEmpty, let wake else { return false }
    wake()
    return true
  }

  /// Class and vendor requests. `nil` means the device has no such request.
  open func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? { nil }
  /// Bulk and interrupt IN.
  open func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse { .nak }
  /// Bulk and interrupt OUT.
  open func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse { .ack }
  /// One isochronous IN service interval; `nil` when the device sends nothing.
  open func isochronousInput(endpoint: UInt8, length: Int) -> [UInt8]? { nil }
  open func isochronousOutput(endpoint: UInt8, data: [UInt8]) {}
  /// An alternate setting was selected.
  open func interfaceChanged(_ interface: UInt8, alternate: UInt8) {}

  /// Records something the host did that the device's class does not
  /// allow; for device models outside this module.
  public func noteProtocolError(_ reason: String) { protocolErrors.append(reason) }

  private func refuse(_ reason: String) -> SimulatedResponse {
    protocolErrors.append(reason)
    return .stall
  }

  /// A control transfer addressed to the device.
  public func control(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse {
    if unresponsive { return .nak }
    let recipient = setup.requestType & 0x1f
    guard setup.requestType & 0x60 == 0 else { return classRequest(setup, data) ?? .stall }
    switch (setup.request, recipient) {
    case (6, _) where setup.requestType & 0x80 != 0:
      switch UInt8(setup.value >> 8) {
      case 1: return .data(deviceDescriptor())
      case 2:
        let index = Int(setup.value & 0xff)
        guard index < configurations.count else { return .stall }
        return .data(configurations[index].bytes(superSpeed: isSuperSpeed))
      case 3:
        if setup.value & 0xff == 0 { return .data([4, 3, 0x09, 0x04]) }
        let text: String
        if setup.value & 0xff == 3, let serial {
          text = serial
        } else if let other = strings[UInt8(setup.value & 0xff)] {
          text = other
        } else {
          return .stall
        }
        var out: [UInt8] = [0, 3]
        for unit in text.utf16 { out += [UInt8(unit & 0xff), UInt8(unit >> 8)] }
        out[0] = UInt8(out.count)
        return .data(out)
      case 0x0f:
        guard let bos else { return .stall }
        return .data(bos)
      default: return classRequest(setup, data) ?? .stall
      }
    case (5, 0):
      guard address == 0 || setup.value == UInt16(address) else {
        return refuse("SET_ADDRESS on a device that already has one")
      }
      address = UInt8(setup.value & 0x7f)
      return .ack
    case (9, 0):
      guard address != 0 else { return refuse("SET_CONFIGURATION before SET_ADDRESS") }
      guard setup.value == 0 || configurations.contains(where: { UInt16($0.value) == setup.value })
      else { return .stall }
      configuration = UInt8(setup.value)
      alternates = [:]
      halted = []
      return .ack
    case (8, 0): return .data([configuration])
    case (0, 0):
      let attributes = configurations.first { $0.value == configuration }?.attributes ?? 0
      var status: UInt8 = selfPowered || attributes & 0x40 != 0 ? 1 : 0
      if remoteWakeArmed { status |= 2 }
      if u1Enabled { status |= 4 }
      if u2Enabled { status |= 8 }
      return .data([status, 0])
    case (0, 1): return .data([functionWake.contains(UInt8(setup.index & 0xff)) ? 3 : 1, 0])
    case (0, 2): return .data([halted.contains(UInt8(setup.index & 0xff)) ? 1 : 0, 0])
    case (1, 0), (3, 0):
      let set = setup.request == 3
      let attributes = configurations.first { $0.value == configuration }?.attributes ?? 0
      switch setup.value {
      case 1:
        guard !isSuperSpeed, attributes & 0x20 != 0 else { return .stall }
        remoteWakeArmed = set
      case 48, 49:
        guard isSuperSpeed, configuration != 0 else { return .stall }
        guard !set || exitLatencies != nil else {
          return refuse("link sleep enabled before SET_SEL")
        }
        if setup.value == 48 { u1Enabled = set } else { u2Enabled = set }
      default: return .stall
      }
      return .ack
    case (3, 1) where setup.value == 0:
      // FUNCTION_SUSPEND: options in the high byte of wIndex.
      guard isSuperSpeed else { return .stall }
      let interface = UInt8(setup.index & 0xff)
      let attributes = configurations.first { $0.value == configuration }?.attributes ?? 0
      if setup.index & 0x0200 != 0 {
        guard attributes & 0x20 != 0 else { return .stall }
        functionWake.insert(interface)
      } else {
        functionWake.remove(interface)
      }
      return .ack
    case (1, 2) where setup.value == 0:
      halted.remove(UInt8(setup.index & 0xff))
      return .ack
    case (3, 2) where setup.value == 0:
      halted.insert(UInt8(setup.index & 0xff))
      return .ack
    case (11, 1):
      guard let selected = configurations.first(where: { $0.value == configuration }) else {
        return refuse("SET_INTERFACE on an unconfigured device")
      }
      let interface = UInt8(setup.index & 0xff), alternate = UInt8(setup.value & 0xff)
      guard selected.interfaces.contains(where: { $0.number == interface && $0.alternate == alternate })
      else { return .stall }
      alternates[interface] = alternate
      interfaceChanged(interface, alternate: alternate)
      return .ack
    case (10, 1): return .data([alternates[UInt8(setup.index & 0xff)] ?? 0])
    case (48, 0):
      guard isSuperSpeed, data.count == 6 else { return .stall }
      exitLatencies = data
      return .ack
    case (49, 0): return isSuperSpeed ? .ack : .stall
    default: return classRequest(setup, data) ?? .stall
    }
  }
}

/// A port a device plugs into: a root port of the controller or a
/// downstream port of a hub.
public final class SimulatedHubPort {
  public internal(set) var device: SimulatedUsbDevice?
  var powered = false
  /// The port power controller's over-current condition. It forces power
  /// off and keeps SetFeature(PORT_POWER) from restoring it while active.
  var overcurrent = false
  var enabled = false
  var suspended = false
  var resetDone: UInt64?
  var resumeDone: UInt64?
  /// USB 3 link state as the hub reports it.
  var link: UInt16 = 4
  var change: UInt16 = 0
  var u1Timeout: UInt8 = 0
  var u2Timeout: UInt8 = 0
}

/// A hub: USB 2 (with a transaction translator when it is high-speed) or
/// USB 3, by the speed it is given.
public final class SimulatedHub: SimulatedUsbDevice {
  public let ports: [SimulatedHubPort]
  /// TT think time code (hub descriptor wHubCharacteristics bits 5 and 6).
  public var thinkTime: UInt8 = 1
  /// bHubContrCurrent: the hub controller electronics' own draw in milliamps.
  public var controllerCurrent: UInt8 = 0
  /// SET_HUB_DEPTH's value, once told.
  public private(set) var depth: UInt16?
  /// Exit latencies the hub declares (BOS), for ports that hold timeouts.
  public var holdsTimeouts = true

  public init(speed: UsbSpeed, ports count: Int, selfPowered: Bool = true) {
    ports = (0..<count).map { _ in SimulatedHubPort() }
    let status = SimulatedEndpoint(
      address: 0x81, attributes: 3, maxPacket: UInt16(count / 8 + 1),
      interval: speed == .full ? 255 : 12)
    super.init(
      speed: speed,
      configurations: [
        SimulatedConfiguration(
          attributes: 0xa0 | (selfPowered ? 0x40 : 0), maxPower: selfPowered ? 0 : 50,
          interfaces: [SimulatedInterface(number: 0, classCode: 9, endpoints: [status])])
      ])
    deviceClass = 9
    self.selfPowered = selfPowered
    if speed.usesSuperSpeedEndpointCompanions {
      bos = simulatedBOS(lpm: nil, exitLatency: (u1: 1, u2: 100))
    }
  }

  public override func reset() {
    super.reset()
    depth = nil
    for port in ports {
      if let device = port.device, port.enabled { device.reset() }
      port.powered = false
      port.enabled = false
      port.suspended = false
      port.resetDone = nil
      port.resumeDone = nil
      port.change = port.device == nil ? 0 : 1
      port.link = port.device == nil ? 4 : 0
      port.u1Timeout = 0
      port.u2Timeout = 0
    }
  }

  /// Plugs a device into a downstream port (1-based).
  public func attach(_ device: SimulatedUsbDevice, port number: Int) {
    let port = ports[number - 1]
    port.device = device
    device.clock = clock
    device.reset()
    port.change |= 1
    port.enabled = false
    port.suspended = false
    if isSuperSpeed {
      // A SuperSpeed link trains by itself once the port has power.
      port.enabled = port.powered
      port.link = port.powered ? 0 : 4
    }
    device.wake = { [weak self, weak port] in
      guard let self, let port, port.suspended else { return }
      port.suspended = false
      port.device?.suspended = false
      if self.isSuperSpeed {
        port.link = 0
        port.change |= 1 << 6
      } else {
        port.change |= 1 << 2
      }
      // A suspended hub passes the wakeup on upstream.
      if self.suspended { self.wake?() }
    }
  }

  public func detach(port number: Int) {
    let port = ports[number - 1]
    guard port.device != nil else { return }
    port.device?.wake = nil
    port.device = nil
    port.enabled = false
    port.suspended = false
    port.resetDone = nil
    port.link = 4
    port.change |= 1
  }

  /// Puts a downstream port into or out of over-current. As in xHCI's root
  /// port model, attachment and the power fault are independent register
  /// facts; whether a particular phy still sees the unpowered device is not
  /// something the hub class status can represent beyond these bits.
  public func setOvercurrent(port number: Int, _ active: Bool) {
    let port = ports[number - 1]
    guard port.overcurrent != active else { return }
    port.overcurrent = active
    if active {
      port.powered = false
      port.enabled = false
      port.suspended = false
      port.resetDone = nil
      port.resumeDone = nil
      port.link = 4
    }
    port.change |= 1 << 3
  }

  /// The device a transaction for downstream port `number` reaches.
  func route(_ number: Int) -> SimulatedUsbDevice? {
    guard number >= 1, number <= ports.count else { return nil }
    let port = ports[number - 1]
    settle(port)
    guard port.powered, port.enabled, !port.suspended, !suspended else { return nil }
    return port.device
  }

  private func settle(_ port: SimulatedHubPort) {
    if let done = port.resetDone, clock.microseconds >= done {
      port.resetDone = nil
      port.change |= 1 << 4
      if let device = port.device {
        device.reset()
        port.enabled = true
        port.link = 0
      }
    }
    if let done = port.resumeDone, clock.microseconds >= done {
      port.resumeDone = nil
      port.suspended = false
      port.device?.suspended = false
      if isSuperSpeed {
        port.link = 0
        port.change |= 1 << 6
      } else {
        port.change |= 1 << 2
      }
    }
  }

  private func status(_ port: SimulatedHubPort) -> [UInt8] {
    settle(port)
    var status: UInt16 = 0
    if port.device != nil { status |= 1 }
    if port.enabled { status |= 1 << 1 }
    if port.overcurrent { status |= 1 << 3 }
    if port.resetDone != nil { status |= 1 << 4 }
    if isSuperSpeed {
      let link: UInt16 = port.suspended ? 3 : port.device == nil ? 4 : port.link
      status |= link << 5
      if port.powered { status |= 1 << 9 }
    } else {
      if port.suspended { status |= 1 << 2 }
      if port.powered { status |= 1 << 8 }
      if let device = port.device {
        if device.speed == .low { status |= 1 << 9 }
        if device.speed == .high { status |= 1 << 10 }
      }
    }
    return [
      UInt8(status & 0xff), UInt8(status >> 8), UInt8(port.change & 0xff), UInt8(port.change >> 8),
    ]
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    let number = Int(setup.index & 0xff)
    switch (setup.requestType, setup.request) {
    case (0xa0, 6):
      let characteristics = UInt8(thinkTime << 5 | 1)
      if isSuperSpeed {
        guard setup.value >> 8 == 0x2a else { return .stall }
        return .data([12, 0x2a, UInt8(ports.count), 1, 0, 10, controllerCurrent, 2, 0, 0, 0, 0])
      }
      guard setup.value >> 8 == 0x29 else { return .stall }
      return .data([9, 0x29, UInt8(ports.count), characteristics, 0, 10, controllerCurrent, 0, 0xff])
    case (0xa0, 0): return .data([0, 0, 0, 0])
    case (0x20, 12):
      guard isSuperSpeed, setup.value <= 4 else { return .stall }
      depth = setup.value
      return .ack
    case (0xa3, 0):
      guard number >= 1, number <= ports.count else { return .stall }
      return .data(status(ports[number - 1]))
    case (0x23, 3):
      guard number >= 1, number <= ports.count else { return .stall }
      let port = ports[number - 1]
      settle(port)
      switch setup.value {
      case 8:
        port.powered = !port.overcurrent
        if isSuperSpeed, port.device != nil, port.powered {
          port.enabled = true
          port.link = 0
        }
      case 4:
        guard port.powered else { return .stall }
        port.enabled = false
        port.suspended = false
        port.resetDone = clock.microseconds + 10_000
      case 2:
        guard !isSuperSpeed, port.enabled else { return .stall }
        port.suspended = true
        port.device?.suspended = true
      case 5:
        guard isSuperSpeed, port.device != nil else { return .stall }
        switch setup.index >> 8 {
        case 3:
          port.suspended = true
          port.device?.suspended = true
        case 0:
          if port.suspended { port.resumeDone = clock.microseconds + 5_000 }
        default: return .stall
        }
      case 23, 24:
        guard isSuperSpeed, holdsTimeouts else { return .stall }
        if setup.value == 23 { port.u1Timeout = UInt8(setup.index >> 8) } else {
          port.u2Timeout = UInt8(setup.index >> 8)
        }
      default: return .stall
      }
      return .ack
    case (0x23, 1):
      guard number >= 1, number <= ports.count else { return .stall }
      let port = ports[number - 1]
      settle(port)
      switch setup.value {
      case 16...20: port.change &= ~(1 << (setup.value - 16))
      case 29: port.change &= ~(1 << 5)
      case 25: port.change &= ~(1 << 6)
      case 26: port.change &= ~(1 << 7)
      case 2:
        guard !isSuperSpeed else { return .stall }
        if port.suspended { port.resumeDone = clock.microseconds + 20_000 }
      case 1: port.enabled = false
      case 8: port.powered = false
      default: return .stall
      }
      return .ack
    default: return nil
    }
  }

  /// The timeouts a port was given (USB 3 hubs).
  public func timeouts(port number: Int) -> (u1: UInt8, u2: UInt8) {
    (ports[number - 1].u1Timeout, ports[number - 1].u2Timeout)
  }

  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x81 else { return .silent }
    var bitmap = [UInt8](repeating: 0, count: ports.count / 8 + 1)
    var any = false
    for (index, port) in ports.enumerated() {
      settle(port)
      if port.change != 0 {
        bitmap[(index + 1) / 8] |= 1 << UInt8((index + 1) % 8)
        any = true
      }
    }
    return any ? .data(bitmap) : .nak
  }
}

/// A boot-protocol keyboard: one interrupt IN endpoint, reports queued by
/// the test.
public final class SimulatedKeyboard: SimulatedUsbDevice {
  public static let reportDescriptor: [UInt8] = [
    0x05, 0x01, 0x09, 0x06, 0xa1, 0x01, 0x05, 0x07, 0x19, 0xe0, 0x29, 0xe7, 0x15, 0x00, 0x25,
    0x01, 0x75, 0x01, 0x95, 0x08, 0x81, 0x02, 0x95, 0x01, 0x75, 0x08, 0x81, 0x01, 0x95, 0x05,
    0x75, 0x01, 0x05, 0x08, 0x19, 0x01, 0x29, 0x05, 0x91, 0x02, 0x95, 0x01, 0x75, 0x03, 0x91,
    0x01, 0x95, 0x06, 0x75, 0x08, 0x15, 0x00, 0x25, 0x65, 0x05, 0x07, 0x19, 0x00, 0x29, 0x65,
    0x81, 0x00, 0xc0,
  ]
  public var reports: [[UInt8]] = []
  public private(set) var lights: UInt8 = 0

  public init(speed: UsbSpeed = .low, remoteWake: Bool = true) {
    let count = Self.reportDescriptor.count
    let hid: [UInt8] = [9, 0x21, 0x11, 0x01, 0, 1, 0x22, UInt8(count & 0xff), UInt8(count >> 8)]
    super.init(
      speed: speed,
      configurations: [
        SimulatedConfiguration(
          attributes: remoteWake ? 0xa0 : 0x80, maxPower: 50,
          interfaces: [
            SimulatedInterface(
              number: 0, classCode: 3, subclass: 1, interfaceProtocol: 1,
              endpoints: [
                SimulatedEndpoint(
                  address: 0x81, attributes: 3, maxPacket: 8, interval: speed == .high ? 7 : 10)
              ], extra: hid)
          ])
      ], usbVersion: 0x0200)
    product = 0x0010
  }

  /// Queues a key press; a suspended keyboard armed for it wakes the bus.
  public func press(_ usage: UInt8) {
    reports.append([0, 0, usage, 0, 0, 0, 0, 0])
    reports.append([0, 0, 0, 0, 0, 0, 0, 0])
    signalWake()
  }

  public override func classRequest(_ setup: SimulatedSetup, _ data: [UInt8]) -> SimulatedResponse? {
    switch (setup.requestType, setup.request) {
    case (0x81, 6) where setup.value >> 8 == 0x22: return .data(Self.reportDescriptor)
    case (0x21, 0x0a), (0x21, 0x0b): return .ack
    case (0x21, 0x09):
      lights = data.first ?? 0
      return .ack
    case (0xa1, 0x01): return .data([0, 0, 0, 0, 0, 0, 0, 0])
    default: return nil
    }
  }
  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x81 else { return .silent }
    return reports.isEmpty ? .nak : .data(reports.removeFirst())
  }
}

/// A vendor device for data-path tests: bulk OUT is echoed on bulk IN
/// (per stream at SuperSpeed), an isochronous IN endpoint counts, an
/// isochronous OUT endpoint records. Its streaming interface is idle in
/// alternate 0.
public final class SimulatedLoopback: SimulatedUsbDevice {
  private var echoes: [UInt16: [[UInt8]]] = [:]
  public private(set) var played: [[UInt8]] = []
  private var counter: UInt8 = 0
  /// Stalls the next bulk IN.
  public var stallNextInput = false
  /// Bytes an isochronous IN interval carries; fewer than asked is a short packet.
  public var capturePacketBytes = 64

  public init(speed: UsbSpeed, lpm: Bool = false, isochronousPacket: UInt16 = 192) {
    let packet: UInt16 = speed.usesSuperSpeedEndpointCompanions ? 1024 : speed == .high ? 512 : 64
    let bulk = [
      SimulatedEndpoint(address: 0x01, attributes: 2, maxPacket: packet, interval: 0, companion: (0, 4, 0)),
      SimulatedEndpoint(address: 0x81, attributes: 2, maxPacket: packet, interval: 0, companion: (0, 4, 0)),
    ]
    let interval: UInt8 = speed == .full ? 1 : 4
    let streaming = [
      SimulatedEndpoint(
        address: 0x82, attributes: 0x05, maxPacket: isochronousPacket, interval: interval,
        companion: (0, 0, isochronousPacket)),
      SimulatedEndpoint(
        address: 0x02, attributes: 0x05, maxPacket: isochronousPacket, interval: interval,
        companion: (0, 0, isochronousPacket)),
    ]
    super.init(
      speed: speed,
      configurations: [
        SimulatedConfiguration(
          attributes: 0xa0, maxPower: 50,
          interfaces: [
            SimulatedInterface(number: 0, classCode: 0xff, endpoints: bulk),
            SimulatedInterface(number: 1, alternate: 0, classCode: 0xff, endpoints: []),
            SimulatedInterface(number: 1, alternate: 1, classCode: 0xff, endpoints: streaming),
          ])
      ], usbVersion: lpm || speed.usesSuperSpeedEndpointCompanions ? nil : 0x0200)
    if speed.usesSuperSpeedEndpointCompanions {
      bos = simulatedBOS(lpm: nil, exitLatency: (u1: 2, u2: 200))
    } else if lpm {
      usbVersion = 0x0201
      bos = simulatedBOS(lpm: (besl: true, baseline: 3, deep: 6), exitLatency: nil)
    }
    product = 0x0020
  }

  public override func reset() {
    super.reset()
    echoes = [:]
  }
  public override func output(endpoint: UInt8, data: [UInt8], stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x01 else { return .silent }
    echoes[stream, default: []].append(data)
    return .ack
  }
  public override func input(endpoint: UInt8, length: Int, stream: UInt16) -> SimulatedResponse {
    guard endpoint == 0x81 else { return .silent }
    if stallNextInput {
      stallNextInput = false
      halted.insert(endpoint)
      return .stall
    }
    if halted.contains(endpoint) { return .stall }
    guard let next = echoes[stream]?.first else { return .nak }
    echoes[stream]!.removeFirst()
    return .data(next)
  }
  public override func isochronousInput(endpoint: UInt8, length: Int) -> [UInt8]? {
    guard endpoint == 0x82 else { return nil }
    let count = min(length, capturePacketBytes)
    var out = [UInt8](repeating: 0, count: count)
    for index in 0..<count {
      out[index] = counter
      counter &+= 1
    }
    return out
  }
  public override func isochronousOutput(endpoint: UInt8, data: [UInt8]) {
    if endpoint == 0x02 { played.append(data) }
  }
}
