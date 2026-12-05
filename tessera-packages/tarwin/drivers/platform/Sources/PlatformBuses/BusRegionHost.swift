// Firmware's use of the machine's GPIO controllers and I2C buses (ACPI 6.4
// sections 5.5.2.4.5 and 5.5.2.4.6): the pins behind fields of
// `GeneralPurposeIo` regions and the devices behind fields of
// `GenericSerialBus` regions, served from the drivers of the controllers
// those fields' connections name.

import GPIOBus
import I2CBus
import PlatformDevices
import TarwinDeviceKit

/// The status byte of a serial-bus transaction, as firmware reads it
/// (ACPI 6.4 section 13.1.3, the SMBus status codes).
public enum SerialBusStatus {
  public static let ok: UInt8 = 0x00
  public static let unknownFailure: UInt8 = 0x07
  public static let addressNotAcknowledged: UInt8 = 0x10
  public static let deviceError: UInt8 = 0x11
  public static let accessDenied: UInt8 = 0x17
  public static let unsupportedProtocol: UInt8 = 0x19

  public static func of(_ error: DriverError) -> UInt8 {
    switch error {
    case .deviceNotResponding: return addressNotAcknowledged
    case .hardware: return deviceError
    case .deviceRemoved: return accessDenied
    case .unsupported, .invalidRequest: return unsupportedProtocol
    default: return unknownFailure
    }
  }
}

/// An `AMLHost` that serves GPIO pin fields and I2C serial-bus fields from
/// the controllers' drivers and passes everything else on. The controller
/// is the one the field's connection names, wherever the region is
/// declared. The namespace is loaded and enumerated before any driver
/// runs, so controllers are attached afterwards, each when its driver has
/// started; until then, and again once detached, fields that need it
/// refuse.
public final class BusRegionHost: AMLHost {
  private let inner: any AMLHost
  private var gpio: [String: any GPIOController] = [:]
  private var i2c: [String: any I2CController] = [:]

  public init(inner: any AMLHost = AMLIsolatedHost()) { self.inner = inner }

  /// Waits and the monotonic clock are not bus transactions: they belong to
  /// the machine host below.
  public func wait(microseconds: UInt64) -> Bool { inner.wait(microseconds: microseconds) }
  public func timer() -> UInt64? { inner.timer() }

  /// Serves pins of the GPIO controller at namespace path `path`.
  public func attachGPIO(_ path: String, _ controller: any GPIOController) {
    gpio[Self.key(path)] = controller
  }
  public func detachGPIO(_ path: String) { gpio[Self.key(path)] = nil }
  /// Serves devices on the I2C bus whose controller is at `path`.
  public func attachI2C(_ path: String, _ controller: any I2CController) {
    i2c[Self.key(path)] = controller
  }
  public func detachI2C(_ path: String) { i2c[Self.key(path)] = nil }

  /// One spelling for a controller's path: a descriptor names its
  /// controller as source text does (`\_SB.I2C1`), the namespace with
  /// every segment padded to four characters (`\_SB_.I2C1`).
  static func key(_ path: String) -> String {
    var key: [UInt8] = []
    var padding = 0
    for byte in path.utf8 {
      if byte == UInt8(ascii: "_") {
        padding += 1
        continue
      }
      if byte != UInt8(ascii: ".") { key.append(contentsOf: repeatElement(UInt8(ascii: "_"), count: padding)) }
      padding = 0
      key.append(byte)
    }
    return String(decoding: key, as: UTF8.self)
  }

  // MARK: Pins

  private func lines(_ connection: [UInt8], first: Int, count: Int, writing: Bool)
    -> (controller: any GPIOController, lines: ArraySlice<UInt16>)?
  {
    guard
      case .gpio(let path, let pins, let input, let output)? = acpiConnection(connection),
      let controller = gpio[Self.key(path)], first >= 0, count > 0, count <= 64,
      first + count <= pins.count, writing ? output : input
    else { return nil }
    let lines = pins[first..<first + count]
    guard lines.allSatisfy({ Int($0) < controller.lineCount }) else { return nil }
    return (controller, lines)
  }

  public func readPins(region: String, connection: [UInt8], first: Int, count: Int) -> UInt64? {
    guard case .gpio? = acpiConnection(connection) else {
      return inner.readPins(region: region, connection: connection, first: first, count: count)
    }
    guard let (controller, lines) = lines(connection, first: first, count: count, writing: false)
    else { return nil }
    var levels: UInt64 = 0
    for (index, line) in lines.enumerated() {
      guard case .success(let high) = controller.read(line: Int(line)) else { return nil }
      if high { levels |= 1 << UInt64(index) }
    }
    return levels
  }

  /// Drives the pins, lowest first. A line that is an input becomes an
  /// output starting at the level asked for. When a line refuses, the ones
  /// before it have been driven.
  public func writePins(
    region: String, connection: [UInt8], first: Int, count: Int, value: UInt64
  ) -> Bool {
    guard case .gpio? = acpiConnection(connection) else {
      return inner.writePins(
        region: region, connection: connection, first: first, count: count, value: value)
    }
    guard let (controller, lines) = lines(connection, first: first, count: count, writing: true)
    else { return false }
    for (index, line) in lines.enumerated() {
      let high = value >> UInt64(index) & 1 != 0
      switch controller.write(line: Int(line), high: high) {
      case .success: continue
      case .failure(.invalidRequest):
        guard case .success = controller.configure(line: Int(line), .output(high: high)) else {
          return false
        }
      case .failure: return false
      }
    }
    return true
  }

  // MARK: Serial bus

  /// One GenericSerialBus transaction as I2C transfers. The protocols are
  /// the SMBus ones carried over plain I2C: the command byte first, then
  /// the data. A transfer the bus fails completes the transaction with the
  /// failure in the buffer's status byte, for firmware to test.
  public func transact(_ transaction: AMLTransaction, buffer: inout [UInt8]) -> Bool {
    guard transaction.space == AMLSpace.genericSerialBus,
      case .i2c(let path, let address, let tenBit, let hertz)? = acpiConnection(
        transaction.connection)
    else { return inner.transact(transaction, buffer: &buffer) }
    guard let controller = i2c[Self.key(path)],
      let target = I2CTarget(address: address, tenBit: tenBit, hertz: hertz),
      transaction.command <= 0xff, buffer.count >= 2
    else { return false }
    let command = UInt8(transaction.command)
    let room = buffer.count - 2
    let length = Int(transaction.accessLength)
    // What is sent, how many bytes are read back, and whether those begin
    // with their own count (the SMBus block protocols).
    var read = 0
    var counted = false
    func data(_ count: Int) -> [UInt8]? { count <= room ? Array(buffer[2..<2 + count]) : nil }
    func block() -> [UInt8]? {
      let count = Int(buffer[1])
      return count >= 1 && count <= min(32, room) ? [UInt8(count)] + buffer[2..<2 + count] : nil
    }
    var sent: [UInt8]?
    switch (transaction.attribute, transaction.isWrite) {
    case (0x04, false): (sent, read) = ([], 1)
    case (0x04, true): sent = [command]
    case (0x06, false): (sent, read) = ([command], 1)
    case (0x06, true): sent = data(1).map { [command] + $0 }
    case (0x08, false): (sent, read) = ([command], 2)
    case (0x08, true): sent = data(2).map { [command] + $0 }
    case (0x0a, false): (sent, read, counted) = ([command], 33, true)
    case (0x0a, true): sent = block().map { [command] + $0 }
    case (0x0b, false): (sent, read) = ([command], length)
    case (0x0b, true): sent = data(length).map { [command] + $0 }
    case (0x0c, _): (sent, read) = (data(2).map { [command] + $0 }, 2)
    case (0x0d, _): (sent, read, counted) = (block().map { [command] + $0 }, 33, true)
    case (0x0e, false): (sent, read) = ([], length)
    case (0x0e, true): sent = data(length)
    default: sent = nil
    }
    guard let sent, !(sent.isEmpty && read == 0), read <= (counted ? 33 : room) else {
      buffer[0] = SerialBusStatus.unsupportedProtocol
      return true
    }
    switch controller.transfer(to: target, write: sent, readLength: read) {
    case .failure(let error):
      buffer[0] = SerialBusStatus.of(error)
    case .success(let answer):
      guard answer.count == read else {
        buffer[0] = SerialBusStatus.deviceError
        return true
      }
      var bytes = answer[...]
      if counted {
        // The device says how many bytes it sent; the rest is the idle bus.
        guard let count = answer.first, count >= 1, Int(count) <= min(32, room) else {
          buffer[0] = SerialBusStatus.deviceError
          return true
        }
        bytes = answer[1..<1 + Int(count)]
      }
      buffer[0] = SerialBusStatus.ok
      if read > 0 {
        buffer[1] = UInt8(bytes.count)
        for (index, byte) in bytes.enumerated() { buffer[2 + index] = byte }
      }
    }
    return true
  }

  // MARK: Everything else

  public func read(space: UInt8, region: String, address: UInt64, bytes: Int) -> UInt64? {
    inner.read(space: space, region: region, address: address, bytes: bytes)
  }
  public func write(space: UInt8, region: String, address: UInt64, bytes: Int, value: UInt64)
    -> Bool
  { inner.write(space: space, region: region, address: address, bytes: bytes, value: value) }
  public func supportsInterface(_ name: [UInt8]) -> Bool { inner.supportsInterface(name) }
  public func table(signature: [UInt8], oemID: [UInt8], oemTableID: [UInt8]) -> [UInt8]? {
    inner.table(signature: signature, oemID: oemID, oemTableID: oemTableID)
  }
}

extension ACPIPlatform {
  /// Tells firmware that the pins of the GPIO controller, or the devices on
  /// the I2C bus, at `path` can be used from now on, or no longer: runs
  /// `_REG` for `space` (`AMLSpace.generalPurposeIO` or
  /// `AMLSpace.genericSerialBus`) in the controller's scope. Firmware that
  /// has no `_REG` there is told nothing. What the method notified is
  /// followed.
  public func connectBus(_ path: String, space: UInt8, connected: Bool = true)
    -> ACPIEventOutcome
  {
    let method = path + "._REG"
    guard namespace.kind(of: method) == .method else { return follow() }
    return run(method, arguments: [.integer(UInt64(space)), .integer(connected ? 1 : 0)])
  }
}
