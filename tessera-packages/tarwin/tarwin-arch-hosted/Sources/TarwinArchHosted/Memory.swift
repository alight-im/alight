#if os(macOS)
import Darwin
import libkern

/// Access a Mach memory entry permits or a mapping of it has.
public struct HostMemoryAccess: OptionSet, Sendable {
  public let rawValue: Int32
  public init(rawValue: Int32) { self.rawValue = rawValue }
  public static let read = HostMemoryAccess(rawValue: Int32(VM_PROT_READ))
  public static let write = HostMemoryAccess(rawValue: Int32(VM_PROT_WRITE))
  public static let execute = HostMemoryAccess(rawValue: Int32(VM_PROT_EXECUTE))

  /// Only the Mach access bits are meaningful. Writable and executable access
  /// are never combined: executable memory enters through the sealed-image
  /// path, never as writable shared memory.
  public var isValid: Bool {
    isSubset(of: [.read, .write, .execute]) && !isSuperset(of: [.write, .execute])
  }

  fileprivate var vmProtection: vm_prot_t {
    var protection: vm_prot_t = 0
    if contains(.read) { protection |= VM_PROT_READ }
    if contains(.write) { protection |= VM_PROT_WRITE }
    if contains(.execute) { protection |= VM_PROT_EXECUTE }
    return protection
  }
}

/// Where a memory entry is mapped in this task.
public enum HostMemoryPlacement: Sendable {
  case anywhere
  /// A page-aligned fixed address. Overwrite replaces the occupying mapping;
  /// without it the kernel refuses an occupied address.
  case fixed(address: UInt64, overwrite: Bool)
}

/// Whether a memory entry made from an existing mapping shares its pages or
/// takes a copy-on-write snapshot of them.
public enum HostMemoryCapture: Sendable {
  case shared, copy
}

/// The user-visible state of a purgeable memory object. Setting `.empty`
/// discards the object's contents at once; a later query or state change
/// reporting `.empty` means they did not survive reclamation.
public enum HostMemoryPurgeState: Int32, Sendable {
  case nonvolatile = 0, volatile = 1, empty = 2
}

private func hostMemoryPageBytes() -> UInt64 {
  let value = sysconf(Int32(_SC_PAGESIZE))
  return UInt64(value > 0 ? value : 4096)
}

func validMemoryRange(address: UInt64, bytes: UInt64, requireAddressAlignment: Bool) -> Bool {
  let page = hostMemoryPageBytes()
  let end = address.addingReportingOverflow(bytes)
  return bytes > 0 && bytes & (page - 1) == 0 && !end.overflow &&
    (!requireAddressAlignment || address & (page - 1) == 0)
}

private func hostMemoryPageRoundedUp(_ bytes: UInt64) -> UInt64? {
  let page = hostMemoryPageBytes()
  guard bytes <= UInt64.max - (page - 1) else { return nil }
  return (bytes + page - 1) & ~(page - 1)
}

/// Exclusive ownership of one Mach memory-entry send right.
///
/// The entry is the shared-memory object a task host can send through a Mach
/// message and map into the task it serves. Cloning adds another owned send
/// reference; destroying the owner deallocates exactly the reference it holds.
public struct HostMemory: ~Copyable, Sendable {
  /// The borrowed memory-entry name, valid while this owner is alive.
  public let rawName: UInt32
  /// Bytes in the memory object, rounded to whole host pages.
  public let bytes: UInt64
  /// The greatest access mappings of this entry may have.
  public let maximumAccess: HostMemoryAccess

  /// Validates then adopts one existing memory-entry send reference. When
  /// this throws the caller still owns the right; otherwise it must relinquish
  /// ownership and accurately report the object's page-rounded size and
  /// maximum access.
  public init(adoptingEntry rawName: UInt32, bytes: UInt64, maximumAccess: HostMemoryAccess) throws {
    guard rawName != 0,
      validMemoryRange(address: 0, bytes: bytes, requireAddressAlignment: false),
      maximumAccess.isValid, !maximumAccess.isEmpty
    else { throw HostError("memory entry adoption", code: KERN_INVALID_ARGUMENT) }
    self.rawName = rawName
    self.bytes = bytes
    self.maximumAccess = maximumAccess
  }

  /// Creates an anonymous memory object whose maximum access is `access`.
  /// The object holds whole host pages: a byte count inside a page rounds up
  /// to that page, with the padding zeroed like the rest of the object.
  /// With `purgeable`, XNU may discard the object's volatile pages under
  /// pressure and every mapping of it can drive that state.
  public static func anonymous(
    bytes requestedBytes: UInt64, maximumAccess access: HostMemoryAccess = [.read, .write],
    purgeable: Bool = false
  ) throws -> HostMemory {
    guard requestedBytes > 0, access.isValid, !access.isEmpty,
      let bytes = hostMemoryPageRoundedUp(requestedBytes), bytes <= UInt64(Int.max)
    else { throw HostError("memory entry size", code: KERN_INVALID_ARGUMENT) }
    var size = mach_vm_size_t(bytes)
    var entry: mach_port_t = 0
    let permission = MAP_MEM_NAMED_CREATE | (purgeable ? MAP_MEM_PURGABLE : 0) | access.vmProtection
    let result = mach_make_memory_entry_64(mach_task_self_, &size, 0, permission, &entry, 0)
    guard result == KERN_SUCCESS else { throw HostError("mach_make_memory_entry_64", code: result) }
    guard entry != 0, UInt64(size) == bytes else {
      if entry != 0 { _ = mach_port_deallocate(mach_task_self_, entry) }
      throw HostError("memory entry size", code: KERN_FAILURE)
    }
    return try HostMemory(adoptingEntry: entry, bytes: bytes, maximumAccess: access)
  }

  /// Makes a memory entry from a page-aligned range already mapped in this
  /// task. `.shared` extracts the same pages; `.copy` is copy-on-write.
  public static func capture(
    address: UInt64, bytes: UInt64, access: HostMemoryAccess, mode: HostMemoryCapture
  ) throws -> HostMemory {
    guard validMemoryRange(address: address, bytes: bytes, requireAddressAlignment: true),
      access.isValid, !access.isEmpty, bytes <= UInt64(Int.max)
    else { throw HostError("memory capture range", code: KERN_INVALID_ARGUMENT) }
    var size = mach_vm_size_t(bytes)
    var entry: mach_port_t = 0
    let flag = mode == .shared ? MAP_MEM_VM_SHARE : MAP_MEM_VM_COPY
    let result = mach_make_memory_entry_64(mach_task_self_, &size, address,
      flag | access.vmProtection, &entry, 0)
    guard result == KERN_SUCCESS else { throw HostError("mach_make_memory_entry_64", code: result) }
    guard entry != 0, UInt64(size) == bytes else {
      if entry != 0 { _ = mach_port_deallocate(mach_task_self_, entry) }
      throw HostError("memory capture size", code: KERN_FAILURE)
    }
    return try HostMemory(adoptingEntry: entry, bytes: bytes, maximumAccess: access)
  }

  /// Copies verified image bytes into `MAP_JIT` memory, seals that memory
  /// read-execute and captures it as a memory entry before unmapping the
  /// original range. The entry is exactly the image bytes rounded to whole
  /// pages and can never be mapped writable. Apple silicon is the supported
  /// hosted execution target.
  public static func sealedImage(contents: UnsafeRawBufferPointer) throws -> HostMemory {
    try sealedImage(bytes: UInt64(contents.count), contents: contents)
  }

  /// Copies the prefix of a verified image into `MAP_JIT` memory of
  /// `memoryBytes`, seals that memory read-execute and captures it as a memory
  /// entry before unmapping the original range. Bytes after the contents,
  /// including zero-filled image data and page padding, remain zero. The entry
  /// is page-rounded and can never be mapped writable.
  public static func sealedImage(bytes memoryBytes: UInt64, contents: UnsafeRawBufferPointer) throws -> HostMemory {
    #if arch(arm64)
    guard memoryBytes > 0, !contents.isEmpty, let source = contents.baseAddress,
      UInt64(contents.count) <= memoryBytes,
      let length = hostMemoryPageRoundedUp(memoryBytes), length <= UInt64(Int.max)
    else { throw HostError("sealed image size", code: KERN_INVALID_ARGUMENT) }
    let byteCount = Int(length)
    guard let jit = mmap(nil, byteCount, PROT_READ | PROT_WRITE | PROT_EXEC,
      MAP_PRIVATE | MAP_ANON | MAP_JIT, -1, 0), jit != MAP_FAILED
    else { throw HostError("mmap jit", code: errno) }
    pthread_jit_write_protect_np(0)
    jit.copyMemory(from: source, byteCount: contents.count)
    sys_icache_invalidate(jit, byteCount)
    pthread_jit_write_protect_np(1)
    guard mprotect(jit, byteCount, PROT_READ | PROT_EXEC) == 0 else {
      let failure = errno
      _ = munmap(jit, byteCount)
      throw HostError("mprotect jit", code: failure)
    }
    do {
      let memory = try capture(address: UInt64(UInt(bitPattern: jit)), bytes: length,
        access: [.read, .execute], mode: .shared)
      _ = munmap(jit, byteCount)
      return memory
    } catch {
      _ = munmap(jit, byteCount)
      throw error
    }
    #else
    throw HostError("sealed image unsupported", code: ENOSYS)
    #endif
  }

  /// Creates a memory entry for a page-aligned subrange, with access no
  /// greater than this entry's maximum. The parent object remains shared;
  /// this is a restriction, not a copy.
  public borrowing func subentry(
    offset: UInt64 = 0, bytes requestedBytes: UInt64? = nil,
    maximumAccess access: HostMemoryAccess
  ) throws -> HostMemory {
    let length = requestedBytes ?? bytes - min(offset, bytes)
    let page = hostMemoryPageBytes()
    guard offset < bytes, length > 0, length <= bytes - offset,
      offset & (page - 1) == 0, length & (page - 1) == 0,
      access.isValid, !access.isEmpty, access.isSubset(of: maximumAccess),
      length <= UInt64(Int.max)
    else { throw HostError("memory subentry range", code: KERN_INVALID_ARGUMENT) }
    var size = mach_vm_size_t(length)
    var entry: mach_port_t = 0
    let result = mach_make_memory_entry_64(mach_task_self_, &size, offset,
      access.vmProtection, &entry, rawName)
    guard result == KERN_SUCCESS else { throw HostError("mach_make_memory_entry_64", code: result) }
    guard entry != 0, UInt64(size) == length else {
      if entry != 0 { _ = mach_port_deallocate(mach_task_self_, entry) }
      throw HostError("memory subentry size", code: KERN_FAILURE)
    }
    return try HostMemory(adoptingEntry: entry, bytes: length, maximumAccess: access)
  }

  /// Creates another independently owned send reference to the same object.
  public borrowing func clone() throws -> HostMemory {
    let result = mach_port_mod_refs(mach_task_self_, rawName, MACH_PORT_RIGHT_SEND, 1)
    guard result == KERN_SUCCESS else { throw HostError("memory entry clone", code: result) }
    return try HostMemory(adoptingEntry: rawName, bytes: bytes, maximumAccess: maximumAccess)
  }

  /// Maps whole pages of the object into this task. A copy mapping is
  /// copy-on-write; otherwise every mapping of the object sees the same bytes.
  public borrowing func map(
    offset: UInt64 = 0, bytes requestedBytes: UInt64? = nil,
    access: HostMemoryAccess = [.read, .write], copy: Bool = false,
    placement: HostMemoryPlacement = .anywhere
  ) throws -> HostMemoryMapping {
    let length = requestedBytes ?? bytes - min(offset, bytes)
    let page = hostMemoryPageBytes()
    guard offset < bytes, length > 0, length <= bytes - offset,
      offset & (page - 1) == 0, length & (page - 1) == 0,
      access.isValid, access.isSubset(of: maximumAccess), length <= UInt64(Int.max)
    else { throw HostError("memory map range", code: KERN_INVALID_ARGUMENT) }
    var address: mach_vm_address_t = 0
    var flags = VM_FLAGS_ANYWHERE
    switch placement {
    case .anywhere:
      break
    case .fixed(let fixed, let overwrite):
      guard validMemoryRange(address: fixed, bytes: length, requireAddressAlignment: true) else {
        throw HostError("memory map address", code: KERN_INVALID_ARGUMENT)
      }
      address = fixed
      flags = VM_FLAGS_FIXED | (overwrite ? VM_FLAGS_OVERWRITE : 0)
    }
    let protection = access.vmProtection
    // `mach_vm_map` over a memory entry rejects the call unless the maximum
    // protection carries `VM_PROT_IS_MASK`, marking the value as a mask of
    // the protections the mapping may later take rather than a fixed
    // maximum; the memory entry itself still clips the access.
    let result = mach_vm_map(mach_task_self_, &address, mach_vm_size_t(length), 0, flags,
      rawName, offset, copy ? 1 : 0, protection,
      VM_PROT_READ | VM_PROT_WRITE | VM_PROT_EXECUTE | VM_PROT_IS_MASK, VM_INHERIT_NONE)
    guard result == KERN_SUCCESS else { throw HostError("mach_vm_map", code: result) }
    guard address != 0 else { throw HostError("mach_vm_map", code: KERN_FAILURE) }
    return HostMemoryMapping(address: address, bytes: length, maximumAccess: maximumAccess)
  }

  deinit { _ = mach_port_deallocate(mach_task_self_, rawName) }
}

/// Exclusive ownership of one mapping in this task.
public struct HostMemoryMapping: ~Copyable, Sendable {
  public let address: UInt64
  public let bytes: UInt64
  /// The greatest access the memory object permits this mapping to regain.
  public let maximumAccess: HostMemoryAccess
  private var deallocateOnDestroy = true

  fileprivate init(address: UInt64, bytes: UInt64, maximumAccess: HostMemoryAccess) {
    self.address = address
    self.bytes = bytes
    self.maximumAccess = maximumAccess
  }

  /// The mapped bytes. Whether they may be written is the mapping's access;
  /// the pointer type does not enforce that contract.
  public var buffer: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: UnsafeMutableRawPointer(bitPattern: UInt(address)), count: Int(bytes))
  }

  /// The purgeable state of the memory object this mapping reaches. The
  /// state belongs to the object, not to this mapping alone.
  public borrowing func purgeState() throws -> HostMemoryPurgeState {
    try purgeControl(VM_PURGABLE_GET_STATE, state: 0)
  }

  /// Sets the memory object's purgeable state and returns its previous
  /// state, exactly as XNU reports it. Setting `.empty` is the deterministic
  /// discard: bytes already thrown away or discarded by that transition read
  /// as zero. A previous state of `.empty` is the memory-loss report.
  @discardableResult
  public borrowing func setPurgeState(_ state: HostMemoryPurgeState) throws -> HostMemoryPurgeState {
    try purgeControl(VM_PURGABLE_SET_STATE, state: state.rawValue)
  }

  private borrowing func purgeControl(
    _ operation: vm_purgable_t, state: Int32
  ) throws -> HostMemoryPurgeState {
    var state = state
    let result = mach_vm_purgable_control(mach_task_self_, address, operation, &state)
    guard result == KERN_SUCCESS else { throw HostError("memory purge control", code: result) }
    guard let parsed = HostMemoryPurgeState(rawValue: state & VM_PURGABLE_STATE_MASK) else {
      throw HostError("memory purge state", code: KERN_FAILURE)
    }
    return parsed
  }

  /// Changes the whole mapping's current protection within the memory
  /// object's maximum access.
  public borrowing func protect(_ access: HostMemoryAccess) throws {
    guard access.isValid, access.isSubset(of: maximumAccess) else {
      throw HostError("memory protect", code: KERN_INVALID_ARGUMENT)
    }
    let result = mach_vm_protect(mach_task_self_, address, mach_vm_size_t(bytes), 0, access.vmProtection)
    guard result == KERN_SUCCESS else { throw HostError("mach_vm_protect", code: result) }
  }

  /// Replaces the mapping with inaccessible reserved address space. The
  /// reservation stays behind for a later fixed overwriting mapping; this
  /// owner no longer deallocates the range.
  public mutating func unmapPreservingReservation() throws {
    var fixed = address
    let result = mach_vm_map(mach_task_self_, &fixed, mach_vm_size_t(bytes), 0,
      VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, 0, 0, 0, VM_PROT_NONE, VM_PROT_NONE, VM_INHERIT_NONE)
    guard result == KERN_SUCCESS, fixed == address else {
      throw HostError("memory unmap", code: result == KERN_SUCCESS ? KERN_FAILURE : result)
    }
    deallocateOnDestroy = false
  }

  deinit {
    if deallocateOnDestroy {
      _ = mach_vm_deallocate(mach_task_self_, address, mach_vm_size_t(bytes))
    }
  }
}
#elseif os(Linux)
import Glibc

/// Access a host memory object permits or a mapping of it has. Mach memory
/// entries do not exist on Linux; construction of `HostMemory` fails closed.
public struct HostMemoryAccess: OptionSet, Sendable {
  public let rawValue: Int32
  public init(rawValue: Int32) { self.rawValue = rawValue }
  public static let read = HostMemoryAccess(rawValue: 1)
  public static let write = HostMemoryAccess(rawValue: 2)
  public static let execute = HostMemoryAccess(rawValue: 4)

  public var isValid: Bool {
    isSubset(of: [.read, .write, .execute]) && !isSuperset(of: [.write, .execute])
  }
}

public enum HostMemoryPlacement: Sendable {
  case anywhere
  case fixed(address: UInt64, overwrite: Bool)
}

public enum HostMemoryCapture: Sendable {
  case shared, copy
}

/// The user-visible state of a purgeable memory object. Mach purgeable
/// objects do not exist on Linux; control fails closed there.
public enum HostMemoryPurgeState: Int32, Sendable {
  case nonvolatile = 0, volatile = 1, empty = 2
}

/// Mach memory entries are not portable kernel authority on Linux.
public struct HostMemory: ~Copyable, Sendable {
  public let rawName: UInt32
  public let bytes: UInt64
  public let maximumAccess: HostMemoryAccess

  public init(adoptingEntry rawName: UInt32, bytes: UInt64, maximumAccess: HostMemoryAccess) throws {
    throw HostError("memory entry adoption unsupported", code: ENOSYS)
  }

  public static func anonymous(
    bytes: UInt64, maximumAccess access: HostMemoryAccess = [.read, .write],
    purgeable: Bool = false
  ) throws -> HostMemory {
    throw HostError("memory entry unsupported", code: ENOSYS)
  }

  public static func capture(
    address: UInt64, bytes: UInt64, access: HostMemoryAccess, mode: HostMemoryCapture
  ) throws -> HostMemory {
    throw HostError("memory capture unsupported", code: ENOSYS)
  }

  public static func sealedImage(contents: UnsafeRawBufferPointer) throws -> HostMemory {
    throw HostError("sealed image unsupported", code: ENOSYS)
  }

  public static func sealedImage(bytes memoryBytes: UInt64, contents: UnsafeRawBufferPointer) throws -> HostMemory {
    throw HostError("sealed image unsupported", code: ENOSYS)
  }

  public borrowing func subentry(
    offset: UInt64 = 0, bytes requestedBytes: UInt64? = nil,
    maximumAccess access: HostMemoryAccess
  ) throws -> HostMemory {
    throw HostError("memory subentry unsupported", code: ENOSYS)
  }

  public borrowing func clone() throws -> HostMemory {
    throw HostError("memory entry clone unsupported", code: ENOSYS)
  }

  public borrowing func map(
    offset: UInt64 = 0, bytes requestedBytes: UInt64? = nil,
    access: HostMemoryAccess = [.read, .write], copy: Bool = false,
    placement: HostMemoryPlacement = .anywhere
  ) throws -> HostMemoryMapping {
    throw HostError("memory map unsupported", code: ENOSYS)
  }
}

public struct HostMemoryMapping: ~Copyable, Sendable {
  public let address: UInt64
  public let bytes: UInt64
  public let maximumAccess: HostMemoryAccess
  public var buffer: UnsafeMutableRawBufferPointer { UnsafeMutableRawBufferPointer(start: nil, count: 0) }
  public borrowing func purgeState() throws -> HostMemoryPurgeState {
    throw HostError("memory purge state unsupported", code: ENOSYS)
  }
  public borrowing func setPurgeState(_ state: HostMemoryPurgeState) throws -> HostMemoryPurgeState {
    throw HostError("memory purge control unsupported", code: ENOSYS)
  }
  public borrowing func protect(_ access: HostMemoryAccess) throws {
    throw HostError("memory protect unsupported", code: ENOSYS)
  }
  public mutating func unmapPreservingReservation() throws {
    throw HostError("memory unmap unsupported", code: ENOSYS)
  }
}
#endif
