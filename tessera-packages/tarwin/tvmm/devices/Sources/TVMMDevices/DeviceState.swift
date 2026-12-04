/// Virtio device status bits (virtio 1.3 section 2.1).
public struct VirtioDeviceStatus: OptionSet, Equatable, Sendable {
  public let rawValue: UInt8
  public init(rawValue: UInt8) { self.rawValue = rawValue }

  public static let acknowledge = VirtioDeviceStatus(rawValue: 1 << 0)
  public static let driver = VirtioDeviceStatus(rawValue: 1 << 1)
  public static let driverOK = VirtioDeviceStatus(rawValue: 1 << 2)
  public static let featuresOK = VirtioDeviceStatus(rawValue: 1 << 3)
  public static let deviceNeedsReset = VirtioDeviceStatus(rawValue: 1 << 6)
  public static let failed = VirtioDeviceStatus(rawValue: 1 << 7)
}

/// Common ring and revision feature bits. Device-specific bits occupy the
/// low feature word, transport bits the implementation-defined upper range;
/// all are transported as little-endian bit numbers exactly as virtio names
/// them.
public enum VirtioFeature {
  public static let ringIndirectDescriptor: UInt64 = 1 << 28
  public static let ringEventIndex: UInt64 = 1 << 29
  public static let version1: UInt64 = 1 << 32
  public static let accessPlatform: UInt64 = 1 << 33
  public static let ringPacked: UInt64 = 1 << 34
  public static let inOrder: UInt64 = 1 << 35
  public static let orderPlatform: UInt64 = 1 << 36
  public static let srIOV: UInt64 = 1 << 37
  public static let notificationData: UInt64 = 1 << 38
  public static let notificationConfigData: UInt64 = 1 << 39
  public static let ringReset: UInt64 = 1 << 40
  public static let adminVQ: UInt64 = 1 << 41
}

public enum VirtioDeviceStateError: Error, Equatable, Sendable {
  /// The driver wrote status bits no driver may set, cleared a committed
  /// bit, skipped a required initialization bit, or altered DRIVER_OK.
  case invalidStatusWrite
  /// A feature selection named a bit the device did not offer.
  case unofferedFeature
  /// A modern device cannot operate unless VIRTIO_F_VERSION_1 was accepted.
  case version1Required
  /// Features were marked OK before a complete selection was written.
  case featuresNotSelected
  /// FEATURES_OK cannot change once the driver put the device live.
  case deviceAlreadyLive
}

/// The transport-independent initialization state machine of a virtio
/// device. Transports expose this state through MMIO or PCI registers; every
/// device model shares the same visible sequencing.
///
/// The model treats malformed driver writes as contract violations rather
/// than silently becoming an unspecified device. That is deliberate for a
/// reference implementation: tests must see the exact point at which a guest
/// left the virtio state machine.
public struct VirtioDeviceState: Equatable, Sendable {
  public private(set) var status: VirtioDeviceStatus
  public let offeredFeatures: UInt64
  public private(set) var acceptedFeatures: UInt64
  /// Increments whenever the device-specific configuration may be observed
  /// to change. Transports expose this as the configuration generation.
  public private(set) var configurationGeneration: UInt8

  public init(offeredFeatures: UInt64) {
    status = []
    self.offeredFeatures = offeredFeatures | VirtioFeature.version1
    acceptedFeatures = 0
    configurationGeneration = 0
  }

  public var live: Bool { status.contains(.driverOK) }
  public var failed: Bool { status.contains(.failed) }

  /// Select the features the driver wrote into the transport's feature
  /// select registers. A selection is complete only when VERSION_1 and no
  /// unoffered bits are present. FEATURES_OK closes negotiation; virtio's
  /// only re-negotiation mechanism from that point is a device reset.
  public mutating func selectFeatures(_ selection: UInt64) throws {
    guard !status.contains(.featuresOK) else {
      throw VirtioDeviceStateError.deviceAlreadyLive
    }
    guard selection & ~offeredFeatures == 0 else {
      acceptedFeatures = 0
      throw VirtioDeviceStateError.unofferedFeature
    }
    guard selection & VirtioFeature.version1 != 0 else {
      acceptedFeatures = 0
      throw VirtioDeviceStateError.version1Required
    }
    acceptedFeatures = selection
  }

  /// Write the device status byte exactly as the transport reports it.
  /// Writing zero is the only way a driver clears committed bits and is a
  /// full device reset.
  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 {
      reset()
      return
    }
    let written = VirtioDeviceStatus(rawValue: value)
    // FAILED is driver-writable (the guest giving up); DEVICE_NEEDS_RESET is
    // owned by the device alone.
    guard !written.contains(.deviceNeedsReset) else {
      throw VirtioDeviceStateError.invalidStatusWrite
    }
    // After FAILED the only useful driver operation is reset. Rewriting the
    // same value is harmless; every other write continues initialization
    // after the driver said it had given up.
    if status.contains(.failed), written != status {
      throw VirtioDeviceStateError.invalidStatusWrite
    }
    // virtio status bits accumulate. Reset is the sole mechanism for feature
    // re-negotiation or for clearing DRIVER_OK or FEATURES_OK.
    guard written.isSuperset(of: status) else {
      throw VirtioDeviceStateError.invalidStatusWrite
    }
    if written.contains(.driver), !written.contains(.acknowledge) {
      throw VirtioDeviceStateError.invalidStatusWrite
    }
    if written.contains(.featuresOK) {
      guard written.contains(.driver), acceptedFeatures != 0 else {
        throw VirtioDeviceStateError.featuresNotSelected
      }
    }
    if written.contains(.driverOK), !written.contains(.featuresOK) {
      throw VirtioDeviceStateError.invalidStatusWrite
    }
    status = written
  }

  /// Device-initiated reset request, visible through DEVICE_NEEDS_RESET.
  public mutating func requestReset() {
    status.insert(.deviceNeedsReset)
  }

  /// A virtio reset returns the device to its power-on initialization state.
  /// Device-specific state hooks off this common reset in their own models.
  public mutating func reset() {
    status = []
    acceptedFeatures = 0
  }

  /// Record a device-initiated configuration change. The generation wraps as
  /// an eight-bit transport value; readers compare it before and after a
  /// configuration read rather than interpreting it numerically.
  public mutating func configurationChanged() {
    configurationGeneration &+= 1
  }
}
