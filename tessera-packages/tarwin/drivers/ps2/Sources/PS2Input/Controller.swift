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
  /// The four auxiliary ports of a controller in active multiplexing mode.
  /// They share the second port's interrupt; `second` is the unmultiplexed
  /// auxiliary device.
  case mux0 = 2
  case mux1 = 3
  case mux2 = 4
  case mux3 = 5

  /// The physical device ports, which are the ones with an interrupt of
  /// their own. Multiplexed auxiliary ports share `second`.
  public static let physical: [PS2Port] = [.first, .second]

  /// Which multiplexed auxiliary port this is; nil outside multiplexing.
  public var muxIndex: Int? {
    switch self {
    case .mux0: return 0
    case .mux1: return 1
    case .mux2: return 2
    case .mux3: return 3
    case .first, .second: return nil
    }
  }

  /// The multiplexed auxiliary port of this number.
  public static func mux(_ index: Int) -> PS2Port {
    switch index {
    case 0: return .mux0
    case 1: return .mux1
    case 2: return .mux2
    default: return .mux3
    }
  }
}

/// What answered on a port.
public enum PS2DeviceKind: Equatable, Sendable {
  case keyboard
  /// A mouse and its packet form: plain, with a wheel, or with a wheel and
  /// two more buttons.
  case mouse(wheel: Bool, extraButtons: Bool)
  /// A Synaptics touchpad in its native absolute mode.
  case synapticsTouchpad(PS2SynapticsTouchpadInfo)
  /// An Elantech touchpad in its native absolute mode.
  case elantechTouchpad(PS2ElantechTouchpadInfo)
  /// A Cypress touchpad in its native absolute mode.
  case cypressTouchpad(PS2CypressTouchpadInfo)
  /// An ALPS touchpad in its native absolute mode.
  case alpsTouchpad(PS2ALPSTouchpadInfo)
}

/// A pointing stick behind or beside a touchpad, served as a pointing
/// device of its own. A pass-through stick is a standard PS/2 mouse in
/// its relative mode, probed through the pad's command tunnel; an
/// integrated trackpoint is translated into that same mouse form.
public struct PS2PassThroughStick: Equatable, Sendable {
  /// The stick's packet form: three bytes plain, or four with a wheel,
  /// or four with a wheel and two more buttons.
  public let wheel: Bool
  public let extraButtons: Bool
  /// The identity byte a pass-through stick answered with after its form
  /// sequences, or zero for an integrated trackpoint with no such byte.
  public let identity: UInt8

  public init(wheel: Bool, extraButtons: Bool, identity: UInt8) {
    self.wheel = wheel
    self.extraButtons = extraButtons
    self.identity = identity
  }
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
  private let timestampNanoseconds: (@Sendable () -> UInt64)?
  /// The most recent multiplexed input port and when its byte arrived. Some
  /// controllers report a multiplexer error but leave the data byte intact;
  /// within a short interval it belongs to that same port.
  private var lastMuxInput: (index: Int, nanoseconds: UInt64)?
  /// Loopback probe bytes are not device input and must not become the
  /// error-byte quirk's previous input port.
  private var probingLoopback = false
  /// Bytes that arrived while a command's answer was awaited.
  private var backlog: [(port: PS2Port, byte: UInt8)] = []
  private var configuration: UInt8 = 0
  private var hasSecondPort = false
  /// Whether the auxiliary side is in active multiplexing mode, and the
  /// version the multiplexer answered with.
  public private(set) var multiplexed = false
  public private(set) var muxVersion: UInt8?
  private var asleep = false
  /// The configuration byte written for sleep; a different one on resume
  /// means the controller was reset meanwhile.
  private var sleeping: UInt8 = 0
  public private(set) var devices: [PS2Port: PS2DeviceKind] = [:]
  /// The pass-through pointing stick each touchpad carries, where one
  /// answered its probe. The stick is a pointing device of its own behind
  /// the pad's port; its bytes arrive wrapped in the pad's absolute stream.
  public private(set) var sticks: [PS2Port: PS2PassThroughStick] = [:]
  /// Identity bytes each device gave, for the node's properties.
  public private(set) var identities: [PS2Port: UInt16] = [:]
  /// The keyboard lights last asked for, put back after a keyboard resets.
  var lights: UInt8 = 0

  /// `dataPort` and `commandPort` come from the device's firmware resources.
  /// `timestampNanoseconds` is the monotonic time used for the multiplexed
  /// error-byte quirk; without it such bytes are conservatively errors.
  public init(
    ports: any PS2PortBackend, delay: any PS2Delay, dataPort: UInt16 = 0x60,
    commandPort: UInt16 = 0x64, timestampNanoseconds: (@Sendable () -> UInt64)? = nil
  ) throws(DriverError) {
    self.ports = ports
    self.delay = delay
    self.dataPort = dataPort
    self.commandPort = commandPort
    self.timestampNanoseconds = timestampNanoseconds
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
        let port: PS2Port
        let damaged: Bool
        if status & 0x20 == 0 {
          port = .first
          damaged = status & 0xc0 != 0
        } else if multiplexed {
          // In multiplexing mode the top two status bits are the auxiliary
          // port number, not the legacy parity and timeout bits. A
          // multiplexer error is bit 2. Bytes 0xfc through 0xff are the error
          // itself; some controllers instead leave valid data in the byte,
          // in which case it belongs to the port the multiplexer had just
          // been delivering.
          var index = Int(status >> 6) & 3
          var muxDamaged = false
          if status & 0x04 != 0 {
            switch byte {
            case 0xfc...0xff:
              muxDamaged = true
            default:
              if let now = timestampNanoseconds?(), let lastMuxInput,
                now >= lastMuxInput.nanoseconds,
                now - lastMuxInput.nanoseconds < 100_000_000
              {
                index = lastMuxInput.index
              } else {
                muxDamaged = true
              }
            }
          }
          if !probingLoopback, let now = timestampNanoseconds?() { lastMuxInput = (index, now) }
          port = .mux(index)
          damaged = muxDamaged
        } else {
          port = .second
          damaged = status & 0xc0 != 0
        }
        return (port, damaged ? nil : byte)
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

  /// Sends one byte through the controller's auxiliary loopback command and
  /// returns what came back. Bytes of a device that interrupted the probe are
  /// kept for the normal input path.
  private func loopbackAuxiliary(_ value: UInt8) throws(DriverError) -> UInt8? {
    probingLoopback = true
    defer { probingLoopback = false }
    try command(0xd3, argument: value)
    guard let (port, byte) = try take(within: PS2Limits.acknowledgeMicroseconds) else { return nil }
    guard port != .first, let byte else {
      keep(port, byte)
      return nil
    }
    return byte
  }

  /// Runs the active-multiplexing mode probe. The controller loopback first
  /// echoes two fixed bytes, then answers the third with the multiplexer
  /// version instead of an echo; 0xac is a legacy-emulation artifact, not a
  /// version. Nil means no multiplexer. `enable` selects the mode the probe
  /// leaves behind when one answers.
  private func probeMultiplexer(enable: Bool) throws(DriverError) -> UInt8? {
    try flush()
    guard try loopbackAuxiliary(0xf0) == 0xf0 else { return nil }
    let mode: UInt8 = enable ? 0x56 : 0xf6
    guard try loopbackAuxiliary(mode) == mode else { return nil }
    let sentinel: UInt8 = enable ? 0xa4 : 0xa5
    guard let version = try loopbackAuxiliary(sentinel), version != sentinel, version != 0xac
    else { return nil }
    return version
  }

  /// Sends one controller command to one multiplexed auxiliary port.
  private func muxCommand(_ index: Int, _ commandByte: UInt8) throws(DriverError) {
    try command(UInt8(0x90 + index))
    try command(commandByte)
  }

  private func start() throws(DriverError) {
    // A bus with no controller on it reads as all ones. Bytes already taken
    // out of it (what a device sent to wake the system, say) stay backlogged:
    // this is also the controller-reset path of `resume`.
    let heldBacklog = backlog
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
    multiplexed = false
    muxVersion = nil
    var working: [PS2Port] = []
    try command(0xab)
    if try answer() == 0 { working.append(.first) }
    if hasSecondPort {
      try command(0xa9)
      if try answer() == 0 {
        // A multiplexer hides the unmultiplexed auxiliary device behind
        // four independently controlled ports. The probe leaves the
        // controller in multiplexed mode; the global auxiliary enable below
        // then gates the multiplexer as a whole.
        if let version = try probeMultiplexer(enable: true) {
          multiplexed = true
          muxVersion = version
          for index in 0..<4 {
            try muxCommand(index, 0xa8)
            working.append(.mux(index))
          }
          try command(0xa8)
        } else {
          working.append(.second)
        }
      }
    }
    backlog = heldBacklog
    devices = [:]
    identities = [:]
    for port in working {
      switch port {
      case .first: try command(0xae)
      case .second: try command(0xa8)
      case .mux0, .mux1, .mux2, .mux3: break
      }
      do throws(DriverError) {
        try bringUp(port, preservingInput: true)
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
  /// In multiplexing mode the auxiliary bit gates the multiplexer as a
  /// whole and each logical port has its own clock command.
  private func applyConfiguration(listening: Set<PS2Port>) throws(DriverError) {
    let auxiliary = listening.contains(.second) || listening.contains { $0.muxIndex != nil }
    var value = configuration & ~0x33
    if listening.contains(.first) { value |= 0x01 } else { value |= 0x10 }
    if auxiliary { value |= 0x02 } else { value |= 0x20 }
    try command(0x60, argument: value)
    sleeping = value
    try command(listening.contains(.first) ? 0xae : 0xad)
    guard hasSecondPort else { return }
    if multiplexed {
      // The global disable reaches every muxed port. Enable exactly the
      // logical ports that are to listen, then open the multiplexer itself.
      try command(0xa7)
      for index in 0..<4 {
        try muxCommand(index, listening.contains(.mux(index)) ? 0xa8 : 0xa7)
      }
      if auxiliary { try command(0xa8) }
    } else {
      try command(auxiliary ? 0xa8 : 0xa7)
    }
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
        if port == .second {
          try command(0xd4)
        } else if let index = port.muxIndex {
          try command(UInt8(0x90 + index))
        }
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

  /// A command in the sliced form advanced pointing devices understand:
  /// scaling 1:1, then four SET_RESOLUTION pairs carrying the command two
  /// bits at a time, most significant first.
  private func slicedCommand(_ port: PS2Port, _ value: UInt8) throws(DriverError) {
    var bytes: [UInt8] = [0xe6]
    for shift in stride(from: 6, through: 0, by: -2) {
      bytes += [0xe8, value >> UInt8(shift) & 3]
    }
    try send(port, bytes)
  }

  /// One three-byte touchpad query. A short answer is no answer: the bytes
  /// cannot be told from input that arrived meanwhile.
  private func synapticsQuery(_ port: PS2Port, _ query: UInt8) throws(DriverError) -> [UInt8] {
    try slicedCommand(port, query)
    let answer = try send(port, [0xe9], expecting: 3)
    guard answer.count == 3 else { throw .deviceNotResponding }
    return answer
  }

  private func synapticsQueryValue(_ port: PS2Port, _ query: UInt8) throws(DriverError) -> UInt32 {
    let answer = try synapticsQuery(port, query)
    return UInt32(answer[0]) << 16 | UInt32(answer[1]) << 8 | UInt32(answer[2])
  }

  /// The identification probe: four plain resolutions of zero, then GET_INFO.
  /// A Synaptics answers with 0x47 in the middle byte; an ordinary mouse's
  /// resolution byte is never that.
  private func synapticsDetected(_ port: PS2Port) throws(DriverError) -> Bool {
    for _ in 0..<4 { try send(port, [0xe8, 0]) }
    let answer = try send(port, [0xe9], expecting: 3)
    return answer.count == 3 && answer[1] == 0x47
  }

  /// Reads every property the firmware offers, exactly in the order the
  /// touchpad expects the queries to be made.
  private func synapticsHardware(_ port: PS2Port) throws(DriverError) -> PS2SynapticsTouchpadInfo {
    let identity = try synapticsQueryValue(port, 0)
    guard identity & 0xff00 == 0x4700 else { throw .unsupported("not a Synaptics touchpad") }
    let model = try synapticsQueryValue(port, 3)
    let firmware = try synapticsQueryValue(port, 0x0a)
    let major = Int(identity & 0x0f)
    let fullVersion = major << 8 | Int(identity >> 16 & 0xff)

    var board: UInt32 = 0
    var capabilities10: UInt32 = 0
    if fullVersion >= 0x705 {
      let modes = try synapticsQuery(port, 1)
      board = UInt32(modes[0] & 0xfc) << 6 | UInt32(modes[1])
      if modes[0] & 2 != 0 { capabilities10 = try synapticsQueryValue(port, 0x10) }
    }

    var capabilities = try synapticsQueryValue(port, 2)
    // Firmware before 7.5 had the submodel fixed at 0x47. Without the
    // extended bit every other capability is undefined rather than false.
    if fullVersion < 0x705, capabilities >> 8 & 0xff != 0x47 {
      throw .unsupported("touchpad capabilities are not valid")
    }
    if capabilities & 1 << 23 == 0 { capabilities = 0 }
    var extended: UInt32 = 0
    var extended0c: UInt32 = 0
    let queries = Int(capabilities >> 20 & 7)
    if queries >= 1, let value = try? synapticsQueryValue(port, 9) {
      extended = value
      if extended >> 12 & 0x0f > 8 { extended &= ~UInt32(0xf000) }
    }
    if queries >= 4, let value = try? synapticsQueryValue(port, 0x0c) { extended0c = value }

    var xResolution = 0, yResolution = 0
    var xMinimum = 0, xMaximum = 0, yMinimum = 0, yMaximum = 0
    if major >= 4 {
      if let resolution = try? synapticsQuery(port, 8),
        resolution[0] != 0, resolution[1] & 0x80 != 0, resolution[2] != 0
      {
        xResolution = Int(resolution[0])
        yResolution = Int(resolution[2])
      }
      if queries >= 5, extended0c & 1 << 17 != 0,
        let maximums = try? synapticsQuery(port, 0x0d)
      {
        xMaximum = Int(maximums[0]) << 5 | Int(maximums[1] & 0x0f) << 1
        yMaximum = Int(maximums[2]) << 5 | Int(maximums[1] & 0xf0) >> 3
      }
      if extended0c & 1 << 13 != 0, queries >= 7 || fullVersion == 0x801,
        let minimums = try? synapticsQuery(port, 0x0f)
      {
        xMinimum = Int(minimums[0]) << 5 | Int(minimums[1] & 0x0f) << 1
        yMinimum = Int(minimums[2]) << 5 | Int(minimums[1] & 0xf0) >> 3
      }
    }

    return PS2SynapticsTouchpadInfo(
      identity: identity, model: model, firmware: firmware, board: board,
      capabilities: capabilities, extendedCapabilities: extended,
      capabilities0c: extended0c, capabilities10: capabilities10,
      xResolution: xResolution, yResolution: yResolution,
      xMinimum: xMinimum, xMaximum: xMaximum, yMinimum: yMinimum, yMaximum: yMaximum)
  }

  /// Puts the touchpad in absolute mode at its high rate, with the width
  /// bits of extended firmware and without firmware tap gestures: contacts
  /// are the input service's to interpret. Advanced-gesture firmware is
  /// asked for its second-contact packets with the model-3 command. A
  /// pass-through stick speaking four-byte packets is named in the mode's
  /// client bit, so the pad wraps its whole packet rather than three bytes
  /// of it.
  private func synapticsStart(
    _ port: PS2Port, _ info: PS2SynapticsTouchpadInfo, fourByteClient: Bool = false
  ) throws(DriverError) {
    var mode: UInt8 = 0x80 | 0x40
    if info.majorVersion >= 4 { mode |= 0x04 }
    if info.hasExtendedCapabilities { mode |= 0x01 }
    if fourByteClient { mode |= 0x02 }
    try slicedCommand(port, mode)
    try send(port, [0xf3, 0x14])
    if info.hasAdvancedGestureMode {
      try slicedCommand(port, 3)
      try send(port, [0xf3, 0xc8])
    }
  }

  /// Writes one byte to the pass-through stick behind a Synaptics pad: the
  /// byte in the sliced form, then SET_RATE with the client-command rate
  /// that routes it to the stick rather than the pad. The pad acknowledges
  /// the routing bytes; the stick's own acknowledgement then arrives bare
  /// in the port's stream.
  private func synapticsStickWrite(_ port: PS2Port, _ byte: UInt8) throws(DriverError) {
    var acknowledged = false
    var attempts = 0
    while !acknowledged {
      guard attempts < 3 else { throw .deviceNotResponding }
      attempts += 1
      try slicedCommand(port, byte)
      try send(port, [0xf3, 0x28])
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

  /// One command to the pass-through stick: each byte tunnelled and
  /// acknowledged, then the stick's bare answer bytes.
  private func synapticsStickCommand(
    _ port: PS2Port, _ bytes: [UInt8], expecting: Int = 0,
    within microseconds: UInt64 = PS2Limits.acknowledgeMicroseconds
  ) throws(DriverError) -> [UInt8] {
    for byte in bytes { try synapticsStickWrite(port, byte) }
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

  /// Finds the pointing stick behind a pass-through touchpad. Every stick
  /// command runs while the pad is still in its relative mode, because the
  /// stick's answers arrive bare in the port's stream only there; the pad's
  /// absolute mode wraps what the stick sends and a wrapped answer cannot be
  /// told apart from input. The probe is the directly attached mouse's own,
  /// tunnelled: a reset, then the wheel and five-button rate sequences and
  /// the identity byte that says which packet form the stick took. Nil is
  /// no stick — the pass-through capability is the pad's, and nothing need
  /// be plugged into it. The stick is left reporting: movement in the short
  /// window before the pad's absolute mode starts arrives bare and is noise
  /// the absolute packet validation drops, while everything after it is
  /// wrapped in the pass-through packets the stick is served through.
  private func synapticsProbeStick(_ port: PS2Port) throws(DriverError) -> PS2PassThroughStick? {
    do throws(DriverError) {
      let test = try synapticsStickCommand(
        port, [0xff], expecting: 1, within: PS2Limits.resetMicroseconds)
      guard test.first == 0xaa else { return nil }
      _ = try synapticsStickCommand(port, [0xf5])
      // The identity byte after the self-test is reset noise, not input:
      // drop it and anything else the reset produced before asking.
      var drained = 0
      while drained < PS2Limits.bytesPerPoll {
        guard let (from, value) = try take(within: 20_000) else { break }
        if from == port { drained += 1 } else { keep(from, value) }
      }
      // The wheel and five-button forms are unlocked by the sample-rate
      // sequences of the directly attached probe.
      _ = try synapticsStickCommand(port, [0xf3, 200, 0xf3, 100, 0xf3, 80])
      var form = try synapticsStickCommand(port, [0xf2], expecting: 1).first ?? 0
      if form == 3 {
        _ = try synapticsStickCommand(port, [0xf3, 200, 0xf3, 200, 0xf3, 80])
        form = try synapticsStickCommand(port, [0xf2], expecting: 1).first ?? 0
      }
      guard form == 0 || form == 3 || form == 4 else { return nil }
      _ = try synapticsStickCommand(port, [0xf3, 100, 0xe8, 3, 0xe6, 0xf4])
      return PS2PassThroughStick(wheel: form != 0, extraButtons: form == 4, identity: form)
    } catch {
      guard error == .deviceNotResponding else { throw error }
      return nil
    }
  }

  private func synapticsRelativeMode(_ port: PS2Port) throws(DriverError) {
    try slicedCommand(port, 0)
    try send(port, [0xf3, 0x14])
  }

  /// Detects and starts a Synaptics touchpad. Nil is both no touchpad and a
  /// touchpad whose native mode cannot be started; such a device is then
  /// served as the relative mouse it still emulates. A pass-through stick
  /// is probed before the absolute mode it is served through exists, and
  /// starts reporting only once that mode wraps everything it sends.
  private func synapticsTouchpad(_ port: PS2Port) throws(DriverError) -> PS2SynapticsTouchpadInfo? {
    guard try synapticsDetected(port) else { return nil }
    do throws(DriverError) {
      let info = try synapticsHardware(port)
      let stick = info.hasPassThrough ? try synapticsProbeStick(port) : nil
      try synapticsStart(port, info, fourByteClient: stick?.wheel == true)
      sticks[port] = stick
      return info
    } catch {
      try? synapticsRelativeMode(port)
      return nil
    }
  }

  // MARK: Cypress touchpads

  /// The response-status byte Cypress firmware returns for mode-changing
  /// extension commands: no SMBus or scaling bits, stream mode, a valid
  /// resolution and a valid sample rate. Query commands are answers rather
  /// than mode changes and do not carry this status shape.
  private func cypressAnswerValid(command: UInt8, answer: [UInt8]) -> Bool {
    if command == 0x00 || command == 0x01 || command == 0x20 { return true }
    guard answer.count >= 3 else { return false }
    guard answer[0] & 0x88 == 0, answer[0] & 0x40 == 0 else { return false }
    return [0, 1, 2, 3].contains(answer[1])
      && [10, 20, 40, 60, 100, 200].contains(answer[2])
  }

  /// One Cypress extension command. The command byte travels four
  /// resolution-setting pairs at a time, least significant nibble first,
  /// followed by GET_INFO. Metrics answers are eight bytes; all others are
  /// three. The whole conversation is retried because a touchpad can
  /// reject it while it recalibrates.
  private func cypressExtendedCommand(
    _ port: PS2Port, _ command: UInt8, responseBytes: Int = 3
  ) throws(DriverError) -> [UInt8] {
    let nibbles = [
      command & 3,
      command >> 2 & 3,
      command >> 4 & 3,
      command >> 6 & 3,
    ]
    var lastError = DriverError.deviceNotResponding
    for _ in 0..<3 {
      do throws(DriverError) {
        for nibble in nibbles { try send(port, [0xe8, nibble]) }
        let answer = try send(port, [0xe9], expecting: responseBytes)
        guard answer.count == responseBytes else { throw .deviceNotResponding }
        guard cypressAnswerValid(command: command, answer: answer) else {
          throw .deviceNotResponding
        }
        return answer
      } catch {
        guard error != .deviceRemoved else { throw error }
        lastError = error
      }
    }
    throw lastError
  }

  /// Whether the device answers the Cypress identity query with the
  /// signature 33 CC. A mute or wrong answer is another pointing device,
  /// not a controller failure.
  private func cypressDetected(_ port: PS2Port) throws(DriverError) -> Bool {
    do throws(DriverError) {
      let answer = try cypressExtendedCommand(port, 0x00)
      return answer.count >= 2 && answer[0] == 0x33 && answer[1] == 0xcc
    } catch {
      guard error == .deviceNotResponding else { throw error }
      return false
    }
  }

  /// Reads the identity and, when this firmware's metrics answer is
  /// trustworthy, the geometry it reports. Firmware without metrics uses
  /// the geometry of the common Cypress surface: 1600 by 900 units over
  /// 97 by 59 millimetres and pressure from zero through 255.
  private func cypressHardware(_ port: PS2Port) throws(DriverError) -> PS2CypressTouchpadInfo {
    let identity = try cypressExtendedCommand(port, 0x00)
    guard identity.count >= 3, identity[0] == 0x33, identity[1] == 0xcc else {
      throw .unsupported("not a Cypress touchpad")
    }
    let firmware = Int(identity[2] & 0x7f)
    let metricsSupported = identity[2] & 0x80 != 0 && firmware < 11

    var xMaximum = 1600
    var yMaximum = 900
    var pressureMinimum = 0
    var pressureMaximum = 255
    if metricsSupported, let metrics = try? cypressExtendedCommand(port, 0x01, responseBytes: 8),
      metrics.count == 8
    {
      xMaximum = Int(metrics[0]) | Int(metrics[1]) << 8
      yMaximum = Int(metrics[2]) | Int(metrics[3]) << 8
      pressureMinimum = Int(metrics[4])
      pressureMaximum = Int(metrics[5])
    }
    let width = 97
    let height = 59
    guard pressureMaximum > 0, pressureMaximum >= pressureMinimum,
      xMaximum > 0, xMaximum >= width, yMaximum > 0, yMaximum >= height
    else { throw .unsupported("touchpad metrics are not valid") }
    return PS2CypressTouchpadInfo(
      firmwareVersion: firmware, metricsSupported: metricsSupported,
      width: width, height: height,
      xMaximum: xMaximum, yMaximum: yMaximum,
      pressureMinimum: pressureMinimum, pressureMaximum: pressureMaximum,
      xResolution: xMaximum / width, yResolution: yMaximum / height)
  }

  /// Selects the absolute packet form with pressure. The mode command's
  /// answer is itself checked for the firmware's stream-mode status shape.
  private func cypressStart(_ port: PS2Port) throws(DriverError) {
    _ = try cypressExtendedCommand(port, 0x11)
  }

  /// Resets the touchpad after its detection conversation, before its
  /// firmware is queried. The identity byte that follows the power-on test
  /// is reset noise, not input.
  private func cypressReset(_ port: PS2Port, preservingInput: Bool = false) throws(DriverError) {
    let held = preservingInput ? backlog.filter { $0.port == port } : []
    if preservingInput { backlog.removeAll { $0.port == port } }
    let test = try send(port, [0xff], expecting: 1, within: PS2Limits.resetMicroseconds)
    guard test.first == 0xaa else { throw .deviceNotResponding }
    try send(port, [0xf5])
    backlog.removeAll { $0.port == port }
    if preservingInput { backlog.insert(contentsOf: held, at: 0) }
  }

  /// Detects and starts a Cypress touchpad. Nil is both no such touchpad
  /// and one whose native mode cannot be started; the device is then served
  /// as the relative mouse it still emulates.
  private func cypressTouchpad(_ port: PS2Port) throws(DriverError) -> PS2CypressTouchpadInfo? {
    guard try cypressDetected(port) else { return nil }
    do throws(DriverError) {
      try cypressReset(port)
      let info = try cypressHardware(port)
      try cypressStart(port)
      return info
    } catch {
      _ = try? cypressReset(port)
      return nil
    }
  }

  /// One ALPS report command: resolution zero, the repeated scaling or
  /// wrap command three times, then GET_INFO. The answer is the E6, E7 or
  /// EC report depending on the repeated command.
  private func alpsReport(_ port: PS2Port, repeated: UInt8) throws(DriverError) -> [UInt8] {
    try send(port, [0xe8, 0])
    try send(port, [repeated, repeated, repeated])
    let answer = try send(port, [0xe9], expecting: 3)
    guard answer.count == 3 else { throw .deviceNotResponding }
    return answer
  }

  /// One one-time programmable configuration row of a version 8 device.
  /// Row 1 is answered after two poll-mode commands and row 0 after two
  /// stream-mode commands; the repetition is the firmware's addressing
  /// knock, not a mode the driver means to leave behind.
  private func alpsV8OTP(_ port: PS2Port, row: Int) throws(DriverError) -> [UInt8] {
    let command: UInt8 = row == 1 ? 0xf0 : 0xea
    try send(port, [command, command])
    let answer = try send(port, [0xe9], expecting: 3)
    guard answer.count == 3 else { throw .deviceNotResponding }
    return answer
  }

  /// Reads the geometry, button shape and optional stick facts a version 8
  /// device carries in its two OTP rows. Distances stay in sensor units;
  /// the pitch is needed only for the firmware's geometry conversation, not
  /// for the HID surface. Standard devices have no stick bit; SS4+ devices
  /// without one in OTP are distinguished by their 0x00d7 register.
  private func alpsV8Facts(
    _ port: PS2Port, deviceID: UInt32
  ) throws(DriverError) -> (
    xMaximum: Int, yMaximum: Int, usesButtonPad: Bool, hasDualPoint: Bool
  ) {
    let otp1 = try alpsV8OTP(port, row: 1)
    let otp0 = try alpsV8OTP(port, row: 0)
    let plus = deviceID == 0x730328

    let xMaximum: Int
    let yMaximum: Int
    let buttonPad: Bool
    var dualPoint = false
    if plus {
      let xElectrodes = 16 + Int(otp0[2] & 0x0f)
      let yElectrodes = 5 + Int(otp0[2] >> 4 & 0x0f)
      xMaximum = (xElectrodes - 1) * 128
      yMaximum = (yElectrodes - 1) * 128
      buttonPad = otp1[0] & 0x02 != 0
      dualPoint = otp0[0] & 0x10 != 0
    } else {
      let xElectrodes = 7 + Int(otp1[0] & 0x0f)
      let yElectrodes = 7 + Int(otp1[0] >> 4 & 0x0f)
      xMaximum = (xElectrodes - 1) * 256
      yMaximum = (yElectrodes - 1) * 256
      buttonPad = otp1[1] & 0x08 != 0
    }

    if plus, !dualPoint {
      var register: UInt8?
      if (try? alpsV3ExitCommandMode(port)) != nil {
        do throws(DriverError) {
          try alpsV3EnterCommandMode(port)
          register = try alpsV3ReadRegister(port, 0x00d7)
          try alpsV3ExitCommandMode(port)
        } catch {
          _ = try? alpsV3ExitCommandMode(port)
        }
      }
      // The firmware expects reporting enabled after this probe even though
      // the real bring-up enables it again later.
      _ = try? send(port, [0xf4])
      dualPoint = register == 0x0c || register == 0x1d
    }
    return (xMaximum, yMaximum, buttonPad, dualPoint)
  }

  /// Reads the E6, E7 and EC reports and matches the model table. Nil is
  /// another pointing device or an ALPS generation or packet form this
  /// driver does not serve; it is not a controller failure.
  private func alpsIdentify(_ port: PS2Port) throws(DriverError) -> PS2ALPSTouchpadInfo? {
    let e6 = try alpsReport(port, repeated: 0xe6)
    guard e6[0] & 0xf8 == 0, e6[1] == 0, e6[2] == 10 || e6[2] == 100 else { return nil }
    let e7 = try alpsReport(port, repeated: 0xe7)
    let ec = try alpsReport(port, repeated: 0xec)
    try send(port, [0xea])

    let dualpoint: UInt16 = 0x02
    let pass: UInt16 = 0x04
    let wheel: UInt16 = 0x08
    let frontBack1: UInt16 = 0x10
    let frontBack2: UInt16 = 0x20
    let fourButtons: UInt16 = 0x40
    let interleaved: UInt16 = 0x80
    let models: [([UInt8], version: Int, byte0: UInt8, mask0: UInt8, flags: UInt16)] = [
      ([0x20, 0x02, 0x0e], 2, 0xf8, 0xf8, pass | dualpoint),
      ([0x22, 0x02, 0x0a], 2, 0xf8, 0xf8, pass | dualpoint),
      ([0x22, 0x02, 0x14], 2, 0xff, 0xff, pass | dualpoint),
      ([0x32, 0x02, 0x14], 2, 0xf8, 0xf8, pass | dualpoint),
      ([0x33, 0x02, 0x0a], 1, 0x88, 0xf8, 0),
      ([0x52, 0x01, 0x14], 2, 0xff, 0xff, pass | dualpoint | interleaved),
      ([0x53, 0x02, 0x0a], 2, 0xf8, 0xf8, 0),
      ([0x53, 0x02, 0x14], 2, 0xf8, 0xf8, 0),
      ([0x60, 0x03, 0xc8], 2, 0xf8, 0xf8, 0),
      ([0x62, 0x02, 0x14], 2, 0xcf, 0xcf, pass | dualpoint | interleaved),
      ([0x63, 0x02, 0x0a], 2, 0xf8, 0xf8, 0),
      ([0x63, 0x02, 0x14], 2, 0xf8, 0xf8, 0),
      ([0x63, 0x02, 0x28], 2, 0xf8, 0xf8, frontBack2),
      ([0x63, 0x02, 0x3c], 2, 0x8f, 0x8f, wheel),
      ([0x63, 0x02, 0x50], 2, 0xef, 0xef, frontBack1),
      ([0x63, 0x02, 0x64], 2, 0xf8, 0xf8, 0),
      ([0x63, 0x03, 0xc8], 2, 0xf8, 0xf8, pass | dualpoint),
      ([0x73, 0x00, 0x0a], 2, 0xf8, 0xf8, dualpoint),
      ([0x73, 0x00, 0x14], 6, 0xff, 0xff, dualpoint),
      ([0x73, 0x02, 0x0a], 2, 0xf8, 0xf8, 0),
      ([0x73, 0x02, 0x14], 2, 0xf8, 0xf8, frontBack2),
      ([0x73, 0x02, 0x50], 2, 0xcf, 0xcf, fourButtons),
    ]
    if let model = models.first(where: { $0.0 == e7 }),
      model.version == 1 || model.version == 2 || model.version == 6
    {
      let frontBack: PS2ALPSFrontBackButtons
      if model.flags & frontBack1 != 0 {
        frontBack = .firstForm
      } else if model.flags & frontBack2 != 0 {
        frontBack = .secondForm
      } else {
        frontBack = .none
      }
      return PS2ALPSTouchpadInfo(
        protocolVersion: model.version,
        deviceID: UInt32(e7[0]) << 16 | UInt32(e7[1]) << 8 | UInt32(e7[2]),
        firmwareVersion: UInt32(ec[0]) << 16 | UInt32(ec[1]) << 8 | UInt32(ec[2]),
        byte0: model.byte0,
        mask0: model.mask0,
        hasPassThrough: model.flags & pass != 0,
        hasDualPoint: model.flags & dualpoint != 0,
        hasWheel: model.flags & wheel != 0,
        frontBackButtons: frontBack,
        hasFourButtons: model.flags & fourButtons != 0,
        usesInterleavedPackets: model.flags & interleaved != 0,
        xMaximum: model.version == 6 ? 2047 : 1023,
        yMaximum: model.version == 6 ? 1535 : 767)
    }

    // Version 5 has one fixed E7 signature and a firmware response whose
    // first byte is 0x73. Its sensor geometry is not fixed: the Dolphin
    // register query answers how many electrodes each profile has.
    if e7 == [0x73, 0x03, 0x50], ec[0] == 0x73, ec[1] == 0x01 || ec[1] == 0x02 {
      let area = try alpsV5DeviceArea(port)
      return PS2ALPSTouchpadInfo(
        protocolVersion: 5,
        deviceID: UInt32(e7[0]) << 16 | UInt32(e7[1]) << 8 | UInt32(e7[2]),
        firmwareVersion: UInt32(ec[0]) << 16 | UInt32(ec[1]) << 8 | UInt32(ec[2]),
        byte0: 0xc8,
        mask0: 0xd8,
        xMaximum: area.xMaximum,
        yMaximum: area.yMaximum,
        xBitmapBits: area.xBits,
        yBitmapBits: area.yBits)
    }

    // Version 4 has one fixed E7 signature; EC's third byte is 0x8a. Its
    // packet shape and sensor geometry are Pinnacle's, but its register
    // command mode uses disable as the address command.
    if e7 == [0x73, 0x02, 0x64], ec[2] == 0x8a {
      return PS2ALPSTouchpadInfo(
        protocolVersion: 4,
        deviceID: UInt32(e7[0]) << 16 | UInt32(e7[1]) << 8 | UInt32(e7[2]),
        firmwareVersion: UInt32(ec[0]) << 16 | UInt32(ec[1]) << 8 | UInt32(ec[2]),
        byte0: 0x8f,
        mask0: 0x8f,
        xMaximum: 2000,
        yMaximum: 1400,
        xBitmapBits: 15,
        yBitmapBits: 11)
    }

    // Version 7 is named by the command-mode firmware response rather
    // than a fixed model signature. Its register base is Rushmore's, its
    // packet form carries two tracked positions, and firmware other than
    // the BA generation is a clickpad whose button-area bits add to the
    // contact count instead of naming right and middle buttons.
    if ec[0] == 0x88, (ec[1] & 0xf0) == 0xb0 || (ec[1] & 0xf0) == 0xc0 {
      return PS2ALPSTouchpadInfo(
        protocolVersion: 7,
        deviceID: UInt32(e7[0]) << 16 | UInt32(e7[1]) << 8 | UInt32(e7[2]),
        firmwareVersion: UInt32(ec[0]) << 16 | UInt32(ec[1]) << 8 | UInt32(ec[2]),
        byte0: 0x48,
        mask0: 0x48,
        hasDualPoint: alpsV3ProbeTrackstick(port, registerBase: 0xc2c0),
        xMaximum: 0xfff,
        yMaximum: 0x7ff,
        usesButtonPad: ec[1] != 0xba)
    }


    // Version 8 is the SS4 generation: the E7 signature alone selects it,
    // while its OTP rows carry the sensor geometry, whether it is a clickpad
    // and whether an SS4+ device has a stick.
    if e7[0] == 0x73, e7[1] == 0x03, e7[2] == 0x14 || e7[2] == 0x28 {
      let deviceID = UInt32(e7[0]) << 16 | UInt32(e7[1]) << 8 | UInt32(e7[2])
      let facts = try alpsV8Facts(port, deviceID: deviceID)
      return PS2ALPSTouchpadInfo(
        protocolVersion: 8,
        deviceID: deviceID,
        firmwareVersion: UInt32(ec[0]) << 16 | UInt32(ec[1]) << 8 | UInt32(ec[2]),
        byte0: 0x18,
        mask0: 0x18,
        hasDualPoint: facts.hasDualPoint,
        xMaximum: facts.xMaximum,
        yMaximum: facts.yMaximum,
        usesButtonPad: facts.usesButtonPad)
    }

    // Version 3 devices share no fixed E7 signature. The command-mode
    // response names Pinnacle (88-07-90 through 88-07-9d) and Rushmore
    // (88-08-xx); both use the same packet framing with different bitmap
    // widths, bitmap bit order and register bases.
    let rushmore: Bool
    if ec[0] == 0x88, ec[1] == 0x08 {
      rushmore = true
    } else if ec[0] == 0x88, ec[1] == 0x07, ec[2] >= 0x90, ec[2] <= 0x9d {
      rushmore = false
    } else {
      return nil
    }
    let registerBase: UInt16 = rushmore ? 0xc2c0 : 0x0000
    return PS2ALPSTouchpadInfo(
      protocolVersion: 3,
      deviceID: UInt32(e7[0]) << 16 | UInt32(e7[1]) << 8 | UInt32(e7[2]),
      firmwareVersion: UInt32(ec[0]) << 16 | UInt32(ec[1]) << 8 | UInt32(ec[2]),
      byte0: 0x8f,
      mask0: 0x8f,
      hasDualPoint: alpsV3ProbeTrackstick(port, registerBase: registerBase),
      xMaximum: 2000,
      yMaximum: 1400,
      usesRushmore: rushmore,
      xBitmapBits: rushmore ? 16 : 15,
      yBitmapBits: rushmore ? 12 : 11)
  }

  /// Enters the version 3 and 4 register command mode. Three wrap-reset
  /// commands followed by GET_INFO both select the mode and return the
  /// firmware identity; leaving mode is stream mode.
  private func alpsV3EnterCommandMode(_ port: PS2Port) throws(DriverError) {
    try send(port, [0xec, 0xec, 0xec])
    let answer = try send(port, [0xe9], expecting: 3)
    guard answer.count == 3 else { throw .deviceNotResponding }
    let valid = answer[0] == 0x73
      || (answer[0] == 0x88
        && (answer[1] == 0x07 || answer[1] == 0x08
          || answer[1] & 0xf0 == 0xb0 || answer[1] & 0xf0 == 0xc0))
    guard valid else { throw .deviceNotResponding }
  }

  private func alpsV3ExitCommandMode(_ port: PS2Port) throws(DriverError) {
    try send(port, [0xea])
  }

  /// One nibble of a version 3 or 4 register address or value. The
  /// generation carries nibbles in ordinary rate and resolution commands,
  /// except that version 4's zero nibble is the enable command; the value
  /// ten is a GET_ID-shaped command whose one response byte is command
  /// noise and is read away.
  private func alpsV3Nibble(
    _ port: PS2Port, _ nibble: UInt8, version4: Bool = false
  ) throws(DriverError) {
    switch nibble {
    case 0: try send(port, [version4 ? 0xf4 : 0xf0])
    case 1: try send(port, [0xf6])
    case 2: try send(port, [0xe7])
    case 3...9:
      let rates: [UInt8] = [0x0a, 0x14, 0x28, 0x3c, 0x50, 0x64, 0xc8]
      try send(port, [0xf3, rates[Int(nibble - 3)]])
    case 0x0a: _ = try send(port, [0xf2], expecting: 1)
    case 0x0b...0x0e: try send(port, [0xe8, nibble - 0x0b])
    default: try send(port, [0xe6])
    }
  }

  /// Selects a register in command mode. Version 3's address command is
  /// wrap reset and version 4's is disable, followed by the sixteen
  /// address bits a nibble at a time, most significant first.
  private func alpsV3SetAddress(
    _ port: PS2Port, _ address: UInt16, version4: Bool = false
  ) throws(DriverError) {
    try send(port, [version4 ? 0xf5 : 0xec])
    for shift in stride(from: 12, through: 0, by: -4) {
      try alpsV3Nibble(port, UInt8(address >> UInt16(shift) & 0x0f), version4: version4)
    }
  }

  /// Reads the selected register. The answer carries its address in the
  /// first two bytes; a different address is not the register asked for.
  private func alpsV3ReadRegister(
    _ port: PS2Port, _ address: UInt16, version4: Bool = false
  ) throws(DriverError) -> UInt8 {
    try alpsV3SetAddress(port, address, version4: version4)
    let answer = try send(port, [0xe9], expecting: 3)
    guard answer.count == 3,
      UInt16(answer[0]) << 8 | UInt16(answer[1]) == address
    else { throw .deviceNotResponding }
    return answer[2]
  }

  /// Writes the register whose address the last read or address command
  /// selected, high nibble first as the register protocol expects.
  private func alpsV3WriteCurrentRegister(
    _ port: PS2Port, _ value: UInt8, version4: Bool = false
  ) throws(DriverError) {
    try alpsV3Nibble(port, value >> 4, version4: version4)
    try alpsV3Nibble(port, value & 0x0f, version4: version4)
  }

  private func alpsV3WriteRegister(
    _ port: PS2Port, _ address: UInt16, _ value: UInt8, version4: Bool = false
  ) throws(DriverError) {
    try alpsV3SetAddress(port, address, version4: version4)
    try alpsV3WriteCurrentRegister(port, value, version4: version4)
  }

  /// Whether bit 7 of the generation's trackstick register says a stick is
  /// present. A device that cannot answer the probe is treated as not
  /// having one rather than failing the touchpad's detection.
  private func alpsV3ProbeTrackstick(_ port: PS2Port, registerBase: UInt16) -> Bool {
    do throws(DriverError) {
      try alpsV3EnterCommandMode(port)
      let value = try alpsV3ReadRegister(port, registerBase + 0x0008)
      try alpsV3ExitCommandMode(port)
      return value & 0x80 != 0
    } catch {
      _ = try? alpsV3ExitCommandMode(port)
      return false
    }
  }

  /// Selects whether commands pass through a version 3 DualPoint device to
  /// its stick by bit 0 of the generation's trackstick register.
  private func alpsV3Passthrough(
    _ port: PS2Port, registerBase: UInt16, enable: Bool
  ) throws(DriverError) {
    try alpsV3EnterCommandMode(port)
    do throws(DriverError) {
      var value = try alpsV3ReadRegister(port, registerBase + 0x0008)
      if enable { value |= 0x01 } else { value &= ~0x01 }
      try alpsV3WriteCurrentRegister(port, value)
    } catch {
      _ = try? alpsV3ExitCommandMode(port)
      throw error
    }
    try alpsV3ExitCommandMode(port)
  }

  /// Puts the stick in its extended six-byte form, then tells the pad that
  /// stick packets have that form. False means the stick did not answer its
  /// identity report and is treated as absent; the pad is still usable.
  private func alpsV3SetupTrackstick(_ port: PS2Port, registerBase: UInt16) throws(DriverError) -> Bool {
    try alpsV3Passthrough(port, registerBase: registerBase, enable: true)
    var stickAnswered = true
    do throws(DriverError) {
      try send(port, [0xe7, 0xe7, 0xe7])
      let report = try send(port, [0xe9], expecting: 3)
      guard report.count == 3 else { throw .deviceNotResponding }
    } catch {
      guard error == .deviceNotResponding else {
        _ = try? alpsV3Passthrough(port, registerBase: registerBase, enable: false)
        throw error
      }
      stickAnswered = false
    }
    if stickAnswered {
      do throws(DriverError) {
        try send(port, [0xe6, 0xe6, 0xe6, 0xf3, 0xc8, 0xf3, 0x14])
      } catch {
        _ = try? alpsV3Passthrough(port, registerBase: registerBase, enable: false)
        throw error
      }
    }
    try alpsV3Passthrough(port, registerBase: registerBase, enable: false)
    guard stickAnswered else { return false }

    try alpsV3EnterCommandMode(port)
    do throws(DriverError) {
      let value = try alpsV3ReadRegister(port, registerBase + 0x0008)
      try alpsV3WriteCurrentRegister(port, value | 0x02)
    } catch {
      _ = try? alpsV3ExitCommandMode(port)
      throw error
    }
    try alpsV3ExitCommandMode(port)
    return true
  }

  /// Selects absolute mode and the generation's interrupt and gesture
  /// registers. Pinnacle uses the zero-based register file; Rushmore has
  /// its own base, spacing calibration registers and enable write.
  private func alpsV3Start(_ port: PS2Port, _ info: PS2ALPSTouchpadInfo) throws(DriverError) {
    let registerBase: UInt16 = info.usesRushmore ? 0xc2c0 : 0x0000
    if info.hasDualPoint { _ = try alpsV3SetupTrackstick(port, registerBase: registerBase) }

    try alpsV3EnterCommandMode(port)
    do throws(DriverError) {
      if info.usesRushmore {
        _ = try alpsV3ReadRegister(port, 0xc2d9)
        try alpsV3WriteRegister(port, 0xc2cb, 0x00)
        // The two spacing registers are read even though the HID surface
        // uses sensor units: the firmware expects the full calibration
        // conversation before its mode bits are changed.
        _ = try alpsV3ReadRegister(port, 0xc2da)
        _ = try alpsV3ReadRegister(port, 0xc2db)
        let mute = try alpsV3ReadRegister(port, 0xc2c6)
        try alpsV3WriteCurrentRegister(port, mute & 0xfd)
        try alpsV3WriteRegister(port, 0xc2c9, 0x64)
        let mode = try alpsV3ReadRegister(port, 0xc2c4)
        try alpsV3WriteCurrentRegister(port, mode | 0x02)
      } else {
        let mode = try alpsV3ReadRegister(port, 0x0004)
        try alpsV3WriteCurrentRegister(port, mode | 0x06)
        let firstInterrupt = try alpsV3ReadRegister(port, 0x0006)
        try alpsV3WriteCurrentRegister(port, firstInterrupt | 0x01)
        let secondInterrupt = try alpsV3ReadRegister(port, 0x0007)
        try alpsV3WriteCurrentRegister(port, secondInterrupt | 0x01)
        _ = try alpsV3ReadRegister(port, 0x0144)
        try alpsV3WriteCurrentRegister(port, 0x04)
        _ = try alpsV3ReadRegister(port, 0x0159)
        try alpsV3WriteCurrentRegister(port, 0x03)
        try alpsV3WriteRegister(port, 0x0163, 0x03)
        try alpsV3WriteRegister(port, 0x0162, 0x04)
      }
    } catch {
      _ = try? alpsV3ExitCommandMode(port)
      throw error
    }
    try alpsV3ExitCommandMode(port)
    if info.usesRushmore {
      try send(port, [0xf4])
    } else {
      try send(port, [0xf3, 0x64, 0xf4])
    }
  }

  /// Reads a version 5 device's sensor geometry. In command mode, wrap
  /// reset, two polls, two rate-10 commands and GET_INFO are the Dolphin
  /// register query; its third answer byte carries the X and Y electrode
  /// counts as offsets from 8 and 1. Every electrode spans 64 sensor units.
  private func alpsV5DeviceArea(
    _ port: PS2Port
  ) throws(DriverError) -> (xBits: Int, yBits: Int, xMaximum: Int, yMaximum: Int) {
    try alpsV3EnterCommandMode(port)
    let answer: [UInt8]
    do throws(DriverError) {
      try send(port, [0xec, 0xf0, 0xf0, 0xf3, 0x0a, 0xf3, 0x0a])
      answer = try send(port, [0xe9], expecting: 3)
      guard answer.count == 3 else { throw .deviceNotResponding }
    } catch {
      _ = try? alpsV3ExitCommandMode(port)
      throw error
    }
    try alpsV3ExitCommandMode(port)
    let xBits = 8 + Int(answer[2] & 0x0f)
    let yBits = 1 + Int(answer[2] >> 4 & 0x0f)
    return (xBits, yBits, (xBits - 1) * 64, (yBits - 1) * 64)
  }

  /// Selects version 5 absolute mode. The stream command and rate sequence
  /// are the whole Dolphin bring-up; the generic device enable afterwards
  /// starts reporting.
  private func alpsV5Start(_ port: PS2Port) throws(DriverError) {
    try send(port, [0xea, 0xf3, 0x64, 0xf3, 0x28])
  }

  /// Selects version 4 absolute mode and programs its interrupt and
  /// gesture registers. After command mode the rate sequence changes the
  /// packet stream from nine bytes to the denser eight-byte form; the one
  /// byte of the GET_ID answer is register noise and is read away.
  private func alpsV4Start(_ port: PS2Port) throws(DriverError) {
    try alpsV3EnterCommandMode(port)
    do throws(DriverError) {
      let mode = try alpsV3ReadRegister(port, 0x0004, version4: true)
      try alpsV3WriteCurrentRegister(port, mode | 0x02, version4: true)
      for (address, value) in [
        (0x0007, 0x8c), (0x0149, 0x03), (0x0160, 0x03), (0x017f, 0x15),
        (0x0151, 0x01), (0x0168, 0x03), (0x014a, 0x03), (0x0161, 0x03),
      ] {
        try alpsV3WriteRegister(port, UInt16(address), UInt8(value), version4: true)
      }
    } catch {
      _ = try? alpsV3ExitCommandMode(port)
      throw error
    }
    try alpsV3ExitCommandMode(port)
    try send(port, [0xf3, 0xc8, 0xf3, 0x64, 0xf3, 0x50])
    _ = try send(port, [0xf2], expecting: 1)
    try send(port, [0xf3, 0x64, 0xf4])
  }

  /// Selects version 8 absolute mode. The two stream commands and the
  /// rate pair are the generation's mode knock; register 0x001d then lowers
  /// the noise-packet rate before ordinary reporting is enabled.
  private func alpsV8Start(_ port: PS2Port) throws(DriverError) {
    try send(port, [0xea, 0xea, 0xf3, 0x64, 0xf3, 0x28])
    try alpsV3ExitCommandMode(port)
    do throws(DriverError) {
      try alpsV3EnterCommandMode(port)
      try alpsV3WriteRegister(port, 0x001d, 0x20)
    } catch {
      _ = try? alpsV3ExitCommandMode(port)
      throw error
    }
    try alpsV3ExitCommandMode(port)
    try send(port, [0xf4])
  }

  /// Selects version 7 absolute mode. The two resolution registers are
  /// read even though the HID surface stays in sensor units: the firmware
  /// expects the whole geometry conversation before its mode register is
  /// changed. 0xc2c4 bit 1 is the absolute-mode bit.
  private func alpsV7Start(_ port: PS2Port) throws(DriverError) {
    try alpsV3EnterCommandMode(port)
    do throws(DriverError) {
      _ = try alpsV3ReadRegister(port, 0xc2d9)
      _ = try alpsV3ReadRegister(port, 0xc397)
      _ = try alpsV3ReadRegister(port, 0xc398)
      try alpsV3WriteRegister(port, 0xc2c9, 0x64)
      let mode = try alpsV3ReadRegister(port, 0xc2c4)
      try alpsV3WriteCurrentRegister(port, mode | 0x02)
    } catch {
      _ = try? alpsV3ExitCommandMode(port)
      throw error
    }
    try alpsV3ExitCommandMode(port)
    try send(port, [0xf4])
  }

  /// Selects whether commands pass through a DualPoint device to its
  /// stick. The device may answer with as many as three bytes; they are
  /// command noise and are discarded, as the hardware expects.
  private func alpsPassthrough(_ port: PS2Port, enable: Bool) throws(DriverError) {
    let scaling: UInt8 = enable ? 0xe7 : 0xe6
    try send(port, [scaling, scaling, scaling, 0xf5])
    for _ in 0..<3 {
      guard let (from, byte) = try take(within: 100_000) else { return }
      if from != port { keep(from, byte) }
    }
  }

  /// Enables hardware tapping: GET_INFO, two disables, rate 10, then the
  /// three-disable status query the firmware expects after the change.
  private func alpsTapMode(_ port: PS2Port) throws(DriverError) {
    _ = try send(port, [0xe9], expecting: 3)
    try send(port, [0xf5, 0xf5, 0xf3, 0x0a])
    try send(port, [0xf5, 0xf5, 0xf5])
    _ = try send(port, [0xe9], expecting: 3)
  }

  /// One nibble of a version 6 command-mode word. The generation carries
  /// the nibble in the low bits of ordinary rate and resolution commands,
  /// with a small set of mode commands standing for the values they cannot.
  private func alpsV6Nibble(_ port: PS2Port, _ nibble: UInt8) throws(DriverError) {
    switch nibble {
    case 0: try send(port, [0xf4])
    case 1...7:
      let rates: [UInt8] = [0x0a, 0x14, 0x28, 0x3c, 0x50, 0x64, 0xc8]
      try send(port, [0xf3, rates[Int(nibble - 1)]])
    case 8: try send(port, [0xf2])
    case 9: try send(port, [0xe9])
    case 0x0a...0x0d: try send(port, [0xe8, nibble - 0x0a])
    case 0x0e: try send(port, [0xe7])
    default: try send(port, [0xe6])
    }
  }

  /// Sends one twelve-bit word, least significant nibble first as the
  /// monitor-mode register protocol expects.
  private func alpsV6MonitorWord(_ port: PS2Port, _ word: UInt16) throws(DriverError) {
    for shift in stride(from: 0, through: 8, by: 4) {
      try alpsV6Nibble(port, UInt8(word >> UInt16(shift) & 0x0f))
    }
  }

  /// Enters or leaves monitor mode. The two status answers in the entry
  /// sequence are read rather than left to masquerade as input.
  private func alpsV6MonitorMode(_ port: PS2Port, enable: Bool) throws(DriverError) {
    guard enable else {
      try send(port, [0xec])
      return
    }
    try send(port, [0xec])
    _ = try send(port, [0xe9], expecting: 3)
    try send(port, [0xf5, 0xf5, 0xe7, 0xe6, 0xe7])
    _ = try send(port, [0xe9], expecting: 3)
  }

  /// Writes the mode register through monitor mode: command 0x0a0, then
  /// the address, then the value. 0x181 selects absolute packets.
  private func alpsV6Start(_ port: PS2Port) throws(DriverError) {
    // A DualPoint stick is put in its extended six-byte form through the
    // pass-through port before the pad's own mode is selected.
    try alpsPassthrough(port, enable: true)
    try send(port, [0xe6, 0xe6, 0xe6, 0xf3, 0xc8, 0xf3, 0x14])
    try alpsPassthrough(port, enable: false)

    try alpsV6MonitorMode(port, enable: true)
    do throws(DriverError) {
      try send(port, [0xf4])
      try alpsV6MonitorWord(port, 0x0a0)
      try alpsV6MonitorWord(port, 0x000)
      try alpsV6MonitorWord(port, 0x181)
      try send(port, [0xf5])
    } catch {
      _ = try? alpsV6MonitorMode(port, enable: false)
      throw error
    }
    try alpsV6MonitorMode(port, enable: false)
  }

  /// Puts a touchpad in absolute mode. Versions 1 and 2 use the
  /// four-disable knock followed by enable; poll mode keeps motion out of
  /// the rest of bring-up, and stream mode is restored afterwards. Versions
  /// 3, 4, 6 and 7 use their register command modes, and version 5 uses
  /// its stream and rate sequence.
  private func alpsStart(_ port: PS2Port, _ info: PS2ALPSTouchpadInfo) throws(DriverError) {
    if info.protocolVersion == 3 {
      try alpsV3Start(port, info)
      return
    }
    if info.protocolVersion == 4 {
      try alpsV4Start(port)
      return
    }
    if info.protocolVersion == 5 {
      try alpsV5Start(port)
      return
    }
    if info.protocolVersion == 6 {
      try alpsV6Start(port)
      return
    }
    if info.protocolVersion == 7 {
      try alpsV7Start(port)
      return
    }
    if info.protocolVersion == 8 {
      try alpsV8Start(port)
      return
    }
    if info.hasPassThrough { try alpsPassthrough(port, enable: true) }
    try alpsTapMode(port)
    try send(port, [0xf5, 0xf5, 0xf5, 0xf5, 0xf4, 0xf0])
    if info.hasPassThrough { try alpsPassthrough(port, enable: false) }
    try send(port, [0xea])
  }

  /// Resets the touchpad before redetection. The identity byte after the
  /// power-on test is reset noise, not input.
  private func alpsReset(_ port: PS2Port, preservingInput: Bool = false) throws(DriverError) {
    let held = preservingInput ? backlog.filter { $0.port == port } : []
    if preservingInput { backlog.removeAll { $0.port == port } }
    let test = try send(port, [0xff], expecting: 1, within: PS2Limits.resetMicroseconds)
    guard test.first == 0xaa else { throw .deviceNotResponding }
    try send(port, [0xf5])
    backlog.removeAll { $0.port == port }
    if preservingInput { backlog.insert(contentsOf: held, at: 0) }
  }

  /// Detects and starts an ALPS touchpad. Nil is both no such touchpad
  /// and one whose native mode cannot be started; the device is then served
  /// as the relative mouse it still emulates.
  private func alpsTouchpad(_ port: PS2Port) throws(DriverError) -> PS2ALPSTouchpadInfo? {
    do throws(DriverError) {
      try send(port, [0xf6])
      guard let info = try alpsIdentify(port) else { return nil }
      do throws(DriverError) {
        try alpsStart(port, info)
        return info
      } catch {
        _ = try? alpsReset(port)
        return nil
      }
    } catch {
      guard error == .deviceNotResponding else { throw error }
      return nil
    }
  }

  /// One three-byte query in the form version-3-and-later Elantech firmware
  /// understands: the custom-command prefix, the query, then GET_INFO.
  private func elantechFastQuery(_ port: PS2Port, _ query: UInt8) throws(DriverError) -> [UInt8] {
    try send(port, [0xf8, query])
    let answer = try send(port, [0xe9], expecting: 3)
    guard answer.count == 3 else { throw .deviceNotResponding }
    return answer
  }

  /// One three-byte firmware query. Versions 1 and 2 take the sliced form;
  /// version 3 added the shorter custom-command form.
  private func elantechQuery(_ port: PS2Port, _ query: UInt8, hardwareVersion: Int)
    throws(DriverError) -> [UInt8]
  {
    if hardwareVersion >= 3 { return try elantechFastQuery(port, query) }
    return try synapticsQuery(port, query)
  }

  /// A short command sequence with the retry timing Elantech firmware
  /// expects. Retrying starts the sequence over; a device that never
  /// acknowledges still fails after three bounded attempts.
  private func elantechCommand(
    _ port: PS2Port, _ bytes: [UInt8], expecting: Int = 0
  ) throws(DriverError) -> [UInt8] {
    for attempt in 0..<3 {
      do throws(DriverError) {
        return try send(port, bytes, expecting: expecting)
      } catch {
        guard error == .deviceNotResponding else { throw error }
        if attempt == 2 { throw error }
        delay.wait(microseconds: 500_000)
      }
    }
    throw .deviceNotResponding
  }

  private func elantechSignatureValid(_ answer: [UInt8]) -> Bool {
    guard answer.count == 3, answer[0] != 0 else { return false }
    if answer[1] == 0 { return true }
    // Newer hardware may use revision numbers below 40 that collide with
    // the ordinary sample rates; those rates are not evidence against it.
    if (answer[0] & 0x0f) >= 0x06, (answer[1] & 0xaf) == 0x0f, answer[2] < 40 { return true }
    return ![200, 100, 80, 60, 40, 20, 10].contains(answer[2])
  }

  /// The Elantech magic knock: scaling 1:1 three times makes the firmware's
  /// GET_INFO answer its fixed signature. The firmware-version query then
  /// keeps mice that imitate the knock from being misidentified.
  private func elantechDetected(_ port: PS2Port) throws(DriverError) -> Bool {
    try send(port, [0xf6, 0xf5, 0xe6, 0xe6, 0xe6])
    let knock = try send(port, [0xe9], expecting: 3)
    guard knock.count == 3, knock[0] == 0x3c, knock[1] == 0x03,
      knock[2] == 0xc8 || knock[2] == 0x00
    else { return false }
    let version: [UInt8]
    do throws(DriverError) {
      version = try synapticsQuery(port, 1)
    } catch {
      if error == .deviceRemoved { throw error }
      return false
    }
    return elantechSignatureValid(version)
  }

  /// Reads the firmware facts of any Elantech generation whose packet
  /// form this driver serves. The generation is selected by the firmware
  /// version first and its integrated-circuit nibble second; the queries
  /// then use the command form that generation understands.
  private func elantechHardware(_ port: PS2Port) throws(DriverError) -> PS2ElantechTouchpadInfo {
    let firmware = try synapticsQueryValue(port, 1)
    let firmwareIC = firmware >> 16 & 0x0f
    let hardwareVersion: Int
    if firmware < 0x020030 || firmware == 0x020600 {
      hardwareVersion = 1
    } else {
      switch firmwareIC {
      case 2, 4: hardwareVersion = 2
      case 5: hardwareVersion = 3
      case 6...15: hardwareVersion = 4
      default: throw .unsupported("unknown Elantech hardware generation")
      }
    }
    let pattern: UInt32 = firmwareIC == 0x0f && (firmware & 0xff) <= 0x02 ? firmware & 0xff : 0

    let capabilities = try elantechQuery(port, 2, hardwareVersion: hardwareVersion)
    var samples: [UInt8] = [0, 0, 0]
    if hardwareVersion != 1 {
      samples = try elantechQuery(port, 3, hardwareVersion: hardwareVersion)
      // This version-3 module's absolute mode is broken; its relative
      // mouse emulation is the usable form.
      if hardwareVersion == 3, samples[1] == 0x74 {
        throw .unsupported("touchpad absolute mode is broken")
      }
    }
    var icVersion = firmwareIC
    if pattern != 0 {
      let body = try elantechQuery(port, 5, hardwareVersion: hardwareVersion)
      icVersion = UInt32(body[0]) << 8 | UInt32(body[1])
    }

    var xResolution = 0
    var yResolution = 0
    var bus = 0
    if hardwareVersion == 4 {
      xResolution = 31
      yResolution = 31
      if let resolution = try? elantechQuery(port, 4, hardwareVersion: hardwareVersion) {
        func dotsPerMillimetre(_ value: Int) -> Int { (value * 10 + 790) * 10 / 254 }
        xResolution = dotsPerMillimetre(Int(resolution[1] & 0x0f))
        yResolution = dotsPerMillimetre(Int(resolution[1] >> 4))
        bus = Int(resolution[2])
      }
    }

    var xMaximum = 0
    var yMaximum = 0
    switch hardwareVersion {
    case 1:
      // The first generation's application-note range, less its edge
      // fuzz: X is 32 through 544 and Y is 32 through 352. The HID
      // translation uses zero as its logical minimum; positions remain
      // exactly the sensor's values.
      xMaximum = 544
      yMaximum = 352
    case 2:
      if firmware == 0x020800 || firmware == 0x020b00 || firmware == 0x020030 {
        xMaximum = 1152
        yMaximum = 768
      } else {
        let inset = firmware > 0x020800 && firmware < 0x020900 ? 1 : 2
        let identity = try elantechQuery(port, 0, hardwareVersion: hardwareVersion)
        if firmware >> 16 == 0x14, identity[1] & 0x10 != 0 {
          let sample = try elantechQuery(port, 3, hardwareVersion: hardwareVersion)
          xMaximum = (Int(capabilities[1]) - inset) * Int(sample[1]) / 2
          yMaximum = (Int(capabilities[2]) - inset) * Int(sample[2]) / 2
        } else if firmware == 0x040216 {
          xMaximum = 819
          yMaximum = 405
        } else if firmware == 0x040219 || firmware == 0x040215 {
          xMaximum = 900
          yMaximum = 500
        } else {
          xMaximum = (Int(capabilities[1]) - inset) * 64
          yMaximum = (Int(capabilities[2]) - inset) * 64
        }
      }
    case 3, 4:
      let identity = try elantechQuery(port, 0, hardwareVersion: hardwareVersion)
      xMaximum = Int(identity[0] & 0x0f) << 8 | Int(identity[1])
      yMaximum = Int(identity[0] & 0xf0) << 4 | Int(identity[2])
    default:
      throw .unsupported("unknown Elantech hardware generation")
    }
    guard xMaximum > 0, yMaximum > 0 else {
      throw .unsupported("touchpad coordinate range is not valid")
    }

    var width = 1
    var xTraces = 0
    var yTraces = 0
    if hardwareVersion == 4 {
      xTraces = Int(capabilities[1])
      guard xTraces >= 2, xTraces <= xMaximum else {
        throw .unsupported("touchpad trace geometry is not valid")
      }
      width = xMaximum / (xTraces - 1)
      let rowTraces = Int(capabilities[2])
      if rowTraces >= 2, rowTraces <= yMaximum { yTraces = rowTraces }
    }

    var product = Int(samples[0]) << 8 | Int(samples[1])
    if pattern == 0 { product &= 0xff }
    let clickpad = firmware & 0x1000 != 0
    let hostNotify = hardwareVersion == 4
      && (firmware & 0x0f2000) == 0x0f2000 && (firmware & 0xff) != 0
    return PS2ElantechTouchpadInfo(
      firmwareVersion: firmware,
      icVersion: icVersion,
      productID: UInt16(truncatingIfNeeded: product),
      capabilities: UInt32(capabilities[0]) << 16 | UInt32(capabilities[1]) << 8 | UInt32(capabilities[2]),
      samples: UInt32(samples[0]) << 16 | UInt32(samples[1]) << 8 | UInt32(samples[2]),
      crcEnabled: firmware & 0x4000 != 0,
      xResolution: xResolution,
      yResolution: yResolution,
      xMaximum: xMaximum,
      yMaximum: yMaximum,
      width: width,
      xTraces: xTraces,
      yTraces: yTraces,
      bus: bus,
      clickpad: clickpad,
      hasMiddleButton: hostNotify && !clickpad,
      hasTrackpoint: capabilities[0] & 0x80 != 0,
      hardwareVersion: hardwareVersion)
  }

  /// Reads one register using the command form of its hardware generation.
  /// Versions before 4 return the first answer byte; version 4 returns the
  /// second.
  private func elantechReadRegister(
    _ port: PS2Port, _ register: UInt8, _ info: PS2ElantechTouchpadInfo
  ) throws(DriverError) -> UInt8 {
    guard register >= 0x07, register <= 0x26, !(0x12..<0x20).contains(register) else {
      throw .invalidRequest("not an Elantech register")
    }
    let answer: [UInt8]
    switch info.hardwareVersion {
    case 1:
      try slicedCommand(port, 0x10)
      try slicedCommand(port, register)
      answer = try send(port, [0xe9], expecting: 3)
    case 2:
      answer = try elantechCommand(port, [0xf8, 0x10, 0xf8, register, 0xe9], expecting: 3)
    default:
      answer = try elantechCommand(port, [0xf8, 0x00, 0xf8, register, 0xe9], expecting: 3)
    }
    guard answer.count == 3 else { throw .deviceNotResponding }
    return info.hardwareVersion == 4 ? answer[1] : answer[0]
  }

  /// Writes one register using the command form of its hardware
  /// generation. Every sequence ends with scaling 1:1, which commits it.
  private func elantechWriteRegister(
    _ port: PS2Port, _ register: UInt8, _ value: UInt8, _ info: PS2ElantechTouchpadInfo
  ) throws(DriverError) {
    guard register >= 0x07, register <= 0x26, !(0x12..<0x20).contains(register) else {
      throw .invalidRequest("not an Elantech register")
    }
    switch info.hardwareVersion {
    case 1:
      try slicedCommand(port, 0x11)
      try slicedCommand(port, register)
      try slicedCommand(port, value)
      try send(port, [0xe6])
    case 2:
      _ = try elantechCommand(port, [0xf8, 0x11, 0xf8, register, 0xf8, value, 0xe6])
    case 3:
      _ = try elantechCommand(port, [0xf8, 0x00, 0xf8, register, 0xf8, value, 0xe6])
    default:
      _ = try elantechCommand(port, [
        0xf8, 0x00, 0xf8, register,
        0xf8, 0x00, 0xf8, value,
        0xe6,
      ])
    }
  }

  /// Puts the touchpad in absolute mode. Versions 1 through 3 then prove
  /// the mode register by reading it back; the read may legitimately fail
  /// while the firmware initializes, so it gets five bounded attempts.
  private func elantechStart(_ port: PS2Port, _ info: PS2ElantechTouchpadInfo) throws(DriverError) {
    switch info.hardwareVersion {
    case 1:
      try elantechWriteRegister(port, 0x10, 0x16, info)
      try elantechWriteRegister(port, 0x11, 0x8f, info)
    case 2:
      try elantechWriteRegister(port, 0x10, 0x54, info)
      try elantechWriteRegister(port, 0x11, 0x88, info)
      try elantechWriteRegister(port, 0x21, 0x60, info)
    case 3:
      // Bit 3 asks for the sensor's real resolution and bit 0 selects
      // absolute mode.
      try elantechWriteRegister(port, 0x10, 0x0b, info)
    default:
      try elantechWriteRegister(port, 0x07, 0x01, info)
      return
    }

    for attempt in 0..<5 {
      do throws(DriverError) {
        let value = try elantechReadRegister(port, 0x10, info)
        if info.hardwareVersion != 1 || value & 0x04 != 0 { return }
        throw .unsupported("touchpad refuses to switch to absolute mode")
      } catch {
        guard error == .deviceNotResponding else { throw error }
        if attempt == 4 { throw error }
        delay.wait(microseconds: 2_000_000)
      }
    }
  }

  /// Resets the touchpad after its detection knock, before its firmware is
  /// queried. The identity byte that follows the power-on test is reset
  /// noise, not input.
  private func elantechReset(_ port: PS2Port, preservingInput: Bool = false) throws(DriverError) {
    let held = preservingInput ? backlog.filter { $0.port == port } : []
    if preservingInput { backlog.removeAll { $0.port == port } }
    let test = try send(port, [0xff], expecting: 1, within: PS2Limits.resetMicroseconds)
    guard test.first == 0xaa else { throw .deviceNotResponding }
    try send(port, [0xf5])
    backlog.removeAll { $0.port == port }
    if preservingInput { backlog.insert(contentsOf: held, at: 0) }
  }

  /// Detects and starts a version-4 Elantech touchpad. Nil is both no such
  /// touchpad and one whose native mode cannot be started; the device is
  /// then served as the relative mouse it still emulates.
  private func elantechTouchpad(_ port: PS2Port) throws(DriverError) -> PS2ElantechTouchpadInfo? {
    guard try elantechDetected(port) else { return nil }
    do throws(DriverError) {
      try elantechReset(port)
      let info = try elantechHardware(port)
      try elantechStart(port, info)
      sticks[port] = info.hasTrackpoint
        ? PS2PassThroughStick(wheel: false, extraButtons: false, identity: 0)
        : nil
      return info
    } catch {
      _ = try? elantechReset(port)
      return nil
    }
  }

  /// Resets and identifies whatever is on `port` and sets it reporting.
  /// Input already taken from the controller is normally an old device's
  /// and is dropped with it. `preservingInput` is for a wake or resume
  /// reset: those bytes are still input and survive the reset noise cleanup.
  func bringUp(_ port: PS2Port, preservingInput: Bool = false) throws(DriverError) {
    devices[port] = nil
    identities[port] = nil
    sticks[port] = nil
    var held: [(port: PS2Port, byte: UInt8)] = []
    if preservingInput {
      held = backlog.filter { $0.port == port }
      backlog.removeAll { $0.port == port }
    }
    defer {
      if preservingInput { backlog.insert(contentsOf: held, at: 0) }
    }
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
      if let touchpad = try synapticsTouchpad(port) {
        devices[port] = .synapticsTouchpad(touchpad)
        identities[port] = touchpad.product
      } else if let touchpad = try elantechTouchpad(port) {
        devices[port] = .elantechTouchpad(touchpad)
        identities[port] = touchpad.productID
      } else if let touchpad = try cypressTouchpad(port) {
        devices[port] = .cypressTouchpad(touchpad)
        identities[port] = touchpad.product
      } else if let touchpad = try alpsTouchpad(port) {
        devices[port] = .alpsTouchpad(touchpad)
        identities[port] = touchpad.product
      } else {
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
      }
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
        // The configuration cannot say whether the auxiliary side is still
        // multiplexed. Re-run the mode probe while the ports are held off; a
        // multiplexer that forgot its mode takes the whole controller through
        // bring-up again rather than leave bytes routed to the wrong places.
        var redetected = false
        if multiplexed {
          if let version = try probeMultiplexer(enable: true) {
            muxVersion = version
          } else {
            try start()
            redetected = true
          }
        }
        if !redetected {
          var listening: Set<PS2Port> = [.first]
          if multiplexed {
            for index in 0..<4 { listening.insert(.mux(index)) }
          } else if hasSecondPort {
            listening.insert(.second)
          }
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
              case .synapticsTouchpad(let information):
                // Native mode does not change the pass-through identity:
                // the touchpad is still itself only when every firmware
                // query answers the same. Restarting the mode is idempotent.
                if try synapticsDetected(port), (try? synapticsHardware(port)) == information {
                  kept = true
                  try synapticsStart(port, information)
                  try send(port, [0xf4])
                }
              case .elantechTouchpad(let information):
                // Every query has to answer the same before the stream can
                // be trusted as the same absolute packet format. Register 7
                // is rewritten even when it survived sleep: the write is
                // idempotent and some firmware drops it across power states.
                try elantechReset(port, preservingInput: true)
                if try elantechDetected(port), (try? elantechHardware(port)) == information {
                  kept = true
                  try elantechStart(port, information)
                  try send(port, [0xf4])
                }
              case .cypressTouchpad(let information):
                // Absolute mode does not survive a touchpad reset. The
                // identity query and metrics have to agree exactly before
                // the stream can be trusted as the same packet format.
                try cypressReset(port, preservingInput: true)
                if try cypressDetected(port), (try? cypressHardware(port)) == information {
                  kept = true
                  try cypressStart(port)
                  try send(port, [0xf4])
                }
              case .alpsTouchpad(let information):
                // The report signatures are stable across power, while the
                // absolute-mode knock is not. Redetect the exact model
                // before trusting its packet stream and rewrite the mode.
                try alpsReset(port, preservingInput: true)
                if try alpsIdentify(port) == information {
                  kept = true
                  try alpsStart(port, information)
                  try send(port, [0xf4])
                }
              }
            } catch {
              guard error == .deviceNotResponding else { throw error }
            }
            if !kept {
              do throws(DriverError) {
                try bringUp(port, preservingInput: true)
              } catch {
                guard error == .deviceNotResponding || isUnsupported(error) else { throw error }
              }
            }
          }
        }
      }
      return .success(Set(PS2Port.allCases.filter { devices[$0] != before[$0] }))
    } catch { return .failure(error) }
  }
}
