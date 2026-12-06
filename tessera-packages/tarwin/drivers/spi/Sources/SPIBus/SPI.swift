// The `SPI` family (DeviceKit.md section 10.3) as the driver of a device
// on the bus sees it, and as a controller's driver offers it. SPI is a
// synchronous full-duplex bus: every frame clocked out clocks one frame in
// at the same time. The family therefore transfers frames, not separate
// byte writes and reads, and keeps chip select asserted for exactly one
// transaction.

import TarwinDeviceKit

/// Bounds on one transaction, so neither side can make the other hold or
/// clock an unbounded amount.
public enum SPILimits {
  /// Most frames clocked in one transaction, including trailing read-only
  /// frames. This is larger than any normal flash or touch-controller
  /// exchange while keeping a hostile client bounded.
  public static let framesPerTransfer = 4096
}

/// The SPI clock polarity and phase of Motorola-format transfers.
public enum SPIMode: UInt8, Equatable, Hashable, Sendable, CaseIterable {
  /// Clock idle low, data captured on the first edge.
  case mode0 = 0
  /// Clock idle low, data captured on the second edge.
  case mode1 = 1
  /// Clock idle high, data captured on the first edge.
  case mode2 = 2
  /// Clock idle high, data captured on the second edge.
  case mode3 = 3

  public var clockPolarityHigh: Bool { rawValue & 2 != 0 }
  public var clockPhaseSecondEdge: Bool { rawValue & 1 != 0 }
}

/// The polarity with which a device expects its chip select to be
/// asserted. Most devices are active low; firmware evidence is carried
/// exactly rather than normalised away because driving the wrong polarity
/// selects no device, or every device, on a shared bus.
public enum SPIChipSelectPolarity: UInt8, Equatable, Hashable, Sendable, CaseIterable {
  case activeLow = 0
  case activeHigh = 1
}

/// One device on an SPI bus as firmware names it: its chip-select index
/// and polarity, frame width, clock mode and highest tolerated clock.
public struct SPITarget: Equatable, Hashable, Sendable {
  public let chipSelect: UInt16
  /// Bits in one frame. Standard SPI permits controller-specific widths;
  /// the PL022 supports four through sixteen.
  public let frameBits: UInt8
  public let mode: SPIMode
  public let hertz: UInt32
  public let chipSelectPolarity: SPIChipSelectPolarity

  /// Nil for a frame width outside four through sixteen bits or a rate of
  /// zero. Controllers may further restrict the chip-select index and the
  /// polarities they can drive.
  public init?(
    chipSelect: UInt16, frameBits: UInt8 = 8, mode: SPIMode = .mode0, hertz: UInt32,
    chipSelectPolarity: SPIChipSelectPolarity = .activeLow
  ) {
    guard frameBits >= 4, frameBits <= 16, hertz > 0 else { return nil }
    self.chipSelect = chipSelect
    self.frameBits = frameBits
    self.mode = mode
    self.hertz = hertz
    self.chipSelectPolarity = chipSelectPolarity
  }

  /// The largest value one frame carries.
  public var frameMask: UInt16 { UInt16((1 << UInt32(frameBits)) - 1) }
}

/// Validation common to every controller implementation. It is separate
/// from target validation because a composing controller must prove the
/// whole transaction shape before it touches chip-select hardware.
public enum SPITransactionValidation {
  /// Validates the transaction's frame count and outgoing values against
  /// `target` without touching hardware. The success value is the exact
  /// number of frames that must be clocked and answered.
  public static func validate(
    target: SPITarget, outgoing: [UInt16], additionalReadFrames: Int
  ) -> Result<Int, DriverError> {
    guard additionalReadFrames >= 0 else {
      return .failure(.invalidRequest("negative read frame count"))
    }
    let total = outgoing.count + additionalReadFrames
    guard total > 0 else { return .failure(.invalidRequest("empty SPI transaction")) }
    guard total <= SPILimits.framesPerTransfer else {
      return .failure(.invalidRequest("SPI transaction is too long"))
    }
    guard outgoing.allSatisfy({ $0 & ~target.frameMask == 0 }) else {
      return .failure(.invalidRequest("outgoing frame does not fit the target width"))
    }
    return .success(total)
  }
}

/// A bus as its controller's driver offers it. Implementations serialize
/// transactions and never interleave two chip-select assertions.
public protocol SPIController: Sendable {
  /// One whole transaction with `target`. Chip select is asserted before
  /// the first frame and released after the last. Every outgoing frame is
  /// clocked while one input frame is sampled; after `outgoing`,
  /// `additionalReadFrames` zero-valued frames are clocked so the device
  /// can answer. The result is exactly one input frame for every clocked
  /// frame, in order: its count is `outgoing.count + additionalReadFrames`.
  ///
  /// Frames carry their value in their low bits. A value with bits above
  /// the target's frame width, an empty transaction, a transaction over
  /// `SPILimits.framesPerTransfer`, or a target the controller cannot
  /// serve is `invalidRequest`/`unsupported` before chip select changes.
  /// `deviceNotResponding` means the controller timed out in hardware;
  /// `deviceRemoved` means it is gone. A failed transaction leaves the
  /// controller deselected.
  func transfer(
    to target: SPITarget, outgoing: [UInt16], additionalReadFrames: Int
  ) -> Result<[UInt16], DriverError>
}

/// A controller that can validate a target without a hardware effect.
/// Composed chip-select layers need this separate preflight: once they
/// assert a GPIO line it is too late to learn that the upstream controller
/// cannot serve the target's clock, width, mode or physical select.
public protocol SPIPreflightController: SPIController {
  /// Returns whether `target` is representable by this controller. The
  /// operation reads no device-visible state, writes no register and does
  /// not change chip select; it is pure validation of the target evidence.
  func validateTarget(_ target: SPITarget) -> Result<Void, DriverError>
}

/// One device on an SPI bus as its driver uses it: the same transaction
/// contract as `SPIController.transfer`, narrowed so this endpoint can name
/// no other chip select, width, mode or rate.
public protocol SPIDeviceEndpoint: Sendable {
  func transfer(outgoing: [UInt16], additionalReadFrames: Int) -> Result<[UInt16], DriverError>
}

/// The endpoint a device's driver gets from the manager.
public struct SPIScopedDevice: SPIDeviceEndpoint {
  private let controller: any SPIController
  public let target: SPITarget

  public init(controller: any SPIController, target: SPITarget) {
    self.controller = controller
    self.target = target
  }

  public func transfer(outgoing: [UInt16], additionalReadFrames: Int)
    -> Result<[UInt16], DriverError>
  {
    controller.transfer(
      to: target, outgoing: outgoing, additionalReadFrames: additionalReadFrames)
  }
}

public enum SPIFamily: DeviceKitFamilyType {
  public static let familyName = "SPI"
  public typealias Implementation = any SPIController
  public typealias Client = any SPIDeviceEndpoint
}
