// The `FirmwareUpdate` family (DeviceKit.md sections 15 and 17.4): the
// paths by which firmware stored on a device itself is replaced, for the
// update service. A driver registers an endpoint on the node of the device
// (or of the interface) that takes the image. Whether an image may be
// written, and which, is the update service's policy; the endpoint only
// carries it.

import TarwinDeviceKit

/// Whether the device takes an image as it stands.
public enum FirmwareUpdateMode: UInt8, Equatable, Sendable {
  /// The device runs its firmware and has to be asked to take an image
  /// (`prepare`). It then leaves, and the device that takes the image
  /// arrives as a new node in `update` mode.
  case application = 0
  /// The device takes or gives images.
  case update = 1
}

/// What an update path is, fixed from the moment it is registered.
public struct FirmwareUpdateDescription: Equatable, Sendable {
  /// The path's name, as the update service's packages name it
  /// ("usb-dfu").
  public var path: String
  public var mode: FirmwareUpdateMode
  /// The device as its bus names it: vendor, product and the revision of
  /// what it runs now.
  public var vendor: UInt32
  public var product: UInt32
  public var revision: UInt32
  /// The images the device holds, numbered from zero: its firmware, and
  /// on some devices further memories (a bootloader, settings).
  public var targets: UInt8
  public var canWrite: Bool
  public var canRead: Bool

  public init(
    path: String, mode: FirmwareUpdateMode, vendor: UInt32, product: UInt32, revision: UInt32,
    targets: UInt8, canWrite: Bool, canRead: Bool
  ) {
    self.path = path
    self.mode = mode
    self.vendor = vendor
    self.product = product
    self.revision = revision
    self.targets = targets
    self.canWrite = canWrite
    self.canRead = canRead
  }
}

/// Why an update did not go through.
public enum FirmwareUpdateFailure: Equatable, Sendable {
  /// The device refused: `status` is its own code for why, in the path's
  /// terms (for USB DFU the bStatus of DFU 1.1 section 6.1.2).
  case device(status: UInt8)
  /// The device stopped answering as its path says it must.
  case transport
}

public enum FirmwareUpdatePhase: Equatable, Sendable {
  case idle
  /// `prepare` was asked: the device is leaving for its update mode.
  case entering
  /// An image is being written and the driver takes its bytes.
  case writing
  /// Every byte is with the device, which is making the image its own.
  case committing
  /// The image is the device's. With `restarts` the device is restarting
  /// into it, and the endpoint goes with it.
  case written(restarts: Bool)
  /// An image is being read.
  case reading
  /// The device gave the last byte of the image; what was not yet taken
  /// with `read` still waits.
  case readFinished
  /// The operation ended without its image. The device is where it was
  /// before as far as its path allows; what it holds is the path's to say.
  case failed(FirmwareUpdateFailure)
}

public struct FirmwareUpdateState: Equatable, Sendable {
  public var phase: FirmwareUpdatePhase
  /// Bytes of the image being written that `write` took.
  public var bytesAccepted: UInt64
  /// Bytes of it the device has.
  public var bytesWritten: UInt64
  /// The image's length, as `beginWrite` gave it.
  public var bytesExpected: UInt64
  /// Bytes of the image being read that the device gave.
  public var bytesRead: UInt64

  public init(
    phase: FirmwareUpdatePhase, bytesAccepted: UInt64 = 0, bytesWritten: UInt64 = 0,
    bytesExpected: UInt64 = 0, bytesRead: UInt64 = 0
  ) {
    self.phase = phase
    self.bytesAccepted = bytesAccepted
    self.bytesWritten = bytesWritten
    self.bytesExpected = bytesExpected
    self.bytesRead = bytesRead
  }
}

/// One update path as the update service holds it. Nothing here waits for
/// the device: a call says what is to happen and `state` says how far it
/// is; the driver tells its client when the state moved or `write` and
/// `read` have something new to offer.
public protocol FirmwareUpdateEndpoint: Sendable {
  var description: FirmwareUpdateDescription { get }
  func state() -> Result<FirmwareUpdateState, DriverError>
  /// Asks a device in `application` mode to enter its update mode.
  func prepare() -> Result<Void, DriverError>
  /// Begins writing an image of `bytes` bytes to `target`. The image is
  /// committed when the device has taken that many.
  func beginWrite(target: UInt8, bytes: UInt64) -> Result<Void, DriverError>
  /// Gives the next bytes of the image. The answer is how many were taken,
  /// from the front: fewer than were given when the driver holds as many
  /// as it keeps ahead of the device, and none past the image's length.
  func write(_ bytes: [UInt8]) -> Result<Int, DriverError>
  /// Begins reading the image of `target`.
  func beginRead(target: UInt8) -> Result<Void, DriverError>
  /// The next bytes of the image being read, `atMost` of them; empty when
  /// the device has given no more yet.
  func read(atMost: Int) -> Result<[UInt8], DriverError>
  /// Gives up the write or read under way. A write that is being
  /// committed cannot be given up.
  func cancel() -> Result<Void, DriverError>
}

public enum FirmwareUpdateFamily: DeviceKitFamilyType {
  public static let familyName = "FirmwareUpdate"
  public typealias Implementation = any FirmwareUpdateEndpoint
  public typealias Client = any FirmwareUpdateEndpoint
}
