import Synchronization
import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinTrace

// Tarwin §11.4/§28.4: after every exception lane passes, or memory-error
// termination wins its termination edge, the kernel records one system crash
// report for the crash-handler service. This is the bounded publication
// region for those reports: a directory page and a fixed number of slots.
//
// Directory page:
//   0     u32 magic 54 43 52 50 ("TCRP"), u16 version 1, u16 slot count
//   8     u64 payload bytes in every slot
//   64    u64 head: successful writes since the region was made
//   72    u64 tail: next sequence the crash-handler service has not consumed
//   80    u64 lost: reports dropped or overwritten before that tail
//   88    u64 waiting: the service stores 1 before it sleeps; the kernel
//         clears it and asks its machine to wake the service after publishing
//
// Slot n starts at pageBytes + n * stride, where stride is the payload size
// plus sixteen bytes of metadata, rounded to sixteen:
//   0     u64 sequence, zero while the slot is being written
//   8     u64 committed crash-report bytes
//   16    the commit-last report defined by tarwin-trace
//
// Slot payloads follow the directory page in one fixed publication region.
// The kernel never trusts shared head/tail words for where it writes: its pinned
// cursor carries the write generation and loss count.
public enum KernelCrashReportLayout {
  public static let magic: UInt32 = 0x5052_4354
  public static let version: UInt16 = 1
  public static let pageBytes = 4096
  public static let headOffset = 64
  public static let tailOffset = 72
  public static let lostOffset = 80
  public static let waitingOffset = 88
  public static let slotHeaderBytes = 16
  public static let maximumSlots = 4096
  public static let maximumPayloadBytes = Int(CrashReportLayout.maxBytes)

  /// Nil unless the geometry can hold at least one small canonical report and
  /// is bounded for a fixed kernel/service publication region.
  public static func stride(payloadBytes: Int) -> Int? {
    guard payloadBytes >= 128, payloadBytes <= maximumPayloadBytes else { return nil }
    return (slotHeaderBytes + payloadBytes + 15) & ~15
  }

  /// Bytes of the whole region, exactly whole pages because the first page is
  /// the directory and slot storage follows it.
  public static func regionBytes(slots: Int, payloadBytes: Int) -> Int? {
    guard slots >= 1, slots <= maximumSlots, let stride = stride(payloadBytes: payloadBytes)
    else { return nil }
    let (slotBytes, overflow) = stride.multipliedReportingOverflow(by: slots)
    let (total, totalOverflow) = slotBytes.addingReportingOverflow(pageBytes)
    guard !overflow, !totalOverflow else { return nil }
    return (total + pageBytes - 1) & ~(pageBytes - 1)
  }
}

/// Kernel-private write state of one crash-report region. It is pinned for
/// the life of the region; nothing the service can write is believed here.
public struct KernelCrashReportCursor: ~Copyable {
  var head: UInt64 = 0
  var lost: UInt64 = 0
  var attended: UInt8 = 0
  public init() {}
}

/// The outcome of one bounded system crash-record write.
public enum KernelCrashReportWrite: Equatable, Sendable {
  /// A complete report was committed. Associated value is true when the
  /// service had announced that it was waiting and must be woken.
  case published(readerWaiting: Bool)
  /// The report was well formed but the attended ring was full; `lost` was
  /// counted instead of overwriting evidence the service had not consumed.
  case droppedFull
  /// The evidence or identity cannot form a canonical crash report, or one
  /// report cannot fit the fixed slot payload even with frame truncation.
  case rejected
}

/// The kernel end of the fixed system crash-report region.
///
/// Recording is allocation-free and bounded by the report payload. The space
/// lock is ordered inside process locks because memory-error termination calls
/// it while the victim process lock is held; recording never takes another
/// lock, sleeps or copies outside its own slot. Publishing is commit-last in
/// two layers: tarwin-trace commits the report bytes only when whole, then the
/// slot length and sequence are released only after the report validates.
@safe
public struct KernelCrashReportSpace: ~Copyable, @unchecked Sendable {
  private let base: UnsafeMutableRawPointer
  public let slots: Int
  public let payloadBytes: Int
  private let stride: Int
  private let cursor: UnsafeMutablePointer<KernelCrashReportCursor>
  private let lock = KernelSpinLock(class: .callCrashReports)

  /// Initialize `storage` as a crash-report region. `cursor` is pinned kernel
  /// memory outside the service mapping and outlives the space. Nil means the
  /// geometry is invalid or the storage is smaller than the derived whole-page
  /// region.
  // Invariant: the caller pins `storage` and `cursor` for the space's life.
  // Every slot index used later is derived modulo the checked slot count.
  @_semantics("tarwin.context.any")
  public init?(
    storage: UnsafeMutableRawBufferPointer,
    slots: Int,
    payloadBytes: Int,
    cursor: UnsafeMutablePointer<KernelCrashReportCursor>
  ) {
    guard let base = storage.baseAddress, UInt(bitPattern: base) & 7 == 0,
      let stride = KernelCrashReportLayout.stride(payloadBytes: payloadBytes),
      let bytes = KernelCrashReportLayout.regionBytes(slots: slots, payloadBytes: payloadBytes),
      storage.count >= bytes
    else { return nil }
    unsafe self.base = base
    self.slots = slots
    self.payloadBytes = payloadBytes
    self.stride = stride
    unsafe self.cursor = cursor
    unsafe storage.initializeMemory(as: UInt8.self, repeating: 0)
    let first = UInt64(KernelCrashReportLayout.magic)
      | UInt64(KernelCrashReportLayout.version) << 32 | UInt64(slots) << 48
    unsafe base.storeBytes(of: first.littleEndian, toByteOffset: 0, as: UInt64.self)
    unsafe base.storeBytes(of: UInt64(payloadBytes).littleEndian, toByteOffset: 8, as: UInt64.self)
    unsafe sharedWord(base, KernelCrashReportLayout.tailOffset).pointee.store(1, ordering: .sequentiallyConsistent)
  }

  /// The region the crash-handler service maps. The directory is writable by
  /// that service for tail/waiting words; slot payload validation is always
  /// whole-report before consumption.
  public var serviceRegion: UnsafeMutableRawBufferPointer {
    unsafe UnsafeMutableRawBufferPointer(
      start: base,
      count: KernelCrashReportLayout.regionBytes(slots: slots, payloadBytes: payloadBytes) ?? 0)
  }

  private func slotBase(sequence: UInt64) -> UnsafeMutableRawPointer {
    let index = Int((sequence - 1) % UInt64(slots))
    return unsafe base + KernelCrashReportLayout.pageBytes + index * stride
  }

  /// Mark that the crash-handler service is or is not draining. While
  /// detached, bounded slots keep the newest reports by overwriting the
  /// oldest. While attended, a full ring drops the new report and counts it
  /// rather than destroying unconsumed evidence.
  @_semantics("tarwin.context.any")
  public func setServiceAttached(_ attached: Bool) {
    lock.lock()
    unsafe cursor.pointee.attended = attached ? 1 : 0
    lock.unlock()
  }

  public var publishedCount: UInt64 {
    lock.lock()
    defer { lock.unlock() }
    return unsafe cursor.pointee.head
  }

  public var lostCount: UInt64 {
    lock.lock()
    defer { lock.unlock() }
    return unsafe cursor.pointee.lost
  }

  /// Append `snapshot` as one system crash report. This method is innermost:
  /// it may run under a victim process lock and takes only the crash-report
  /// space lock. `persist` is the composition's cache/persistence fence for
  /// the bytes just committed and runs inside the tarwin-trace commit point.
  // Invariant: all payload stores are inside `payloadBytes`, the capacity
  // handed to the canonical writer. Shared sequence/length words are zero
  // until validation has proved the complete committed container.
  @_semantics("tarwin.context.any")
  public func record(_ snapshot: some CrashSnapshot, persist: () -> Void) -> KernelCrashReportWrite {
    lock.lock()
    defer { lock.unlock() }
    let head = unsafe cursor.pointee.head
    let sequence = head &+ 1
    var tail = unsafe sharedWord(base, KernelCrashReportLayout.tailOffset).pointee.load(
      ordering: .sequentiallyConsistent)
    if tail == 0 || tail > head &+ 1 { tail = 1 }
    let full = head &- tail &+ 1 >= UInt64(slots)
    if full && (unsafe cursor.pointee.attended) != 0 {
      unsafe cursor.pointee.lost &+= 1
      unsafe sharedWord(base, KernelCrashReportLayout.lostOffset).pointee.store(
        cursor.pointee.lost, ordering: .sequentiallyConsistent)
      return .droppedFull
    }

    let slot = unsafe slotBase(sequence: sequence)
    let sequenceWord = unsafe sharedWord(slot, 0)
    let lengthWord = unsafe sharedWord(slot, 8)
    unsafe sequenceWord.pointee.store(0, ordering: .sequentiallyConsistent)
    unsafe lengthWord.pointee.store(0, ordering: .sequentiallyConsistent)
    let payload = unsafe slot + KernelCrashReportLayout.slotHeaderBytes
    let wrote = captureCrashReport(
      snapshot, capacity: UInt64(payloadBytes),
      put: { offset, byte in
        unsafe payload.storeBytes(of: byte, toByteOffset: Int(offset), as: UInt8.self)
      }, persist: persist)
    guard wrote,
      let validation = validateCrashReport(UInt64(payloadBytes), { offset in
        unsafe payload.load(fromByteOffset: Int(offset), as: UInt8.self)
      })
    else {
      unsafe payload.storeBytes(of: 0, toByteOffset: 0, as: UInt8.self)
      return .rejected
    }

    if full {
      // The victim is the report this circular slot replaces. Count it only
      // when the service tail says it was still unconsumed.
      let victim = sequence &- UInt64(slots)
      if tail <= victim {
        unsafe cursor.pointee.lost &+= 1
      }
    }
    unsafe lengthWord.pointee.store(validation.length, ordering: .sequentiallyConsistent)
    unsafe sequenceWord.pointee.store(sequence, ordering: .sequentiallyConsistent)
    let newHead = head &+ 1
    unsafe cursor.pointee.head = newHead
    unsafe sharedWord(base, KernelCrashReportLayout.headOffset).pointee.store(
      newHead, ordering: .sequentiallyConsistent)
    if unsafe cursor.pointee.lost != 0 {
      unsafe sharedWord(base, KernelCrashReportLayout.lostOffset).pointee.store(
        cursor.pointee.lost, ordering: .sequentiallyConsistent)
    }
    let waiting = unsafe sharedWord(base, KernelCrashReportLayout.waitingOffset)
    let wake = unsafe waiting.pointee.load(ordering: .sequentiallyConsistent) != 0
    if wake { unsafe waiting.pointee.store(0, ordering: .sequentiallyConsistent) }
    return .published(readerWaiting: wake)
  }
}

/// Signing facts of one crashing process in the representation the system
/// crash container carries. `application` and `team` are the process identity's
/// two canonical little-endian u64 identifiers; a zero team is exactly no
/// developer-team identifier. The security layer's signing-source encoding is
/// one byte in this evidence container.
public struct KernelCrashIdentity: Equatable, Sendable {
  public let application: UInt64
  public let team: UInt64
  public let signingSource: UInt8
  public let developerMode: Bool

  public init?(application: UInt64, team: UInt64, signingSource: UInt32, developerMode: Bool) {
    guard signingSource <= 0xff else { return nil }
    self.application = application
    self.team = team
    self.signingSource = UInt8(signingSource)
    self.developerMode = developerMode
  }

  /// The crash-evidence form of the identity recorded at process creation.
  /// Nil only for a noncanonical signing source, which process creation now
  /// rejects before a process can exist.
  public init?(_ identity: ProcessIdentity) {
    self.init(
      application: identity.appId, team: identity.team,
      signingSource: identity.signingSource, developerMode: identity.developerMode)
  }
}

/// What the crash-record composition needs from its machine beyond the fixed
/// space: the pinned store and the machine's wake/persistence operations. The
/// crashing process's immutable creation identity comes from its task state,
/// never from bytes controlled by the crashing thread.
public protocol KernelCrashReportMachine {
  /// The pinned fixed crash-report store.
  @_semantics("tarwin.context.any") var crashReports: UnsafePointer<KernelCrashReportSpace> { get }
  /// Wake the crash-handler service after it announced waiting. This may run
  /// through memory-error recording while the victim process lock is held, so
  /// it must be bounded, non-sleeping and inner-lock ordered: queue the wake,
  /// never wait for the service.
  @_semantics("tarwin.context.any") func wakeCrashReportReader()
  /// Persistence/cache maintenance required by the composition at the
  /// canonical writer's commit points. It has the same bounded inner-lock
  /// contract as `wakeCrashReportReader`.
  @_semantics("tarwin.context.any") func persistCrashReportStore()
}

extension KernelCrashReportMachine {
  @_semantics("tarwin.context.any") public func wakeCrashReportReader() {}
  @_semantics("tarwin.context.any") public func persistCrashReportStore() {}
}

// Invariant: the register and backtrace buffers are borrowed only while the
// canonical writer runs; the snapshot never stores beyond the call.
@safe
private struct KernelCrashSnapshot {
  let process: UInt64
  let thread: UInt64
  let runtimeCode: UInt32
  let crashCause: TarwinTrace.CrashReportCause
  let faultAddress: UInt64
  let retiredMemoryPage: UInt64
  let identity: KernelCrashIdentity
  let registers: UnsafeBufferPointer<UInt64>
  let backtrace: UnsafeBufferPointer<UInt64>
}

extension KernelCrashSnapshot: CrashSnapshot {
  var signingSource: UInt8 { identity.signingSource }
  var developerMode: UInt8 { identity.developerMode ? 1 : 0 }
  var applicationIdentifierBytes: UInt16 { 8 }
  var developerTeamBytes: UInt16 { identity.team == 0 ? 0 : 8 }
  func applicationIdentifierByte(_ offset: UInt16) -> UInt8 {
    UInt8((identity.application >> (UInt64(offset) * 8)) & 0xff)
  }
  func developerTeamByte(_ offset: UInt16) -> UInt8 {
    UInt8((identity.team >> (UInt64(offset) * 8)) & 0xff)
  }
  var registerBytes: UInt32 { UInt32((unsafe registers).count * 8) }
  func registerByte(_ offset: UInt32) -> UInt8 {
    let word = unsafe registers[Int(offset / 8)]
    return UInt8((word >> (UInt64(offset % 8) * 8)) & 0xff)
  }
  var frameCount: UInt16 {
    (unsafe backtrace).count > 256 ? UInt16.max : UInt16((unsafe backtrace).count)
  }
  func frame(_ index: UInt16) -> UInt64 {
    unsafe backtrace[Int(index)]
  }
}

/// Production crash-record adapters over the canonical tarwin-trace writer.
public enum KernelCrashReportRecorder {
  /// Record one unhandled-exception crash with explicit process identity.
  /// `.rejected` includes malformed evidence, noncanonical identity, more
  /// frames than the container's bounded chain or a slot too small for the
  /// mandatory evidence.
  @_semantics("tarwin.context.any")
  public static func recordException<M: KernelCrashReportMachine>(
    _ message: borrowing ExceptionMessage, identity: KernelCrashIdentity?, machine: M
  ) -> KernelCrashReportWrite {
    guard let identity, (unsafe message.backtrace).count <= 256
    else { return .rejected }
    let snapshot = unsafe KernelCrashSnapshot(
      process: message.processKoid, thread: message.threadKoid,
      runtimeCode: crashReportReasonCode(.exception(message.cause)),
      crashCause: .exception, faultAddress: message.faultingAddress,
      retiredMemoryPage: 0, identity: identity,
      registers: message.registers, backtrace: message.backtrace)
    let outcome = unsafe machine.crashReports.pointee.record(snapshot) {
      machine.persistCrashReportStore()
    }
    if case .published(readerWaiting: true) = outcome { machine.wakeCrashReportReader() }
    return outcome
  }

  /// Record one memory-error crash with explicit process identity, cause
  /// fifteen and the retired system physical page as faulting-address evidence.
  @_semantics("tarwin.context.any")
  public static func recordMemoryError<M: KernelCrashReportMachine>(
    _ evidence: borrowing MemoryErrorCrashEvidence, identity: KernelCrashIdentity?, machine: M
  ) -> KernelCrashReportWrite {
    guard let identity, (unsafe evidence.backtrace).count <= 256
    else { return .rejected }
    let snapshot = unsafe KernelCrashSnapshot(
      process: evidence.processKoid, thread: evidence.threadKoid,
      runtimeCode: crashReportReasonCode(.memoryError), crashCause: .memoryError,
      faultAddress: evidence.retiredPage, retiredMemoryPage: evidence.retiredPage,
      identity: identity, registers: evidence.registers, backtrace: evidence.backtrace)
    let outcome = unsafe machine.crashReports.pointee.record(snapshot) {
      machine.persistCrashReportStore()
    }
    if case .published(readerWaiting: true) = outcome { machine.wakeCrashReportReader() }
    return outcome
  }

  /// Record one unhandled-exception crash using the immutable identity of its
  /// pinned process state. A process/message koid mismatch is rejected rather
  /// than producing evidence for the wrong process.
  @_semantics("tarwin.context.any")
  public static func recordException<M: KernelCrashReportMachine>(
    _ message: borrowing ExceptionMessage,
    of process: UnsafeMutablePointer<ProcessCallState>, machine: M
  ) -> KernelCrashReportWrite {
    guard unsafe process.pointee.koid == message.processKoid else { return .rejected }
    let identity = unsafe KernelCrashIdentity(process.pointee.identity)
    return recordException(message, identity: identity, machine: machine)
  }

  /// Record one memory-error crash using the immutable identity of the victim's
  /// pinned process state, already held stable by the termination operation.
  @_semantics("tarwin.context.any")
  public static func recordMemoryError<M: KernelCrashReportMachine>(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    of process: UnsafeMutablePointer<ProcessCallState>, machine: M
  ) -> KernelCrashReportWrite {
    guard unsafe process.pointee.koid == evidence.processKoid else { return .rejected }
    let identity = unsafe KernelCrashIdentity(process.pointee.identity)
    return recordMemoryError(evidence, identity: identity, machine: machine)
  }
}

extension ExceptionMachine where Self: KernelCrashReportMachine {
  /// Default production system crash recording for an unhandled exception.
  /// It is bounded and allocation-free so exception routing can terminate the
  /// process even when diagnostic storage is full.
  @_semantics("tarwin.context.any")
  public func recordCrash(
    _ message: borrowing ExceptionMessage,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    _ = unsafe KernelCrashReportRecorder.recordException(message, of: process, machine: self)
  }
}

extension MemoryErrorMachine where Self: KernelCrashReportMachine {
  /// Default production system crash recording for memory-error termination.
  /// It obeys the stricter victim-process-lock contract: one innermost spin
  /// lock, fixed slots, no sleeping and no allocation.
  @_semantics("tarwin.context.any")
  public func recordMemoryErrorCrash(
    _ evidence: borrowing MemoryErrorCrashEvidence,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) {
    _ = unsafe KernelCrashReportRecorder.recordMemoryError(evidence, of: process, machine: self)
  }
}

/// One validated report still borrowing its slot bytes. The service must copy
/// or consume it before `accept`; after acceptance the kernel may reuse the
/// slot, so these bytes are not a stable archive reference.
@safe
public struct KernelCrashReportEvidence {
  public let sequence: UInt64
  public let validation: CrashReportValidation
  public let bytes: UnsafeRawBufferPointer
}

public enum KernelCrashReportRead {
  case empty
  /// The bounded ring overwrote reports before this reader reached them; the
  /// associated value is the first sequence still retained.
  case skipped(to: UInt64)
  /// Slot metadata or report bytes failed exact validation.
  case invalid
  case report(KernelCrashReportEvidence)
}

/// The crash-handler service's bounded reader. Consumption is explicit:
/// `read` validates and lends one report, and only `accept` advances the
/// shared tail. The composition must mark the service attached before this
/// reader drains: that is what stops detached-ring replacement from overwriting
/// the lent bytes while the service copies them. A service crash or malformed
/// write cannot make the kernel treat evidence as archived.
@safe
public struct KernelCrashReportReader: ~Copyable {
  private let base: UnsafeMutableRawPointer
  public let slots: Int
  public let payloadBytes: Int
  private let stride: Int
  private var nextSequence: UInt64 = 1
  private var pending: UInt64? = nil

  /// Resume at the service-visible tail, clamped to the oldest report still
  /// retained. Nil means the directory or geometry is not a version-1
  /// crash-report region.
  public init?(mapping: UnsafeMutableRawBufferPointer) {
    guard let base = mapping.baseAddress, UInt(bitPattern: base) & 7 == 0,
      mapping.count >= KernelCrashReportLayout.pageBytes
    else { return nil }
    let first = unsafe UInt64(littleEndian: base.load(as: UInt64.self))
    let payloadWord = unsafe UInt64(littleEndian: base.load(fromByteOffset: 8, as: UInt64.self))
    guard payloadWord <= UInt64(KernelCrashReportLayout.maximumPayloadBytes) else { return nil }
    let payload = Int(payloadWord)
    guard first & 0xffff_ffff == UInt64(KernelCrashReportLayout.magic),
      (first >> 32) & 0xffff == UInt64(KernelCrashReportLayout.version),
      let stride = KernelCrashReportLayout.stride(payloadBytes: payload),
      let bytes = KernelCrashReportLayout.regionBytes(slots: Int(first >> 48), payloadBytes: payload),
      mapping.count >= bytes
    else { return nil }
    unsafe self.base = base
    slots = Int(first >> 48)
    payloadBytes = payload
    self.stride = stride
    let head = unsafe sharedWord(base, KernelCrashReportLayout.headOffset).pointee.load(
      ordering: .sequentiallyConsistent)
    let tail = unsafe sharedWord(base, KernelCrashReportLayout.tailOffset).pointee.load(
      ordering: .sequentiallyConsistent)
    let oldest = head >= UInt64(slots) ? head &- UInt64(slots) &+ 1 : 1
    var start = tail >= 1 && tail <= head &+ 1 ? tail : 1
    if start < oldest { start = oldest }
    if start > head &+ 1 { start = head &+ 1 }
    nextSequence = start
  }

  private func slotBase(sequence: UInt64) -> UnsafeMutableRawPointer {
    unsafe base + KernelCrashReportLayout.pageBytes + Int((sequence - 1) % UInt64(slots)) * stride
  }

  /// Reports the kernel counted as dropped or overwritten before the service
  /// consumed them. This is diagnostic loss evidence, not a retry counter.
  public func lostCount() -> UInt64 {
    unsafe sharedWord(base, KernelCrashReportLayout.lostOffset).pointee.load(
      ordering: .sequentiallyConsistent)
  }

  /// Advance the shared consumption tail without rewinding it. A replacement
  /// service may overlap the one it replaces; both can legitimately validate
  /// the same pending report, but acceptance must remain a monotonic
  /// consumption watermark rather than a race that republishes evidence.
  private func advanceTail(to sequence: UInt64) {
    let word = unsafe sharedWord(base, KernelCrashReportLayout.tailOffset)
    while true {
      let current = unsafe word.pointee.load(ordering: .sequentiallyConsistent)
      if current >= sequence { return }
      if unsafe word.pointee.compareExchange(
        expected: current, desired: sequence, ordering: .sequentiallyConsistent
      ).exchanged { return }
    }
  }

  /// Announce that the service is about to sleep. The service re-reads once
  /// after this store before sleeping, closing the publication race.
  public func announceWaiting() {
    unsafe sharedWord(base, KernelCrashReportLayout.waitingOffset).pointee.store(
      1, ordering: .sequentiallyConsistent)
  }

  /// Validate and lend the next retained report. `.empty` includes a writer
  /// in progress: kernel publication order means the shared head does not
  /// cover that sequence yet. Calling `read` again before `accept` revalidates
  /// and lends the same pending report rather than treating service
  /// backpressure or a failed archive attempt as consumption.
  public mutating func read() -> KernelCrashReportRead {
    let wanted = pending ?? nextSequence
    let head = unsafe sharedWord(base, KernelCrashReportLayout.headOffset).pointee.load(
      ordering: .sequentiallyConsistent)
    guard wanted <= head else { return .empty }
    let oldest = head >= UInt64(slots) ? head &- UInt64(slots) &+ 1 : 1
    if pending == nil, wanted < oldest {
      nextSequence = oldest
      advanceTail(to: oldest)
      return .skipped(to: oldest)
    }
    let slot = unsafe slotBase(sequence: wanted)
    let sequence = unsafe sharedWord(slot, 0).pointee.load(ordering: .sequentiallyConsistent)
    if sequence == 0 { return .empty }
    guard sequence == wanted else {
      if pending == nil, sequence > wanted {
        nextSequence = sequence
        advanceTail(to: sequence)
        return .skipped(to: sequence)
      }
      return .invalid
    }
    let length = unsafe sharedWord(slot, 8).pointee.load(ordering: .sequentiallyConsistent)
    guard length <= UInt64(payloadBytes) else { return .invalid }
    let payload = unsafe slot + KernelCrashReportLayout.slotHeaderBytes
    guard let validation = validateCrashReport(length, { offset in
      unsafe payload.load(fromByteOffset: Int(offset), as: UInt8.self)
    }) else { return .invalid }
    pending = sequence
    return .report(
      unsafe KernelCrashReportEvidence(
        sequence: sequence, validation: validation,
        bytes: UnsafeRawBufferPointer(start: payload, count: Int(length))))
  }

  /// The report lent by the immediately preceding successful `read` has been
  /// copied or otherwise consumed; advance the service-visible tail so the
  /// kernel may reuse its slot.
  public mutating func accept() {
    guard let sequence = pending else { return }
    pending = nil
    nextSequence = sequence &+ 1
    advanceTail(to: nextSequence)
  }
}

/// The outcome of one composed crash-handler service drain step.
public enum KernelCrashReportServiceResult: Equatable, Sendable {
  /// No retained report is waiting.
  case empty
  /// One copied report was accepted by the sink and its slot was released.
  case progress
  /// The sink refused the copied report. Nothing was consumed; a later step
  /// copies and offers the same pending report again.
  case backpressure
  /// Slot metadata, the report container or the copy validation failed.
  case invalid
  /// The caller-pinned scratch cannot hold the validated report. Nothing was
  /// consumed because partial archival would misrepresent the evidence.
  case scratchTooSmall
  /// Circular overwrite passed reports before this service reached them. The
  /// associated value is the first sequence still retained; step again to
  /// drain it.
  case skipped(to: UInt64)
}

/// One crash report copied into service-owned storage. `bytes` borrows the
/// service's scratch only for the sink call; the sink must copy or archive
/// what it keeps rather than retaining the pointer.
@safe
public struct KernelCrashReportServiceRecord {
  public let sequence: UInt64
  public let validation: CrashReportValidation
  public let bytes: UnsafeRawBufferPointer
}

/// The crash-handler service's composed drain end. It strengthens the raw
/// reader into the same ownership contract as the log and trace service
/// rings: the report is copied once into pinned service storage, the copy is
/// validated again, output backpressure leaves the pending report
/// unconsumed, and the shared tail moves only after the sink accepts the
/// stable copy.
///
/// `scratch` is caller-pinned memory outside the shared crash-report region
/// and must remain valid while the service exists. A production crash handler
/// gives it room for the report capacity it intends to archive; a smaller
/// scratch never consumes a report whose mandatory evidence it cannot copy
/// whole.
@safe
public struct KernelCrashReportService: ~Copyable {
  public private(set) var reader: KernelCrashReportReader
  private let scratch: UnsafeMutableRawBufferPointer

  /// Resume a crash-handler service at the mapped region's consumption tail.
  /// Nil is exactly the reader's malformed-region refusal.
  // Invariant: the caller pins `scratch` outside the shared region for the
  // service's life. The reader owns no storage; it only interprets the
  // service-mapped region checked by its initializer.
  public init?(
    mapping: UnsafeMutableRawBufferPointer,
    scratch: UnsafeMutableRawBufferPointer
  ) {
    guard let reader = unsafe KernelCrashReportReader(mapping: mapping) else { return nil }
    self.reader = reader
    unsafe self.scratch = scratch
  }

  /// Announce that the service is about to sleep. The service re-drains once
  /// after this store before sleeping, closing the publication race.
  public func announceWaiting() {
    reader.announceWaiting()
  }

  /// Drain reports until the ring is empty or a terminal service condition
  /// stops the pass. Every overwrite skip is reported to `skip` before the
  /// drain resumes at the oldest retained report; backpressure, malformed
  /// evidence and insufficient scratch retain exactly the ownership semantics
  /// of one `step`.
  public mutating func drain(
    skip: (UInt64) -> Void,
    sink: (borrowing KernelCrashReportServiceRecord) -> Bool
  ) -> KernelCrashReportServiceResult {
    while true {
      let result = step(sink: sink)
      switch result {
      case .progress: continue
      case .skipped(let retained):
        skip(retained)
        continue
      case .empty, .backpressure, .invalid, .scratchTooSmall:
        return result
      }
    }
  }

  /// The sleeping crash-handler publication race sequence: drain first,
  /// announce waiting, then drain once more. A report published between the
  /// first drain and the announcement clears the waiting word and wakes the
  /// service; one published after it is reached by the second drain. Overwrite
  /// skips are surfaced through `skip` in both passes.
  public mutating func prepareForSleep(
    skip: (UInt64) -> Void,
    sink: (borrowing KernelCrashReportServiceRecord) -> Bool
  ) -> KernelCrashReportServiceResult {
    let first = drain(skip: skip, sink: sink)
    guard first == .empty else { return first }
    announceWaiting()
    return drain(skip: skip, sink: sink)
  }

  /// Copy, validate and deliver at most one report. The shared slot remains
  /// unconsumed until `sink` returns true, and a skipped-report result does
  /// not fabricate a report for evidence the ring already destroyed.
  // Invariant: `evidence.bytes.count` is the canonical length proved by the
  // first validation and is no more than tarwin-trace's 256 KiB maximum, so
  // conversion to `Int` cannot overflow on Tarwin's 64-bit platforms. The
  // copy and revalidation writes stay below that checked length in scratch.
  public mutating func step(
    sink: (borrowing KernelCrashReportServiceRecord) -> Bool
  ) -> KernelCrashReportServiceResult {
    switch reader.read() {
    case .empty: return .empty
    case .invalid: return .invalid
    case .skipped(let retained): return .skipped(to: retained)
    case .report(let evidence):
      let length = Int(evidence.validation.length)
      guard length <= (unsafe scratch).count,
        let destination = unsafe scratch.baseAddress,
        let source = unsafe evidence.bytes.baseAddress
      else { return .scratchTooSmall }
      unsafe destination.copyMemory(from: source, byteCount: length)
      guard let copiedValidation = validateCrashReport(evidence.validation.length, { offset in
        unsafe destination.load(fromByteOffset: Int(offset), as: UInt8.self)
      }), copiedValidation == evidence.validation
      else { return .invalid }
      let stable = unsafe KernelCrashReportServiceRecord(
        sequence: evidence.sequence, validation: copiedValidation,
        bytes: UnsafeRawBufferPointer(start: destination, count: length))
      guard sink(stable) else { return .backpressure }
      reader.accept()
      return .progress
    }
  }
}
