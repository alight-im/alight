import KCore

// The serial port (Tarwin.md sections 4, 6 and 28.5): the UART behind the
// early console of a debug image and behind the kernel debugger's serial
// line. It is a 16550A, the part x64 and rv64 platforms have, behind
// eight byte-wide registers that `mapDeviceMemory` maps like any other
// device. The test is the far end of the wire: it sends the bytes the
// kernel receives and takes the bytes the kernel transmits.

/// A fixed-capacity byte queue.
struct HostedByteRing {
  private var bytes: [UInt8]
  private var head = 0
  private(set) var count = 0

  init(capacity: Int) { bytes = [UInt8](repeating: 0, count: capacity) }

  var capacity: Int { bytes.count }
  var isEmpty: Bool { count == 0 }
  var isFull: Bool { count == bytes.count }

  /// False, changing nothing, when full.
  mutating func push(_ byte: UInt8) -> Bool {
    guard count < bytes.count else { return false }
    bytes[(head + count) % bytes.count] = byte
    count += 1
    return true
  }

  mutating func pop() -> UInt8? {
    guard count > 0 else { return nil }
    let byte = bytes[head]
    head = (head + 1) % bytes.count
    count -= 1
    return byte
  }

  var first: UInt8? { count > 0 ? bytes[head] : nil }

  mutating func removeAll() {
    head = 0
    count = 0
  }
}

/// A 16550A serial port.
///
/// The transmitter moves a byte onto the wire when the wire has room for
/// it. A port made without a `wireCapacity` has a far end that takes
/// every byte at once, so the transmitter is always empty. With one, the
/// wire holds that many bytes until the far end takes them
/// (`takeTransmitted`); beyond it they wait in the transmitter, and a
/// byte stored while the transmitter is full is lost, as it is on
/// hardware when a driver does not wait for the transmitter.
public final class HostedSerialPort: HostedDeviceRegisters, @unchecked Sendable {
  /// Bytes of device memory the registers take.
  public static let registerBytes: UInt64 = 8
  /// Bytes each FIFO holds once the driver has enabled them; one before.
  public static let fifoDepth = 16

  private weak let machine: HostedMachine?
  private let line: Int
  private let lock = HostMonitor()

  private var interruptEnable: UInt8 = 0
  private var lineControlValue: UInt8 = 0
  private var modemControl: UInt8 = 0
  private var scratch: UInt8 = 0
  private var divisor: UInt16
  private var fifoEnabled = false
  private var receiveTrigger = 1
  private var receiver = HostedByteRing(capacity: HostedSerialPort.fifoDepth)
  private var transmitter = HostedByteRing(capacity: HostedSerialPort.fifoDepth)
  private var overrun = false
  /// The transmitter emptied and the driver has not been told yet.
  private var transmitterEmptied = false

  private let paced: Bool
  private var wire: HostedByteRing
  private var sent: UInt64 = 0
  private var dropped: UInt64 = 0
  private var overruns: UInt64 = 0
  private var refused: UInt64 = 0

  /// `line` is the wired line the port's interrupt output drives, as a
  /// level; nil for a port that is only polled. `divisor` is what
  /// firmware left in the divisor latch. `wireCapacity` paces the
  /// transmitter (see the type); without it `transmitLogBytes` is how
  /// many of the newest transmitted bytes are kept for `takeTransmitted`.
  /// Nil for a line the machine does not have or a capacity below one.
  public init?(
    machine: HostedMachine, line: Int? = nil, divisor: UInt16 = 1, wireCapacity: Int? = nil,
    transmitLogBytes: Int = 1 << 16
  ) {
    if let line, line < 0 || line >= machine.lineCount { return nil }
    guard wireCapacity ?? 1 >= 1, transmitLogBytes >= 1 else { return nil }
    self.machine = machine
    self.line = line ?? -1
    self.divisor = divisor
    paced = wireCapacity != nil
    wire = HostedByteRing(capacity: wireCapacity ?? transmitLogBytes)
  }

  private var depth: Int { fifoEnabled ? Self.fifoDepth : 1 }

  // MARK: Interrupts

  /// The interrupt identification, highest priority first.
  private var identification: UInt8 {
    let fifoBits: UInt8 = fifoEnabled ? 0xC0 : 0
    if interruptEnable & 0x04 != 0, overrun { return 0x06 | fifoBits }
    if interruptEnable & 0x01 != 0, !receiver.isEmpty {
      // Below the trigger level the bytes are reported by the character
      // timeout: the far end has stopped sending.
      return (receiver.count >= receiveTrigger ? 0x04 : 0x0C) | fifoBits
    }
    if interruptEnable & 0x02 != 0, transmitterEmptied { return 0x02 | fifoBits }
    return 0x01 | fifoBits
  }

  /// Drives the interrupt output. Under the lock, so the line always
  /// follows the newest state.
  private func driveLine() {
    guard line >= 0 else { return }
    machine?.setLineLevel(line, asserted: identification & 0x01 == 0)
  }

  // MARK: The wire

  /// Moves what the wire has room for out of the transmitter.
  private func shift() {
    let hadBytes = !transmitter.isEmpty
    while let byte = transmitter.first {
      if modemControl & 0x10 != 0 {
        // Loopback: the transmitter feeds the receiver; nothing leaves.
        accept(byte)
      } else if !wire.isFull {
        _ = wire.push(byte)
      } else if !paced {
        // The log keeps the newest bytes.
        _ = wire.pop()
        _ = wire.push(byte)
      } else {
        break
      }
      _ = transmitter.pop()
      sent &+= 1
    }
    if hadBytes, transmitter.isEmpty { transmitterEmptied = true }
  }

  /// A byte arrives at the receiver.
  private func accept(_ byte: UInt8) {
    if receiver.count < depth {
      _ = receiver.push(byte)
    } else {
      overrun = true
      overruns &+= 1
    }
  }

  // MARK: Registers

  private var divisorLatchOpen: Bool { lineControlValue & 0x80 != 0 }

  public func load(offset: UInt64, width: Int) -> UInt64 {
    lock.lock()
    defer { lock.unlock() }
    guard width == 1, offset < Self.registerBytes else {
      refused &+= 1
      return width >= 8 ? .max : (UInt64(1) << UInt64(width * 8)) - 1
    }
    defer { driveLine() }
    switch offset {
    case 0:
      if divisorLatchOpen { return UInt64(divisor & 0xFF) }
      return UInt64(receiver.pop() ?? 0)
    case 1:
      if divisorLatchOpen { return UInt64(divisor >> 8) }
      return UInt64(interruptEnable)
    case 2:
      let value = identification
      // Reading it is how the driver is told the transmitter emptied.
      if value & 0x0F == 0x02 { transmitterEmptied = false }
      return UInt64(value)
    case 3: return UInt64(lineControlValue)
    case 4: return UInt64(modemControl)
    case 5:
      var status: UInt8 = 0
      if !receiver.isEmpty { status |= 0x01 }
      if overrun { status |= 0x02 }
      if transmitter.isEmpty { status |= 0x20 }
      if transmitter.isEmpty, !paced || wire.isEmpty { status |= 0x40 }
      overrun = false
      return UInt64(status)
    case 6:
      // Loopback wires the modem outputs to the inputs; otherwise the far
      // end holds carrier, data-set-ready and clear-to-send asserted.
      if modemControl & 0x10 != 0 {
        var status: UInt8 = 0
        if modemControl & 0x01 != 0 { status |= 0x20 }
        if modemControl & 0x02 != 0 { status |= 0x10 }
        if modemControl & 0x04 != 0 { status |= 0x40 }
        if modemControl & 0x08 != 0 { status |= 0x80 }
        return UInt64(status)
      }
      return 0xB0
    default: return UInt64(scratch)
    }
  }

  public func store(offset: UInt64, width: Int, value: UInt64) {
    lock.lock()
    defer { lock.unlock() }
    guard width == 1, offset < Self.registerBytes else {
      refused &+= 1
      return
    }
    defer { driveLine() }
    let byte = UInt8(truncatingIfNeeded: value)
    switch offset {
    case 0:
      if divisorLatchOpen {
        divisor = divisor & 0xFF00 | UInt16(byte)
        return
      }
      transmitterEmptied = false
      if transmitter.count < depth {
        _ = transmitter.push(byte)
      } else {
        dropped &+= 1
      }
      shift()
    case 1:
      if divisorLatchOpen {
        divisor = divisor & 0x00FF | UInt16(byte) << 8
        return
      }
      let enabling = byte & 0x02 != 0 && interruptEnable & 0x02 == 0
      interruptEnable = byte & 0x0F
      // Enabling the transmitter interrupt with nothing to send reports
      // it, which is how a driver starts an interrupt-driven transmit.
      if enabling, transmitter.isEmpty { transmitterEmptied = true }
    case 2:
      let enable = byte & 0x01 != 0
      if enable != fifoEnabled || byte & 0x02 != 0 { receiver.removeAll() }
      if enable != fifoEnabled || byte & 0x04 != 0 {
        if !transmitter.isEmpty { transmitterEmptied = true }
        transmitter.removeAll()
      }
      fifoEnabled = enable
      receiveTrigger = enable ? [1, 4, 8, 14][Int(byte >> 6)] : 1
    case 3: lineControlValue = byte
    case 4:
      modemControl = byte & 0x1F
      shift()
    case 5, 6: break
    default: scratch = byte
    }
  }

  // MARK: The far end

  /// The far end sends bytes. Each is received while the receiver has
  /// room; the rest are lost to an overrun, which the line status shows
  /// once. The result is how many were received. Nothing arrives while
  /// the port is in loopback.
  @discardableResult
  public func receive(_ bytes: [UInt8]) -> Int {
    lock.lock()
    defer { lock.unlock() }
    guard modemControl & 0x10 == 0 else { return 0 }
    let before = overruns
    for byte in bytes { accept(byte) }
    driveLine()
    return bytes.count - Int(overruns - before)
  }

  /// The far end takes up to `max` transmitted bytes off the wire, oldest
  /// first, which makes room for what waits in the transmitter.
  public func takeTransmitted(max: Int = .max) -> [UInt8] {
    lock.lock()
    defer { lock.unlock() }
    var taken: [UInt8] = []
    taken.reserveCapacity(min(max, wire.count))
    while taken.count < max, let byte = wire.pop() {
      taken.append(byte)
      shift()
    }
    driveLine()
    return taken
  }

  // MARK: Inspection

  /// Bytes that left the transmitter, onto the wire or into loopback.
  public var transmittedCount: UInt64 { lock.withLock { sent } }

  /// Bytes stored while the transmitter was full, and lost.
  public var droppedTransmitCount: UInt64 { lock.withLock { dropped } }

  /// Received bytes lost because the driver had not read the ones before.
  public var overrunCount: UInt64 { lock.withLock { overruns } }

  /// Accesses that were not one byte wide: the port ignored the store or
  /// answered the load with all ones.
  public var refusedAccessCount: UInt64 { lock.withLock { refused } }

  /// The divisor latch: the line rate is the port's clock over sixteen
  /// times this.
  public var baudDivisor: UInt16 { lock.withLock { divisor } }

  /// The line control register without its divisor-latch bit: word
  /// length, stop bits and parity as the driver set them.
  public var lineControl: UInt8 { lock.withLock { lineControlValue & 0x7F } }

  /// Whether the port's interrupt output is asserted.
  public var interruptAsserted: Bool { lock.withLock { identification & 0x01 == 0 } }
}
