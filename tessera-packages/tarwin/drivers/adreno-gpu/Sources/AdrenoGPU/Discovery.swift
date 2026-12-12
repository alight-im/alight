/// One MMIO aperture in the user-space discovery snapshot of a GPU slot.
public struct AdrenoMmioAperture: Equatable, Sendable {
  public let range: DeviceRange
  public let frameBuffer: Bool

  public init(range: DeviceRange, frameBuffer: Bool) {
    self.range = range
    self.frameBuffer = frameBuffer
  }
}

/// The register and memory apertures of one discovered device, held inline.
/// As in the trusted hardware inventory, a device has at most sixteen
/// apertures; a description with more is not representable rather than being
/// truncated into one the driver might match.
public struct AdrenoMmioApertureList: Equatable, Sendable {
  public static let capacity = 16
  private var storage = InlineArray<16, AdrenoMmioAperture>(
    repeating: AdrenoMmioAperture(range: DeviceRange(base: 0, length: 0), frameBuffer: false))
  public private(set) var count = 0
  public private(set) var overflowed = false

  public init() {}

  /// Builds the fixed list from a hosted array. Nil means the array did not
  /// fit the inventory shape; no truncated list is produced.
  public init?(_ apertures: [AdrenoMmioAperture]) {
    self.init()
    for aperture in apertures where !append(aperture) { return nil }
  }

  /// False, with the list unchanged apart from `overflowed`, when it is full.
  @discardableResult
  public mutating func append(_ aperture: AdrenoMmioAperture) -> Bool {
    guard count < Self.capacity else {
      overflowed = true
      return false
    }
    storage[count] = aperture
    count += 1
    return true
  }

  public subscript(index: Int) -> AdrenoMmioAperture {
    precondition(index >= 0 && index < count, "aperture index outside the list")
    return storage[index]
  }

  public static func == (left: AdrenoMmioApertureList, right: AdrenoMmioApertureList) -> Bool {
    guard left.count == right.count, left.overflowed == right.overflowed else { return false }
    for i in 0..<left.count where left[i] != right[i] { return false }
    return true
  }
}

/// The discovery facts a user-space driver runtime may pass to this provider.
/// This is deliberately not the kernel hardware-registry record: the runtime
/// has already projected the slot it was granted into plain identity, MMIO
/// and interrupt facts. Matching these facts grants no MMIO, DMA, interrupt
/// or command access.
public struct AdrenoDiscoveredDevice: Equatable, Sendable {
  public let identity: UInt64
  public let mmio: AdrenoMmioApertureList
  public let wiredInterrupts: UInt16

  public init?(identity: UInt64, mmio: AdrenoMmioApertureList, wiredInterrupts: UInt16) {
    guard !mmio.overflowed else { return nil }
    self.identity = identity
    self.mmio = mmio
    self.wiredInterrupts = wiredInterrupts
  }
}

/// A discovery snapshot that looks like the S23+ GPU. Matching is discovery
/// only: it grants no MMIO, DMA, interrupt or command access.
public struct AdrenoCandidate: Equatable, @unchecked Sendable {
  public let chipID: UInt64
  public let registers: DeviceRange
  public let interrupts: UInt16
}

public enum AdrenoDiscovery {
  /// Adreno 740 in the Galaxy S23+ (SM8550, dm2q).
  public static let adreno740: UInt64 = 0x4305_0a01
  /// Every register the provider touches lies below this many bytes.
  static let registerBytes = UInt64(AdrenoRegister.highest + 1) * 4

  public static func match(_ device: AdrenoDiscoveredDevice) -> AdrenoCandidate? {
    guard device.identity == adreno740, device.wiredInterrupts > 0 else { return nil }
    var firstRegisters: DeviceRange?
    for index in 0..<device.mmio.count {
      let aperture = device.mmio[index]
      if !aperture.frameBuffer {
        firstRegisters = aperture.range
        break
      }
    }
    guard let registers = firstRegisters, registers.valid(), registers.length >= registerBytes
    else { return nil }
    return AdrenoCandidate(
      chipID: device.identity, registers: registers, interrupts: device.wiredInterrupts)
  }
}

/// What a trusted platform profile proves before the GPU may be opened: the
/// requester and its IOMMU domain, narrowly scoped register and DMA grants,
/// checked queue/command isolation, and drain/revocation on that hardware.
/// Firmware, power and GMU bring-up also belong to the profile. Only this
/// module can create one, and no hardware-verified profile exists yet.
public struct AdrenoProfile: @unchecked Sendable {
  public let chipID: UInt64
  public let domain: UInt64
  public let gpuAddresses: DeviceRange
  public let page: UInt64
  public let ringBytes: UInt32
  /// On-chip tile memory extent in the GPU's own address space, as the KMetal
  /// kernel contract's device facts require. Every admitted Adreno has GMEM;
  /// placements the provider chooses must never overlap it.
  public let gmemBase: UInt64
  public let gmemBytes: UInt64
  public let counterHz: UInt64?
  /// Meaningful low bits of the always-on counter, when the profile knows
  /// them. Reported through the facts so a client never treats wrapped or
  /// fixed upper bits as elapsed time.
  public let counterBits: Int?

  init(
    chipID: UInt64, domain: UInt64, gpuAddresses: DeviceRange, page: UInt64, ringBytes: UInt32,
    gmemBase: UInt64, gmemBytes: UInt64, counterHz: UInt64?, counterBits: Int?
  ) {
    self.chipID = chipID
    self.domain = domain
    self.gpuAddresses = gpuAddresses
    self.page = page
    self.ringBytes = ringBytes
    self.gmemBase = gmemBase
    self.gmemBytes = gmemBytes
    self.counterHz = counterHz
    self.counterBits = counterBits
  }
}

enum AdrenoTrustedProfiles {
  static func admit(_ candidate: AdrenoCandidate) -> AdrenoProfile? { nil }
}

public enum AdrenoOpenRefusal: Equatable, Sendable {
  case notAdreno740
  /// Matched, but no trusted platform profile admits this device.
  case notAdmitted
}

public enum AdrenoOpenResult {
  case opened(AdrenoGPUProvider)
  case unavailable(AdrenoOpenRefusal)
}

public enum AdrenoGPUOpener {
  /// The production opener. It touches the platform only after admission,
  /// so today every device, matching or not, is reported unavailable.
  public static func open(_ device: AdrenoDiscoveredDevice, platform: any AdrenoPlatform) -> AdrenoOpenResult {
    guard let candidate = AdrenoDiscovery.match(device) else { return .unavailable(.notAdreno740) }
    guard let profile = AdrenoTrustedProfiles.admit(candidate) else {
      return .unavailable(.notAdmitted)
    }
    do {
      return .opened(try AdrenoGPUProvider(candidate: candidate, profile: profile, platform: platform))
    } catch {
      return .unavailable(.notAdmitted)
    }
  }
}
