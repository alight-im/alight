import KCore

public enum KernelRegionKind: UInt8, Equatable, Sendable {
  case directMap = 0
  case kernelStack = 1
  case perCPU = 2
  case allocator = 3
  case code = 4
  case pageTables = 5
}

public struct KernelRegion {
  fileprivate var active = false
  fileprivate var kind = KernelRegionKind.directMap
  fileprivate var base: UInt64 = 0
  fileprivate var size: UInt64 = 0
  fileprivate var writable = false
  fileprivate var executable = false
  fileprivate var randomSlide: UInt64 = 0
  public init() {}
}

/// Kernel-address-space layout policy. Architecture code programs the MMU;
/// this fixed table is the authority that rejects executable writable memory
/// and executable direct-map aliases before any page-table write exists.
public struct KernelAddressLayout: ~Copyable {
  private let regions: UnsafeMutableBufferPointer<KernelRegion>
  public let architecture: MemoryArchitecture
  public let userBits: UInt8
  private var bootFinished = false

  public init?(
    regions: UnsafeMutableBufferPointer<KernelRegion>, architecture: MemoryArchitecture,
    userBits: UInt8
  ) {
    guard validUserAddressWidth(architecture, userBits: userBits) else { return nil }
    for i in regions.indices { regions[i] = KernelRegion() }
    self.regions = regions
    self.architecture = architecture
    self.userBits = userBits
  }

  public borrowing func install(
    kind: KernelRegionKind, base: UInt64, size: UInt64, randomSlide: UInt64?
  ) -> Bool {
    guard size != 0, validExtent(base, length: size),
      kernelAddressRangeContains(architecture, userBits: userBits, address: base, length: size),
      let slot = regions.indices.first(where: { !regions[$0].active })
    else { return false }
    for i in regions.indices where regions[i].active {
      if base < regions[i].base + regions[i].size && regions[i].base < base + size {
        return false
      }
    }
    var writable = true
    var executable = false
    switch kind {
    case .directMap:
      writable = true
      executable = false
    case .kernelStack, .perCPU, .allocator:
      guard randomSlide != nil else { return false }
    case .code:
      writable = false
      executable = true
    case .pageTables:
      writable = !bootFinished
      executable = false
    }
    regions[slot].active = true
    regions[slot].kind = kind
    regions[slot].base = base
    regions[slot].size = size
    regions[slot].writable = writable
    regions[slot].executable = executable
    regions[slot].randomSlide = randomSlide ?? 0
    return true
  }

  /// A kernel access may never execute through a writable or direct-map
  /// region. Reads and writes remain subject to the region's own permission.
  public borrowing func permits(
    _ address: UInt64, length: UInt64, write: Bool, execute: Bool
  ) -> Bool {
    for i in regions.indices where regions[i].active {
      if withinRange(address, length: length, lower: regions[i].base, upper: regions[i].base + regions[i].size) {
        if execute {
          return regions[i].executable && !regions[i].writable && regions[i].kind == .code
        }
        return !write || regions[i].writable
      }
    }
    return false
  }

  /// After boot the code page tables become read-only. No later install or
  /// permission change can reopen them without a reset.
  public mutating func finishBoot() {
    bootFinished = true
    for i in regions.indices where regions[i].active && regions[i].kind == .pageTables {
      regions[i].writable = false
    }
  }

  public borrowing func pageTablesWritable() -> Bool {
    for i in regions.indices where regions[i].active && regions[i].kind == .pageTables {
      if regions[i].writable { return true }
    }
    return false
  }
}

/// Indirect-branch landing-pad placement for kernel code: every valid target
/// is either a function entry or a return-adjacent architected landing pad.
/// The exact instruction belongs to the ISA package; this predicate enforces
/// the Tarwin invariant that writable kernel memory never supplies one.
public func validKernelBranchTarget(
  target: UInt64, landingPads: UnsafeBufferPointer<UInt64>, writable: Bool
) -> Bool {
  guard !writable else { return false }
  return landingPads.contains(target)
}

public enum DeviceBindingKind: UInt8, Equatable, Sendable {
  case pasid = 0
  case smmuSubstream = 1
}

public struct SharedBinding {
  fileprivate var active = false
  fileprivate var kind = DeviceBindingKind.pasid
  fileprivate var device: UInt64 = 0
  fileprivate var process: UInt64 = 0
  fileprivate var substream: UInt32 = 0
  public init() {}
}

/// Shared-virtual-addressing bindings. A device sees the process page tables
/// only after the binding names one nonzero device, process and architected
/// substream/PASID. Device PRI/ATS faults carry the CPU mapping permissions;
/// no device-only permission escalation exists here.
public struct SharedAddressBindings: ~Copyable {
  private let bindings: UnsafeMutableBufferPointer<SharedBinding>

  public init(bindings: UnsafeMutableBufferPointer<SharedBinding>) {
    for i in bindings.indices { bindings[i] = SharedBinding() }
    self.bindings = bindings
  }

  public borrowing func bind(
    kind: DeviceBindingKind, device: UInt64, process: UInt64, substream: UInt32
  ) -> Bool {
    guard device != 0, process != 0,
      let slot = bindings.indices.first(where: { !bindings[$0].active }),
      !bindings.indices.contains(where: {
        bindings[$0].active && bindings[$0].device == device
          && bindings[$0].substream == substream
      })
    else { return false }
    bindings[slot].active = true
    bindings[slot].kind = kind
    bindings[slot].device = device
    bindings[slot].process = process
    bindings[slot].substream = substream
    return true
  }

  public borrowing func unbind(device: UInt64, substream: UInt32) -> Bool {
    guard let slot = bindings.indices.first(where: {
      bindings[$0].active && bindings[$0].device == device && bindings[$0].substream == substream
    }) else { return false }
    bindings[slot] = SharedBinding()
    return true
  }

  /// Resolve a device page request exactly like the CPU lookup. The result is
  /// nil for unbound devices, guard pages, absent mappings and permission
  /// violations alike; the device faults rather than receiving a fallback.
  public borrowing func serviceRequest(
    device: UInt64, substream: UInt32, process: UInt64,
    space: borrowing UserAddressSpace, address: UInt64, write: Bool, execute: Bool
  ) -> MappingInfo? {
    guard bindings.indices.contains(where: {
      bindings[$0].active && bindings[$0].device == device && bindings[$0].process == process
        && bindings[$0].substream == substream
    }) else { return nil }
    return space.lookup(address, write: write, execute: execute)
  }
}
