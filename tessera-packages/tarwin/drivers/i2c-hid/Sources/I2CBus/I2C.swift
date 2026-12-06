// The `I2C` family (DeviceKit.md section 10.3) as the driver of a device on
// the bus sees it, and as a controller's driver offers it. The controller's
// driver registers an `I2CController`; the manager hands a device's driver
// an endpoint that reaches that one device, at the address the firmware gave
// it, and nothing else on the bus.

import TarwinDeviceKit

/// Bounds on one transaction, so neither side can make the other hold or
/// clock an unbounded amount.
public enum I2CLimits {
  public static let writeBytes = 8192
  public static let readBytes = 8192
}

/// One device on an I2C bus.
public protocol I2CDeviceEndpoint: Sendable {
  /// One transaction, waited for: the bytes of `write` are sent when there
  /// are any, then, after a repeated start, `readLength` bytes are read when
  /// that is not zero. The answer is exactly `readLength` bytes: on this bus
  /// the controller clocks every byte and the device cannot end a read.
  ///
  /// `deviceNotResponding` when the device did not acknowledge its address
  /// or the bus timed out, `hardware` when it stopped acknowledging part way
  /// or the bus was lost, `deviceRemoved` when the device or its controller
  /// is gone, `invalidRequest` for a transaction that is empty or over
  /// `I2CLimits`.
  func transfer(write: [UInt8], readLength: Int) -> Result<[UInt8], DriverError>
}

/// The speed classes of the bus, by the highest SCL rate each allows.
///
/// High-speed mode is the I2C 3.4 MHz class, not merely a faster clock in
/// fast mode: the transaction begins with the master code at fast-mode
/// timing and the controller changes speed after the repeated start.
public enum I2CSpeed: UInt8, Comparable, Sendable, CaseIterable {
  case standard
  case fast
  case fastPlus
  case highSpeed

  public var hertz: UInt32 {
    switch self {
    case .standard: 100_000
    case .fast: 400_000
    case .fastPlus: 1_000_000
    case .highSpeed: 3_400_000
    }
  }

  /// The fastest class a device that tolerates `hertz` may be clocked at;
  /// nil below standard mode, where only an exact rate will do.
  public init?(atMost hertz: UInt32) {
    guard let speed = Self.allCases.last(where: { $0.hertz <= hertz }) else { return nil }
    self = speed
  }

  public static func < (left: I2CSpeed, right: I2CSpeed) -> Bool { left.rawValue < right.rawValue }
}

/// One device on a bus as firmware names it: its address, whether that
/// address is a ten-bit one, and the highest SCL rate the device takes.
public struct I2CTarget: Equatable, Hashable, Sendable {
  public let address: UInt16
  public let tenBit: Bool
  public let hertz: UInt32

  /// Nil for an address the bus cannot carry or a rate of zero.
  public init?(address: UInt16, tenBit: Bool = false, hertz: UInt32) {
    guard hertz > 0, address <= (tenBit ? 0x3ff : 0x7f) else { return nil }
    self.address = address
    self.tenBit = tenBit
    self.hertz = hertz
  }
}

/// A bus as its controller's driver offers it: one transaction with any
/// device on it. The contract is `I2CDeviceEndpoint.transfer`'s; the bus is
/// never clocked faster than the target takes. Transactions are serialized.
public protocol I2CController: Sendable {
  func transfer(to target: I2CTarget, write: [UInt8], readLength: Int)
    -> Result<[UInt8], DriverError>
}

/// The endpoint a device's driver gets: a controller, narrowed to the one
/// device firmware put at `target`. The manager makes it when it answers
/// `connect`; the holder can name no other address.
public struct I2CScopedDevice: I2CDeviceEndpoint {
  private let controller: any I2CController
  public let target: I2CTarget

  public init(controller: any I2CController, target: I2CTarget) {
    self.controller = controller
    self.target = target
  }

  public func transfer(write: [UInt8], readLength: Int) -> Result<[UInt8], DriverError> {
    controller.transfer(to: target, write: write, readLength: readLength)
  }
}

public enum I2CFamily: DeviceKitFamilyType {
  public static let familyName = "I2C"
  public typealias Implementation = any I2CController
  public typealias Client = any I2CDeviceEndpoint
}
