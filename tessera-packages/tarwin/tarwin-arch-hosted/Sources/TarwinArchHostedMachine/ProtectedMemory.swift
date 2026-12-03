#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import KCore

/// The machine's per-CPU alias windows (section 25.2.1): one page of address
/// space per CPU, inaccessible except while that CPU's alias is open.
final class HostedProtectedState: @unchecked Sendable {
  private let lock = HostMonitor()
  /// The windows' base address once reserved; zero before.
  private let base = KernelAtomicUInt64(0)
  private var bytes = 0

  /// The window of CPU `index`, reserving every CPU's on first use. The
  /// reservation is address space only and is never moved, so after the
  /// first call this is one load.
  func window(cpu index: Int, of count: Int) -> UnsafeMutableRawPointer? {
    let page = hostPageBytes()
    var address = base.loadAcquire()
    if address == 0 {
      lock.lock()
      address = base.loadAcquire()
      if address == 0, let reserved = hostReservePages(bytes: count * page) {
        bytes = count * page
        address = UInt64(UInt(bitPattern: reserved))
        base.storeRelease(address)
      }
      lock.unlock()
    }
    guard address != 0 else { return nil }
    // Invariant: the reservation spans `count` pages and `index < count`.
    return UnsafeMutableRawPointer(bitPattern: UInt(address) + UInt(index * page))
  }

  deinit {
    let address = base.loadAcquire()
    // Invariant: nothing else unmaps the reservation, and no CPU thread
    // outlives the machine that owns it.
    if address != 0, let pointer = UnsafeMutableRawPointer(bitPattern: UInt(address)) {
      hostReleasePages(pointer, bytes: bytes)
    }
  }
}

/// Protected kernel data (section 25.2): whole host pages the kernel sees
/// read-only for their entire life. Nothing can store through `base`; a
/// stray kernel write there is a host fault, as it is a permission fault
/// on hardware. The only way to change the bytes is the calling CPU's
/// writable alias (section 25.2.1), which is one page wide, exists only
/// between `openAlias` and `closeAlias`, and can only be opened while
/// ordinary interrupts are masked on that CPU.
///
/// These are the architecture's three pieces of the gated writer
/// (`GatedWriter.write` in tarwin-security): the machine's interrupt mask,
/// `openAlias`, `store` and `closeAlias`. Validation of what is written
/// belongs to the writer, not to the port.
public final class HostedProtectedMemory: @unchecked Sendable {
  public let machine: HostedMachine
  /// The read-only view. Valid while this object lives.
  public let base: UnsafeRawPointer
  public let byteCount: Int
  public let pageBytes: Int
  private let descriptor: Int32

  /// `pageCount` zeroed protected pages. Nil when the host cannot provide
  /// them.
  public init?(machine: HostedMachine, pageCount: Int) {
    let page = hostPageBytes()
    guard pageCount > 0, pageCount <= Int.max / page else { return nil }
    let bytes = pageCount * page
    guard let descriptor = hostSharedMemory(bytes: bytes) else { return nil }
    guard let view = hostMapShared(descriptor, at: nil, offset: 0, bytes: bytes, writable: false)
    else {
      close(descriptor)
      return nil
    }
    self.machine = machine
    self.descriptor = descriptor
    base = UnsafeRawPointer(view)
    byteCount = bytes
    pageBytes = page
  }

  deinit {
    // Invariant: `base` is this object's own mapping of `byteCount` bytes;
    // a CPU with an alias open onto it holds a reference, so none is open.
    hostReleasePages(UnsafeMutableRawPointer(mutating: base), bytes: byteCount)
    close(descriptor)
  }

  /// Opens the calling CPU's writable alias onto the page that holds
  /// `offset` and returns that page's writable address. Nil, with nothing
  /// opened, unless the calling thread executes for a CPU of the machine,
  /// ordinary interrupts are masked on it, the CPU has no alias open and
  /// `offset` lies inside this memory.
  public func openAlias(containing offset: Int) -> UnsafeMutableRawPointer? {
    guard offset >= 0, offset < byteCount, let cpu = machine.current(), cpu.mask != 0,
      cpu.protectedAlias == nil,
      let window = machine.protected.window(cpu: cpu.index, of: machine.cpuCount)
    else { return nil }
    let page = offset / pageBytes
    guard
      hostMapShared(descriptor, at: window, offset: page * pageBytes, bytes: pageBytes, writable: true)
        != nil
    else { return nil }
    cpu.protectedAlias = HostedOpenAlias(memory: self, page: page, window: window)
    return window
  }

  /// Stores `bytes` at `offset` through the calling CPU's open alias.
  /// False, with nothing written, unless that alias is open onto the one
  /// page of this memory that holds the whole range.
  public func store(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> Bool {
    guard let cpu = machine.current(), let alias = cpu.protectedAlias, alias.memory === self,
      offset >= 0, bytes.count <= pageBytes, offset / pageBytes == alias.page
    else { return false }
    let within = offset % pageBytes
    guard within <= pageBytes - bytes.count else { return false }
    // Invariant: the alias page is mapped writable on this CPU until
    // `closeAlias`, and `within + bytes.count` does not pass its end.
    if let source = bytes.baseAddress, bytes.count > 0 {
      (alias.window + within).copyMemory(from: source, byteCount: bytes.count)
    }
    return true
  }

  /// Stores one word at `offset` through the calling CPU's open alias.
  public func storeWord(_ value: UInt64, at offset: Int) -> Bool {
    var value = value
    return withUnsafeBytes(of: &value) { store($0, at: offset) }
  }

  /// The word at `offset`, read through the read-only view.
  public func loadWord(at offset: Int) -> UInt64? {
    guard offset >= 0, offset <= byteCount - MemoryLayout<UInt64>.size else { return nil }
    // Invariant: the range lies inside the read-only view.
    return base.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
  }

  /// Closes the calling CPU's alias onto this memory, leaving its window
  /// inaccessible again. False when this CPU has no alias open onto this
  /// memory, or when the host could not take the mapping away; the alias
  /// then stays recorded as open, so the CPU can open no other.
  public func closeAlias() -> Bool {
    guard let cpu = machine.current(), let alias = cpu.protectedAlias, alias.memory === self
    else { return false }
    return machine.closeProtectedAlias(on: cpu)
  }
}

/// A CPU's open alias. Owner state of that CPU.
struct HostedOpenAlias {
  let memory: HostedProtectedMemory
  let page: Int
  let window: UnsafeMutableRawPointer
}

extension HostedMachine {
  /// True while the calling CPU has a writable alias open.
  public var protectedAliasOpen: Bool { current()?.protectedAlias != nil }

  /// Takes the CPU's alias mapping away. Called on the CPU's own thread.
  @discardableResult
  func closeProtectedAlias(on cpu: HostedCPU) -> Bool {
    guard let alias = cpu.protectedAlias else { return false }
    guard hostSealPages(alias.window, bytes: alias.memory.pageBytes) else { return false }
    cpu.protectedAlias = nil
    return true
  }
}
