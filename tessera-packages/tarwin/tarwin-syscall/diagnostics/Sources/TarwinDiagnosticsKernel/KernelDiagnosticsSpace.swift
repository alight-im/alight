import Synchronization
import TarwinCallKernel
import TarwinKernelCalls
import TarwinSyscall

/// What the diagnostics calls ask of the rest of the kernel.
public protocol DiagnosticsMachine: CallMachine {
  /// Whether the calling process holds `tessera.trace`, which every signed
  /// note grants unless it is taken away (LibTessera section 20.1). Read
  /// from the process's own launch record: no lookup, no lock.
  @_semantics("tarwin.context.any") var callerMayTrace: Bool { get }
  /// The logger service said it was about to sleep and a record has been
  /// published since: make its thread runnable. Called with preemption
  /// enabled and no lock held; it only queues.
  @_semantics("tarwin.context.any") func wakeLogReader()
  /// The same for the trace service.
  @_semantics("tarwin.context.any") func wakeTraceReader()
}

/// The kernel's log and trace rings for user processes (LibTessera section
/// 20.1): one log ring and one trace ring per CPU, and the bitmap of trace
/// categories the trace service records.
///
/// A ring is written only by code running on its CPU inside the machine's
/// critical section, so the rings take no lock and CPUs never wait for each
/// other. A write costs its own bytes whatever the rings already hold.
@safe
public struct KernelDiagnosticsSpace: ~Copyable {
  // Invariant: Pinned storage handed over in `init`, which checked that
  // each region and slab holds what the geometry below says.
  private let log: UnsafeMutableRawPointer
  private let logCursors: UnsafeMutablePointer<UserLogCursor>
  private let trace: UnsafeMutableRawPointer
  private let traceCursors: UnsafeMutablePointer<UserTraceCursor>
  private let bitmap: UnsafeMutableRawPointer
  public let cpus: Int
  public let logCapacity: Int
  public let traceCapacity: Int
  private let logBytes: Int
  private let traceRingBytes: Int
  private let traceBytes: Int
  private let bitmapBytes: Int

  /// The log region, for the Memory object the logger service maps.
  // Invariant: `log` is the pinned region start and `logBytes` its size,
  // both fixed at construction, so the buffer covers exactly the region.
  public var logRegion: UnsafeMutableRawBufferPointer {
    unsafe UnsafeMutableRawBufferPointer(start: log, count: logBytes)
  }
  /// The trace region, for the Memory object the trace service maps.
  // Invariant: `trace` is the pinned region start and `traceBytes` its
  // size, both fixed at construction.
  public var traceRegion: UnsafeMutableRawBufferPointer {
    unsafe UnsafeMutableRawBufferPointer(start: trace, count: traceBytes)
  }
  /// The enable bitmap: the trace service maps it for writing, every
  /// process for reading. Bit `traceCategoryBit` of a category is set while
  /// someone records it.
  // Invariant: `bitmap` is the pinned bitmap start and `bitmapBytes` its
  // size, both fixed at construction.
  public var enableRegion: UnsafeMutableRawBufferPointer {
    unsafe UnsafeMutableRawBufferPointer(start: bitmap, count: bitmapBytes)
  }

  /// The regions are pinned, page-aligned kernel memory that outlives every
  /// call and holds nothing else: `logRegion` at least
  /// `UserLogLayout.regionBytes(rings: cpus, capacity: logCapacity)`,
  /// `traceRegion` at least `UserTraceRingLayout.regionBytes(rings: cpus,
  /// capacity: traceCapacity)`, `enableRegion` a valid bitmap size. The
  /// slabs hold one cursor per CPU. The regions are zeroed here. Nil when
  /// the geometry is not one the layouts allow or the storage is too small.
  // Invariant: Every write is inside a region or slab whose size was just
  // checked.
  public init?(
    cpus: Int, logCapacity: Int, logRegion: UnsafeMutableRawBufferPointer,
    logCursors: UnsafeMutableBufferPointer<UserLogCursor>, traceCapacity: Int,
    traceRegion: UnsafeMutableRawBufferPointer,
    traceCursors: UnsafeMutableBufferPointer<UserTraceCursor>,
    enableRegion: UnsafeMutableRawBufferPointer
  ) {
    let page = UInt(UserLogLayout.pageBytes - 1)
    guard let logBytes = UserLogLayout.regionBytes(rings: cpus, capacity: logCapacity),
      let traceRingBytes = UserTraceRingLayout.ringBytes(capacity: traceCapacity),
      let traceBytes = UserTraceRingLayout.regionBytes(rings: cpus, capacity: traceCapacity),
      let log = logRegion.baseAddress, logRegion.count >= logBytes,
      UInt(bitPattern: log) & page == 0,
      let trace = traceRegion.baseAddress, traceRegion.count >= traceBytes,
      UInt(bitPattern: trace) & page == 0,
      let bitmap = enableRegion.baseAddress,
      UserTraceRingLayout.validBitmapBytes(enableRegion.count), UInt(bitPattern: bitmap) & 7 == 0,
      let logSlab = logCursors.baseAddress, logCursors.count >= cpus,
      let traceSlab = traceCursors.baseAddress, traceCursors.count >= cpus
    else { return nil }
    unsafe log.initializeMemory(as: UInt8.self, repeating: 0, count: logBytes)
    unsafe trace.initializeMemory(as: UInt8.self, repeating: 0, count: traceBytes)
    unsafe bitmap.initializeMemory(as: UInt8.self, repeating: 0, count: enableRegion.count)
    let logFirst =
      UInt64(UserLogLayout.magic) | UInt64(UserLogLayout.version) << 32 | UInt64(cpus) << 48
    unsafe log.storeBytes(of: logFirst.littleEndian, as: UInt64.self)
    unsafe log.storeBytes(of: UInt64(logCapacity).littleEndian, toByteOffset: 8, as: UInt64.self)
    let traceFirst =
      UInt64(UserTraceRingLayout.magic) | UInt64(UserTraceRingLayout.version) << 32
      | UInt64(cpus) << 48
    unsafe trace.storeBytes(of: traceFirst.littleEndian, as: UInt64.self)
    unsafe trace.storeBytes(
      of: (UInt64(traceCapacity) | UInt64(UserTraceRingLayout.slotBytes) << 32).littleEndian,
      toByteOffset: 8, as: UInt64.self)
    var cpu = 0
    while cpu < cpus {
      unsafe (logSlab + cpu).initialize(to: UserLogCursor())
      unsafe (traceSlab + cpu).initialize(to: UserTraceCursor())
      cpu += 1
    }
    unsafe self.log = log
    unsafe self.logCursors = logSlab
    unsafe self.trace = trace
    unsafe self.traceCursors = traceSlab
    unsafe self.bitmap = bitmap
    self.cpus = cpus
    self.logCapacity = logCapacity
    self.traceCapacity = traceCapacity
    self.logBytes = logBytes
    self.traceRingBytes = traceRingBytes
    self.traceBytes = traceBytes
    bitmapBytes = enableRegion.count
  }

  // Invariant: `cpu < cpus`, checked by the callers; the ring is inside the
  // region `init` checked.
  @inline(__always)
  func logRing(_ cpu: Int) -> UserLogRing {
    unsafe UserLogRing(
      base: log + (UserLogLayout.pageBytes + cpu * (UserLogLayout.pageBytes + logCapacity)),
      cursor: logCursors + cpu, capacity: logCapacity)
  }

  // Invariant: As `logRing`.
  @inline(__always)
  func traceRing(_ cpu: Int) -> UserTraceRing {
    unsafe UserTraceRing(
      base: trace + (UserTraceRingLayout.pageBytes + cpu * traceRingBytes),
      cursor: traceCursors + cpu, capacity: traceCapacity)
  }

  /// Whether the trace service records `category`: one load from the
  /// bitmap. An empty name is no category.
  // Invariant: The bit is reduced by the bitmap's size, so the word is
  // inside it.
  @inline(__always)
  public func records(category: UnsafeRawBufferPointer) -> Bool {
    guard category.count >= 1, category.count <= UserTraceRingLayout.maximumCategory else {
      return false
    }
    let bit = unsafe traceCategoryBit(category, bitCount: UInt64(bitmapBytes) * 8)
    return unsafe sharedWord(bitmap, Int(bit >> 6) * 8).pointee.load(ordering: .relaxed)
      & (1 << (bit & 63)) != 0
  }

  /// Clear a reader's waiting word; true when it was set and the reader is
  /// to be woken.
  // Invariant: `region` is one of the two regions; the word is in its
  // directory page.
  @inline(__always)
  func takeWaiting(_ region: UnsafeMutableRawPointer, _ offset: Int) -> Bool {
    let word = unsafe sharedWord(region, offset)
    guard unsafe word.pointee.load(ordering: .sequentiallyConsistent) != 0 else { return false }
    return unsafe word.pointee.exchange(0, ordering: .sequentiallyConsistent) != 0
  }

  // Invariant: `log` is a region whose directory page holds the word, as
  // `takeWaiting` requires.
  func logReaderWaits() -> Bool { unsafe takeWaiting(log, UserLogLayout.waitingOffset) }
  // Invariant: `trace` is a region whose directory page holds the word.
  func traceReaderWaits() -> Bool { unsafe takeWaiting(trace, UserTraceRingLayout.waitingOffset) }
}

/// The diagnostics calls of one system call of one thread: `Log.write` and
/// the six `Trace` calls over the kernel's diagnostics space.
@safe
public struct KernelDiagnosticsContext<M: DiagnosticsMachine> {
  public let diagnostics: UnsafePointer<KernelDiagnosticsSpace>
  /// The calling process's koid and the calling thread's.
  public let process: UInt64
  public let thread: UInt64
  public let machine: M

  /// `diagnostics` is pinned kernel storage that outlives the call.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    diagnostics: UnsafePointer<KernelDiagnosticsSpace>, process: UInt64, thread: UInt64, machine: M
  ) {
    unsafe self.diagnostics = diagnostics
    self.process = process
    self.thread = thread
    self.machine = machine
  }

  public var userRange: Range<UInt64> { machine.userRange }

  // Invariant: `destination` is the provider's kernel scratch; the user
  // address goes only to the machine's fault-recoverable accessors.
  public mutating func readBytes(
    from address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe copyBytesFromUser(
      from: address, into: destination, range: machine.userRange, primitive: machine.copy)
  }
}

extension KernelDiagnosticsContext: LogCallContext {
  /// `Log.write`: the record goes to the ring of the CPU the call runs on,
  /// stamped by the kernel with `Monotonic` time and the caller's process
  /// and thread, which the caller cannot choose. It never fails: a full
  /// ring drops its oldest records (EX-017).
  // Invariant: `diagnostics` is the pinned space; the three buffers are the
  // provider's scratch, valid for the call.
  public mutating func appendRecord(
    level: UInt32, subsystem: UnsafeRawBufferPointer, category: UnsafeRawBufferPointer,
    message: UnsafeRawBufferPointer
  ) {
    let machine = self.machine
    let space = unsafe diagnostics
    let process = self.process
    let thread = self.thread
    machine.critical {
      let cpu = machine.cpuSlot
      guard cpu >= 0, unsafe cpu < space.pointee.cpus else { return }
      unsafe space.pointee.logRing(cpu).append(
        level: UInt8(truncatingIfNeeded: level), monotonic: machine.monotonic(), process: process,
        thread: thread, subsystem: subsystem, category: category, message: message)
    }
    if unsafe space.pointee.logReaderWaits() { machine.wakeLogReader() }
  }
}

extension KernelDiagnosticsContext: TraceCallContext {
  /// `Trace.enabled`, and the check before every event: the category's bit
  /// in the shared bitmap, then the caller's `tessera.trace`. A process
  /// without the entitlement sees every category disabled.
  // Invariant: `diagnostics` is the pinned space.
  public func categoryEnabled(_ category: UnsafeRawBufferPointer) -> Bool {
    unsafe diagnostics.pointee.records(category: category) && machine.callerMayTrace
  }

  // Invariant: `diagnostics` is the pinned space; the buffers are the
  // provider's scratch, valid for the call.
  private func record(
    _ kind: UserTraceEvent, value: UInt64, phase: UInt8, category: UnsafeRawBufferPointer,
    name: UnsafeRawBufferPointer, args: UnsafeRawBufferPointer
  ) {
    let machine = self.machine
    let space = unsafe diagnostics
    let process = self.process
    let thread = self.thread
    let written = machine.critical { () -> Bool in
      let cpu = machine.cpuSlot
      guard cpu >= 0, unsafe cpu < space.pointee.cpus else { return false }
      return unsafe space.pointee.traceRing(cpu).write(
        kind, value: value, phase: phase, monotonic: machine.monotonic(), process: process,
        thread: thread, category: category, name: name, args: args)
    }
    if written, unsafe space.pointee.traceReaderWaits() { machine.wakeTraceReader() }
  }

  // Invariant: An empty buffer; no pointer is formed.
  private var nothing: UnsafeRawBufferPointer { unsafe UnsafeRawBufferPointer(start: nil, count: 0) }

  /// `Trace.begin`. An event without a name is not one a record holds and
  /// is counted as lost, as is one whose arguments do not fit the record.
  // Invariant: The call's scratch buffers are forwarded unchanged to
  // `record`, whose contract they already satisfy.
  public mutating func recordBegin(
    category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, args: UnsafeRawBufferPointer
  ) {
    unsafe record(.begin, value: 0, phase: 0, category: category, name: name, args: args)
  }

  // Invariant: As `recordBegin`; the empty buffers form no pointer.
  public mutating func recordEnd(category: UnsafeRawBufferPointer) {
    unsafe record(.end, value: 0, phase: 0, category: category, name: nothing, args: nothing)
  }

  // Invariant: As `recordBegin`.
  public mutating func recordInstant(
    category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, args: UnsafeRawBufferPointer
  ) {
    unsafe record(.instant, value: 0, phase: 0, category: category, name: name, args: args)
  }

  // Invariant: As `recordBegin`.
  public mutating func recordCounter(
    category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, value: Int64
  ) {
    unsafe record(
      .counter, value: UInt64(bitPattern: value), phase: 0, category: category, name: name,
      args: nothing)
  }

  // Invariant: As `recordBegin`.
  public mutating func recordFlow(
    category: UnsafeRawBufferPointer, name: UnsafeRawBufferPointer, flowId: UInt64, phase: UInt32
  ) {
    guard phase <= 2 else { return }
    unsafe record(
      .flow, value: flowId, phase: UInt8(phase), category: category, name: name, args: nothing)
  }
}
