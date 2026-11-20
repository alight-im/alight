// Typed MMIO register blocks (DeviceKit.md section 9.2). The access backend
// is the volatile device-memory primitive: VolatileMmioRegisterBackend for a
// kernel-mapped user range, or a LibTessera adapter where the runtime owns the
// object boundary. This layer owns layout validation, access direction, width,
// bounds and the ordering contract visible to drivers.

/// Width of one indivisible MMIO access. Wider or narrower accesses are never
/// synthesized by this wrapper: a driver must describe exactly the width the
/// hardware register requires.
public enum MmioAccessWidth: UInt64, Equatable, Sendable {
  case u8 = 1
  case u16 = 2
  case u32 = 4
  case u64 = 8

  var mask: UInt64 {
    self == .u64 ? UInt64.max : (UInt64(1) << (rawValue * 8)) - 1
  }
}

/// Ordering declared for an MMIO operation. Relaxed operations still execute
/// as volatile device-memory accesses; they are never eliminated, merged or
/// turned into ordinary memory accesses. Acquire applies to reads, release to
/// writes, and ordered operations have both edges. The backend lowers these to
/// the architecture's device-memory barrier rules.
public enum MmioOrdering: Equatable, Sendable {
  case relaxed
  case acquire
  case release
  case ordered
}

public enum RegisterAccess: Equatable, Sendable {
  case readOnly
  case writeOnly
  case readWrite

  var readable: Bool { self != .writeOnly }
  var writable: Bool { self != .readOnly }
}

/// One register or register field container in a typed layout. Sub-byte field
/// shifts and masks belong to the layout owner's pure value logic; an MMIO
/// operation itself is always one naturally aligned byte width.
public struct RegisterDefinition: Equatable, Sendable {
  public let offset: UInt64
  public let width: MmioAccessWidth
  public let access: RegisterAccess
  public let ordering: MmioOrdering

  public init?(
    offset: UInt64, width: MmioAccessWidth, access: RegisterAccess,
    ordering: MmioOrdering = .relaxed
  ) {
    guard offset % width.rawValue == 0 else { return nil }
    self.offset = offset
    self.width = width
    self.access = access
    self.ordering = ordering
  }
}

/// A typed register block layout. Implementations are normally generated or
/// hand-written per hardware manual; `byteCount` is the size of the complete
/// block the layout describes, not merely its highest register.
public protocol RegisterLayout {
  static var byteCount: UInt64 { get }
}

/// Volatile device-memory access primitive. Implementations must map exactly
/// one indivisible load/store of the requested width, apply the architecture's
/// device-memory/barrier semantics for `ordering`, and zero-extend loads. They
/// must not allocate, cache, batch or retry an MMIO operation.
public protocol MmioRegisterBackend: Sendable {
  var byteCount: UInt64 { get }
  func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError>
  func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError>
}

/// Typed access to one mapped MmioRange. The kernel owns mapping attributes,
/// NX and process exclusivity (Tarwin.md section 19.3); this wrapper never
/// treats write-combining framebuffer memory as an ordered register block.
public struct Registers<Layout: RegisterLayout>: Sendable {
  private let backend: any MmioRegisterBackend

  public init?(backend: any MmioRegisterBackend) {
    guard Layout.byteCount != 0, backend.byteCount >= Layout.byteCount else { return nil }
    self.backend = backend
  }

  private func validate(
    _ register: RegisterDefinition, width: MmioAccessWidth, write: Bool
  ) -> Result<Void, DriverError> {
    guard register.width == width else {
      return .failure(.invalidRequest("register access width does not match its definition"))
    }
    guard register.offset < Layout.byteCount,
      width.rawValue <= Layout.byteCount - register.offset
    else { return .failure(.invalidRequest("register is outside its layout")) }
    if write {
      guard register.access.writable else {
        return .failure(.invalidRequest("register is not writable"))
      }
      guard register.ordering != .acquire else {
        return .failure(.invalidRequest("acquire is not a write ordering"))
      }
    } else {
      guard register.access.readable else {
        return .failure(.invalidRequest("register is not readable"))
      }
      guard register.ordering != .release else {
        return .failure(.invalidRequest("release is not a read ordering"))
      }
    }
    return .success(())
  }

  private func read(
    _ register: RegisterDefinition, width: MmioAccessWidth
  ) -> Result<UInt64, DriverError> {
    switch validate(register, width: width, write: false) {
    case .failure(let error): return .failure(error)
    case .success:
      return backend.load(
        offset: register.offset, width: width, ordering: register.ordering)
    }
  }

  private func write(
    _ register: RegisterDefinition, width: MmioAccessWidth, value: UInt64
  ) -> Result<Void, DriverError> {
    switch validate(register, width: width, write: true) {
    case .failure(let error): return .failure(error)
    case .success:
      return backend.store(
        offset: register.offset, width: width, value: value & width.mask,
        ordering: register.ordering)
    }
  }

  public func read8(_ register: RegisterDefinition) -> Result<UInt8, DriverError> {
    read(register, width: .u8).map { UInt8($0) }
  }
  public func read16(_ register: RegisterDefinition) -> Result<UInt16, DriverError> {
    read(register, width: .u16).map { UInt16($0) }
  }
  public func read32(_ register: RegisterDefinition) -> Result<UInt32, DriverError> {
    read(register, width: .u32).map { UInt32($0) }
  }
  public func read64(_ register: RegisterDefinition) -> Result<UInt64, DriverError> {
    read(register, width: .u64)
  }

  public func write8(_ register: RegisterDefinition, _ value: UInt8) -> Result<Void, DriverError> {
    write(register, width: .u8, value: UInt64(value))
  }
  public func write16(_ register: RegisterDefinition, _ value: UInt16) -> Result<Void, DriverError> {
    write(register, width: .u16, value: UInt64(value))
  }
  public func write32(_ register: RegisterDefinition, _ value: UInt32) -> Result<Void, DriverError> {
    write(register, width: .u32, value: UInt64(value))
  }
  public func write64(_ register: RegisterDefinition, _ value: UInt64) -> Result<Void, DriverError> {
    write(register, width: .u64, value: value)
  }
}
