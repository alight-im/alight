// §24.2 CPU topology selection. The topology is rectangular so every virtual
// CPU index has one exact, stable firmware coordinate across snapshot,
// restore and hot-plug. The host geometry supplied by the machine composer is
// a rectangular envelope inside the host's admissible execution set: tvmm may
// narrow that envelope for the guest, but never invent a socket, core, thread,
// CPU count or feature bit the host did not offer.
public struct MachineCpuCoordinate: Equatable, Sendable {
  public let index: Int
  public let socket: Int
  public let core: Int
  public let thread: Int
}

public enum MachineCpuArchitecture: Sendable {
  case aarch64, x64, rv64
}

public enum MachineCpuIdentifier: Equatable, Hashable, Sendable {
  case aarch64Mpidr(UInt64)
  case x64ApicId(UInt32)
  case rv64Hart(UInt64)
}

/// One rectangular CPU geometry. Asymmetric hosts are represented by the
/// largest rectangular subset their composer can honestly offer; the guest may
/// then select a narrower rectangle in each dimension.
public struct MachineCpuGeometry: Equatable, Sendable {
  public let sockets: Int
  public let coresPerSocket: Int
  public let threadsPerCore: Int
  public let count: Int

  public init?(sockets: Int, coresPerSocket: Int, threadsPerCore: Int) {
    guard sockets > 0, coresPerSocket > 0, threadsPerCore > 0 else { return nil }
    let coreCount = sockets.multipliedReportingOverflow(by: coresPerSocket)
    let allCount = coreCount.partialValue.multipliedReportingOverflow(by: threadsPerCore)
    guard !coreCount.overflow, !allCount.overflow else { return nil }
    self.sockets = sockets
    self.coresPerSocket = coresPerSocket
    self.threadsPerCore = threadsPerCore
    count = allCount.partialValue
  }

  public func contains(_ guest: MachineCpuGeometry) -> Bool {
    guest.sockets <= sockets && guest.coresPerSocket <= coresPerSocket
      && guest.threadsPerCore <= threadsPerCore
  }
}

public struct MachineCpuTopology: Equatable, Sendable {
  public static let cpuLimit = 512

  public let architecture: MachineCpuArchitecture
  public let hostCount: Int
  public let hostGeometry: MachineCpuGeometry
  public let geometry: MachineCpuGeometry
  public let maximumCount: Int
  public let bootCount: Int
  public let featureMask: UInt64

  public var sockets: Int { geometry.sockets }
  public var coresPerSocket: Int { geometry.coresPerSocket }
  public var threadsPerCore: Int { geometry.threadsPerCore }

  /// `hostCommonFeatures` is the intersection across every host CPU on which
  /// this machine may run, not a vector queried from only the creating CPU.
  /// `selectedFeatures` is the exact guest-visible subset chosen by the VM
  /// configuration. A bit absent from the host intersection is never exposed.
  /// The host geometry is evidence about the admissible execution set supplied
  /// by the machine composer; its rectangle must fit in `hostCount` and contain
  /// the guest rectangle in every topology dimension.
  public init?(
    architecture: MachineCpuArchitecture,
    hostCount: Int,
    hostGeometry: MachineCpuGeometry,
    hostCommonFeatures: UInt64,
    geometry: MachineCpuGeometry,
    bootCount: Int,
    selectedFeatures: UInt64
  ) {
    guard hostCount > 0, hostGeometry.count <= hostCount,
      hostGeometry.contains(geometry), geometry.count <= Self.cpuLimit,
      bootCount > 0, bootCount <= geometry.count,
      selectedFeatures & hostCommonFeatures == selectedFeatures,
      Self.representationValid(geometry, architecture: architecture)
    else { return nil }
    self.architecture = architecture
    self.hostCount = hostCount
    self.hostGeometry = hostGeometry
    self.geometry = geometry
    maximumCount = geometry.count
    self.bootCount = bootCount
    featureMask = selectedFeatures
  }

  /// The immutable coordinate for one possible CPU index. Indexes below
  /// `bootCount` are online at boot; the rest start absent and may be hot-added.
  /// Thread is the fastest-varying coordinate, then core, then socket. This
  /// makes boot CPU zero the machine anchor and keeps every index unique even
  /// when a dimension is not a power of two.
  public func coordinate(_ index: Int) -> MachineCpuCoordinate? {
    guard index >= 0, index < maximumCount else { return nil }
    let thread = index % threadsPerCore
    let core = (index / threadsPerCore) % coresPerSocket
    let socket = index / (threadsPerCore * coresPerSocket)
    return MachineCpuCoordinate(index: index, socket: socket, core: core, thread: thread)
  }

  public func isBootCpu(_ index: Int) -> Bool {
    index >= 0 && index < bootCount
  }

  /// Whether the architecture can represent every coordinate in this
  /// geometry without truncation. Because the fields are disjoint whenever
  /// they fit, representability also proves identifier uniqueness in constant
  /// time; the fuller uniqueness scan below remains as defensive validation.
  public static func representationValid(
    _ geometry: MachineCpuGeometry, architecture: MachineCpuArchitecture
  ) -> Bool {
    switch architecture {
    case .aarch64:
      return geometry.threadsPerCore <= 256 && geometry.coresPerSocket <= 256
        && geometry.sockets <= 65_536
    case .x64:
      let width = binaryWidth(geometry.threadsPerCore)
        + binaryWidth(geometry.coresPerSocket) + binaryWidth(geometry.sockets)
      return width <= 32
    case .rv64:
      return true
    }
  }

  private static func binaryWidth(_ dimension: Int) -> Int {
    var width = 0
    var capacity = 1
    while capacity < dimension {
      width += 1
      capacity <<= 1
    }
    return width
  }

  private func binaryFieldWidth(_ dimension: Int) -> Int {
    Self.binaryWidth(dimension)
  }

  /// The architecture-specific identifier presented for one virtual CPU.
  /// x64 uses packed APIC topology bits; aarch64 uses MPIDR affinity levels
  /// thread/core/socket(low,high) in Aff0/Aff1/Aff2/Aff3; rv64 uses the flat
  /// virtual hart index. All are derived rather than copied from host CPU
  /// identifiers, so migration never exposes host topology as guest authority.
  public func identifier(_ index: Int) -> MachineCpuIdentifier? {
    guard let coordinate = coordinate(index) else { return nil }
    switch architecture {
    case .aarch64:
      guard coordinate.thread <= 0xff, coordinate.core <= 0xff, coordinate.socket <= 0xffff
      else { return nil }
      var mpidr = UInt64(1) << 31
      if threadsPerCore > 1 { mpidr |= UInt64(1) << 24 }
      mpidr |= UInt64(coordinate.thread)
      mpidr |= UInt64(coordinate.core) << 8
      mpidr |= UInt64(coordinate.socket & 0xff) << 16
      mpidr |= UInt64((coordinate.socket >> 8) & 0xff) << 32
      return .aarch64Mpidr(mpidr)
    case .x64:
      let threadWidth = binaryFieldWidth(threadsPerCore)
      let coreWidth = binaryFieldWidth(coresPerSocket)
      let socketWidth = binaryFieldWidth(sockets)
      guard threadWidth + coreWidth + socketWidth <= 32 else { return nil }
      let apic = UInt32(coordinate.thread)
        | UInt32(coordinate.core) << UInt32(threadWidth)
        | UInt32(coordinate.socket) << UInt32(threadWidth + coreWidth)
      return .x64ApicId(apic)
    case .rv64:
      return .rv64Hart(UInt64(index))
    }
  }

  /// Whether every possible index has a unique identifier. Widths that the
  /// architecture representation cannot carry fail closed instead of silently
  /// aliasing two CPUs in firmware or an interrupt-controller target register.
  public func identifiersAreUnique() -> Bool {
    var seen = Set<MachineCpuIdentifier>()
    for index in 0..<maximumCount {
      guard let id = identifier(index), seen.insert(id).inserted
      else { return false }
    }
    return true
  }
}
