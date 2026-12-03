// The 8042 keyboard controller of a PC (ACPI `PNP0303` for its keyboard
// port, `PNP0F13` and relatives for its auxiliary port): two serial device
// ports behind a data port and a status/command port. This file brings the
// controller up, finds what is plugged into each port, and moves bytes.
// What the bytes mean is in Keyboard.swift and Mouse.swift.
//
// The controller and its devices are untrusted: every wait is bounded,
// every byte is taken as data, and nothing here traps on what it reads.

import TarwinDeviceKit

/// Byte-wide I/O port access granted with the platform device's slot. One
/// port instruction per call; removal or revocation is an error.
public protocol PS2PortBackend: Sendable {
  func load8(port: UInt16) -> Result<UInt8, DriverError>
  func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError>
}

public protocol PS2Delay: AnyObject {
  /// Returns after at least this long has passed for the device.
  func wait(microseconds: UInt64)
}

public enum PS2Port: UInt8, Sendable, CaseIterable {
  case first = 0
  case second = 1
}

/// What answered on a port.
public enum PS2DeviceKind: Equatable, Sendable {
  case keyboard
  /// A mouse and its packet form: plain, with a wheel, or with a wheel and
  /// two more buttons.
  case mouse(wheel: Bool, extraButtons: Bool)
}

public enum PS2Limits {
  /// Longest wait for a device to acknowledge a byte.
  public static let acknowledgeMicroseconds: UInt64 = 100_000
  /// Longest wait for a device to finish its power-on test after a reset.
  public static let resetMicroseconds: UInt64 = 1_000_000
  /// Bytes taken from the controller in one `poll`.
  public static let bytesPerPoll = 256
}

public final class I8042Controller {
  private let ports: any PS2PortBackend
  private let delay: any PS2Delay
  private let dataPort: UInt16
  private let commandPort: UInt16
  /// Bytes that arrived while a command's answer was awaited.
  private var backlog: [(port: PS2Port, byte: UInt8)] = []
  private var configuration: UInt8 = 0
  private var hasSecondPort = false
  private var asleep = false
  /// The configuration byte written for sleep; a different one on resume
  /// means the controller was reset meanwhile.
  private var sleeping: UInt8 = 0
  public private(set) var devices: [PS2Port: PS2DeviceKind] = [:]
  /// Identity bytes each device gave, for the node's properties.
  public private(set) var identities: [PS2Port: UInt16] = [:]
  /// The keyboard lights last asked for, put back after a keyboard resets.
  var lights: UInt8 = 0

  /// `dataPort` and `commandPort` come from the device's firmware resources.
  public init(
    ports: any PS2PortBackend, delay: any PS2Delay, dataPort: UInt16 = 0x60,
    commandPort: UInt16 = 0x64
  ) throws(DriverError) {
    self.ports = ports
    self.delay = delay
    self.dataPort = dataPort
    self.commandPort = commandPort
    try start()
  }

  // MARK: The controller

  private var status: UInt8 {
    get throws(DriverError) { try ports.load8(port: commandPort).get() }
  }

  private func awaitInputEmpty() throws(DriverError) {
    for _ in 0..<1000 {
      if try status & 0x02 == 0 { return }
      delay.wait(microseconds: 100)
    }
    throw .deviceNotResponding
  }

  private func command(_ code: UInt8, argument: UInt8? = nil) throws(DriverError) {
    try awaitInputEmpty()
    try ports.store8(port: commandPort, value: code).get()
    if let argument {
      try awaitInputEmpty()
      try ports.store8(port: dataPort, value: argument).get()
    }
  }

  /// The next byte the controller holds, with the port it came from. Nil
  /// when nothing arrives within `microseconds`. A byte the controller
  /// flags as a parity or timeout error is reported as nil data.
  private func take(within microseconds: UInt64) throws(DriverError) -> (PS2Port, UInt8?)? {
    var waited: UInt64 = 0
    while true {
      let status = try status
      if status & 0x01 != 0 {
        let byte = try ports.load8(port: dataPort).get()
        let port: PS2Port = status & 0x20 != 0 ? .second : .first
        return (port, status & 0xc0 != 0 ? nil : byte)
      }
      guard waited < microseconds else { return nil }
      delay.wait(microseconds: 1000)
      waited += 1000
    }
  }

  /// The controller's own answer to a command.
  private func answer() throws(DriverError) -> UInt8 {
    guard let (_, byte) = try take(within: PS2Limits.acknowledgeMicroseconds), let byte else {
      throw .deviceNotResponding
    }
    return byte
  }

  private func flush() throws(DriverError) {
    for _ in 0..<PS2Limits.bytesPerPoll {
      guard try status & 0x01 != 0 else { return }
      _ = try ports.load8(port: dataPort).get()
    }
    throw .hardware(0, "keyboard controller never runs out of data")
  }

  private func start() throws(DriverError) {
    // A bus with no controller on it reads as all ones.
    guard try status != 0xff else { throw .deviceNotResponding }
    try command(0xad)
    try command(0xa7)
    try flush()
    try command(0x20)
    // No interrupts and no translation: scan codes arrive as the keyboard
    // sends them.
    configuration = try answer() & ~0x43
    try command(0x60, argument: configuration)
    try command(0xaa)
    guard try answer() == 0x55 else { throw .hardware(0, "keyboard controller failed its self test") }
    // Some controllers come out of the self test with their defaults back.
    try command(0x60, argument: configuration)
    // A second port exists when enabling it clears its clock-disable bit.
    try command(0xa8)
    try command(0x20)
    hasSecondPort = try answer() & 0x20 == 0
    try command(0xa7)
    var working: [PS2Port] = []
    try command(0xab)
    if try answer() == 0 { working.append(.first) }
    if hasSecondPort {
      try command(0xa9)
      if try answer() == 0 { working.append(.second) }
    }
    backlog = []
    devices = [:]
    identities = [:]
    for port in working {
      try command(port == .first ? 0xae : 0xa8)
      do throws(DriverError) {
        try bringUp(port)
      } catch {
        // Nothing usable is plugged in; the port stays off until
        // something announces itself.
        guard error == .deviceNotResponding || isUnsupported(error) else { throw error }
      }
    }
    try applyConfiguration(listening: Set(working))
  }

  private func isUnsupported(_ error: DriverError) -> Bool {
    if case .unsupported = error { return true }
    return false
  }

  /// Interrupts and clocks for the ports in `listening`; the rest are off.
  private func applyConfiguration(listening: Set<PS2Port>) throws(DriverError) {
    var value = configuration & ~0x33
    if listening.contains(.first) { value |= 0x01 } else { value |= 0x10 }
    if listening.contains(.second) { value |= 0x02 } else { value |= 0x20 }
    try command(0x60, argument: value)
    sleeping = value
    try command(listening.contains(.first) ? 0xae : 0xad)
    if hasSecondPort { try command(listening.contains(.second) ? 0xa8 : 0xa7) }
  }

  // MARK: Devices

  /// Sends bytes to a device, each acknowledged, then reads `expecting`
  /// bytes of answer (fewer when the device stops sending). Bytes that are
  /// not part of the exchange are kept for `poll`.
  @discardableResult
  func send(
    _ port: PS2Port, _ bytes: [UInt8], expecting: Int = 0,
    within microseconds: UInt64 = PS2Limits.acknowledgeMicroseconds
  ) throws(DriverError) -> [UInt8] {
    for byte in bytes {
      var acknowledged = false
      var attempts = 0
      while !acknowledged {
        guard attempts < 3 else { throw .deviceNotResponding }
        attempts += 1
        if port == .second { try command(0xd4) }
        try awaitInputEmpty()
        try ports.store8(port: dataPort, value: byte).get()
        var resend = false
        var strays = 0
        while !acknowledged, !resend {
          guard let (from, value) = try take(within: PS2Limits.acknowledgeMicroseconds) else {
            throw .deviceNotResponding
          }
          if from == port, value == 0xfa {
            acknowledged = true
          } else if from == port, value == 0xfe || value == nil {
            resend = true
          } else {
            keep(from, value)
            strays += 1
            guard strays < PS2Limits.bytesPerPoll else { throw .deviceNotResponding }
          }
        }
      }
    }
    var reply: [UInt8] = []
    var strays = 0
    while reply.count < expecting, strays < PS2Limits.bytesPerPoll {
      guard let (from, value) = try take(within: reply.isEmpty ? microseconds : 20_000) else {
        break
      }
      if from == port, let value {
        reply.append(value)
      } else {
        keep(from, value)
        strays += 1
      }
    }
    return reply
  }

  private func keep(_ port: PS2Port, _ byte: UInt8?) {
    guard backlog.count < PS2Limits.bytesPerPoll else { return }
    // A damaged byte reaches the decoder as an overrun, which makes it
    // forget what it had half-read.
    backlog.append((port, byte ?? 0xff))
  }

  /// Resets and identifies whatever is on `port` and sets it reporting.
  func bringUp(_ port: PS2Port) throws(DriverError) {
    devices[port] = nil
    identities[port] = nil
    let test = try send(port, [0xff], expecting: 1, within: PS2Limits.resetMicroseconds)
    guard test.first == 0xaa else { throw .deviceNotResponding }
    // A mouse follows its test result with its identity; drop it and ask.
    try send(port, [0xf5])
    backlog.removeAll { $0.port == port }
    let identity = try send(port, [0xf2], expecting: 2)
    switch identity.first {
    case nil, 0xab, 0xac:
      // Scan code set 2, confirmed by asking.
      try send(port, [0xf0, 0x02])
      guard try send(port, [0xf0, 0x00], expecting: 1).first == 0x02 else {
        throw .unsupported("keyboard has no scan code set 2")
      }
      try send(port, [0xed, lights])
      devices[port] = .keyboard
      identities[port] = identity.count == 2 ? UInt16(identity[0]) << 8 | UInt16(identity[1]) : 0
    case 0x00, 0x03, 0x04:
      try send(port, [0xf6])
      // The wheel and five-button forms are unlocked by sample-rate
      // sequences; the identity then says which form the mouse took.
      try send(port, [0xf3, 200, 0xf3, 100, 0xf3, 80])
      var form = try send(port, [0xf2], expecting: 1).first ?? 0
      if form == 3 {
        try send(port, [0xf3, 200, 0xf3, 200, 0xf3, 80])
        form = try send(port, [0xf2], expecting: 1).first ?? 0
      }
      guard form == 0 || form == 3 || form == 4 else {
        throw .unsupported("pointing device speaks no known packet form")
      }
      try send(port, [0xf3, 100, 0xe8, 3, 0xe6])
      devices[port] = .mouse(wheel: form != 0, extraButtons: form == 4)
      identities[port] = UInt16(form)
    default:
      throw .unsupported("unknown device on the keyboard controller")
    }
    try send(port, [0xf4])
  }

  /// A device announced itself on `port` (it was plugged in, or reset
  /// itself): find out what it is. Returns nil when nothing usable answers.
  public func replugged(_ port: PS2Port) -> Result<PS2DeviceKind?, DriverError> {
    guard !asleep else { return .failure(.invalidRequest("keyboard controller is suspended")) }
    do throws(DriverError) {
      try bringUp(port)
    } catch {
      guard error == .deviceNotResponding || isUnsupported(error) else { return .failure(error) }
    }
    return .success(devices[port])
  }

  /// Sets the keyboard's lights: bit 0 scroll lock, 1 num lock, 2 caps lock.
  func setLights(_ port: PS2Port, _ value: UInt8) throws(DriverError) {
    guard !asleep else { throw .invalidRequest("keyboard controller is suspended") }
    guard devices[port] == .keyboard else { throw .deviceRemoved }
    try send(port, [0xed, value & 7])
    lights = value & 7
  }

  /// Every byte waiting, oldest first, with the port it came from. Called
  /// when either port's interrupt fires.
  public func poll() -> Result<[(port: PS2Port, byte: UInt8)], DriverError> {
    do throws(DriverError) {
      var bytes = backlog
      backlog = []
      while bytes.count < PS2Limits.bytesPerPoll {
        guard let (port, byte) = try take(within: 0) else { break }
        bytes.append((port, byte ?? 0xff))
      }
      return .success(bytes)
    } catch { return .failure(error) }
  }

  // MARK: Power

  /// Quiets the controller for system sleep. Ports in `wake` keep their
  /// clocks and interrupts, so a key or a mouse movement raises the
  /// interrupt that wakes the system; the others are switched off.
  public func suspend(wake: Set<PS2Port>) -> Result<Void, DriverError> {
    do throws(DriverError) {
      try applyConfiguration(listening: wake.filter { devices[$0] != nil })
      asleep = true
      return .success(())
    } catch { return .failure(error) }
  }

  /// Wakes the controller. A device that kept its settings carries on, and
  /// what it sent to wake the system is still delivered by `poll`; one
  /// that lost them is brought up again. Returns the ports whose device is
  /// not what it was (gone, new, or of another kind).
  public func resume() -> Result<Set<PS2Port>, DriverError> {
    guard asleep else { return .success([]) }
    do throws(DriverError) {
      asleep = false
      // Hold both devices off so the controller's answers are not mixed
      // with what they send, and keep what they sent to wake the system.
      try command(0xad)
      if hasSecondPort { try command(0xa7) }
      while backlog.count < PS2Limits.bytesPerPoll {
        guard let (port, byte) = try take(within: 0) else { break }
        keep(port, byte)
      }
      // What the controller itself forgot shows in its configuration.
      try command(0x20)
      guard let (_, held) = try take(within: PS2Limits.acknowledgeMicroseconds) else {
        throw .deviceNotResponding
      }
      let before = devices
      if held.map({ ($0 ^ sleeping) & ~0x30 != 0 }) ?? true {
        // The controller forgot what it was told: it was reset.
        try start()
      } else {
        var listening: Set<PS2Port> = [.first]
        if hasSecondPort { listening.insert(.second) }
        try applyConfiguration(listening: listening)
        for (port, kind) in before {
          var kept = false
          do throws(DriverError) {
            switch kind {
            case .keyboard:
              kept = try send(port, [0xf0, 0x00], expecting: 1).first == 0x02
              // Lights are not something a keyboard is asked about.
              if kept { try send(port, [0xed, lights]) }
            case .mouse:
              // Asking for the identity stops a mouse reporting.
              kept = try send(port, [0xf2], expecting: 1).first.map(UInt16.init) == identities[port]
              if kept { try send(port, [0xf4]) }
            }
          } catch {
            guard error == .deviceNotResponding else { throw error }
          }
          if !kept {
            do throws(DriverError) {
              try bringUp(port)
            } catch {
              guard error == .deviceNotResponding || isUnsupported(error) else { throw error }
            }
          }
        }
      }
      return .success(Set(PS2Port.allCases.filter { devices[$0] != before[$0] }))
    } catch { return .failure(error) }
  }
}
