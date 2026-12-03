// The HID over I2C protocol (specification 1.0, sections 6 and 7): requests
// through the command and data registers, output reports through the output
// register, input reports read when the device raises its interrupt.

import HIDInput
import I2CBus
import TarwinDeviceKit

/// The requests of section 7.2.
enum I2CHIDOpcode: UInt8 {
  case reset = 1
  case getReport = 2
  case setReport = 3
  case setPower = 8
}

/// What reading the device's input gave.
public enum I2CHIDInput: Equatable, Sendable {
  /// A report, with its ID when the device uses report IDs.
  case report([UInt8])
  /// A length of zero: the device says it has been reset.
  case reset
  /// A length of two: nothing behind the length.
  case empty
}

public struct I2CHIDTransport: HIDTransport, Sendable {
  public let bus: any I2CDeviceEndpoint
  public let descriptor: I2CHIDDescriptor

  public var vendor: UInt16 { descriptor.vendor }
  public var product: UInt16 { descriptor.product }
  public var reportDescriptorLength: Int { descriptor.reportDescriptorLength }

  /// Reads the HID descriptor at `descriptorRegister`. Nothing else has
  /// been said to the device at that point.
  public init(bus: any I2CDeviceEndpoint, descriptorRegister: UInt16) throws(DriverError) {
    let bytes = try bus.transfer(
      write: Self.register(descriptorRegister), readLength: I2CHIDDescriptor.byteCount
    ).get()
    descriptor = try I2CHIDDescriptor(bytes: bytes)
    self.bus = bus
  }

  private static func register(_ register: UInt16) -> [UInt8] {
    [UInt8(truncatingIfNeeded: register), UInt8(truncatingIfNeeded: register >> 8)]
  }

  /// The bytes that start a request: the command register, then the report
  /// type and ID, then the opcode. An ID that does not fit four bits is
  /// written as 15 with the ID in a third byte.
  private func command(_ opcode: I2CHIDOpcode, type: UInt8 = 0, reportID: UInt8 = 0) -> [UInt8] {
    var bytes = Self.register(descriptor.commandRegister)
    bytes.append(type << 4 | min(reportID, 15))
    bytes.append(opcode.rawValue)
    if reportID >= 15 { bytes.append(reportID) }
    return bytes
  }

  private func type(_ kind: HIDReportKind) -> UInt8 {
    switch kind {
    case .input: return 1
    case .output: return 2
    case .feature: return 3
    }
  }

  /// The length field that precedes every report: it counts itself.
  private static func prefixed(_ report: [UInt8]) -> [UInt8] {
    let length = report.count + 2
    return [UInt8(truncatingIfNeeded: length), UInt8(truncatingIfNeeded: length >> 8)] + report
  }

  /// Takes a length-prefixed answer of `bytes` apart. Nil when the length
  /// it carries is neither a report within what was read nor zero.
  private static func unprefixed(_ bytes: [UInt8]) -> I2CHIDInput? {
    guard bytes.count >= 2 else { return nil }
    let length = Int(bytes[0]) | Int(bytes[1]) << 8
    if length == 0 { return .reset }
    guard length >= 2, length <= bytes.count else { return nil }
    return length == 2 ? .empty : .report(Array(bytes[2..<length]))
  }

  public mutating func readReportDescriptor() -> Result<[UInt8], DriverError> {
    bus.transfer(
      write: Self.register(descriptor.reportDescriptorRegister),
      readLength: descriptor.reportDescriptorLength)
  }

  public mutating func getReport(_ kind: HIDReportKind, reportID: UInt8, length: Int)
    -> Result<[UInt8], DriverError>
  {
    guard kind != .output else {
      return .failure(.invalidRequest("output reports are not read"))
    }
    guard length > 0, length + 2 <= I2CHIDLimits.transferBytes else {
      return .failure(.invalidRequest("report size is outside what the driver accepts"))
    }
    let request =
      command(.getReport, type: type(kind), reportID: reportID)
      + Self.register(descriptor.dataRegister)
    switch bus.transfer(write: request, readLength: length + 2) {
    case .failure(let error): return .failure(error)
    case .success(let answer):
      guard answer.count == length + 2, case .report(let report)? = Self.unprefixed(answer) else {
        return .failure(.hardware(UInt32(I2CHIDOpcode.getReport.rawValue), "no report in answer"))
      }
      return .success(report)
    }
  }

  public mutating func setReport(_ kind: HIDReportKind, reportID: UInt8, _ bytes: [UInt8])
    -> Result<Void, DriverError>
  {
    guard kind != .input else { return .failure(.invalidRequest("input reports are not sent")) }
    guard bytes.count + 2 <= I2CHIDLimits.transferBytes else {
      return .failure(.invalidRequest("report size is outside what the driver accepts"))
    }
    let request: [UInt8]
    if kind == .output, descriptor.maxOutputLength > 0 {
      // The device said how much its output register takes; more would be
      // cut off or overrun it.
      guard bytes.count + 2 <= descriptor.maxOutputLength else {
        return .failure(.unsupported("report is longer than the device's output register takes"))
      }
      request = Self.register(descriptor.outputRegister) + Self.prefixed(bytes)
    } else {
      request =
        command(.setReport, type: type(kind), reportID: reportID)
        + Self.register(descriptor.dataRegister) + Self.prefixed(bytes)
    }
    return bus.transfer(write: request, readLength: 0).map { _ in }
  }

  /// The protocol makes SET_IDLE optional and a device reports on change
  /// anyway (section 7.2.5): nothing is sent.
  public mutating func setIdleIndefinite() -> Result<Void, DriverError> { .success(()) }

  /// There is no boot protocol on this bus to leave.
  public mutating func selectReportProtocol() -> Result<Void, DriverError> {
    .failure(.unsupported("HID over I2C devices speak the report protocol only"))
  }

  // MARK: What only this bus has

  /// Asks the device to reset itself. It answers by raising its interrupt
  /// with a length of zero to read.
  public func reset() -> Result<Void, DriverError> {
    bus.transfer(write: command(.reset), readLength: 0).map { _ in }
  }

  /// SET_POWER: on, or the sleep in which the device keeps its settings and
  /// may still raise its interrupt to wake the system.
  public func setPower(on: Bool) -> Result<Void, DriverError> {
    var request = command(.setPower)
    request[2] = on ? 0 : 1
    return bus.transfer(write: request, readLength: 0).map { _ in }
  }

  /// Reads what the device holds its interrupt up for.
  public func readInput() -> Result<I2CHIDInput, DriverError> {
    switch bus.transfer(write: [], readLength: descriptor.maxInputLength) {
    case .failure(let error): return .failure(error)
    case .success(let answer):
      guard answer.count == descriptor.maxInputLength, let input = Self.unprefixed(answer) else {
        return .failure(.hardware(0, "input carries a length the device cannot have sent"))
      }
      return .success(input)
    }
  }
}
