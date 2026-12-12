import Synchronization
import TVMM

// The not-yet-running machine half of §24.4 live-migration installation.
// Memory frames are written straight into the machine's RAM object, device
// records are installed in their already constructed quiescent models, and
// vCPU records are retained because no vCPU exists to receive them yet. The
// migration receiver owns ordering and retransmission; this object owns the
// machine-side meaning of acceptance: no out-of-shape access, no duplicate
// architectural state, and no claim of readiness before every required record
// has been accepted exactly once.

/// Destination machine installation state for one migration attempt.
///
/// The write and device-installation closures are supplied by the machine
/// constructor because they are backend-specific. They must be quiescent
/// while migration uses them: no vCPU may run and no asynchronous device
/// request may be outstanding against the object being installed. This type
/// serializes record bookkeeping itself and treats failure as definite. A
/// correct retransmission never arrives here after success because the
/// migration state receiver has already filtered it; a duplicate therefore
/// means composition or peer misbehavior and is refused.
public final class MigrationDestinationMachine: @unchecked Sendable {
  /// The exact machine shape the migration must install.
  public let shape: TvmmSnapshotShape
  /// The exact non-RAM object plan available to the storage stream.
  public let storagePlan: MigrationStoragePlan

  private let storage: MigrationStorageBackingSet
  private let storageLock = Mutex(())
  private let memoryLock = Mutex(())
  private let writeRAM: (UInt64, [UInt8]) -> Bool
  private let installDevice: (Int, [UInt8]) -> Bool

  private enum Ownership: Sendable {
    case installing, committed, abandoned
  }

  private struct Records: Sendable {
    var cpus: [[UInt8]?]
    var devices: UInt64 = 0
    var ownership: Ownership = .installing
  }

  private let records: Mutex<Records>

  /// Construct installation state. `writeMemory` takes a byte offset in the
  /// machine's contiguous memory image, not a guest physical address in an
  /// address space containing device gaps. `installDevice` takes the stable
  /// snapshot/migration device index and must either install the complete
  /// record or leave the device unchanged. Construction is refused when the
  /// backing plan is not exactly the storage-bearing shape of this machine:
  /// migration cannot repair a missing disk or persistent-memory object by
  /// moving only RAM and device control state.
  public init?(
    shape: TvmmSnapshotShape,
    storage: MigrationStorageBackingSet,
    writeMemory: @escaping (UInt64, [UInt8]) -> Bool,
    installDevice: @escaping (Int, [UInt8]) -> Bool
  ) {
    guard shape.pageShift == 12 || shape.pageShift == 14,
      storage.plan.matches(shape)
    else { return nil }
    self.shape = shape
    self.storage = storage
    storagePlan = storage.plan
    writeRAM = writeMemory
    self.installDevice = installDevice
    records = Mutex(Records(cpus: [[UInt8]?](repeating: nil, count: shape.cpuCount)))
  }

  /// Accept migration memory bytes at a contiguous memory-image byte offset.
  /// Alignment and bounds are checked here as well as by the receiver because
  /// this is the final machine boundary: a malformed composition must not
  /// become a partial machine-memory write even if it bypasses one transport
  /// helper.
  public func writeMemory(_ offset: UInt64, _ bytes: [UInt8]) -> Bool {
    let pageBytes = UInt64(1) << UInt64(shape.pageShift)
    guard !bytes.isEmpty,
      offset & (pageBytes - 1) == 0,
      UInt64(bytes.count) & (pageBytes - 1) == 0,
      offset < shape.memoryBytes,
      UInt64(bytes.count) <= shape.memoryBytes - offset
    else { return false }
    return memoryLock.withLock { _ in writeRAM(offset, bytes) }
  }

  /// Accept one bounded storage-stream data frame into the exact object it
  /// names. The object set performs identity and range validation; this lock
  /// additionally makes every accepted write indivisible from destination-side
  /// durability synchronization.
  public func writeStorage(
    object: MigrationStorageObject, offset: UInt64, bytes: [UInt8]
  ) -> Bool {
    storageLock.withLock { _ in
      storage.write(object: object, offset: offset, bytes: bytes)
    }
  }

  /// Make one bounded storage zero frame's coverage read as zero, with the
  /// same serialization and exact object identity as a data write.
  public func zeroStorage(
    object: MigrationStorageObject, offset: UInt64, length: UInt64
  ) -> Bool {
    storageLock.withLock { _ in
      storage.zero(object: object, offset: offset, length: length)
    }
  }

  /// Make every storage byte already accepted by this destination durable in
  /// canonical plan order. Because synchronization takes the same boundary as
  /// writes and zero operations, true is evidence for a definite prefix in
  /// migration stream order; no concurrently executing frame can be half inside
  /// or half outside that evidence. Callers must still take this evidence only
  /// after the storage stream's finish position, because later accepted writes
  /// are not retroactively covered.
  @discardableResult public func synchronizeStorage() -> Bool {
    storageLock.withLock { _ in storage.synchronize() }
  }

  /// Accept one CPU or device state record. CPU state is retained until the
  /// backend creates its vCPUs; device state is installed immediately because
  /// migration destination composition constructs all devices before it
  /// starts the first processor. The terminal finish frame carries no machine
  /// effect: readiness is proved by `installationComplete`, never by having
  /// merely observed finish.
  public func applyState(_ content: MigrationStateFrameContent) -> Bool {
    switch content {
    case .cpu(let index, let payload):
      guard Int(index) < shape.cpuCount else { return false }
      return records.withLock { records in
        guard records.cpus[Int(index)] == nil else { return false }
        records.cpus[Int(index)] = payload
        return true
      }
    case .device(let index, let payload):
      guard index < 64 else { return false }
      let bit = UInt64(1) << UInt64(index)
      guard shape.requiredDevices & bit != 0 else { return false }
      return records.withLock { records in
        guard records.devices & bit == 0 else { return false }
        guard installDevice(Int(index), payload) else { return false }
        records.devices |= bit
        return true
      }
    case .finish:
      return true
    }
  }

  /// Whether every required vCPU and device record has been accepted. Memory
  /// coverage is intentionally not part of this answer: the migration memory
  /// receiver owns the memory bitmap frontier, and conflating the two would
  /// duplicate authority over completion.
  public var installationComplete: Bool {
    records.withLock { records in
      records.devices == shape.requiredDevices
        && records.cpus.allSatisfy { $0 != nil }
    }
  }

  /// Whether authenticated commit ownership has reached this machine. This
  /// bit is machine-start evidence, separate from installation completeness:
  /// a complete prepared machine still must never execute while the source
  /// owns it, and commit remains ownership truth even if a defective
  /// composition then fails machine validation.
  public var ownershipIsCommitted: Bool {
    records.withLock { $0.ownership == .committed }
  }

  /// Whether this attempt was abandoned before commit. A replacement network
  /// connection after transport failure is not abandonment and therefore does
  /// not set this bit; only an explicit local/peer abandonment does.
  public var ownershipIsAbandoned: Bool {
    records.withLock { $0.ownership == .abandoned }
  }

  /// Record the ownership move observed by the confidential migration control
  /// plane. Internal visibility keeps the bit grounded in composition code
  /// rather than making it a caller assertion: the network wait operation is
  /// the only path that marks commit, after the endpoint has accepted the
  /// authenticated commit record. Idempotent because reconnection can present
  /// the same ownership fact again.
  func markCommitted() {
    records.withLock { records in
      if records.ownership == .installing { records.ownership = .committed }
    }
  }

  /// Record explicit pre-commit abandonment. Once committed no abandonment
  /// exists; once abandoned a later byte of the same epoch cannot resurrect
  /// this machine because the endpoint itself is terminal.
  func markAbandoned() {
    records.withLock { records in
      if records.ownership == .installing { records.ownership = .abandoned }
    }
  }

  /// The exact accepted state for one vCPU, or nil when it has not arrived.
  /// The returned bytes are a copy of Swift's value-type array and therefore
  /// remain immutable evidence independent of any later migration failure.
  public func cpuState(_ index: Int) -> [UInt8]? {
    guard index >= 0, index < shape.cpuCount else { return nil }
    return records.withLock { $0.cpus[index] }
  }

  /// The exact set of device records already installed, as a bit mask in the
  /// same device-index space as the shape's required-device mask.
  public var installedDevices: UInt64 {
    records.withLock { $0.devices }
  }
}
