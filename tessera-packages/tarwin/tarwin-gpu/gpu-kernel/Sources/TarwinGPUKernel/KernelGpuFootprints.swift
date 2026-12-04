import Synchronization
import TarwinCallKernel
import TarwinObject
import TarwinSync

/// The ledger's record of one process: the two terms of its footprint.
@safe
public struct GpuFootprintRecord {
  // All under the gate. The address of the process's header; zero when the
  // record is free.
  fileprivate var process: UInt = 0
  fileprivate var gpu: UInt64 = 0
  fileprivate var memory: UInt64 = 0
  @_semantics("tarwin.context.any")
  public init() {}
}

/// The two terms of a process's footprint as the ledger holds them.
public struct GpuFootprintTerms: Equatable, Sendable {
  /// GPU memory allocated on behalf of the process (Tarwin §22.1 rule 2).
  public let gpuBytes: UInt64
  /// What the memory package last reported: resident private memory,
  /// compressed blocks at stored size and kernel memory (§13.13).
  public let memoryBytes: UInt64
  @_semantics("tarwin.context.any")
  public init(gpuBytes: UInt64, memoryBytes: UInt64) {
    self.gpuBytes = gpuBytes
    self.memoryBytes = memoryBytes
  }
}

/// The footprint of every process as its job is charged for it (Tarwin
/// §13.13, §22.1 rule 2): the GPU memory drivers attributed to the process
/// and the memory package's own term, added and handed to the job tree
/// through `KernelTaskSpace.setFootprint`, which is where a job's memory
/// limit is enforced (§11.1).
///
/// The job tree keeps one number for each process, and two owners change
/// it: the memory package as pages become resident, compressed or freed,
/// and device-local memory as a driver describes and releases it. This is
/// the one writer of that number. Each owner states its own term here and
/// the sum is set under the ledger's gate, so neither can overwrite the
/// other's with a sum it computed from a stale reading. It answers
/// `DeviceMemoryCallMachine.chargeDeviceMemory` and `releaseDeviceMemory`
/// with `charge` and `release`; the memory package states its term with
/// `setMemoryBytes` and reads `gpuBytes(of:)` for the GPU component of
/// `UserAddressSpace.processFootprint`; a kernel's
/// `CallMachine.terminated(process:)` calls `terminated(_:)`.
///
/// Nothing is allocated. A process's record is found by the address of its
/// header in an open-addressed table, so every operation costs the same
/// however many processes have a record, plus the depth of the process's
/// job for the tree's own walk. A record exists while either term is not
/// zero.
///
/// Locks, outermost first: the device space's lock (a charge runs under
/// it), the gate here, the task space's tree lock. Nothing here sleeps.
@safe
public struct KernelGpuFootprints: ~Copyable, @unchecked Sendable {
  public let tasks: UnsafeMutablePointer<KernelTaskSpace>
  private let records: UnsafeMutablePointer<GpuFootprintRecord>
  private let mask: Int
  private let gate = KernelSpinLock()
  // Under the gate.
  private let used = Atomic<Int>(0)

  /// `tasks` is the kernel's pinned task space. `records` is the caller's
  /// pinned storage, reached only through the ledger: a power-of-two count,
  /// at least twice the processes that can exist at once, so a probe is
  /// short and a record is always free.
  // Invariant: The caller's promise above, taken once. Every index used
  // below is masked into the count checked here.
  @_semantics("tarwin.context.any")
  public init?(
    tasks: UnsafeMutablePointer<KernelTaskSpace>,
    records storage: UnsafeMutableBufferPointer<GpuFootprintRecord>
  ) {
    guard let records = storage.baseAddress, storage.count >= 2,
      storage.count & (storage.count - 1) == 0
    else { return nil }
    unsafe self.tasks = tasks
    unsafe self.records = records
    mask = storage.count - 1
    unsafe storage.initialize(repeating: GpuFootprintRecord())
  }

  /// Processes with a record: a term that is not zero.
  public var recordCount: Int {
    @_semantics("tarwin.context.any") get { used.load(ordering: .acquiring) }
  }

  @_semantics("tarwin.context.any")
  private func home(_ key: UInt) -> Int {
    // Headers are slab elements: the low bits carry nothing.
    var mixed = UInt64(key) &* 0x9E37_79B9_7F4A_7C15
    mixed ^= mixed >> 29
    return Int(truncatingIfNeeded: mixed) & mask
  }

  /// The record of `key`, or nil. Under the gate.
  // Invariant: Indexes are masked into the storage.
  @_semantics("tarwin.context.any")
  private func find(_ key: UInt) -> Int? {
    var at = home(key)
    while true {
      let held = unsafe records[at].process
      if held == key { return at }
      if held == 0 { return nil }
      at = (at + 1) & mask
    }
  }

  /// The record of `key`, made when there is none; nil when no record but
  /// the last free one is left, which stays free so that probes end. Under
  /// the gate.
  // Invariant: Indexes are masked into the storage.
  @_semantics("tarwin.context.any")
  private func claim(_ key: UInt) -> Int? {
    var at = home(key)
    while true {
      let held = unsafe records[at].process
      if held == key { return at }
      if held == 0 {
        guard used.load(ordering: .relaxed) < mask else { return nil }
        unsafe records[at].process = key
        used.add(1, ordering: .releasing)
        return at
      }
      at = (at + 1) & mask
    }
  }

  /// Free the record at `at` and close the gap its probe run would have:
  /// the records after it move back as far as their home allows. Under the
  /// gate.
  // Invariant: Indexes are masked into the storage.
  @_semantics("tarwin.context.any")
  private func vacate(_ at: Int) {
    var hole = at
    var next = (at + 1) & mask
    while true {
      let held = unsafe records[next].process
      if held == 0 { break }
      // A record may move to the hole when its home is not after the hole
      // on the way to where it is.
      let distance = (next - home(held)) & mask
      if distance >= (next - hole) & mask {
        unsafe records[hole] = records[next]
        hole = next
      }
      next = (next + 1) & mask
    }
    unsafe records[hole] = GpuFootprintRecord()
    used.subtract(1, ordering: .releasing)
  }

  /// Set the record's terms and the job tree's number for the process, or
  /// change nothing. Under the gate.
  // Invariant: `at` is a claimed record's index and `process` one of the
  // task space's pinned states, kept by the caller's reference.
  @_semantics("tarwin.context.any")
  private func settle(
    _ at: Int, process: UnsafeMutablePointer<ProcessCallState>, gpu: UInt64, memory: UInt64
  ) -> Bool {
    let (total, overflow) = gpu.addingReportingOverflow(memory)
    guard !overflow, unsafe tasks.pointee.setFootprint(of: process, to: total) else {
      if unsafe records[at].gpu == 0 && records[at].memory == 0 { vacate(at) }
      return false
    }
    unsafe records[at].gpu = gpu
    unsafe records[at].memory = memory
    if gpu == 0 && memory == 0 { vacate(at) }
    return true
  }

  /// Add `bytes` of GPU memory to the footprint of `client` (Tarwin §22.1
  /// rule 2), or refuse and change nothing:
  /// `DeviceMemoryCallMachine.chargeDeviceMemory`. `overLimit` when the
  /// client's job or one above it has no room for the bytes (§11.1), or the
  /// ledger has no record left; `clientExiting` when the client is not a
  /// process of the task space, is to terminate or has left its job. The
  /// caller holds a reference to `client`.
  // Invariant: `tasks` is the pinned space the initializer was promised;
  // the client's state is kept by the caller's reference.
  @_semantics("tarwin.context.any")
  public func charge(client: UnsafePointer<ObjectHeader>, bytes: UInt64) -> DeviceMemoryCharge {
    guard let process = unsafe tasks.pointee.process(of: client),
      let standing = unsafe tasks.pointee.standing(of: process), standing.gate != .terminate
    else { return .clientExiting }
    gate.lock()
    defer { gate.unlock() }
    guard let at = claim(UInt(bitPattern: client)) else { return .overLimit }
    let (gpu, overflow) = unsafe records[at].gpu.addingReportingOverflow(bytes)
    guard !overflow else {
      if unsafe records[at].gpu == 0 && records[at].memory == 0 { vacate(at) }
      return .overLimit
    }
    let memory = unsafe records[at].memory
    if unsafe settle(at, process: process, gpu: gpu, memory: memory) { return .charged }
    // The tree refuses growth past a limit and anything of a process that
    // left its job in between.
    return unsafe tasks.pointee.standing(of: process) == nil ? .clientExiting : .overLimit
  }

  /// Take back what one `charge` of `client` added:
  /// `DeviceMemoryCallMachine.releaseDeviceMemory`. A process that has
  /// terminated has no record and its job no longer counts it (§11.5), so
  /// there is nothing to take back; bytes beyond what is charged are not
  /// taken. The caller holds a reference to `client`.
  // Invariant: As in `charge`.
  @_semantics("tarwin.context.any")
  public func release(client: UnsafePointer<ObjectHeader>, bytes: UInt64) {
    guard let process = unsafe tasks.pointee.process(of: client) else { return }
    gate.lock()
    defer { gate.unlock() }
    guard let at = find(UInt(bitPattern: client)) else { return }
    let held = unsafe records[at].gpu
    let gpu = held >= bytes ? held - bytes : 0
    let memory = unsafe records[at].memory
    if unsafe !settle(at, process: process, gpu: gpu, memory: memory) {
      // Only a process that left its job is refused a smaller footprint;
      // the tree has dropped its number, the ledger drops its terms.
      vacate(at)
    }
  }

  /// The memory package's term for `client` is now `bytes`: resident
  /// private memory, compressed blocks at stored size and kernel memory,
  /// without GPU memory (§13.13). False, with nothing changed, when the
  /// growth would take the client's job or one above it past its memory
  /// limit, the client is not a process of the task space or has left its
  /// job, or the ledger has no record left. The caller holds a reference to
  /// `client`.
  // Invariant: As in `charge`.
  @_semantics("tarwin.context.any")
  public func setMemoryBytes(of client: UnsafePointer<ObjectHeader>, to bytes: UInt64) -> Bool {
    guard let process = unsafe tasks.pointee.process(of: client) else { return false }
    gate.lock()
    defer { gate.unlock() }
    guard let at = bytes == 0 ? find(UInt(bitPattern: client)) : claim(UInt(bitPattern: client))
    else { return bytes == 0 }
    let gpu = unsafe records[at].gpu
    return unsafe settle(at, process: process, gpu: gpu, memory: bytes)
  }

  /// The two terms of `client`'s footprint; both zero for a process with no
  /// record.
  // Invariant: The record is read under the gate.
  @_semantics("tarwin.context.any")
  public func terms(of client: UnsafePointer<ObjectHeader>) -> GpuFootprintTerms {
    gate.lock()
    defer { gate.unlock() }
    guard let at = find(UInt(bitPattern: client)) else {
      return GpuFootprintTerms(gpuBytes: 0, memoryBytes: 0)
    }
    return unsafe GpuFootprintTerms(gpuBytes: records[at].gpu, memoryBytes: records[at].memory)
  }

  /// The GPU memory charged to `client`: the GPU component of
  /// `UserAddressSpace.processFootprint`.
  // Invariant: `client` is only compared by `terms`; the tuple it returns
  // copies integers out of the locked record.
  @_semantics("tarwin.context.any")
  public func gpuBytes(of client: UnsafePointer<ObjectHeader>) -> UInt64 {
    unsafe terms(of: client).gpuBytes
  }

  /// `client` has terminated (§11.5): its job no longer counts it, and its
  /// record goes. Device-local memory still described for it is released by
  /// `KernelDeviceMemorySpace.withdraw(client:)`, before or after this.
  // Invariant: The address is only compared.
  @_semantics("tarwin.context.any")
  public func terminated(_ client: UnsafePointer<ObjectHeader>) {
    gate.lock()
    if let at = find(UInt(bitPattern: client)) { vacate(at) }
    gate.unlock()
  }
}
