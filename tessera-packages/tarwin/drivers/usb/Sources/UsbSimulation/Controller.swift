import TarwinDeviceKit
import UsbHost

// A register-level model of an xHCI host controller (DeviceKit.md section
// 20.3), written to the xHCI 1.2 specification rather than to the driver:
// capability, operational, runtime and doorbell registers, the command and
// event rings, device slots and contexts, transfer rings with streams, and
// root ports of both protocols. It is also the DMA memory and the clock of
// the machine it stands in, so a driver runs against it with nothing else.
//
// The model holds the driver to the specification where real hardware would
// only misbehave: what it objects to is listed in `findings`.

public struct SimulatedXHCIConfiguration: Sendable {
  public var usb2Ports = 2
  public var usb3Ports = 2
  public var slots = 16
  public var wideContexts = false
  public var scratchpads = 2
  /// Firmware owns the controller until the OS claims it.
  public var firmwareOwned = true
  public var hardwareLPM = true
  public var besl = true
  /// Root-port exit latencies, in microseconds (HCSPARAMS3).
  public var u1ExitLatency: UInt32 = 4
  public var u2ExitLatency: UInt32 = 400
  /// MaxPSASize; zero for a controller without bulk streams.
  public var streamArrayExponent: UInt32 = 7
  /// Whether USB 3 root ports hold U1 and U2 timeouts.
  public var holdsTimeouts = true
  /// Periodic bytes one microframe carries at high speed and one frame
  /// carries at full speed; SuperSpeed has ten times the first.
  public var highSpeedPeriodicBytes = 6000
  public var fullSpeedPeriodicBytes = 1000
  public init() {}
}

public final class SimulatedXHCI: MmioRegisterBackend, UsbDmaMemory, UsbDelay, @unchecked Sendable {
  public let configuration: SimulatedXHCIConfiguration
  public let clock = SimulatedClock()
  public let byteCount: UInt64 = 0x4000
  /// What the driver did that the specification does not allow.
  public private(set) var findings: [String] = []

  static let operational: UInt64 = 0x40
  static let extended: UInt64 = 0x1800
  static let runtime: UInt64 = 0x2000
  static let doorbells: UInt64 = 0x3000

  final class Port {
    let usb3: Bool
    var device: SimulatedUsbDevice?
    var power = true, connected = false, enabled = false
    /// The port power controller's over-current condition. While it is
    /// active the power bit reads clear and writes cannot bring power back.
    var overcurrent = false
    var link: UInt32 = 5
    var changes: UInt32 = 0
    var wake: UInt32 = 0
    var indicator: UInt32 = 0
    var resetDone: UInt64?
    var warm = false
    var management: UInt32 = 0, hardwareLPM: UInt32 = 0
    var lastActivity: UInt64 = 0
    /// The link comes up inactive and needs a warm reset.
    var failsTraining = false
    init(usb3: Bool) { self.usb3 = usb3 }
  }
  final class Endpoint {
    var state: UInt32 = 0
    var words: [UInt32] = []
    var dequeue: UInt64 = 0, cycle: UInt32 = 0
    var streamArray: UInt64 = 0, streamEntries = 0
    var streams: [UInt16: (dequeue: UInt64, cycle: UInt32)] = [:]
    var rung: Set<UInt16> = []
    var setup: (packet: SimulatedSetup, address: UInt64)?
    var controlData: (address: UInt64, buffer: UInt64, length: Int, ioc: Bool)?
    var nextService: UInt64?
    var load = 0
    var type: UInt32 { words.count > 1 ? words[1] >> 3 & 7 : 0 }
    var interval: UInt32 { words.isEmpty ? 0 : words[0] >> 16 & 0xff }
  }
  final class Slot {
    var state: UInt32 = 0  // 0 enabled, 1 default, 2 addressed, 3 configured
    var words: [UInt32] = [0, 0, 0, 0]
    var device: SimulatedUsbDevice?
    var context: UInt64 = 0
    var endpoints: [Int: Endpoint] = [:]
    var bucket = ""
  }

  let ports: [Port]
  var slots: [Int: Slot] = [:]
  var pages: [UInt64: [UInt8]] = [:]
  public private(set) var live: [UInt64: Int] = [:]
  private var free: [Int: [UInt64]] = [:]
  private var nextAddress: UInt64 = 0x10_0000

  var command: UInt32 = 0, status: UInt32 = 1, notification: UInt32 = 0, configure: UInt32 = 0
  var commandRing: UInt64 = 0, commandCycle: UInt32 = 0, commandRunning = false
  var contextArray: UInt64 = 0
  var legacy: UInt32 = 0, legacyControl: UInt32 = 0
  var management: UInt32 = 0, moderation: UInt32 = 0, tableSize: UInt32 = 0
  var table: UInt64 = 0, eventDequeue: UInt64 = 0
  var eventSegment: (base: UInt64, size: Int) = (0, 0)
  var eventIndex = 0, eventCycle: UInt32 = 1
  var backlog: [[UInt32]] = []
  var runStart: UInt64 = 0, wraps: UInt64 = 0
  var saved = false
  var polling = false
  /// Isochronous service intervals to skip, by slot and endpoint context
  /// index: the controller reports each as a missed service.
  public var missedServices: [Int: Int] = [:]
  /// Whether a missed-service event names the transfer it skipped.
  public var missedServiceNamesTransfer = true
  /// Called for every event before it is written: fuzzing changes it here.
  public var tamperEvent: ((inout [UInt32]) -> Void)?
  /// Called for every register read: fuzzing changes the value here.
  public var tamperRegister: ((UInt64, UInt32) -> UInt32)?
  /// Register and memory accesses the driver has made: what a benchmark counts.
  public private(set) var accesses = 0
  /// Events written since the model was made.
  public private(set) var eventCount = 0

  public init(configuration: SimulatedXHCIConfiguration = SimulatedXHCIConfiguration()) {
    self.configuration = configuration
    ports =
      (0..<configuration.usb2Ports).map { _ in Port(usb3: false) }
      + (0..<configuration.usb3Ports).map { _ in Port(usb3: true) }
    legacy = configuration.firmwareOwned ? 1 << 16 : 1 << 24
  }

  var contextBytes: Int { configuration.wideContexts ? 64 : 32 }
  func find(_ text: String) { if findings.count < 64 { findings.append(text) } }

  /// Whether the controller's interrupt line is asserted.
  public var interruptAsserted: Bool { management & 3 == 3 && command & 1 << 2 != 0 }
  /// Whether the controller asks to wake the system (it is halted and an
  /// armed port saw its event).
  public private(set) var wakeAsserted = false

  // MARK: Memory and time

  public func allocate(bytes: Int) -> Result<UInt64, DriverError> {
    let size = (max(bytes, 1) + 4095) & ~4095
    let address: UInt64
    if let reused = free[size]?.popLast() { address = reused } else {
      address = nextAddress
      nextAddress += UInt64(size) + 4096
    }
    for page in 0..<size / 4096 { pages[address / 4096 + UInt64(page)] = nil }
    live[address] = size
    return .success(address)
  }
  public func release(_ address: UInt64, bytes: Int) {
    guard let size = live.removeValue(forKey: address) else {
      find("released memory that was not allocated")
      return
    }
    if size != (max(bytes, 1) + 4095) & ~4095 { find("released memory with another size") }
    free[size, default: []].append(address)
  }
  private func owned(_ address: UInt64, _ count: Int) -> Bool {
    // Allocations are page-aligned with a guard page between them.
    var base = address & ~4095
    for _ in 0..<257 {
      if let size = live[base] { return address + UInt64(count) <= base + UInt64(size) }
      guard base >= 4096 else { return false }
      base -= 4096
    }
    return false
  }
  private func raw(_ address: UInt64, _ count: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: count)
    for index in 0..<count {
      let at = address + UInt64(index)
      if let page = pages[at / 4096] { out[index] = page[Int(at % 4096)] }
    }
    return out
  }
  private func put(_ address: UInt64, _ bytes: [UInt8]) {
    for (index, byte) in bytes.enumerated() {
      let at = address + UInt64(index)
      pages[at / 4096, default: [UInt8](repeating: 0, count: 4096)][Int(at % 4096)] = byte
    }
  }
  public func read(_ address: UInt64, count: Int) -> Result<[UInt8], DriverError> {
    accesses += 1
    guard owned(address, count) else { return .failure(.invalidRequest("memory is not mapped")) }
    return .success(raw(address, count))
  }
  public func write(_ address: UInt64, _ bytes: [UInt8]) -> Result<Void, DriverError> {
    accesses += 1
    guard owned(address, bytes.count) else { return .failure(.invalidRequest("memory is not mapped")) }
    put(address, bytes)
    return .success(())
  }
  /// The controller's own accesses: only memory the driver holds.
  func fetch(_ address: UInt64, _ count: Int) -> [UInt8] {
    guard count > 0 else { return [] }
    guard owned(address, count) else {
      find("controller read memory the driver does not hold")
      return [UInt8](repeating: 0, count: count)
    }
    return raw(address, count)
  }
  func deposit(_ address: UInt64, _ bytes: [UInt8]) {
    guard !bytes.isEmpty else { return }
    guard owned(address, bytes.count) else {
      find("controller wrote memory the driver does not hold")
      return
    }
    put(address, bytes)
  }
  func fetchWords(_ address: UInt64, _ count: Int) -> [UInt32] {
    let bytes = fetch(address, count * 4)
    return (0..<count).map { index in
      UInt32(bytes[index * 4]) | UInt32(bytes[index * 4 + 1]) << 8 | UInt32(bytes[index * 4 + 2]) << 16
        | UInt32(bytes[index * 4 + 3]) << 24
    }
  }
  func depositWords(_ address: UInt64, _ values: [UInt32]) {
    deposit(address, values.flatMap { value in (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } })
  }

  public func wait(microseconds: UInt64) { advance(microseconds: microseconds) }
  /// Lets virtual time pass and the bus run.
  public func advance(microseconds: UInt64) {
    clock.microseconds += microseconds
    poll()
  }

  // MARK: Ports

  /// Plugs a device into a root port (1-based; USB 2 ports come first).
  public func attach(_ device: SimulatedUsbDevice, port number: Int) {
    let port = ports[number - 1]
    if port.usb3 != device.speed.usesSuperSpeedEndpointCompanions {
      find("test plugged a device into a port of the other protocol")
    }
    port.device = device
    adopt(device)
    device.reset()
    device.wake = { [weak self, weak port] in
      guard let self, let port, port.link == 3 else { return }
      port.device?.suspended = false
      port.link = port.usb3 ? 0 : 15
      self.change(port, 1 << 22)
      if port.wake & 1 != 0 || self.command & 1 == 0 { self.wakeAsserted = true }
    }
    connect(port)
  }
  private func adopt(_ device: SimulatedUsbDevice) {
    device.clock = clock
    if let hub = device as? SimulatedHub {
      for port in hub.ports { if let below = port.device { adopt(below) } }
    }
  }
  private func connect(_ port: Port) {
    port.connected = true
    port.enabled = false
    port.link = 7
    if port.usb3 {
      if port.overcurrent { port.link = 5 } else if port.failsTraining { port.link = 6 } else {
        port.enabled = true
        port.link = 0
      }
    }
    change(port, 1 << 17)
    if port.wake & 1 << 0 != 0, command & 1 == 0 { wakeAsserted = true }
  }
  public func detach(port number: Int) {
    let port = ports[number - 1]
    guard port.device != nil else { return }
    port.device?.wake = nil
    port.device = nil
    port.connected = false
    port.enabled = false
    port.link = 5
    port.resetDone = nil
    change(port, 1 << 17)
    if port.wake & 1 << 1 != 0, command & 1 == 0 { wakeAsserted = true }
  }
  /// Makes a USB 3 port come up with a link that did not train.
  public func setTrainingFails(port number: Int, _ fails: Bool) { ports[number - 1].failsTraining = fails }
  /// Puts a root port into or out of over-current. The attachment itself is
  /// not changed: a register model exposes the condition independently, as
  /// xHCI's status bits do.
  public func setOvercurrent(port number: Int, _ active: Bool) {
    let port = ports[number - 1]
    guard port.overcurrent != active else { return }
    port.overcurrent = active
    if active {
      port.power = false
      port.enabled = false
      port.link = 5
      port.resetDone = nil
    }
    change(port, 1 << 20)
    if port.wake & 1 << 2 != 0, command & 1 == 0 { wakeAsserted = true }
  }
  /// The timeouts and hardware LPM a root port holds.
  public func portManagement(port number: Int) -> UInt32 { ports[number - 1].management }
  /// The link state a root port reports.
  public func linkState(port number: Int) -> UInt32 { portStatus(ports[number - 1]) >> 5 & 0xf }

  private func change(_ port: Port, _ bits: UInt32) {
    let before = port.changes
    port.changes |= bits
    guard before == 0, let index = ports.firstIndex(where: { $0 === port }) else { return }
    status |= 1 << 4
    post([UInt32(index + 1) << 24, 0, 1 << 24, 34 << 10])
  }

  private func settle(_ port: Port) {
    if let done = port.resetDone, clock.microseconds >= done {
      port.resetDone = nil
      let warm = port.warm
      port.warm = false
      if let device = port.device {
        device.reset()
        port.enabled = true
        port.link = 0
      }
      // A warm reset completes through WRC; PRC is the hot/USB 2 reset
      // change. Software waiting for the wrong one never leaves reset.
      change(port, warm ? 1 << 19 : 1 << 21)
    }
  }

  private func portStatus(_ port: Port) -> UInt32 {
    settle(port)
    var link = port.link
    if port.enabled, link == 0, let device = port.device {
      // The light sleep states the port takes by itself when idle.
      let idle = clock.microseconds - port.lastActivity
      if port.usb3 {
        let u1 = UInt64(port.management & 0xff), u2 = UInt64(port.management >> 8 & 0xff) * 256
        if u2 != 0, u2 != 255 * 256, idle >= u2, device.exitLatencies != nil { link = 2 }
        else if u1 != 0, u1 != 255, idle >= u1, device.exitLatencies != nil { link = 1 }
      } else if port.management & 1 << 16 != 0, device.bos != nil, idle >= 1000 {
        link = 2
        port.link = 2
      }
    }
    var value: UInt32 = (port.connected ? 1 : 0) | (port.enabled ? 2 : 0) | link << 5
    if port.overcurrent { value |= 1 << 3 }
    if port.resetDone != nil { value |= 1 << 4 }
    if port.power && !port.overcurrent { value |= 1 << 9 }
    if port.enabled, let device = port.device { value |= UInt32(device.speed.rawValue) << 10 }
    return value | port.indicator << 14 | port.changes | port.wake << 25
  }

  private func writePort(_ port: Port, _ value: UInt32) {
    settle(port)
    port.changes &= ~(value & 0x00fe_0000)
    if value & 2 != 0, port.enabled {
      port.enabled = false
      port.link = port.usb3 ? 4 : 7
    }
    port.power = value & 1 << 9 != 0 && !port.overcurrent
    port.indicator = value >> 14 & 3
    port.wake = value >> 25 & 7
    if value & 1 << 4 != 0 || (value & 1 << 31 != 0 && port.usb3) {
      guard !port.overcurrent else { return }
      port.warm = value & 1 << 31 != 0
      port.enabled = false
      port.resetDone = clock.microseconds + (port.usb3 ? 20_000 : 50_000)
      return
    }
    guard value & 1 << 16 != 0, port.connected else { return }
    switch value >> 5 & 0xf {
    case 0:
      guard port.enabled else { return }
      if port.link == 3 || port.link == 15 {
        if !port.usb3, port.link == 3 { find("USB 2 port resumed without resume signalling") }
        port.device?.suspended = false
        port.link = 0
        port.changes |= 1 << 22
        port.lastActivity = clock.microseconds
      } else if port.link == 2 || port.link == 1 {
        port.link = 0
        port.lastActivity = clock.microseconds
      }
    case 3:
      guard port.enabled else { return }
      _ = portStatus(port)
      port.link = 3
      port.device?.suspended = true
    case 15:
      guard !port.usb3, port.link == 3 else { return }
      port.link = 15
    default: break
    }
  }

  // MARK: Registers

  public func load(offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering)
    -> Result<UInt64, DriverError>
  {
    guard width == .u32, offset % 4 == 0, offset + 4 <= byteCount else {
      return .failure(.invalidRequest("register access outside the block"))
    }
    accesses += 1
    let value = register(offset)
    return .success(UInt64(tamperRegister?(offset, value) ?? value))
  }

  private func register(_ offset: UInt64) -> UInt32 {
    let c = configuration
    let portBase = Self.operational + 0x400
    switch offset {
    case 0x00: return 0x0110_0040
    case 0x04: return UInt32(c.slots) | 1 << 8 | UInt32(ports.count) << 24
    case 0x08: return UInt32(c.scratchpads & 0x1f) << 27 | UInt32(c.scratchpads >> 5 & 0x1f) << 21
    case 0x0c: return c.u1ExitLatency | c.u2ExitLatency << 16
    case 0x10:
      return 1 | (c.wideContexts ? 1 << 2 : 0) | c.streamArrayExponent << 12
        | UInt32(Self.extended / 4) << 16
    case 0x14: return UInt32(Self.doorbells)
    case 0x18: return UInt32(Self.runtime)
    case Self.operational: return command
    case Self.operational + 0x04: return status
    case Self.operational + 0x08: return 1
    case Self.operational + 0x14: return notification
    case Self.operational + 0x18: return commandRunning ? 1 << 3 : 0
    case Self.operational + 0x30: return UInt32(truncatingIfNeeded: contextArray)
    case Self.operational + 0x34: return UInt32(truncatingIfNeeded: contextArray >> 32)
    case Self.operational + 0x38: return configure
    case portBase..<portBase + 0x10 * UInt64(ports.count):
      let port = ports[Int((offset - portBase) / 0x10)]
      switch (offset - portBase) % 0x10 {
      case 0: return portStatus(port)
      case 4: return port.management
      case 0xc: return port.hardwareLPM
      default: return 0
      }
    case Self.extended: return 1 | 4 << 8 | legacy
    case Self.extended + 4: return legacyControl
    case Self.extended + 0x10: return 2 | 4 << 8 | 0x0200 << 16
    case Self.extended + 0x14, Self.extended + 0x24: return 0x2042_5355
    case Self.extended + 0x18:
      return 1 | UInt32(c.usb2Ports) << 8 | (c.hardwareLPM ? 1 << 19 : 0) | (c.besl ? 1 << 20 : 0)
    case Self.extended + 0x20: return 2 | 0x0300 << 16
    case Self.extended + 0x28: return UInt32(c.usb2Ports + 1) | UInt32(c.usb3Ports) << 8
    case Self.runtime:
      guard command & 1 != 0 else { return 0 }
      return UInt32((clock.microseconds - runStart) / 125 & 0x3fff)
    case Self.runtime + 0x20: return management
    case Self.runtime + 0x24: return moderation
    case Self.runtime + 0x28: return tableSize
    case Self.runtime + 0x30: return UInt32(truncatingIfNeeded: table)
    case Self.runtime + 0x34: return UInt32(truncatingIfNeeded: table >> 32)
    case Self.runtime + 0x38: return UInt32(truncatingIfNeeded: eventDequeue)
    case Self.runtime + 0x3c: return UInt32(truncatingIfNeeded: eventDequeue >> 32)
    default: return 0
    }
  }

  public func store(offset: UInt64, width: MmioAccessWidth, value wide: UInt64, ordering: MmioOrdering)
    -> Result<Void, DriverError>
  {
    guard width == .u32, offset % 4 == 0, offset + 4 <= byteCount else {
      return .failure(.invalidRequest("register access outside the block"))
    }
    accesses += 1
    let value = UInt32(truncatingIfNeeded: wide)
    func low(_ old: UInt64) -> UInt64 { old & ~0xffff_ffff | UInt64(value) }
    func high(_ old: UInt64) -> UInt64 { old & 0xffff_ffff | UInt64(value) << 32 }
    let portBase = Self.operational + 0x400
    switch offset {
    case Self.operational: writeCommand(value)
    case Self.operational + 0x04: status &= ~(value & (1 << 2 | 1 << 3 | 1 << 4 | 1 << 10))
    case Self.operational + 0x14: notification = value & 0xffff
    case Self.operational + 0x18:
      guard !commandRunning else { break }
      commandRing = low(commandRing) & ~0x3f
      commandCycle = value & 1
    case Self.operational + 0x1c: if !commandRunning { commandRing = high(commandRing) }
    case Self.operational + 0x30: contextArray = low(contextArray) & ~0x3f
    case Self.operational + 0x34: contextArray = high(contextArray)
    case Self.operational + 0x38: configure = value & 0x3ff
    case portBase..<portBase + 0x10 * UInt64(ports.count):
      let port = ports[Int((offset - portBase) / 0x10)]
      switch (offset - portBase) % 0x10 {
      case 0: writePort(port, value)
      case 4:
        if port.usb3 {
          port.management = configuration.holdsTimeouts ? value & 0x1_ffff : 0
        } else {
          port.management = value & (configuration.hardwareLPM ? 0x1_fff8 : 0xfff8)
        }
      case 0xc: if !port.usb3, configuration.hardwareLPM { port.hardwareLPM = value & 0x3fff }
      default: break
      }
    case Self.extended:
      if value & 1 << 24 != 0 { legacy = 1 << 24 }
    case Self.extended + 4: legacyControl = value & 0xe000_0000 == 0xe000_0000 ? value & 0x1fff_ffff : value
    case Self.runtime + 0x20:
      management = management & ~2 | value & 2
      if value & 1 != 0 { management &= ~1 }
    case Self.runtime + 0x24: moderation = value
    case Self.runtime + 0x28: tableSize = value & 0xffff
    case Self.runtime + 0x30: table = low(table) & ~0x3f
    case Self.runtime + 0x34:
      table = high(table)
      let entry = fetchWords(table, 4)
      eventSegment = (UInt64(entry[0]) | UInt64(entry[1]) << 32, Int(entry[2] & 0xffff))
      // Saved state holds the enqueue position: a restore goes on from it.
      if !saved {
        eventIndex = 0
        eventCycle = 1
      }
    case Self.runtime + 0x38: eventDequeue = low(eventDequeue) & ~0xf
    case Self.runtime + 0x3c:
      eventDequeue = high(eventDequeue)
      flush()
    case Self.doorbells..<Self.doorbells + 4 * UInt64(configuration.slots + 1):
      let slot = Int((offset - Self.doorbells) / 4)
      guard command & 1 != 0 else { break }
      if slot == 0 { runCommands() } else { doorbell(slot, Int(value & 0xff), UInt16(value >> 16)) }
    default: break
    }
    return .success(())
  }

  private func writeCommand(_ value: UInt32) {
    if value & 1 << 1 != 0 {
      reset()
      return
    }
    let was = command & 1
    command = value & (1 | 1 << 2 | 1 << 3 | 1 << 10)
    if value & 1 != 0, was == 0 {
      status &= ~1
      runStart = clock.microseconds
      wraps = 0
      wakeAsserted = false
      if configuration.scratchpads > 0 {
        let array = fetchWords(contextArray, 2)
        let base = UInt64(array[0]) | UInt64(array[1]) << 32
        if base == 0 { find("controller started without its scratchpad buffers") } else {
          for index in 0..<configuration.scratchpads {
            let entry = fetchWords(base + UInt64(index * 8), 2)
            deposit(UInt64(entry[0]) | UInt64(entry[1]) << 32, [UInt8](repeating: 0x5a, count: 4096))
          }
        }
      }
      if configure & 0xff == 0 { find("controller started with no device slots enabled") }
    } else if value & 1 == 0 {
      status |= 1
      commandRunning = false
    }
    if value & 1 << 8 != 0 {
      if command & 1 != 0 { find("state saved while the controller was running") }
      saved = true
    }
    if value & 1 << 9 != 0 {
      if !saved { status |= 1 << 10 }
      saved = false
    }
  }

  /// Host controller reset: every slot is gone and the ports start over.
  private func reset() {
    command = 0
    status = 1
    notification = 0
    configure = 0
    commandRing = 0
    commandRunning = false
    contextArray = 0
    management = 0
    moderation = 0
    tableSize = 0
    table = 0
    eventDequeue = 0
    eventSegment = (0, 0)
    backlog = []
    slots = [:]
    saved = false
    for port in ports {
      port.changes = 0
      port.wake = 0
      port.management = 0
      port.hardwareLPM = 0
      port.resetDone = nil
      if let device = port.device {
        device.reset()
        port.connected = false
        connectQuietly(port, device)
      }
    }
  }
  private func connectQuietly(_ port: Port, _ device: SimulatedUsbDevice) {
    port.connected = true
    port.enabled = port.usb3 && !port.failsTraining && !port.overcurrent
    port.link = port.overcurrent ? 5 : port.usb3 ? (port.failsTraining ? 6 : 0) : 7
    port.changes |= 1 << 17
  }
  /// The controller lost power while the system slept: nothing it held is
  /// kept, and it says so when asked to restore.
  public func losePower() {
    reset()
    saved = false
  }

  // MARK: Events

  func post(_ event: [UInt32]) {
    guard command & 1 != 0 else { return }
    backlog.append(event)
    flush()
  }
  private func flush() {
    while !backlog.isEmpty, eventSegment.size > 0 {
      let next = (eventIndex + 1) % eventSegment.size
      // Full when writing would make the enqueue pointer meet the dequeue.
      if eventSegment.base + UInt64(next * 16) == eventDequeue & ~0xf { return }
      var event = backlog.removeFirst()
      tamperEvent?(&event)
      event[3] = event[3] & ~1 | eventCycle
      depositWords(eventSegment.base + UInt64(eventIndex * 16), event)
      eventCount += 1
      eventIndex = next
      if next == 0 { eventCycle ^= 1 }
      management |= 1
      status |= 1 << 3
    }
  }
  func transferEvent(_ slot: Int, _ dci: Int, _ pointer: UInt64, _ code: UInt32, _ residual: Int) {
    post([
      UInt32(truncatingIfNeeded: pointer), UInt32(truncatingIfNeeded: pointer >> 32),
      UInt32(residual) & 0xff_ffff | code << 24, 32 << 10 | UInt32(dci) << 16 | UInt32(slot) << 24,
    ])
  }

  /// Runs everything that became due: port timers, the frame counter, and
  /// endpoints with transfers waiting on their device.
  func poll() {
    guard !polling else { return }
    polling = true
    defer { polling = false }
    for port in ports { settle(port) }
    guard command & 1 != 0 else { return }
    let now = ((clock.microseconds - runStart) / 125) >> 14
    if now > wraps {
      wraps = now
      if command & 1 << 10 != 0 { post([0, 0, 1 << 24, 39 << 10]) }
    }
    for (id, slot) in slots.sorted(by: { $0.key < $1.key }) {
      for (dci, endpoint) in slot.endpoints.sorted(by: { $0.key < $1.key }) where endpoint.state == 1 {
        for stream in endpoint.rung.sorted() { run(id, slot, dci, endpoint, stream) }
      }
    }
  }
}
