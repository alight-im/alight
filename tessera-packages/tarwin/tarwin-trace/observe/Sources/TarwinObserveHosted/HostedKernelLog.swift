import Synchronization
import TarwinTrace

/// The hosted machine's fixed-boot kernel log composition (Tarwin.md
/// section 28.1): page-aligned ring storage the logger service can later be
/// given as a Memory object, and the one `KernelLog` every kernel path logs
/// through.
///
/// Hosted code allocates. The allocation is fixed at construction; logging,
/// installing a log list and changing attendance allocate nothing and use
/// `KernelLog`'s own bounded writer protocol. The composing kernel publishes
/// the object to concurrent paths only after construction succeeds.
public final class HostedKernelLog: @unchecked Sendable {
  public let capacity: UInt64
  private let storage: UnsafeMutableRawBufferPointer
  private let wireCopy: UnsafeMutableRawBufferPointer
  private let wireCopyLock = Mutex(())

  /// The kernel log. Keep access as a property of this composition rather
  /// than copying it: `KernelLog` is noncopyable and borrows the pinned ring
  /// storage owned here.
  public private(set) var log: KernelLog

  /// Build the composition. `filter` is the boot log list. Nil when the
  /// ring geometry or storage extent cannot be represented.
  public init?(capacity: UInt64, filter: KernelLogFilter) {
    guard let bytes = KernelLog.storageBytes(capacity: capacity), bytes <= UInt64(Int.max),
      let wireBytes = KernelLogListWireLayout.byteCount(entries: KernelLogListLimits.maximumEntries),
      wireBytes <= UInt64(Int.max)
    else { return nil }
    let storage = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(bytes), alignment: Int(KernelLogRingLayout.pageBytes))
    let wireCopy = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(wireBytes), alignment: 16)
    guard let log = KernelLog(storage: storage, capacity: capacity, filter: filter) else {
      wireCopy.deallocate()
      storage.deallocate()
      return nil
    }
    self.capacity = capacity
    self.storage = storage
    self.wireCopy = wireCopy
    self.log = log
  }

  deinit {
    wireCopy.deallocate()
    storage.deallocate()
  }

  /// The ring's pages, for the Memory object the logger service maps.
  public var ringRegion: UnsafeMutableRawBufferPointer { log.ringRegion }

  /// Say whether a service reads the ring, forwarded to the log.
  public func setUnattended(_ unattended: Bool, cpu: UInt64) -> Bool {
    log.setUnattended(unattended, cpu: cpu)
  }

  /// Install the canonical wire form of a log list (OB-090 and OB-138).
  /// The input may be sender-writable memory, so it is first copied into the
  /// composition's fixed immutable-for-validation buffer under one lock. The
  /// copy is bounded by the canonical wire format and installation itself
  /// allocates nothing. Malformed input and bounded busy refusal both leave
  /// the previous list in force and answer false to this hosted convenience.
  public func installListWire(_ bytes: UnsafeRawBufferPointer, cpu: UInt64) -> Bool {
    guard bytes.baseAddress != nil,
      let maximumWireBytes = KernelLogListWireLayout.byteCount(
        entries: KernelLogListLimits.maximumEntries),
      UInt64(bytes.count) <= maximumWireBytes
    else { return false }
    return wireCopyLock.withLock { _ in
      var index = 0
      while index < bytes.count {
        wireCopy[index] = bytes[index]
        index += 1
      }
      return log.installListWire(length: UInt64(bytes.count), byte: { wireCopy[Int($0)] }, cpu: cpu)
        == .installed
    }
  }
}
