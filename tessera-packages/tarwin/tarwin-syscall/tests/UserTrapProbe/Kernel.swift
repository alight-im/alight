// Kernel half of the user-trap probe. It owns a real handle table holding one
// object, and answers the process's system calls through the package's own
// trap decoder, dispatcher and handle provider. Nothing here knows which calls
// the process will make.
import TarwinABI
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
/// The address range user mappings may occupy. It is wider than what the
/// process has mapped, and in this identity-mapped probe it even contains the
/// kernel's own pages, so only the unprivileged access itself stands between
/// a system-call argument and memory the process may not touch.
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
  var retired = 0
  var invalidated = 0
  var lastClosed = 0
  mutating func retire(_: UnsafePointer<ObjectHeader>) { retired += 1 }
  mutating func invalidate(_: UInt64) { invalidated += 1 }
  mutating func lastHandleClosed(koid _: UInt64, kind _: UInt32) { lastClosed += 1 }
}

struct KernelState: ~Copyable {
  var table: HandleTable
  var lifecycle = Lifecycle()
  var calls = 0
  let object: UnsafeMutablePointer<ObjectHeader>
}

/// The probe's kernel memory: one state record, one object, the handle cells
/// and the dispatcher's scratch words, carved from a zeroed region the boot
/// code reserves.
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

struct ProcessContext: HandleCallContext {
  var userRange: Range<UInt64> { rangeBegin()..<rangeEnd() }
  mutating func readWords(from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>)
    -> Bool
  {
    copyWordsFromUser(from: address, into: destination, range: userRange, primitive: Unprivileged())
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
}

func fail(_ line: StaticString) -> Never { finish(line.utf8Start, 1) }

/// Build the process's handle table and return its first handle name.
@_cdecl("probe_kernel_start")
public func kernelStart() -> UInt64 {
  guard MemoryLayout<KernelState>.size <= 1024, MemoryLayout<ObjectHeader>.size <= 1024,
    MemoryLayout<HandleCell>.stride * Layout.cellCount <= 6144
  else { fail("USER-TRAP-PROBE-FAILED kernel memory layout\n") }
  guard
    let header = ObjectHeader(
      source: KoidSource(), ownerJob: 1, kind: TarwinKind.job,
      maximumRights: TarwinRights.defaultCreated),
    let table = HandleTable(storage: Layout.cells, salt: 7)
  else { fail("USER-TRAP-PROBE-FAILED kernel objects\n") }
  Layout.object.initialize(to: header)
  Layout.state.initialize(to: KernelState(table: table, object: Layout.object))
  guard
    case .installed(let name) = Layout.state.pointee.table.install(
      UnsafePointer(Layout.object), rights: TarwinRights.defaultCreated)
  else { fail("USER-TRAP-PROBE-FAILED first handle\n") }
  return name
}

/// The process ended on a system-call instruction outside LibTessera
/// (`TARWIN-S0001`). That is the probe's planned last step: the verdict the
/// process left behind and the kernel's own record must agree.
func processTerminatedForOrigin() -> Never {
  let state = Layout.state
  var verdict: UInt64 = 0
  guard userLoad64(imageBase() + 24, &verdict) == 0 else {
    fail("USER-TRAP-PROBE-FAILED verdict unreadable\n")
  }
  guard verdict == userPassVerdict else {
    // Name the process's failed check (a small number) in the line.
    let line: StaticString = "USER-TRAP-PROBE-FAILED process check ?\n"
    let text = UnsafeMutableRawPointer(Layout.scratch.baseAddress!).assumingMemoryBound(
      to: UInt8.self)
    for index in 0...line.utf8CodeUnitCount { text[index] = line.utf8Start[index] }
    if verdict < 10 { text[line.utf8CodeUnitCount - 2] = 0x30 + UInt8(verdict) }
    finish(text, 1)
  }
  // Every handle the process held is closed: the object lost its last handle
  // exactly once, and no closeable reference remains.
  guard state.pointee.lifecycle.lastClosed == 1,
    state.pointee.object.pointee.handleReferenceCount == 0, state.pointee.calls > 0
  else { fail("USER-TRAP-PROBE-FAILED kernel state after the calls\n") }
  finish(passLine.utf8Start, 0)
}

/// What the process writes at its image's verdict word after every check.
let userPassVerdict: UInt64 = 0x5441_5257_494e_4f4b

let passLine: StaticString = "USER-TRAP-PROBE-PASSED\n"

/// LibTessera's executable range, as the loader would record it (§10.1).
func libraryCode() -> Range<UInt64> {
  var begin: UInt64 = 0
  var end: UInt64 = 0
  guard userLoad64(imageBase() + 8, &begin) == 0, userLoad64(imageBase() + 16, &end) == 0,
    begin < end
  else { fail("USER-TRAP-PROBE-FAILED image header\n") }
  return begin..<end
}

/// One synchronous trap from the process. Returns only to resume it.
/// `cause`, `status` and `pc` are the architecture's exception registers.
@_cdecl("probe_trap")
public func trap(
  _ frame: UnsafeMutablePointer<UInt64>, _ cause: UInt64, _ status: UInt64, _ pc: UInt64
) {
  var provider = HandleCalls(context: ProcessContext())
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
    case .stopCaller: fail("USER-TRAP-PROBE-FAILED unexpected process exit\n")
    case .otherSynchronousException: fail("USER-TRAP-PROBE-FAILED process fault\n")
    case .invalidKernelFrame: fail("USER-TRAP-PROBE-FAILED kernel frame\n")
    }
  #elseif arch(riscv64)
    let gprs = UnsafeMutableBufferPointer(start: frame, count: 32)
    switch dispatchRv64EL0(
      scause: cause, sstatus: status, sepc: pc, gprs: gprs, libraryCode: libraryCode(),
      userRange: range, scratch: Layout.scratch, provider: &provider)
    {
    case .resumeUser: return
    case .terminateBadOrigin: processTerminatedForOrigin()
    case .stopCaller: fail("USER-TRAP-PROBE-FAILED unexpected process exit\n")
    case .otherSynchronousException: fail("USER-TRAP-PROBE-FAILED process fault\n")
    case .invalidKernelFrame: fail("USER-TRAP-PROBE-FAILED kernel frame\n")
    }
  #elseif arch(x86_64)
    // The entry body saves the registers in X64SyscallFrame's order.
    let saved = UnsafeMutableRawPointer(frame).assumingMemoryBound(to: X64SyscallFrame.self)
    switch dispatchX64Syscall(
      frame: &saved.pointee, libraryCode: libraryCode(), userRange: range,
      scratch: Layout.scratch, provider: &provider)
    {
    case .resumeUser: return
    case .terminateBadOrigin: processTerminatedForOrigin()
    case .stopCaller: fail("USER-TRAP-PROBE-FAILED unexpected process exit\n")
    }
  #endif
}
