#if os(Linux)
import Dispatch
import Foundation
import Glibc
import TarwinTaskTransport

public let hostedPageSize: UInt64 = 1 << 14

public struct HostedProtection: OptionSet, Sendable {
  public let rawValue: Int32
  public init(rawValue: Int32) { self.rawValue = rawValue }

  // These are the Mach protection bits used by the cross-platform task wire.
  public static let read = Self(rawValue: 1)
  public static let write = Self(rawValue: 2)
  public static let execute = Self(rawValue: 4)

  public var isValid: Bool {
    let known: Self = [.read, .write, .execute]
    return isSubset(of: known) && !isSuperset(of: [.write, .execute])
  }
}

public enum HostedMemoryError: Error, Equatable {
  case unsupportedHost
  case invalidRange
  case invalidProtection
  case rollbackFailed
  case snapshotUnavailable
  case protectUnavailable
  case unreadableForkRange
  case liveMemoryUnavailable
  case pinned
  case notPurgeable
  case posix(Int32)
  case mach(kern_return_t)
}

func checkMach(_ code: kern_return_t) throws {
  guard code == KERN_SUCCESS else { throw HostedMemoryError.mach(code) }
}

public enum HostedPurgeState: Equatable, Sendable {
  case nonvolatile, volatile, empty
}

/// A Linux memory entry is a local test backing store, not a transferable
/// kernel capability. `port` is always zero because Mach memory-entry rights
/// do not exist here; remote task commands remain fail-closed in transport.
public final class HostedMemoryEntry {
  final class Identity {
    let base: UInt64
    let size: UInt64
    let owned: Bool
    var purgeable: HostedPurgeableState?

    init(size: UInt64, protection: HostedProtection) throws {
      var prot: Int32 = 0
      if protection.contains(.read) { prot |= PROT_READ }
      if protection.contains(.write) { prot |= PROT_WRITE }
      if protection.contains(.execute) { prot |= PROT_EXEC }
      let pointer = mmap(nil, Int(size), prot, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0)
      guard pointer != MAP_FAILED, let pointer else { throw HostedMemoryError.posix(errno) }
      base = UInt64(UInt(bitPattern: pointer))
      self.size = size
      owned = true
    }

    init(executableSize size: UInt64, bytes: UnsafeRawBufferPointer) throws {
      var prot = PROT_READ | PROT_WRITE
      let pointer = mmap(nil, Int(size), prot, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0)
      guard pointer != MAP_FAILED, let pointer else { throw HostedMemoryError.posix(errno) }
      if let source = bytes.baseAddress, !bytes.isEmpty {
        pointer.copyMemory(from: source, byteCount: bytes.count)
      }
      prot = PROT_READ | PROT_EXEC
      guard mprotect(pointer, Int(size), prot) == 0 else {
        let code = errno
        munmap(pointer, Int(size))
        throw HostedMemoryError.posix(code)
      }
      base = UInt64(UInt(bitPattern: pointer))
      self.size = size
      owned = true
    }

    init(placeheldSize size: UInt64) {
      base = 0
      self.size = size
      owned = false
    }

    deinit {
      if owned, base != 0 {
        munmap(UnsafeMutableRawPointer(bitPattern: UInt(base)), Int(size))
      }
    }
  }

  public let port: mach_port_t = 0
  public let size: UInt64
  public let protection: HostedProtection
  private let object: Identity
  let objectOffset: UInt64
  var objectID: ObjectIdentifier { ObjectIdentifier(object) }
  var purgeable: HostedPurgeableState? { object.purgeable }

  private init(size: UInt64, protection: HostedProtection, object: Identity, objectOffset: UInt64) {
    self.size = size
    self.protection = protection
    self.object = object
    self.objectOffset = objectOffset
  }

  /// Anonymous zero-filled backing of at least `size` bytes. Positive
  /// partial-page requests round up to whole hosted pages; the entry's size is
  /// that rounded page extent, whose bytes are all initially zero. Zero,
  /// requests whose rounding overflows, and requests whose rounded extent
  /// exceeds the host's signed byte indexing remain invalid.
  public static func anonymous(size: UInt64, purgeable: Bool = false) throws -> HostedMemoryEntry {
    guard let rounded = hostedAnonymousMemorySize(size) else { throw HostedMemoryError.invalidRange }
    let rw: HostedProtection = [.read, .write]
    let object = try Identity(size: rounded, protection: rw)
    let entry = HostedMemoryEntry(size: rounded, protection: rw, object: object, objectOffset: 0)
    if purgeable {
      entry.object.purgeable = try HostedPurgeableState(mapping: entry.mapLocally(protection: rw))
    }
    return entry
  }

  public func restricted(to protection: HostedProtection) throws -> HostedMemoryEntry {
    try restricted(to: protection, offset: 0, size: size)
  }

  public func restricted(to protection: HostedProtection, offset: UInt64, size: UInt64) throws -> HostedMemoryEntry {
    guard offset % hostedPageSize == 0, offset <= self.size, size != 0,
      size % hostedPageSize == 0, size <= self.size - offset
    else {
      throw HostedMemoryError.invalidRange
    }
    guard protection.isValid, !protection.isEmpty, protection.isSubset(of: self.protection) else {
      throw HostedMemoryError.invalidProtection
    }
    if protection == self.protection && offset == 0 && size == self.size { return self }
    return HostedMemoryEntry(
      size: size, protection: protection, object: object, objectOffset: objectOffset + offset)
  }

  public static func sealedCode(size: UInt64, verifiedBytes: UnsafeRawBufferPointer) throws -> HostedMemoryEntry {
    guard size > 0, size % hostedPageSize == 0, size <= UInt64(Int.max),
      !verifiedBytes.isEmpty, verifiedBytes.count <= Int(size)
    else { throw HostedMemoryError.invalidRange }
    let object = try Identity(executableSize: size, bytes: verifiedBytes)
    return HostedMemoryEntry(size: size, protection: [.read, .execute], object: object, objectOffset: 0)
  }

  public func privateCopy() throws -> HostedMemoryEntry {
    let copy = try Self.anonymous(size: size)
    let source = object.base + objectOffset
    copy.withWritableBytes { destination in
      if let target = destination.baseAddress,
        let sourcePointer = UnsafeRawPointer(bitPattern: UInt(source))
      {
        memcpy(target, sourcePointer, Int(size))
      }
    }
    guard protection != [.read, .write] else { return copy }
    return try copy.restricted(to: protection)
  }

  static func adoptSnapshot(port: mach_port_t, size: UInt64) -> HostedMemoryEntry {
    HostedMemoryEntry(
      size: size, protection: [.read, .write], object: Identity(placeheldSize: size), objectOffset: 0)
  }

  public func mapLocally(protection: HostedProtection, copy: Bool = false) throws -> HostedLocalMapping {
    guard protection.isValid, protection.isSubset(of: self.protection) else {
      throw HostedMemoryError.invalidProtection
    }
    if copy {
      guard size <= UInt64(Int.max) else { throw HostedMemoryError.invalidRange }
      let pointer = mmap(nil, Int(size), PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0)
      guard pointer != MAP_FAILED, let pointer else { throw HostedMemoryError.posix(errno) }
      if object.base != 0,
        let sourcePointer = UnsafeRawPointer(bitPattern: UInt(object.base + objectOffset))
      {
        memcpy(pointer, sourcePointer, Int(size))
      }
      return HostedLocalMapping(
        address: UInt64(UInt(bitPattern: pointer)), size: size, protection: protection,
        ownedMapping: true, owner: nil)
    }
    guard object.base != 0 else { throw HostedMemoryError.snapshotUnavailable }
    return HostedLocalMapping(
      address: object.base + objectOffset, size: size, protection: protection,
      ownedMapping: false, owner: self)
  }

  fileprivate func withWritableBytes(_ body: (UnsafeMutableRawBufferPointer) -> Void) {
    guard let base = UnsafeMutableRawPointer(bitPattern: UInt(object.base + objectOffset)) else { return }
    body(UnsafeMutableRawBufferPointer(start: base, count: Int(size)))
  }
}

public final class HostedLocalMapping {
  public let address: UInt64
  public let size: UInt64
  public let protection: HostedProtection
  private let ownedMapping: Bool
  private let owner: HostedMemoryEntry?

  fileprivate init(
    address: UInt64, size: UInt64, protection: HostedProtection, ownedMapping: Bool,
    owner: HostedMemoryEntry?
  ) {
    self.address = address
    self.size = size
    self.protection = protection
    self.ownedMapping = ownedMapping
    self.owner = owner
  }

  deinit {
    if ownedMapping, let pointer = UnsafeMutableRawPointer(bitPattern: UInt(address)) {
      munmap(pointer, Int(size))
    }
  }

  public func write(_ bytes: UnsafeRawBufferPointer, offset: UInt64 = 0) throws {
    guard protection.contains(.write) else { throw HostedMemoryError.invalidProtection }
    guard offset <= size, UInt64(bytes.count) <= size - offset else {
      throw HostedMemoryError.invalidRange
    }
    guard let source = bytes.baseAddress, !bytes.isEmpty else { return }
    UnsafeMutableRawPointer(bitPattern: UInt(address + offset))!.copyMemory(
      from: source, byteCount: bytes.count)
  }
}

public final class HostedPurgeableMemory {
  public let entry: HostedMemoryEntry
  private let backing: HostedPurgeableState

  public init(size: UInt64) throws {
    entry = try .anonymous(size: size, purgeable: true)
    guard let backing = entry.purgeable else { throw HostedMemoryError.notPurgeable }
    self.backing = backing
  }
  public func state() throws -> HostedPurgeState { try backing.state() }
  @discardableResult public func makeVolatile() throws -> HostedPurgeState { try backing.makeVolatile() }
  public func makeNonvolatile() throws -> Bool { try backing.makeNonvolatile() }
  @discardableResult public func discardIfVolatile() throws -> Bool { try backing.discardIfVolatile() }
}

final class HostedPurgeableState {
  private let mapping: HostedLocalMapping
  private let lock = NSLock()
  private var current: HostedPurgeState = .nonvolatile
  private var volatileSince: UInt64?
  private var pinCount = 0
  private var restoreAfterPin: HostedPurgeState?

  init(mapping: HostedLocalMapping) { self.mapping = mapping }

  func state() throws -> HostedPurgeState { lock.withLock { current } }

  func makeVolatile() throws -> HostedPurgeState {
    try lock.withLock {
      guard pinCount == 0 else { throw HostedMemoryError.pinned }
      let previous = current
      if current != .empty {
        current = .volatile
        if previous == .nonvolatile { volatileSince = DispatchTime.now().uptimeNanoseconds }
      }
      return previous
    }
  }

  func makeNonvolatile() throws -> Bool {
    lock.withLock {
      if pinCount > 0 {
        let kept = restoreAfterPin != .empty
        restoreAfterPin = nil
        volatileSince = nil
        return kept
      }
      let kept = current != .empty
      if current != .empty { current = .nonvolatile }
      volatileSince = nil
      return kept
    }
  }

  func candidate() throws -> HostedReclaimCandidate? {
    lock.withLock {
      guard pinCount == 0, let since = volatileSince, current == .volatile else { return nil }
      return HostedReclaimCandidate(since: since) { [weak self] in
        try self?.discardIfVolatile(since: since) ?? false
      }
    }
  }

  func discardIfVolatile(since: UInt64? = nil) throws -> Bool {
    lock.withLock {
      guard pinCount == 0 else { return false }
      if let since, since != volatileSince { return false }
      guard current == .volatile else { return false }
      let pointer = UnsafeMutableRawPointer(bitPattern: UInt(mapping.address))
      if let pointer { madvise(pointer, Int(mapping.size), MADV_DONTNEED) }
      current = .empty
      volatileSince = nil
      return true
    }
  }

  func pin(writing: Bool) throws {
    lock.withLock {
      if pinCount == 0 { restoreAfterPin = current }
      if writing, restoreAfterPin == .empty { restoreAfterPin = .volatile }
      if current != .empty { current = .nonvolatile }
      pinCount += 1
    }
  }

  func unpin() {
    lock.withLock {
      pinCount -= 1
      guard pinCount == 0 else { return }
      defer { restoreAfterPin = nil }
      if restoreAfterPin == .volatile {
        current = .volatile
        if volatileSince == nil { volatileSince = DispatchTime.now().uptimeNanoseconds }
      } else if restoreAfterPin == .empty {
        current = .empty
      }
    }
  }
}
#endif
