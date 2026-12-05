// The ACPI embedded controller (ACPI 6.4 section 12, `PNP0C09`): the
// microcontroller of a laptop that keeps the battery, the lid, the fans and
// the hot keys, reached through a data byte register and a status/command
// byte register. This file is the protocol: reading and writing the
// controller's byte-wide address space, and asking it which event it raised.
//
// The controller is untrusted: every wait is bounded, every byte it gives
// is taken as data, and nothing here traps on what it reads.

import TarwinDeviceKit

/// Byte-wide I/O port access granted with the controller's slot. One port
/// instruction per call; removal or revocation is an error.
public protocol ECPortBackend: Sendable {
  func load8(port: UInt16) -> Result<UInt8, DriverError>
  func store8(port: UInt16, value: UInt8) -> Result<Void, DriverError>
}

/// One byte-wide controller register, however the process reaches it. The
/// embedded controller's protocol is the same whether firmware describes
/// system-I/O ports or two memory-mapped bytes; each backend instance names
/// exactly one register so a data byte can never be sent to the command
/// register by accident.
public protocol ECRegisterBackend: Sendable {
  func load8() -> Result<UInt8, DriverError>
  func store8(_ value: UInt8) -> Result<Void, DriverError>
}

/// One system-I/O port as a byte-wide controller register.
public struct ECPortRegisterBackend: ECRegisterBackend {
  private let ports: any ECPortBackend
  private let port: UInt16

  public init(ports: any ECPortBackend, port: UInt16) {
    self.ports = ports
    self.port = port
  }

  public func load8() -> Result<UInt8, DriverError> { ports.load8(port: port) }
  public func store8(_ value: UInt8) -> Result<Void, DriverError> {
    ports.store8(port: port, value: value)
  }
}

/// One byte of a memory-mapped register block as a controller register.
/// `registers` is the process's exclusive device-memory mapping and `offset`
/// the register's byte within it.
public struct ECMemoryRegisterBackend: ECRegisterBackend {
  private let registers: any MmioRegisterBackend
  private let offset: UInt64

  public init?(registers: any MmioRegisterBackend, offset: UInt64) {
    guard offset < registers.byteCount else { return nil }
    self.registers = registers
    self.offset = offset
  }

  public func load8() -> Result<UInt8, DriverError> {
    registers.load(offset: offset, width: .u8, ordering: .ordered).map {
      UInt8(truncatingIfNeeded: $0)
    }
  }
  public func store8(_ value: UInt8) -> Result<Void, DriverError> {
    registers.store(offset: offset, width: .u8, value: UInt64(value), ordering: .ordered)
  }
}

public protocol ECDelay: AnyObject, Sendable {
  /// Returns after at least this long has passed for the controller.
  func wait(microseconds: UInt64)
}

public enum ECLimits {
  /// Longest wait for the controller to take a byte or to give one.
  public static let transactionMicroseconds: UInt64 = 500_000
  /// Bytes one `read` or `write` may move: the whole address space.
  public static let addressSpace = 256
  /// Events held until they are taken. The controller keeps the rest.
  public static let queuedQueries = 64
  /// Times in a row the controller may claim an event and name none before
  /// its events are given up.
  public static let emptyEvents = 8
}

/// What happened, for diagnostics and benchmarks.
public struct ECCounters: Equatable, Sendable {
  public var bytesRead: UInt64 = 0
  public var bytesWritten: UInt64 = 0
  public var queries: UInt64 = 0
  /// Bytes found in the output buffer that nothing had asked for.
  public var strayBytes: UInt64 = 0
  /// Events the controller claimed and then named none for.
  public var emptyEvents: UInt64 = 0
  public var timeouts: UInt64 = 0
}

/// What serving the controller's event line left behind.
public enum ECEventState: Equatable, Sendable {
  /// The controller claims no further event.
  case idle
  /// As many events are held as may be; the controller still has more.
  case full
  /// The controller keeps claiming an event it does not name.
  case stuck
}

public struct EmbeddedControllerPorts: Sendable {
  private let dataRegister: any ECRegisterBackend
  private let commandRegister: any ECRegisterBackend
  private let delay: any ECDelay
  /// Set once the controller did not acknowledge burst mode; it is not
  /// asked again.
  private var burstRefused = false
  private var emptyRun = 0
  public private(set) var queries: [UInt8] = []
  public private(set) var counters = ECCounters()

  private enum Status {
    static let outputFull: UInt8 = 0x01
    static let inputFull: UInt8 = 0x02
    static let burst: UInt8 = 0x10
    static let event: UInt8 = 0x20
  }
  private enum Command {
    static let read: UInt8 = 0x80
    static let write: UInt8 = 0x81
    static let burstEnable: UInt8 = 0x82
    static let burstDisable: UInt8 = 0x83
    static let query: UInt8 = 0x84
  }
  private static let burstAcknowledge: UInt8 = 0x90

  /// The controller's data and status/command registers. The caller grants
  /// the two distinct registers firmware describes; each backend names only
  /// its own register so the protocol cannot transpose them.
  public init(
    data dataRegister: any ECRegisterBackend, command commandRegister: any ECRegisterBackend,
    delay: any ECDelay
  ) throws(DriverError) {
    self.dataRegister = dataRegister
    self.commandRegister = commandRegister
    self.delay = delay
    // A bus with no controller on it reads as all ones.
    guard try status != 0xff else { throw .deviceNotResponding }
    // Whoever had the controller before may have left it in burst mode or
    // with an answer nobody read.
    if try status & Status.burst != 0 { try command(Command.burstDisable) }
    try awaitInputEmpty()
    try discardOutput()
  }

  /// `dataPort` and `commandPort` come from the device's firmware resources
  /// (the first and second I/O port of `_CRS`).
  public init(
    ports: any ECPortBackend, delay: any ECDelay, dataPort: UInt16 = 0x62,
    commandPort: UInt16 = 0x66
  ) throws(DriverError) {
    try self.init(
      data: ECPortRegisterBackend(ports: ports, port: dataPort),
      command: ECPortRegisterBackend(ports: ports, port: commandPort), delay: delay)
  }

  // MARK: Bytes

  private var status: UInt8 {
    get throws(DriverError) { try commandRegister.load8().get() }
  }

  /// Polls the status port until `ready` holds, backing off from 5 µs to
  /// 1 ms between looks.
  private mutating func poll(until ready: (UInt8) -> Bool) throws(DriverError) {
    var waited: UInt64 = 0
    var step: UInt64 = 5
    while true {
      if ready(try status) { return }
      guard waited < ECLimits.transactionMicroseconds else {
        counters.timeouts += 1
        throw .deviceNotResponding
      }
      delay.wait(microseconds: step)
      waited += step
      step = min(step * 2, 1000)
    }
  }

  private mutating func awaitInputEmpty() throws(DriverError) {
    try poll { $0 & Status.inputFull == 0 }
  }

  /// Takes a byte nothing asked for out of the output buffer, so that it is
  /// not mistaken for the next answer.
  private mutating func discardOutput() throws(DriverError) {
    if try status & Status.outputFull != 0 {
      _ = try dataRegister.load8().get()
      counters.strayBytes += 1
    }
  }

  private mutating func command(_ code: UInt8) throws(DriverError) {
    try awaitInputEmpty()
    try discardOutput()
    try commandRegister.store8(code).get()
  }

  private mutating func send(_ byte: UInt8) throws(DriverError) {
    try awaitInputEmpty()
    try dataRegister.store8(byte).get()
  }

  private mutating func answer() throws(DriverError) -> UInt8 {
    try poll { $0 & Status.outputFull != 0 }
    return try dataRegister.load8().get()
  }

  /// Asks the controller to serve nothing else for a run of bytes. Whether
  /// it agreed.
  private mutating func beginBurst() throws(DriverError) -> Bool {
    guard !burstRefused else { return false }
    try command(Command.burstEnable)
    do throws(DriverError) {
      if try answer() == Self.burstAcknowledge { return true }
    } catch {
      guard error == .deviceNotResponding else { throw error }
    }
    burstRefused = true
    return false
  }

  private mutating func endBurst() throws(DriverError) {
    try command(Command.burstDisable)
    try awaitInputEmpty()
  }

  /// Runs `body`, in burst mode when it moves more than one byte and the
  /// controller takes burst mode. Burst mode is left again on every path.
  private mutating func run<Value>(
    bytes: Int, _ body: (inout EmbeddedControllerPorts) throws(DriverError) -> Value
  ) throws(DriverError) -> Value {
    guard bytes > 1, try beginBurst() else { return try body(&self) }
    let value: Value
    do throws(DriverError) {
      value = try body(&self)
    } catch {
      // The transfer's own failure is the one to report.
      if error != .deviceRemoved { try? endBurst() }
      throw error
    }
    try endBurst()
    return value
  }

  private static func check(offset: UInt8, count: Int) throws(DriverError) {
    guard count >= 0, Int(offset) + count <= ECLimits.addressSpace else {
      throw .invalidRequest("range is outside the controller's address space")
    }
  }

  /// `count` bytes of the controller's address space from `offset`.
  public mutating func read(offset: UInt8, count: Int) throws(DriverError) -> [UInt8] {
    try Self.check(offset: offset, count: count)
    return try run(bytes: count) { ec throws(DriverError) in
      var bytes = [UInt8]()
      bytes.reserveCapacity(count)
      for index in 0..<count {
        try ec.command(Command.read)
        try ec.send(offset + UInt8(index))
        bytes.append(try ec.answer())
        ec.counters.bytesRead += 1
      }
      return bytes
    }
  }

  public mutating func write(offset: UInt8, bytes: [UInt8]) throws(DriverError) {
    try Self.check(offset: offset, count: bytes.count)
    try run(bytes: bytes.count) { ec throws(DriverError) in
      for (index, byte) in bytes.enumerated() {
        try ec.command(Command.write)
        try ec.send(offset + UInt8(index))
        try ec.send(byte)
        ec.counters.bytesWritten += 1
      }
      // The last byte has been taken once the input buffer is empty.
      try ec.awaitInputEmpty()
    }
  }

  // MARK: Events

  /// Asks the controller for its events while it claims one and there is
  /// room to hold them. Called when the controller's event line fires, and
  /// again once events have been taken after `.full`.
  public mutating func service() throws(DriverError) -> ECEventState {
    while try status & Status.event != 0 {
      guard queries.count < ECLimits.queuedQueries else { return .full }
      try command(Command.query)
      let number = try answer()
      counters.queries += 1
      guard number != 0 else {
        // Nothing to report after all. A controller that goes on claiming
        // an event is not asked for ever.
        counters.emptyEvents += 1
        emptyRun += 1
        if try status & Status.event == 0 {
          emptyRun = 0
          return .idle
        }
        if emptyRun >= ECLimits.emptyEvents { return .stuck }
        continue
      }
      emptyRun = 0
      queries.append(number)
    }
    return .idle
  }

  /// The events held, oldest first; they are held no longer.
  public mutating func takeQueries() -> [UInt8] {
    defer { queries.removeAll(keepingCapacity: true) }
    return queries
  }

  /// Leaves the controller as the next owner expects it: out of burst mode.
  public mutating func quiesce() throws(DriverError) {
    if try status & Status.burst != 0 { try endBurst() }
  }
}
