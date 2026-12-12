// The SMBus host controller an embedded controller carries (ACPI 6.4
// section 12.9): the forty-byte register block in the controller's address
// space through which firmware's SMBus operation regions reach smart
// batteries and the other devices of the segment.

import Synchronization
import TarwinDeviceKit

/// Monotonic time and bounded waiting for SMBus completion. Unlike the
/// embedded-controller byte protocol, whose own waits are part of each
/// exchange, SMBus completion is asynchronous; measuring the whole wait
/// needs a clock as well as a pause primitive.
public protocol ECSMBusClock: Sendable {
  /// Monotonic microseconds. Implementations may use a coarser clock as
  /// long as it never runs backwards.
  func microseconds() -> UInt64
  /// Returns after at least this long.
  func wait(microseconds: UInt64)
}

/// The attributes `_EC` of an EC-based SMBus host controller carries: the
/// high byte is the host register block's offset in embedded-controller
/// space, the low byte the query value raised for host events.
public struct ECSMBusAttributes: Equatable, Sendable {
  public let offset: UInt8
  public let query: UInt8

  public init?(value: UInt64) {
    guard value <= 0xffff else { return nil }
    let offset = UInt8(value >> 8)
    let query = UInt8(value & 0xff)
    guard query != 0, Int(offset) + 0x27 < 256 else { return nil }
    self.offset = offset
    self.query = query
  }
}

/// SMBus protocol numbers in the host controller's protocol register
/// (ACPI 6.4 section 12.9.7). Bit zero of paired protocols already selects
/// write or read in these numbers; bit seven separately enables packet
/// error checking.
public enum ECSMBusProtocol {
  public static let writeQuick: UInt8 = 0x02
  public static let readQuick: UInt8 = 0x03
  public static let sendByte: UInt8 = 0x04
  public static let receiveByte: UInt8 = 0x05
  public static let writeByte: UInt8 = 0x06
  public static let readByte: UInt8 = 0x07
  public static let writeWord: UInt8 = 0x08
  public static let readWord: UInt8 = 0x09
  public static let writeBlock: UInt8 = 0x0a
  public static let readBlock: UInt8 = 0x0b
  public static let processCall: UInt8 = 0x0c
  public static let blockProcessCall: UInt8 = 0x0d
  /// ORed into the protocol value when the transaction uses packet error
  /// checking.
  public static let packetErrorChecking: UInt8 = 0x80
}

/// SMBus status codes (ACPI 6.4 table 12.10). These are also the status
/// byte firmware finds in an SMBus operation-region transaction buffer.
public enum ECSMBusStatus {
  public static let ok: UInt8 = 0x00
  public static let unknownFailure: UInt8 = 0x07
  public static let addressNotAcknowledged: UInt8 = 0x10
  public static let deviceError: UInt8 = 0x11
  public static let commandAccessDenied: UInt8 = 0x12
  public static let unknownError: UInt8 = 0x13
  public static let accessDenied: UInt8 = 0x17
  public static let timeout: UInt8 = 0x18
  public static let unsupportedProtocol: UInt8 = 0x19
  public static let busy: UInt8 = 0x1a
  public static let packetError: UInt8 = 0x1f
}

/// The answer of one host-controller transaction. `status` is the five-bit
/// SMBus status code, without the done and alarm bits of the status
/// register; `data` is the bytes of the data register array that the
/// protocol defines as output.
public struct ECSMBusReply: Equatable, Sendable {
  public let status: UInt8
  public let data: [UInt8]

  public init(status: UInt8, data: [UInt8] = []) {
    self.status = status
    self.data = data
  }
}

/// The two data bytes of an SMBus alarm in the order the alarm message and
/// the host's alarm data registers carry them. Their meaning belongs to the
/// alarming device; the host interface does not define a word order.
public struct ECSMBusAlarmData: Equatable, Sendable {
  public let first: UInt8
  public let second: UInt8

  public init(first: UInt8, second: UInt8) {
    self.first = first
    self.second = second
  }
}

/// One SMBus alarm after it has been taken from the host that raised it.
/// `path` is the namespace path of the host-controller device; `address`
/// is the unshifted seven-bit slave address of the alarming device.
public struct ECSMBusAlarm: Equatable, Sendable {
  public let path: String
  public let address: UInt8
  public let data: ECSMBusAlarmData

  public init(path: String, address: UInt8, data: ECSMBusAlarmData) {
    self.path = path
    self.address = address
    self.data = data
  }
}

/// One EC-based SMBus host controller. The endpoint belongs to the
/// controller whose address space holds the register block; `offset` is the
/// high byte of the node's `_EC` value, and `query` its low byte. Every
/// transaction is serialized: the block's command, address, data, count and
/// protocol registers are one piece of state and may not be interleaved.
public final class EmbeddedControllerSMBus: Sendable {
  public enum Register {
    public static let `protocol`: UInt8 = 0
    public static let status: UInt8 = 1
    public static let address: UInt8 = 2
    public static let command: UInt8 = 3
    public static let data: UInt8 = 4
    public static let blockCount: UInt8 = 0x24
    public static let alarmAddress: UInt8 = 0x25
    public static let alarmData: UInt8 = 0x26
  }

  private enum Bit {
    static let pec: UInt8 = 0x80
    static let done: UInt8 = 0x80
    static let alarm: UInt8 = 0x40
    static let status: UInt8 = 0x1f
  }

  private let endpoint: any EmbeddedControllerEndpoint
  private let clock: any ECSMBusClock
  public let offset: UInt8
  public let query: UInt8
  public let timeoutMicroseconds: UInt64
  public let pollMicroseconds: UInt64
  private let serialized = Mutex(())

  public init(
    endpoint: any EmbeddedControllerEndpoint, clock: any ECSMBusClock,
    offset: UInt8, query: UInt8,
    timeoutMicroseconds: UInt64 = 1_000_000, pollMicroseconds: UInt64 = 250
  ) {
    precondition(query != 0)
    precondition(Int(offset) + 0x27 < 256)
    precondition(timeoutMicroseconds > 0)
    precondition(pollMicroseconds > 0 && pollMicroseconds <= timeoutMicroseconds)
    self.endpoint = endpoint
    self.clock = clock
    self.offset = offset
    self.query = query
    self.timeoutMicroseconds = timeoutMicroseconds
    self.pollMicroseconds = pollMicroseconds
  }

  private func register(_ register: UInt8) -> Result<UInt8, DriverError> {
    endpoint.read(offset: offset &+ register, count: 1).map { $0[0] }
  }

  private func write(_ register: UInt8, _ bytes: [UInt8]) -> Result<Void, DriverError> {
    endpoint.write(offset: offset &+ register, bytes: bytes)
  }

  /// Starts one transaction and waits for the host to clear the protocol
  /// register. `protocol` is the exact protocol-register value: the ACPI
  /// protocol number with bit 0 already choosing read or write for paired
  /// protocols and bit 7 choosing packet error checking. `address` is the
  /// seven-bit, unshifted SMBus slave address. `command` is the command
  /// byte the protocol carries; for Send Byte it is the byte itself. The
  /// bytes of `data` are the contents of the data register array and never
  /// include the command byte or the block count.
  public func execute(
    protocol protocolValue: UInt8, address: UInt8, command: UInt8, data: [UInt8]
  ) -> Result<ECSMBusReply, DriverError> {
    guard address < 0x80, data.count <= 32 else {
      return .failure(.invalidRequest("SMBus address or data length is out of range"))
    }
    let protocolNumber = protocolValue & 0x7f
    guard (2...13).contains(protocolNumber), protocolNumber != 1 else {
      return .failure(.invalidRequest("SMBus protocol is reserved"))
    }
    let validLength: Bool
    switch protocolNumber {
    case 0x02, 0x03, 0x04, 0x05, 0x07, 0x09, 0x0b: validLength = data.isEmpty
    case 0x06: validLength = data.count == 1
    case 0x08, 0x0c: validLength = data.count == 2
    case 0x0a: validLength = data.count <= 32
    case 0x0d: validLength = (1...31).contains(data.count)
    default: validLength = false
    }
    guard validLength else {
      return .failure(.invalidRequest("SMBus data length does not fit the protocol"))
    }
    return serialized.withLock { _ in
      switch register(Register.`protocol`) {
      case .failure(let error): return .failure(error)
      case .success(let busy) where busy != 0:
        return .success(ECSMBusReply(status: ECSMBusStatus.busy))
      case .success: break
      }
      if case .failure(let error) = write(Register.command, [command]) { return .failure(error) }
      let needsCount = protocolNumber == 0x0a || protocolNumber == 0x0d
      if needsCount {
        if case .failure(let error) = write(Register.blockCount, [UInt8(data.count)]) {
          return .failure(error)
        }
      }
      if !data.isEmpty, case .failure(let error) = write(Register.data, data) {
        return .failure(error)
      }
      if case .failure(let error) = write(Register.address, [address << 1]) {
        return .failure(error)
      }
      if case .failure(let error) = write(Register.`protocol`, [protocolValue]) {
        return .failure(error)
      }

      let started = clock.microseconds()
      while true {
        let current: UInt8
        switch register(Register.`protocol`) {
        case .failure(let error): return .failure(error)
        case .success(let value): current = value
        }
        if current == 0 { break }
        guard clock.microseconds() - started < timeoutMicroseconds else {
          return .failure(.deviceNotResponding)
        }
        clock.wait(microseconds: pollMicroseconds)
      }

      let rawStatus: UInt8
      switch register(Register.status) {
      case .failure(let error): return .failure(error)
      case .success(let value): rawStatus = value
      }
      let status = rawStatus & Bit.status
      guard status == ECSMBusStatus.ok else { return .success(ECSMBusReply(status: status)) }

      var count = 0
      switch protocolNumber {
      case 0x05, 0x07: count = 1
      case 0x09, 0x0c: count = 2
      case 0x0b, 0x0d:
        switch register(Register.blockCount) {
        case .failure(let error): return .failure(error)
        case .success(let value): count = Int(value & 0x1f)
        }
      default: count = 0
      }
      guard count > 0 else { return .success(ECSMBusReply(status: status)) }
      switch endpoint.read(offset: offset &+ Register.data, count: count) {
      case .failure(let error): return .failure(error)
      case .success(let bytes): return .success(ECSMBusReply(status: status, data: bytes))
      }
    }
  }

  /// Takes a pending SMBus alarm, if the status register reports one, and
  /// clears the alarm bit so the host can receive the next one. Completion
  /// notifications have no alarm bit and answer nil. The returned address is
  /// the unshifted seven-bit address of the device that raised the alarm.
  public func takeAlarm() -> Result<(address: UInt8, data: ECSMBusAlarmData)?, DriverError> {
    serialized.withLock { _ in
      let raw: UInt8
      switch register(Register.status) {
      case .failure(let error): return .failure(error)
      case .success(let value): raw = value
      }
      guard raw & Bit.alarm != 0 else { return .success(nil) }
      let address: UInt8
      switch register(Register.alarmAddress) {
      case .failure(let error): return .failure(error)
      case .success(let value): address = value >> 1
      }
      let bytes: [UInt8]
      switch endpoint.read(offset: offset &+ Register.alarmData, count: 2) {
      case .failure(let error): return .failure(error)
      case .success(let read): bytes = read
      }
      // The specification directs OSPM to write zero after servicing the
      // alarm. Done is completion state, not software-owned alarm state.
      if case .failure(let error) = write(Register.status, [0]) { return .failure(error) }
      return .success((address, ECSMBusAlarmData(first: bytes[0], second: bytes[1])))
    }
  }
}
