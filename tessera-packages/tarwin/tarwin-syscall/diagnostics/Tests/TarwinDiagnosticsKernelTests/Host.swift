import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinDiagnosticsKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

/// The diagnostics space as a kernel composes it, with user memory, a clock
/// and a chosen CPU for each call. Every region is followed by a canary
/// page so a write outside one is seen.
final class Host {
  static let userBase: UInt64 = 0x1_0000
  static let canary: UInt8 = 0xA5
  let user: UnsafeMutableRawBufferPointer
  let space: UnsafeMutablePointer<KernelDiagnosticsSpace>
  let cpus: Int
  private let regions: [(UnsafeMutableRawBufferPointer, Int)]
  var clock: UInt64 = 1000
  var cpu = 0
  var mayTrace = true
  var logWakes = 0
  var traceWakes = 0

  private static func region(_ bytes: Int) -> UnsafeMutableRawBufferPointer {
    let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: bytes + 4096, alignment: 4096)
    buffer.initializeMemory(as: UInt8.self, repeating: canary)
    return buffer
  }

  init(
    cpus: Int = 2, logCapacity: Int = 32_768, traceCapacity: Int = 64, bitmapBytes: Int = 64,
    userBytes: Int = 1 << 16
  ) {
    self.cpus = cpus
    user = .allocate(byteCount: userBytes, alignment: 8)
    user.initializeMemory(as: UInt8.self, repeating: 0)
    let logBytes = UserLogLayout.regionBytes(rings: cpus, capacity: logCapacity)!
    let traceBytes = UserTraceRingLayout.regionBytes(rings: cpus, capacity: traceCapacity)!
    let log = Host.region(logBytes)
    let trace = Host.region(traceBytes)
    let bitmap = Host.region(bitmapBytes)
    regions = [(log, logBytes), (trace, traceBytes), (bitmap, bitmapBytes)]
    let logCursors = UnsafeMutableBufferPointer<UserLogCursor>.allocate(capacity: cpus)
    let traceCursors = UnsafeMutableBufferPointer<UserTraceCursor>.allocate(capacity: cpus)
    space = .allocate(capacity: 1)
    space.initialize(
      to: KernelDiagnosticsSpace(
        cpus: cpus, logCapacity: logCapacity,
        logRegion: UnsafeMutableRawBufferPointer(rebasing: log[..<logBytes]),
        logCursors: logCursors, traceCapacity: traceCapacity,
        traceRegion: UnsafeMutableRawBufferPointer(rebasing: trace[..<traceBytes]),
        traceCursors: traceCursors,
        enableRegion: UnsafeMutableRawBufferPointer(rebasing: bitmap[..<bitmapBytes]))!)
  }

  /// True while no byte after a region has been written.
  var canariesIntact: Bool {
    regions.allSatisfy { region, bytes in region[bytes...].allSatisfy { $0 == Host.canary } }
  }

  func context(process: UInt64 = 7, thread: UInt64 = 9) -> KernelDiagnosticsContext<Machine> {
    KernelDiagnosticsContext(
      diagnostics: UnsafePointer(space), process: process, thread: thread,
      machine: Machine(host: self))
  }

  /// Put `bytes` in user memory at `offset`; the user address.
  @discardableResult
  func place(_ bytes: [UInt8], at offset: Int) -> UInt64 {
    user.baseAddress!.advanced(by: offset).copyMemory(from: bytes, byteCount: bytes.count)
    return Host.userBase + UInt64(offset)
  }

  /// `Log.write` as LibTessera makes it.
  @discardableResult
  func log(
    _ level: UInt64, _ subsystem: String, _ category: String, _ message: [UInt8],
    process: UInt64 = 7, thread: UInt64 = 9
  ) -> CallResult {
    let s = place(Array(subsystem.utf8), at: 0)
    let c = place(Array(category.utf8), at: 64)
    let m = place(message, at: 128)
    var calls = LogCalls(context: context(process: process, thread: thread))
    return calls.call(
      TarwinCall.logWrite,
      [
        level, s, UInt64(subsystem.utf8.count), c, UInt64(category.utf8.count), m,
        UInt64(message.count),
      ])
  }

  /// One of the trace calls, its fields placed in user memory.
  @discardableResult
  func trace(
    _ number: UInt64, _ category: String, name: String = "", args: [UInt8] = [],
    tail: [UInt64] = [], process: UInt64 = 7, thread: UInt64 = 9
  ) -> CallResult {
    let c = place(Array(category.utf8), at: 0)
    let n = place(Array(name.utf8), at: 64)
    let a = place(args, at: 256)
    var words: [UInt64] = [c, UInt64(category.utf8.count)]
    switch number {
    case TarwinCall.traceBegin, TarwinCall.traceInstant:
      words += [n, UInt64(name.utf8.count), a, UInt64(args.count)]
    case TarwinCall.traceCounter, TarwinCall.traceFlow:
      words += [n, UInt64(name.utf8.count)] + tail
    default: break
    }
    var calls = TraceCalls(context: context(process: process, thread: thread))
    return calls.call(number, words)
  }

  /// The trace service starts or stops recording `category`: its bit by the
  /// rule LibTessera and the kernel share (LT-037).
  func record(_ category: String, _ on: Bool = true) {
    let region = space.pointee.enableRegion
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in category.utf8 {
      hash ^= UInt64(byte)
      hash = hash &* 0x0000_0100_0000_01b3
    }
    let bit = Int((hash ^ (hash >> 32)) & UInt64(region.count * 8 - 1))
    var word = UInt64(littleEndian: region.load(fromByteOffset: bit / 64 * 8, as: UInt64.self))
    if on { word |= 1 << UInt64(bit % 64) } else { word &= ~(1 << UInt64(bit % 64)) }
    region.storeBytes(of: word.littleEndian, toByteOffset: bit / 64 * 8, as: UInt64.self)
  }

  struct Copy: UserCopyPrimitive {
    let host: Host
    private func index(_ address: UInt64, _ bytes: UInt64) -> Int? {
      guard address >= Host.userBase,
        address - Host.userBase + bytes <= UInt64(host.user.count)
      else { return nil }
      return Int(address - Host.userBase)
    }
    func loadUserByte(from address: UInt64) -> UInt8? {
      index(address, 1).map { host.user.load(fromByteOffset: $0, as: UInt8.self) }
    }
    func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
      guard let at = index(address, 1) else { return false }
      host.user.storeBytes(of: value, toByteOffset: at, as: UInt8.self)
      return true
    }
  }

  struct Word: PinnedWaitWord {
    var physical: WaitAddress { WaitAddress(frame: 0, offset: 0) }
    func load() -> UInt64? { nil }
  }

  struct Machine: DiagnosticsMachine {
    let host: Host
    var copy: Copy { Copy(host: host) }
    var userRange: Range<UInt64> { 0x1000..<0x1_0000_0000 }
    var cpuSlot: Int { host.cpu }
    var threadSlot: Int { 0 }
    func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? { nil }
    func critical<R>(_ body: () -> R) -> R { body() }
    func monotonic() -> UInt64 { host.clock }
    func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
    func schedule(_ event: AddressChange, deadline: UInt64) {}
    func park(_ ticket: SleepTicket) -> WaitEnd { .timeout }
    func destroy(_ header: UnsafePointer<ObjectHeader>) {}
    func objectInfo(
      _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
      bytesAvailable: UInt64
    ) -> ObjectInfoOutcome { .unsupported }
    func lastHandleClosed(koid: UInt64, kind: UInt32) {}
    func invalidated(process: UInt64, name: UInt64) {}
    func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {}
    func kick(process: UnsafeMutablePointer<ProcessCallState>) {}
    func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func exitCurrentThread(code: Int64) {}
    func terminated(process: UnsafeMutablePointer<ProcessCallState>) {}
    func prepareThread(
      _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadPreparation { .outOfMemory }
    func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {}
    func apply(
      _ policy: ThreadPolicy, toThread thread: UInt64,
      of process: UnsafeMutablePointer<ProcessCallState>
    ) -> ThreadApplyResult { .unsupported }

    var callerMayTrace: Bool { host.mayTrace }
    func wakeLogReader() { host.logWakes += 1 }
    func wakeTraceReader() { host.traceWakes += 1 }
  }
}

extension CallProvider {
  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    arguments.withUnsafeBufferPointer { invoke(number: number, words: $0) }
  }
}

/// A log record with its fields copied out.
struct Entry: Equatable {
  var level: UInt8
  var sequence: UInt64
  var time: UInt64
  var process: UInt64
  var thread: UInt64
  var subsystem: String
  var category: String
  var message: [UInt8]
}

extension Host {
  /// Every record a reader starting at `position` finds on `ring`.
  func entries(ring: Int = 0, from position: inout UInt64) -> [Entry] {
    let reader = UserLogReader(mapping: space.pointee.logRegion)!
    let buffer = UnsafeMutableRawBufferPointer.allocate(
      byteCount: UserLogLayout.maximumRecordBytes, alignment: 1)
    defer { buffer.deallocate() }
    var found: [Entry] = []
    while let record = reader.next(ring: ring, position: &position, into: buffer) {
      found.append(
        Entry(
          level: record.level, sequence: record.sequence, time: record.monotonicNanos,
          process: record.process, thread: record.thread,
          subsystem: String(decoding: buffer[record.subsystem], as: UTF8.self),
          category: String(decoding: buffer[record.category], as: UTF8.self),
          message: Array(buffer[record.message])))
    }
    return found
  }

  func entries(ring: Int = 0) -> [Entry] {
    var position: UInt64 = 0
    return entries(ring: ring, from: &position)
  }

  /// Every slot the trace service takes from `ring`.
  func slots(ring: Int = 0) -> [[UInt8]] {
    let reader = UserTraceReader(mapping: space.pointee.traceRegion)!
    var slot = [UInt8](repeating: 0xEE, count: UserTraceRingLayout.slotBytes)
    var found: [[UInt8]] = []
    while slot.withUnsafeMutableBytes({ reader.take(ring: ring, into: $0) }) { found.append(slot) }
    return found
  }

  func lostEvents(ring: Int = 0) -> UInt64 {
    UserTraceReader(mapping: space.pointee.traceRegion)!.lost(ofRing: ring)
  }
}

func cpuNanoseconds() -> UInt64 {
  var ts = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
  return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
}

/// Best-of-several thread-CPU time per operation, so a preempted batch on a
/// shared machine does not decide the result.
func perOperation(_ operations: Int, _ body: () -> Void) -> Double {
  var best = UInt64.max
  for _ in 0..<5 {
    let start = cpuNanoseconds()
    body()
    best = min(best, cpuNanoseconds() &- start)
  }
  return Double(best) / Double(operations)
}
