// The HID descriptor of a HID over I2C device (HID over I2C Protocol
// Specification 1.0, section 5.1): thirty bytes at a register the firmware
// names, saying where the device's other registers are and how long its
// reports may be.

import HIDInput
import TarwinDeviceKit

public enum I2CHIDLimits {
  /// Longest input or output the driver will read or write in one
  /// transaction: the longest report, its ID and the length prefix.
  public static let transferBytes = HIDLimits.reportBytes + 3
}

public struct I2CHIDDescriptor: Equatable, Sendable {
  public static let byteCount = 30

  public let reportDescriptorLength: Int
  public let reportDescriptorRegister: UInt16
  public let inputRegister: UInt16
  /// Longest input the device sends, its two length bytes included.
  public let maxInputLength: Int
  public let outputRegister: UInt16
  /// Longest output the device takes, its two length bytes included; zero
  /// when the device takes none through the output register.
  public let maxOutputLength: Int
  public let commandRegister: UInt16
  public let dataRegister: UInt16
  public let vendor: UInt16
  public let product: UInt16
  public let version: UInt16

  /// Reads the descriptor. Refused whole when it is not a version 1
  /// descriptor of the right length or names sizes the driver does not
  /// accept; the device is then not brought up at all.
  public init(bytes: [UInt8]) throws(DriverError) {
    guard bytes.count == Self.byteCount else {
      throw .hardware(0, "HID descriptor has the wrong size")
    }
    func word(_ at: Int) -> UInt16 { UInt16(bytes[at]) | UInt16(bytes[at + 1]) << 8 }
    guard word(0) == Self.byteCount else {
      throw .unsupported("HID descriptor declares another length")
    }
    guard word(2) == 0x0100 else { throw .unsupported("HID over I2C version is not 1.0") }
    reportDescriptorLength = Int(word(4))
    reportDescriptorRegister = word(6)
    inputRegister = word(8)
    maxInputLength = Int(word(10))
    outputRegister = word(12)
    maxOutputLength = Int(word(14))
    commandRegister = word(16)
    dataRegister = word(18)
    vendor = word(20)
    product = word(22)
    version = word(24)
    guard reportDescriptorLength > 0, reportDescriptorLength <= HIDLimits.descriptorBytes else {
      throw .unsupported("report descriptor size is outside what the driver accepts")
    }
    // An input is at least its own length field.
    guard maxInputLength >= 2, maxInputLength <= I2CHIDLimits.transferBytes else {
      throw .unsupported("input length is outside what the driver accepts")
    }
    guard maxOutputLength == 0 || maxOutputLength >= 2,
      maxOutputLength <= I2CHIDLimits.transferBytes
    else { throw .unsupported("output length is outside what the driver accepts") }
    // A write to a register is told apart from another by its first two
    // bytes only, so the two registers the driver writes to must differ.
    guard commandRegister != outputRegister || maxOutputLength == 0 else {
      throw .unsupported("HID descriptor names one register for commands and output")
    }
  }
}
