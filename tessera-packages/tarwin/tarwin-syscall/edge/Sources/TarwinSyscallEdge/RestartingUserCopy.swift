import TarwinABI
import TarwinSyscall

public enum UserCopyAccess: UInt8, Sendable {
  case read = 0
  case write = 1
}

/// The memory manager's synchronous fault-resolution boundary for a
/// restartable user copy. Returning true means the access may be retried at
/// once because the faulting page now has the requested user permissions (or
/// an exactly ordered equivalent). Returning false is the unresolved fault
/// that section 10.3 surfaces as InvalidArgument. Implementations must not
/// report success without making the retry able to observe the resolution.
public protocol UserCopyFaultResolver {
  func resolveUserCopyFault(at address: UInt64, access: UserCopyAccess) -> Bool
}

/// A user-copy primitive with the restart edge made explicit. The wrapped
/// architecture primitive still performs the fast unprivileged copy. When it
/// reports a fault, this adapter resolves the fault and re-executes the same
/// logical access rather than treating a resolvable demand fault as malformed
/// input. A bulk copy that faults falls back to byte-granular restart so the
/// resolver receives the exact first byte that cannot be accessed; rewriting
/// or rereading an already copied prefix is idempotent because the bytes come
/// from the same source span.
///
/// There is no arbitrary retry count. A correct resolver either resolves the
/// fault or eventually answers false; a bounded count would turn a valid but
/// heavily racing mapping into InvalidArgument, while a resolver that lies
/// about resolution is already a memory-manager correctness failure.
public struct RestartingUserCopy<Primitive: UserCopyPrimitive, Resolver: UserCopyFaultResolver>:
  UserCopyPrimitive
{
  public let primitive: Primitive
  public let resolver: Resolver
  public let userRange: Range<UInt64>

  public init(primitive: Primitive, resolver: Resolver, userRange: Range<UInt64>) {
    self.primitive = primitive
    self.resolver = resolver
    self.userRange = userRange
  }

  private func inRange(_ address: UInt64, count: UInt64) -> Bool {
    userBufferInRange(
      address, count, userRange.lowerBound, userRange.upperBound)
  }

  private func restartingLoadByte(from address: UInt64) -> UInt8? {
    while true {
      if let value = primitive.loadUserByte(from: address) { return value }
      guard resolver.resolveUserCopyFault(at: address, access: .read) else { return nil }
    }
  }

  private func restartingStoreByte(_ value: UInt8, to address: UInt64) -> Bool {
    while true {
      if primitive.storeUserByte(value, to: address) { return true }
      guard resolver.resolveUserCopyFault(at: address, access: .write) else { return false }
    }
  }

  public func loadUserByte(from address: UInt64) -> UInt8? {
    guard inRange(address, count: 1) else { return nil }
    return restartingLoadByte(from: address)
  }

  public func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    guard inRange(address, count: 1) else { return false }
    return restartingStoreByte(value, to: address)
  }

  public func loadUserWord(from address: UInt64) -> UInt64? {
    guard inRange(address, count: 8) else { return nil }
    if let word = primitive.loadUserWord(from: address) { return word }
    // A wide access can cross a page boundary. Re-read byte by byte after a
    // fault so the resolver is told the first byte that actually faults.
    var word: UInt64 = 0
    for offset in 0..<8 {
      guard let byte = restartingLoadByte(from: address &+ UInt64(offset)) else { return nil }
      word |= UInt64(byte) << UInt64(offset * 8)
    }
    return word
  }

  public func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
    guard inRange(address, count: 8) else { return false }
    if primitive.storeUserWord(value, to: address) { return true }
    for offset in 0..<8 {
      guard restartingStoreByte(
        UInt8(truncatingIfNeeded: value >> UInt64(offset * 8)), to: address &+ UInt64(offset))
      else { return false }
    }
    return true
  }

  // Invariant: `destination` is the caller's kernel storage, handed on
  // unchanged to the architecture primitive. The fallback indexes only that
  // buffer's own indices; user integers are never made into pointers.
  public func loadUserBytes(
    from address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard inRange(address, count: UInt64(destination.count)) else { return false }
    guard destination.count != 0 else { return true }
    if unsafe primitive.loadUserBytes(from: address, into: destination) { return true }
    for index in destination.indices {
      guard let byte = restartingLoadByte(from: address &+ UInt64(index)) else { return false }
      unsafe destination[index] = byte
    }
    return true
  }

  // Invariant: `source` is the caller's kernel storage, handed on unchanged
  // to the architecture primitive. The fallback indexes only that buffer's
  // own indices; user integers are never made into pointers.
  public func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    guard inRange(address, count: UInt64(source.count)) else { return false }
    guard source.count != 0 else { return true }
    if unsafe primitive.storeUserBytes(source, to: address) { return true }
    for index in source.indices {
      guard restartingStoreByte(unsafe source[index], to: address &+ UInt64(index))
      else { return false }
    }
    return true
  }
}
