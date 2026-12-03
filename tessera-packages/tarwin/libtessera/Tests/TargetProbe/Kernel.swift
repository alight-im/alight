// Kernel half of the LibTessera target probe. It holds a real handle table
// with one object and answers the process's system calls through the kernel's
// own trap decoders, `dispatchCall` and call providers (handles, log, time,
// system information). Nothing here knows which calls the process makes.
import TarwinABI
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall

@_extern(c, "probe_finish") func finishStub(_ line: UnsafePointer<UInt8>, _ failed: UInt64)
func finish(_ line: UnsafePointer<UInt8>, _ failed: UInt64) -> Never {
  finishStub(line, failed)
  while true {}
}
@_extern(c, "probe_user_load8") func userLoad8(_ address: UInt64, _ out: UnsafeMutablePointer<UInt8>) -> UInt64
@_extern(c, "probe_user_store8") func userStore8(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_user_load64") func userLoad64(_ address: UInt64, _ out: UnsafeMutablePointer<UInt64>) -> UInt64
@_extern(c, "probe_user_store64") func userStore64(_ address: UInt64, _ value: UInt64) -> UInt64
@_extern(c, "probe_kernel_memory") func kernelMemory() -> UnsafeMutableRawPointer
/// Where the process image starts: its header holds LibTessera's code range
/// and the verdict word.
@_extern(c, "probe_image_base") func imageBase() -> UInt64
@_extern(c, "probe_range_begin") func rangeBegin() -> UInt64
@_extern(c, "probe_range_end") func rangeEnd() -> UInt64

/// The architecture's unprivileged accessors (Tarwin §10.3).
struct Unprivileged: UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8? {
    var byte: UInt8 = 0
    return userLoad8(address, &byte) == 0 ? byte : nil
  }
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
    userStore8(address, UInt64(value)) == 0
  }
  func loadUserWord(from address: UInt64) -> UInt64? {
    var word: UInt64 = 0
    return userLoad64(address, &word) == 0 ? word : nil
  }
  func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
    userStore64(address, value) == 0
  }
}

struct Lifecycle: HandleRetirement {
  var lastClosed = 0
  mutating func retire(_: UnsafePointer<ObjectHeader>) {}
  mutating func invalidate(_: UInt64) {}
  mutating func lastHandleClosed(koid _: UInt64, kind _: UInt32) { lastClosed += 1 }
}

/// What the kernel understood of the process's calls: checked at the end
/// against what the process says it asked for.
struct KernelState: ~Copyable {
  var table: HandleTable
  var lifecycle = Lifecycle()
  var calls = 0
  var ticks: UInt64 = 0
  var logRecords = 0
  /// FNV-1a over the level, subsystem, category and message of every
  /// record, each text followed by its length.
  var logDigest = Script.digestSeed
  let object: UnsafeMutablePointer<ObjectHeader>
}

enum Layout {
  static let cellCount = 8
  static let scratchWords = 16
  static var state: UnsafeMutablePointer<KernelState> {
    kernelMemory().assumingMemoryBound(to: KernelState.self)
  }
  static var object: UnsafeMutablePointer<ObjectHeader> {
    (kernelMemory() + 1024).assumingMemoryBound(to: ObjectHeader.self)
  }
  static var cells: UnsafeMutableBufferPointer<HandleCell> {
    UnsafeMutableBufferPointer(
      start: (kernelMemory() + 2048).assumingMemoryBound(to: HandleCell.self), count: cellCount)
  }
  static var scratch: UnsafeMutableBufferPointer<UInt64> {
    UnsafeMutableBufferPointer(
      start: (kernelMemory() + 8192).assumingMemoryBound(to: UInt64.self), count: scratchWords)
  }
}

struct ProcessContext: HandleCallContext, LogCallContext, TimeCallClock, SystemInfoContext {
  var userRange: Range<UInt64> { rangeBegin()..<rangeEnd() }
  mutating func readWords(from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>)
    -> Bool
  {
    copyWordsFromUser(from: address, into: destination, range: userRange, primitive: Unprivileged())
  }
  mutating func readBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer)
    -> Bool
  {
    copyBytesFromUser(from: address, into: destination, range: userRange, primitive: Unprivileged())
  }
  mutating func writeBytes(to address: UInt64, from source: UnsafeRawBufferPointer) -> Bool {
    copyBytesToUser(to: address, from: source, range: userRange, primitive: Unprivileged())
  }
  mutating func withWriter<R>(_ body: (inout HandleTable, inout Lifecycle) -> R) -> R {
    body(&Layout.state.pointee.table, &Layout.state.pointee.lifecycle)
  }
  mutating func withRead<R>(_ body: (HandleReadView, inout Lifecycle) -> R) -> R {
    body(Layout.state.pointee.table.reader, &Layout.state.pointee.lifecycle)
  }

  mutating func appendRecord(
    level: UInt32, subsystem: UnsafeRawBufferPointer, category: UnsafeRawBufferPointer,
    message: UnsafeRawBufferPointer
  ) {
    let state = Layout.state
    var digest = state.pointee.logDigest
    Script.mix(level: level, into: &digest)
    Script.mix(subsystem, into: &digest)
    Script.mix(category, into: &digest)
    Script.mix(message, into: &digest)
    state.pointee.logDigest = digest
    state.pointee.logRecords += 1
  }

  /// Monotonic and boot time advance by one tick per read; no other clock
  /// exists in this composition.
  func read(clock: UInt32) -> UInt64? {
    guard clock <= 1 else { return nil }
    Layout.state.pointee.ticks += Published.tick
    return Layout.state.pointee.ticks
  }

  mutating func copyInfo(topic: UInt32, version _: UInt32, into: UnsafeMutableRawBufferPointer) {
    for index in into.indices { into[index] = 0 }
    guard topic == 0, into.count >= 32 else { return }
    into.storeBytes(of: Published.osCalVer.littleEndian, toByteOffset: 0, as: UInt32.self)
    into.storeBytes(of: Published.libTesseraAbi.littleEndian, toByteOffset: 4, as: UInt32.self)
    into.storeBytes(of: Published.buildId.littleEndian, toByteOffset: 8, as: UInt64.self)
  }
}

/// The composition: each call goes to the provider that owns its number, and
/// an argument block is copied from the process through the unprivileged
/// accessors.
struct Composition: CallProvider {
  var handles = HandleCalls(context: ProcessContext())
  var log = LogCalls(context: ProcessContext())
  var time = TimeCalls(clock: ProcessContext())
  var info = SystemInfoCalls(context: ProcessContext())

  func argumentCount(for number: UInt64) -> UInt32? {
    handles.argumentCount(for: number) ?? log.argumentCount(for: number)
      ?? time.argumentCount(for: number) ?? info.argumentCount(for: number)
  }
  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    copyWordsFromUser(
      from: address, into: destination, range: rangeBegin()..<rangeEnd(),
      primitive: Unprivileged())
  }
  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    if handles.argumentCount(for: number) != nil {
      return handles.invoke(number: number, words: words)
    }
    if log.argumentCount(for: number) != nil { return log.invoke(number: number, words: words) }
    if time.argumentCount(for: number) != nil { return time.invoke(number: number, words: words) }
    if info.argumentCount(for: number) != nil { return info.invoke(number: number, words: words) }
    return CallResult(status: syscallStatus(10, 1))
  }
}

func fail(_ line: StaticString) -> Never { finish(line.utf8Start, 1) }

/// Build the process's handle table and return its first handle name.
@_cdecl("probe_kernel_start")
public func kernelStart() -> UInt64 {
  guard MemoryLayout<KernelState>.size <= 1024, MemoryLayout<ObjectHeader>.size <= 1024,
    MemoryLayout<HandleCell>.stride * Layout.cellCount <= 6144
  else { fail("LIBTESSERA-PROBE-FAILED kernel memory layout\n") }
  guard
    let header = ObjectHeader(
      source: KoidSource(), ownerJob: 1, kind: TarwinKind.job,
      maximumRights: TarwinRights.defaultCreated),
    let table = HandleTable(storage: Layout.cells, salt: 7)
  else { fail("LIBTESSERA-PROBE-FAILED kernel objects\n") }
  Layout.object.initialize(to: header)
  Layout.state.initialize(to: KernelState(table: table, object: Layout.object))
  guard
    case .installed(let name) = Layout.state.pointee.table.install(
      UnsafePointer(Layout.object), rights: TarwinRights.defaultCreated)
  else { fail("LIBTESSERA-PROBE-FAILED first handle\n") }
  return name
}

/// The verdict word the process left in its image header.
func processVerdict() -> UInt64 {
  var word: UInt64 = 0
  guard userLoad64(imageBase() + 24, &word) == 0 else {
    fail("LIBTESSERA-PROBE-FAILED image header unreadable\n")
  }
  return word
}

let userPassVerdict: UInt64 = 0x5441_5257_494e_4f4b

/// The process ended on a system-call instruction outside LibTessera
/// (`TARWIN-S0001`), the probe's planned last step. The verdict it left and
/// the kernel's own record of its calls must agree.
func processTerminatedForOrigin() -> Never {
  let state = Layout.state
  let verdict = processVerdict()
  guard verdict == userPassVerdict else {
    let line: StaticString = "LIBTESSERA-PROBE-FAILED process check ??\n"
    let text = UnsafeMutableRawPointer(Layout.scratch.baseAddress!).assumingMemoryBound(
      to: UInt8.self)
    for index in 0...line.utf8CodeUnitCount { text[index] = line.utf8Start[index] }
    if verdict < 100 {
      text[line.utf8CodeUnitCount - 3] = 0x30 + UInt8(verdict / 10)
      text[line.utf8CodeUnitCount - 2] = 0x30 + UInt8(verdict % 10)
    }
    finish(text, 1)
  }
  // Every handle the process held is closed.
  guard state.pointee.lifecycle.lastClosed == 1,
    state.pointee.object.pointee.handleReferenceCount == 0, state.pointee.calls > 0
  else { fail("LIBTESSERA-PROBE-FAILED handles after the calls\n") }
  // The log holds exactly the records the process wrote, byte for byte, and
  // the clock was read exactly as often as the process read it.
  guard state.pointee.logRecords == 2, state.pointee.logDigest == Script.expectedDigest()
  else { fail("LIBTESSERA-PROBE-FAILED log records differ\n") }
  guard state.pointee.ticks == Script.clockReads * Published.tick else {
    fail("LIBTESSERA-PROBE-FAILED clock reads differ\n")
  }
  finish(passLine.utf8Start, 0)
}

let passLine: StaticString = "LIBTESSERA-PROBE-PASSED\n"

/// LibTessera's executable range, as the loader would record it (§10.1).
func libraryCode() -> Range<UInt64> {
  var begin: UInt64 = 0
  var end: UInt64 = 0
  guard userLoad64(imageBase() + 8, &begin) == 0, userLoad64(imageBase() + 16, &end) == 0,
    begin < end
  else { fail("LIBTESSERA-PROBE-FAILED image header\n") }
  return begin..<end
}

/// One synchronous trap from the process. Returns only to resume it.
@_cdecl("probe_trap")
public func trap(
  _ frame: UnsafeMutablePointer<UInt64>, _ cause: UInt64, _ status: UInt64, _ pc: UInt64
) {
  var provider = Composition()
  let range = rangeBegin()..<rangeEnd()
  Layout.state.pointee.calls += 1
  #if arch(arm64)
    let gprs = UnsafeMutableBufferPointer(start: frame, count: 31)
    switch dispatchArm64EL0(
      esr: cause, spsr: status, elr: pc, gprs: gprs, libraryCode: libraryCode(),
      userRange: range, scratch: Layout.scratch, provider: &provider)
    {
    case .resumeEL0: return
    case .terminateBadOrigin: processTerminatedForOrigin()
    case .stopCaller: fail("LIBTESSERA-PROBE-FAILED unexpected process exit\n")
    case .otherSynchronousException: fail("LIBTESSERA-PROBE-FAILED process fault\n")
    case .invalidKernelFrame: fail("LIBTESSERA-PROBE-FAILED kernel frame\n")
    }
  #elseif arch(riscv64)
    let gprs = UnsafeMutableBufferPointer(start: frame, count: 32)
    switch dispatchRv64EL0(
      scause: cause, sstatus: status, sepc: pc, gprs: gprs, libraryCode: libraryCode(),
      userRange: range, scratch: Layout.scratch, provider: &provider)
    {
    case .resumeUser: return
    case .terminateBadOrigin: processTerminatedForOrigin()
    case .stopCaller: fail("LIBTESSERA-PROBE-FAILED unexpected process exit\n")
    case .otherSynchronousException: fail("LIBTESSERA-PROBE-FAILED process fault\n")
    case .invalidKernelFrame: fail("LIBTESSERA-PROBE-FAILED kernel frame\n")
    }
  #elseif arch(x86_64)
    let saved = UnsafeMutableRawPointer(frame).assumingMemoryBound(to: X64SyscallFrame.self)
    switch dispatchX64Syscall(
      frame: &saved.pointee, libraryCode: libraryCode(), userRange: range,
      scratch: Layout.scratch, provider: &provider)
    {
    case .resumeUser: return
    case .terminateBadOrigin: processTerminatedForOrigin()
    case .stopCaller: fail("LIBTESSERA-PROBE-FAILED unexpected process exit\n")
    }
  #endif
}
