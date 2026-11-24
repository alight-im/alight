#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import KCore

/// What a CPU's protection-key register allows the kernel to do with the
/// pages under one key.
public enum HostedKeyRights: UInt8, Equatable, Sendable {
  case readWrite = 0
  /// Loads only: the state protected data is kept in.
  case readOnly = 2
  /// Neither loads nor stores.
  case none = 3
}

/// The value of one CPU's protection-key register (sections 25.2 and
/// 25.2.1: the supervisor protection keys of x64, the permission overlay
/// of AArch64): the rights of each key, on this CPU only. No translation
/// changes when it is loaded, so nothing is invalidated and no other CPU
/// is affected.
public struct HostedKeyRegister: Equatable, Sendable {
  /// Two bits a key, from key zero up, holding a `HostedKeyRights`.
  public private(set) var rawValue: UInt64

  /// Every key readable and writable: what a CPU holds when it comes
  /// online or comes back from an idle state that lost its context.
  public static var open: HostedKeyRegister { HostedKeyRegister(rawValue: 0) }

  /// The most keys a machine can have.
  public static var maximumKeyCount: Int { 16 }

  init(rawValue: UInt64) { self.rawValue = rawValue }

  /// The rights of `key`; `.readWrite` for a key outside the register.
  public func rights(of key: Int) -> HostedKeyRights {
    guard key >= 0, key < Self.maximumKeyCount else { return .readWrite }
    let bits = UInt8(truncatingIfNeeded: rawValue >> UInt64(key * 2)) & 3
    // One of the two bits alone refusing loads is no state hardware
    // defines apart from refusing both.
    return HostedKeyRights(rawValue: bits) ?? .none
  }

  /// Sets the rights of `key`. False, with nothing changed, for a key
  /// outside the register.
  @discardableResult
  public mutating func set(_ rights: HostedKeyRights, of key: Int) -> Bool {
    guard key >= 0, key < Self.maximumKeyCount else { return false }
    let shift = UInt64(key * 2)
    rawValue = rawValue & ~(UInt64(3) << shift) | UInt64(rights.rawValue) << shift
    return true
  }

  /// This register with the rights of `key` changed.
  public func setting(_ rights: HostedKeyRights, of key: Int) -> HostedKeyRegister {
    var copy = self
    copy.set(rights, of: key)
    return copy
  }
}

/// An access the calling CPU's protection-key register refused: on
/// hardware, a permission fault taken by the kernel.
public struct HostedKeyFault: Equatable, Sendable {
  public let key: Int
  /// Offset of the access in its `HostedKeyedMemory`.
  public let offset: Int
  public let write: Bool
}

/// The machine's protection keys: how many the hardware has, and what it
/// has refused.
final class HostedKeyState: Sendable {
  /// Zero on a machine without protection keys.
  let count = KernelAtomicUInt32(0)
  let faults = KernelAtomicUInt64(0)
}

/// A CPU's protection-key register and the last access it refused. Owner
/// state of the CPU.
struct HostedCPUKeyState {
  var register = HostedKeyRegister.open
  var fault: HostedKeyFault?
}

extension HostedMachine {
  /// Gives the machine `count` protection keys, key zero among them.
  /// False, with nothing changed, when the machine already has keys or
  /// `count` is not between 2 and `HostedKeyRegister.maximumKeyCount`. A
  /// machine never given any has none, as hardware without the feature:
  /// its kernel uses the per-CPU alias (`HostedProtectedMemory`).
  @discardableResult
  public func installProtectionKeys(count: Int) -> Bool {
    guard count >= 2, count <= HostedKeyRegister.maximumKeyCount else { return false }
    return protectionKeys.count.compareExchangeSeqCst(expected: 0, desired: UInt32(count)).exchanged
  }

  /// How many protection keys the machine has; zero when it has none.
  public var protectionKeyCount: Int { Int(protectionKeys.count.loadAcquire()) }

  /// The calling CPU's protection-key register. Nil when the caller
  /// executes for no CPU or the machine has no keys.
  public var protectionKeyRegister: HostedKeyRegister? {
    guard protectionKeyCount != 0, let cpu = current() else { return nil }
    return cpu.keys.register
  }

  /// Loads the calling CPU's protection-key register, at once and on this
  /// CPU only. False, with the register unchanged, when the caller
  /// executes for no CPU, the machine has no keys, the value restricts a
  /// key the machine does not have, or it restricts key zero: that key
  /// guards all other kernel memory, and a kernel that closed it could
  /// not run its next instruction.
  @discardableResult
  public func loadProtectionKeyRegister(_ value: HostedKeyRegister) -> Bool {
    let count = protectionKeyCount
    guard count != 0, let cpu = current(), value.rawValue & 3 == 0,
      count == HostedKeyRegister.maximumKeyCount || value.rawValue >> UInt64(count * 2) == 0
    else { return false }
    cpu.keys.register = value
    return true
  }

  /// Accesses to keyed memory that a CPU's register refused, on every CPU
  /// since the machine was made.
  public var protectionKeyFaultCount: UInt64 { protectionKeys.faults.loadAcquire() }

  /// The last access the calling CPU's register refused, once.
  public func takeProtectionKeyFault() -> HostedKeyFault? {
    guard let cpu = current() else { return nil }
    defer { cpu.keys.fault = nil }
    return cpu.keys.fault
  }

  func keyFault(on cpu: HostedCPU, key: Int, offset: Int, write: Bool) {
    cpu.keys.fault = HostedKeyFault(key: key, offset: offset, write: write)
    _ = protectionKeys.faults.wrappingAddRelease(1)
  }
}

/// Kernel pages mapped once, under a protection key (section 25.2: "with
/// FEAT_S1POE permission overlays where present", "with PKS where
/// present"). What a CPU may do with them is what its own register says
/// for the key at that moment: a store goes through only on a CPU whose
/// register has the key open for writes, and is a fault everywhere else,
/// including on another CPU while this one has it open.
///
/// Unlike the per-CPU alias, an open key opens every page under it, not
/// one. The kernel side of a write is still the gated writer's: mask
/// interrupts, open the key (`HostedProtectionKey.openWrites`), store,
/// close it, restore.
///
/// `base` is a host view that is always read-only, so a store that does
/// not go through `store` is a host fault whatever any register holds.
public final class HostedKeyedMemory: @unchecked Sendable {
  public let machine: HostedMachine
  public let key: Int
  /// The read-only view. Valid while this object lives.
  public let base: UnsafeRawPointer
  public let byteCount: Int
  public let pageBytes: Int
  /// The same pages, writable: what a store reaches once the calling
  /// CPU's register allows it. Never handed out.
  private let writable: UnsafeMutableRawPointer

  /// `pageCount` zeroed pages under `key`. Nil when the machine does not
  /// have that key, for key zero (which guards ordinary kernel memory and
  /// is never closed), or when the host cannot provide the pages.
  public init?(machine: HostedMachine, pageCount: Int, key: Int) {
    let page = hostPageBytes()
    guard key > 0, key < machine.protectionKeyCount, pageCount > 0, pageCount <= Int.max / page
    else { return nil }
    let bytes = pageCount * page
    guard let descriptor = hostSharedMemory(bytes: bytes) else { return nil }
    // The mappings keep the memory; the descriptor is not needed after.
    defer { close(descriptor) }
    guard let view = hostMapShared(descriptor, at: nil, offset: 0, bytes: bytes, writable: false)
    else { return nil }
    guard let store = hostMapShared(descriptor, at: nil, offset: 0, bytes: bytes, writable: true)
    else {
      hostReleasePages(view, bytes: bytes)
      return nil
    }
    self.machine = machine
    self.key = key
    base = UnsafeRawPointer(view)
    writable = store
    byteCount = bytes
    pageBytes = page
  }

  deinit {
    // Invariant: both are this object's own mappings of `byteCount` bytes.
    hostReleasePages(UnsafeMutableRawPointer(mutating: base), bytes: byteCount)
    hostReleasePages(writable, bytes: byteCount)
  }

  /// Stores `bytes` at `offset` as the calling CPU. False, with nothing
  /// written, when the caller executes for no CPU of the machine or the
  /// range is not inside this memory; false and a protection-key fault
  /// when the CPU's register does not have the key open for writes.
  public func store(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Bool {
    guard let cpu = machine.current(), offset >= 0, bytes.count <= byteCount,
      offset <= byteCount - bytes.count
    else { return false }
    guard cpu.keys.register.rights(of: key) == .readWrite else {
      machine.keyFault(on: cpu, key: key, offset: offset, write: true)
      return false
    }
    // Invariant: the range lies inside the writable view.
    if let source = bytes.baseAddress, bytes.count > 0 {
      (writable + offset).copyMemory(from: source, byteCount: bytes.count)
    }
    return true
  }

  /// Stores one word at `offset` as the calling CPU.
  public func storeWord(_ value: UInt64, at offset: Int) -> Bool {
    var value = value
    return withUnsafeBytes(of: &value) { store($0, at: offset) }
  }

  /// The word at `offset`. On a CPU whose register refuses loads for the
  /// key this is nil and a protection-key fault; a thread that executes
  /// for no CPU (a test looking at the memory) has no register and reads.
  public func loadWord(at offset: Int) -> UInt64? {
    guard offset >= 0, offset <= byteCount - MemoryLayout<UInt64>.size else { return nil }
    if let cpu = machine.current(), cpu.keys.register.rights(of: key) == .none {
      machine.keyFault(on: cpu, key: key, offset: offset, write: false)
      return nil
    }
    // Invariant: the range lies inside the read-only view.
    return base.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
  }
}

/// One protection key as the gated writer's port drives it: the members
/// of `ProtectionKeyHardware` in tarwin-security, so the conformance there
/// is an empty extension and `KeyedProtectedMemoryPort`'s open and close
/// are these.
public struct HostedProtectionKey: Sendable {
  public let machine: HostedMachine
  public let key: Int

  /// Nil unless `key` is one the machine has and is not key zero.
  public init?(machine: HostedMachine, key: Int) {
    guard key > 0, key < machine.protectionKeyCount else { return nil }
    self.machine = machine
    self.key = key
  }

  public var cpuCount: Int { machine.cpuCount }
  public func currentCPU() -> Int? { machine.currentCPU }
  public func maskInterrupts() -> UInt64 { machine.maskInterrupts() }
  public func restoreInterrupts(_ state: UInt64) { machine.restoreInterrupts(state) }
  public func spinPause() { hostedSpinPause() }

  /// `value` with this key's pages readable and not writable: what a CPU
  /// loads before it first reads protected data, and again after an idle
  /// state that lost its context.
  public func closedKeys(_ value: HostedKeyRegister) -> HostedKeyRegister {
    value.setting(.readOnly, of: key)
  }

  /// Lets the calling CPU, and no other, write the pages under the key.
  /// False, with writes still refused, when the caller executes for no CPU.
  public func openWrites() -> Bool {
    guard let value = machine.protectionKeyRegister else { return false }
    return machine.loadProtectionKeyRegister(value.setting(.readWrite, of: key))
  }

  /// Refuses the calling CPU's writes to the pages under the key again.
  public func closeWrites() -> Bool {
    guard let value = machine.protectionKeyRegister else { return false }
    return machine.loadProtectionKeyRegister(closedKeys(value))
  }

  /// Whether the calling CPU can write the pages under the key now: what
  /// a handler asserts is false to prove nothing interrupted an open key.
  public var writesOpen: Bool { machine.protectionKeyRegister?.rights(of: key) == .readWrite }
}
