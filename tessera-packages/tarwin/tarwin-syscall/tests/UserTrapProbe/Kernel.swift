// Kernel half of the user-trap probe. It owns a real handle table holding one
// object, an event registry, a wait table and the kernel side of the namespace
// boundary, and answers the process's system calls through the package's own
// trap decoder, dispatcher and providers, composed the way a kernel composes
// them. Nothing here knows which calls the process will make.
import TarwinABI
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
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

/// A signal word changed: wake the synchronous waiters it satisfies, as the
/// object's notification path does (Tarwin §9.6).
func published(_ object: UnsafePointer<ObjectHeader>) {
  Layout.state.pointee.publications += 1
  _ = wakeObjectWaiters(UnsafePointer(Layout.objectWaits), object: object) { _ in
    // One thread, and it is the one publishing: nobody can be asleep.
    fail("USER-TRAP-PROBE-FAILED woke a sleeper that cannot exist\n")
  }
}

struct Lifecycle: HandleRetirement {
  var retired = 0
  var invalidated = 0
  var lastClosed = 0
  mutating func retire(_: UnsafePointer<ObjectHeader>) { retired += 1 }
  mutating func invalidate(_: UInt64) { invalidated += 1 }
  mutating func lastHandleClosed(koid: UInt64, kind: UInt32) {
    lastClosed += 1
    // The peer of a closed EventPair end learns of it here.
    if kind == TarwinKind.event || kind == TarwinKind.eventPair {
      for index in 0..<Layout.eventRecordCount {
        if Layout.events[index].lastHandleClosed(koid: koid, notify: published) { break }
      }
    }
  }
}

/// What the namespace boundary was last asked to forward to its service.
struct Forwarded {
  var count = 0
  var number: UInt64 = 0
  var words: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
    (0, 0, 0, 0, 0, 0, 0, 0, 0)
}

struct KernelState: ~Copyable {
  var table: HandleTable
  var lifecycle = Lifecycle()
  var calls = 0
  /// Event records already handed to a creator: the standalone event, the pair.
  var eventUsed: (Bool, Bool) = (false, false)
  var publications = 0
  var forwarded = Forwarded()
  var firstName: UInt64 = 0
  let object: UnsafeMutablePointer<ObjectHeader>
}

/// The probe's kernel memory: one state record, one object, the handle cells,
/// the dispatcher's scratch words, three event headers with their two records
/// and the two wait tables, carved from a zeroed region the boot code reserves.
enum Layout {
  static let cellCount = 8
  static let scratchWords = 16
  static let eventHeaderCount = 3
  static let eventRecordCount = 2
  static let bucketCount = 4
  /// Headers 0 is the standalone event, 1 and 2 the two ends of the pair.
  static var eventHeaders: UnsafeMutablePointer<ObjectHeader> {
    (kernelMemory() + 9216).assumingMemoryBound(to: ObjectHeader.self)
  }
  static var events: UnsafeMutablePointer<EventEndpoints> {
    (kernelMemory() + 12288).assumingMemoryBound(to: EventEndpoints.self)
  }
  /// Object waits and address waits are separate key spaces, so separate tables.
  static var objectWaits: UnsafeMutablePointer<AddressQueue> {
    (kernelMemory() + 12800).assumingMemoryBound(to: AddressQueue.self)
  }
  static var addressWaits: UnsafeMutablePointer<AddressQueue> {
    (kernelMemory() + 13056).assumingMemoryBound(to: AddressQueue.self)
  }
  static func buckets(_ table: Int) -> UnsafeMutableBufferPointer<AddressBucket> {
    UnsafeMutableBufferPointer(
      start: (kernelMemory() + 13312 + table * 512).assumingMemoryBound(to: AddressBucket.self),
      count: bucketCount)
  }
  /// One thread, so one sleeper slot in each table.
  static func sleepers(_ table: Int) -> UnsafeMutableBufferPointer<AddressSleeper> {
    UnsafeMutableBufferPointer(
      start: (kernelMemory() + 14336 + table * 512).assumingMemoryBound(to: AddressSleeper.self),
      count: 1)
  }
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

func callError(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 1)) }

/// The event registry: fixed storage for one standalone event and one pair.
extension ProcessContext: EventNamespace {
  mutating func withNewEvent(
    pair: Bool, _ body: (inout EventEndpoints, inout HandleTable) -> CallResult
  ) -> CallResult {
    let state = Layout.state
    let used = pair ? state.pointee.eventUsed.1 : state.pointee.eventUsed.0
    guard !used else { return callError(33) }
    if pair { state.pointee.eventUsed.1 = true } else { state.pointee.eventUsed.0 = true }
    let result = body(&Layout.events[pair ? 1 : 0], &state.pointee.table)
    // The creator's references end here; the handles now keep the objects.
    let range = pair ? 1..<3 : 0..<1
    for index in range where Layout.eventHeaders[index].release() == .destroy {
      state.pointee.lifecycle.retire(UnsafePointer(Layout.eventHeaders + index))
    }
    return result
  }

  mutating func withEvent(
    named name: UInt64,
    _ body: (borrowing EventEndpoints, borrowing HandleTable, (UnsafePointer<ObjectHeader>) -> Void)
      -> CallResult
  ) -> CallResult {
    let state = Layout.state
    let kind: UInt32
    switch state.pointee.table.reader.pinWithinEpoch(name, kind: 0, need: 0) {
    case .invalidHandle: return callError(2)
    case .wrongType: return callError(3)
    case .accessDenied: return callError(4)
    case .found(let grant):
      kind = grant.header.pointee.kind
      grant.drop { state.pointee.lifecycle.retire($0) }
    }
    guard kind == TarwinKind.event || kind == TarwinKind.eventPair else { return callError(3) }
    return body(Layout.events[kind == TarwinKind.eventPair ? 1 : 0], state.pointee.table, published)
  }
}

/// A wait word of the process, reached only through the unprivileged
/// accessors. The probe's memory is identity mapped, so the address is the
/// physical one.
struct WaitWord: PinnedWaitWord {
  let address: UInt64
  let width: UInt32
  var physical: WaitAddress {
    WaitAddress(frame: address >> 12, offset: UInt32(truncatingIfNeeded: address & 4095))
  }
  func load() -> UInt64? {
    var value: UInt64 = 0
    for index in 0..<UInt64(width) {
      var byte: UInt8 = 0
      guard userLoad8(address + index, &byte) == 0 else { return nil }
      value |= UInt64(byte) << (index * 8)
    }
    return value
  }
}

/// The scheduler's side of waiting. With one thread and no timer nothing may
/// ever be put to sleep: a wait either completes at once or is refused.
extension ProcessContext: WaitCallContext, ObjectWaitParkContext {
  var waits: UnsafePointer<AddressQueue> { UnsafePointer(Layout.addressWaits) }
  var objectWaits: UnsafePointer<AddressQueue> { UnsafePointer(Layout.objectWaits) }
  var threadSlot: Int { 0 }
  func withReadable<R>(_ address: UInt64, width: UInt32, _ body: (WaitWord) -> R) -> R? {
    let word = WaitWord(address: address, width: width)
    guard userBufferInRange(address, UInt64(width), rangeBegin(), rangeEnd()), word.load() != nil
    else { return nil }
    return body(word)
  }
  func critical<R>(_ body: () -> R) -> R { body() }
  /// Time stands at one tick: a deadline of 1 has passed, a later one has not.
  func monotonic() -> UInt64 { 1 }
  func liveOwner32(encodedWord: UInt32) -> UInt64 { 0 }
  func change(_ event: AddressChange, deadline: UInt64) {
    fail("USER-TRAP-PROBE-FAILED a wait would have slept\n")
  }
  func park(_ ticket: SleepTicket) -> WaitEnd {
    fail("USER-TRAP-PROBE-FAILED a wait would have slept\n")
  }
  func withWaitObject(
    name: UInt64, mask: UInt32, _ body: (UnsafePointer<ObjectHeader>) -> SplitWaitResult
  ) -> SplitWaitResult {
    let state = Layout.state
    switch state.pointee.table.reader.pinWithinEpoch(name, kind: 0, need: TarwinRights.wait) {
    case .invalidHandle: return .completed(callError(2))
    case .wrongType: return .completed(callError(3))
    case .accessDenied: return .completed(callError(4))
    case .found(let grant):
      let result = body(grant.header)
      grant.drop { state.pointee.lifecycle.retire($0) }
      return result
    }
  }
}

/// The kernel side of the namespace boundary. It proves the handles, then
/// records what it would send to the Namespace service; there is no service.
extension ProcessContext: NamespaceContext {
  mutating func preflight(handle: UInt64, kind: UInt64, need: UInt64, port: UInt64)
    -> NamespaceOutcome?
  {
    let state = Layout.state
    func prove(_ name: UInt64, _ kind: UInt32, _ need: UInt64) -> NamespaceOutcome? {
      switch state.pointee.table.reader.pinWithinEpoch(name, kind: kind, need: need) {
      case .invalidHandle: return .invalidHandle
      case .wrongType: return .wrongType
      case .accessDenied: return .accessDenied
      case .found(let grant):
        grant.drop { state.pointee.lifecycle.retire($0) }
        return nil
      }
    }
    if kind != 0, let failure = prove(handle, UInt32(truncatingIfNeeded: kind), need) {
      return failure
    }
    if port != 0 { return prove(port, TarwinKind.port, TarwinRights.write) }
    return nil
  }
  mutating func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> NamespaceOutcome {
    let state = Layout.state
    state.pointee.forwarded.count += 1
    state.pointee.forwarded.number = number
    withUnsafeMutableBytes(of: &state.pointee.forwarded.words) { bytes in
      let slots = bytes.bindMemory(to: UInt64.self)
      for index in slots.indices { slots[index] = index < words.count ? words[index] : 0 }
    }
    return .submitted
  }
  mutating func watch(node: UInt64, mask: UInt64) -> (NamespaceOutcome?, UInt64) {
    (.unsupported, 0)
  }
  mutating func watchRead(watch: UInt64, out: UInt64, outBytes: UInt64)
    -> (NamespaceOutcome?, UInt64)
  {
    (.unsupported, 0)
  }
  mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
    userBufferInRange(address, count, rangeBegin(), rangeEnd())
  }
}

/// The composition: each provider owns its own call numbers, and the one
/// adapter around them copies an argument block that did not fit in registers.
typealias Composition = UserCopyProvider<
  CallProviderRouter<
    HandleCalls<ProcessContext>,
    CallProviderRouter<
      EventCalls<ProcessContext>,
      CallProviderRouter<
        NamespaceCalls<ProcessContext>,
        CallProviderRouter<ObjectWaitCalls<ProcessContext>, WaitCalls<ProcessContext>>
      >
    >
  >, Unprivileged
>

func composition() -> Composition {
  let context = ProcessContext()
  return UserCopyProvider(
    domain: CallProviderRouter(
      first: HandleCalls(context: context),
      second: CallProviderRouter(
        first: EventCalls(context: context),
        second: CallProviderRouter(
          first: NamespaceCalls(context: context),
          second: CallProviderRouter(
            first: ObjectWaitCalls(context: context), second: WaitCalls(context: context))))),
    primitive: Unprivileged(), userRange: rangeBegin()..<rangeEnd())
}

func fail(_ line: StaticString) -> Never { finish(line.utf8Start, 1) }

/// Build the process's handle table and return its first handle name.
@_cdecl("probe_kernel_start")
public func kernelStart() -> UInt64 {
  guard MemoryLayout<KernelState>.size <= 1024, MemoryLayout<ObjectHeader>.stride <= 1024,
    MemoryLayout<HandleCell>.stride * Layout.cellCount <= 6144,
    MemoryLayout<EventEndpoints>.stride * Layout.eventRecordCount <= 512,
    MemoryLayout<AddressQueue>.size <= 256,
    MemoryLayout<AddressBucket>.stride * Layout.bucketCount <= 512,
    MemoryLayout<AddressSleeper>.stride <= 512
  else { fail("USER-TRAP-PROBE-FAILED kernel memory layout\n") }
  // The process's first object is a directory it may rename entries in.
  let nodeRights = TarwinRights.defaultCreated | TarwinRights.create | TarwinRights.delete
  let koids = KoidSource()
  guard
    let header = ObjectHeader(
      source: koids, ownerJob: 1, kind: TarwinKind.node, maximumRights: nodeRights),
    let table = HandleTable(storage: Layout.cells, salt: 7)
  else { fail("USER-TRAP-PROBE-FAILED kernel objects\n") }
  Layout.object.initialize(to: header)
  Layout.state.initialize(to: KernelState(table: table, object: Layout.object))

  for index in 0..<Layout.eventHeaderCount {
    guard
      let event = ObjectHeader(
        source: koids, ownerJob: 1, kind: index == 0 ? TarwinKind.event : TarwinKind.eventPair,
        maximumRights: EventEndpoints.initialRights)
    else { fail("USER-TRAP-PROBE-FAILED event objects\n") }
    (Layout.eventHeaders + index).initialize(to: event)
  }
  let headers = UnsafePointer(Layout.eventHeaders)
  guard let single = EventEndpoints(first: headers),
    let pair = EventEndpoints(first: headers + 1, second: headers + 2)
  else { fail("USER-TRAP-PROBE-FAILED event records\n") }
  Layout.events.initialize(to: single)
  (Layout.events + 1).initialize(to: pair)

  for table in 0..<2 {
    for index in 0..<Layout.bucketCount {
      Layout.buckets(table).initializeElement(at: index, to: AddressBucket())
    }
    Layout.sleepers(table).initializeElement(at: 0, to: AddressSleeper())
  }
  guard
    let objectWaits = AddressQueue(
      buckets: Layout.buckets(0), sleepers: Layout.sleepers(0), pageBytes: 4096),
    let addressWaits = AddressQueue(
      buckets: Layout.buckets(1), sleepers: Layout.sleepers(1), pageBytes: 4096)
  else { fail("USER-TRAP-PROBE-FAILED wait tables\n") }
  Layout.objectWaits.initialize(to: objectWaits)
  Layout.addressWaits.initialize(to: addressWaits)

  guard
    case .installed(let name) = Layout.state.pointee.table.install(
      UnsafePointer(Layout.object), rights: nodeRights)
  else { fail("USER-TRAP-PROBE-FAILED first handle\n") }
  Layout.state.pointee.firstName = name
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
    // Name the process's failed check, in decimal, in the line.
    let line: StaticString = "USER-TRAP-PROBE-FAILED process check ??\n"
    let text = UnsafeMutableRawPointer(Layout.scratch.baseAddress!).assumingMemoryBound(
      to: UInt8.self)
    for index in 0...line.utf8CodeUnitCount { text[index] = line.utf8Start[index] }
    if verdict < 100 {
      text[line.utf8CodeUnitCount - 3] = 0x30 + UInt8(verdict / 10)
      text[line.utf8CodeUnitCount - 2] = 0x30 + UInt8(verdict % 10)
    }
    finish(text, 1)
  }
  // Every handle the process held is closed: each of the four objects lost
  // its last handle exactly once, and no closeable reference remains.
  guard state.pointee.lifecycle.lastClosed == 4,
    state.pointee.object.pointee.handleReferenceCount == 0, state.pointee.calls > 0,
    state.pointee.table.count == 0
  else { fail("USER-TRAP-PROBE-FAILED kernel state after the calls\n") }
  // The events were created once each, their last references went with their
  // handles, and their signal words changed (the process saw each change
  // through Object.wait; a refused Object.signal changes nothing).
  for index in 0..<Layout.eventHeaderCount {
    guard Layout.eventHeaders[index].handleReferenceCount == 0 else {
      fail("USER-TRAP-PROBE-FAILED an event kept a handle\n")
    }
  }
  guard state.pointee.eventUsed == (true, true),
    state.pointee.lifecycle.retired == Layout.eventHeaderCount, state.pointee.publications > 0
  else { fail("USER-TRAP-PROBE-FAILED event state after the calls\n") }
  // Exactly one Node.rename passed every check. Its nine arguments did not
  // fit in registers, so the last ones came through the argument block; the
  // ninth is the process's checksum of the others (see User.swift), which
  // holds only when every word arrived in its own position.
  let sent = state.pointee.forwarded
  let w = sent.words
  guard sent.count == 1, sent.number == TarwinCall.nodeRename,
    w.0 == state.pointee.firstName, w.3 == state.pointee.firstName, w.7 == 0,
    w.8 == renameChecksum(w.1, w.2, w.4, w.5, w.6)
  else { fail("USER-TRAP-PROBE-FAILED the argument block arrived wrong\n") }
  finish(passLine.utf8Start, 0)
}

/// The ninth argument the process gives Node.rename: a mix of the path
/// addresses, lengths and flags in which no two of them can be exchanged.
func renameChecksum(_ from: UInt64, _ fromBytes: UInt64, _ to: UInt64, _ toBytes: UInt64, _ flags: UInt64)
  -> UInt64
{
  var sum: UInt64 = 0x9e37_79b9_7f4a_7c15
  sum = (sum ^ from) &* 0x0000_0100_0000_01b3
  sum = (sum ^ fromBytes) &* 0x0000_0100_0000_01b3
  sum = (sum ^ to) &* 0x0000_0100_0000_01b3
  sum = (sum ^ toBytes) &* 0x0000_0100_0000_01b3
  sum = (sum ^ flags) &* 0x0000_0100_0000_01b3
  return sum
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
  var provider = composition()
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
