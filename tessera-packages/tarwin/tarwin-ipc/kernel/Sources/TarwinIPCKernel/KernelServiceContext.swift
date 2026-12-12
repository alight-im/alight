import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSched
import TarwinSync
import TarwinSyscall

/// Why a thread that gave up its CPU inside `ServiceCallMachine.onCPU` runs
/// again.
public enum ServiceResume: Equatable {
  /// It never left, or the scheduler runs it again: it was switched to,
  /// woken, or took its scheduling context back.
  case resumed
  /// Its direct wait ended because the deadline passed.
  case timeout
  /// Its direct wait ended because the thread is being stopped.
  case cancelled
}

/// What the synchronous calls need from the kernel beyond `CallMachine`: a
/// direct-switch handle for the calling CPU's scheduler state, the
/// scheduler's propagation graph and the service notification between CPUs
/// (Tarwin §16.4, §12.5). `CPU` is the handle type handed to `onCPU`; it may
/// copyably name pinned noncopyable processor state, as the production
/// scheduler's direct CPU does.
///
/// The kernel that supplies this also owns the paths no system call drives,
/// each a call of `KernelServiceSpace` on the CPU concerned with preemption
/// off: `runWork` from the service notification's handler, the exact deadline
/// and cancellation ending of a receiver or donated caller, and `threadExited`
/// when a thread ends. A composition whose direct operations do not carry a
/// donated call's deadline instead arms a timer for `nextDeadline(on:)` and
/// calls `expire`; the two expiry ownership forms are alternatives, never two
/// authorities for the same donation.
public protocol ServiceCallMachine: CallMachine, PortCompletionLendingMachine {
  associatedtype CPU: DirectSwitchCPU

  /// The calling thread, as the scheduler names it.
  @_semantics("tarwin.context.any") var thread: UInt64 { get }

  /// Run `body` with preemption off on the CPU the calling thread runs on,
  /// with that CPU's scheduler state and index. When `body` leaves the state
  /// running another thread, or none (the caller parked in Service.receive,
  /// lent its scheduling context to a server, or gave one back with a
  /// reply), switch to the thread the state runs, selecting one when it runs
  /// none, before preemption comes back, and return once the calling thread
  /// runs again. `body` has dropped every lock by then.
  ///
  /// A caller still off its processor when `deadline` passes, or when it is
  /// told to stop, is taken out of the exact wait it owns on its CPU: a
  /// parked Service.receive is withdrawn, and a donated synchronous call is
  /// expired or cancelled. It resumes with `.timeout` or `.cancelled`.
  func onCPU<R>(deadline: UInt64, _ body: (inout CPU, UInt32) -> R) -> (R, ServiceResume)

  /// Run `body` on the scheduler's propagation graph under its lock, with
  /// the scheduler's reading of a thread's own class and its way to make a
  /// thread run at an inherited class (IP-050). Called under a channel's
  /// lock; it takes only the scheduler's locks.
  @_semantics("tarwin.context.any") func withPropagation<R>(
    _ body: (inout WaitPropagation, (UInt64) -> UInt8?, (UInt64, UInt8) -> Bool) -> R
  ) -> R

  /// Send `cpu` the service notification: its handler calls
  /// `KernelServiceSpace.runWork`. May run under a channel's lock; it only
  /// raises the interrupt.
  @_semantics("tarwin.context.any") func notifyService(cpu: UInt32)
}

/// One thread's share of the synchronous calls: the word that records an
/// inline delivery into its message area, and the blocking call it is in.
@safe
public struct KernelServiceThread {
  var size = ChannelSize()
  /// The caller's end of its blocking call, referenced until the call ends.
  var endpoint: UnsafePointer<ObjectHeader>?
  var service: UInt64 = 0
  /// The last look found a message that is not the reply at the head.
  var behind = false
  /// The end, referenced, whose direct request is still in the message
  /// area with its handles in transit: the thread's table had no room for
  /// them when it ran (IP-080).
  var request: UnsafePointer<ObjectHeader>?
  // Invariant: comparing with nil dereferences nothing.
  var retained: Bool { unsafe request != nil }

  @_semantics("tarwin.context.any")
  // Invariant: nil refers to no object; the slot takes a live end before
  // it is read.
  public init() { unsafe endpoint = nil }
}

/// Where a thread's synchronous message area lies in the page its thread
/// control block starts. The fused `Thread.spawn` gives every thread one
/// zeroed control page (EX-167), whose first 64 bytes are the control block.
/// Bytes 64 through 223 are the §16.4 area: 128 payload bytes followed by
/// four handle names. The rest of the page stays with the thread.
///
/// A kernel that pins each control page for its thread's lifetime and maps
/// those pages consecutively in a kernel window constructs its
/// `KernelServiceAreas` with `init(threadControlPages:pageBytes:threads:grants:)`.
/// Direct delivery then writes the receiving process's own memory, with no
/// copy through a kernel buffer (IP-090).
public enum KernelServiceAreaLayout {
  public static var threadControlBlockBytes: Int { 64 }
  public static var messageBytesOffset: Int { 64 }
  public static var messageNamesOffset: Int { 192 }
  public static var endOffset: Int { 224 }
}

/// The per-thread message areas of Tarwin §16.4 rule 3: 128 bytes and four
/// handle names for each thread slot. Their storage is pinned for as long as
/// the areas exist. The strided form is the kernel window of the threads'
/// control pages described by `KernelServiceAreaLayout`; the default compact
/// form is kernel memory for kernels and tests that have not composed those
/// pages yet. A direct call or reply is written into the area of the thread
/// it switches to, which copies it to its own user buffer when it runs: a
/// switch never writes through the memory of a process that is not the one
/// running.
///
/// The handles of such a message leave the sender's table at the switch and
/// wait in kernel transit slots, never in user memory; the thread the area
/// belongs to installs them in its own process's table when it runs (IP-080).
/// A kernel calls `discard(slot:retire:)` when a thread ends, so handles it
/// never ran to take are closed with it.
@safe
public struct KernelServiceAreas: @unchecked Sendable {
  let bytes: UnsafeMutableRawBufferPointer
  let names: UnsafeMutableBufferPointer<UInt64>
  let grants: UnsafeMutableBufferPointer<ObjectGrant>
  let threads: UnsafeMutableBufferPointer<KernelServiceThread>
  /// Bytes between one thread's 128-byte message area and the next.
  let byteStride: Int
  /// `UInt64` elements between one thread's four-name area and the next.
  let nameStride: Int

  public static var areaBytes: Int { 128 }
  public static var areaNames: Int { 4 }

  /// The areas of a kernel that pins its thread control pages in one
  /// consecutive kernel window. `pages` is exactly `threads.count` pages of
  /// `pageBytes` bytes; every page carries the layout of
  /// `KernelServiceAreaLayout`, so each thread's payload bytes are at offset
  /// 64 and its handle names at offset 192 of its page. The base must be
  /// eight-byte aligned and the page stride must be a multiple of eight, so
  /// the names in every page are naturally aligned. `grants` is pinned,
  /// uninitialized transit storage as in the strided initializer.
  ///
  /// Returning nil leaves all three caller-owned buffers uninitialized. This
  /// is the production composition for the no-kernel-copy layout: it never
  /// falls back to compact kernel areas when a control page is short,
  /// misaligned, or not present for every thread.
  // Invariant: `pages`, `threads` and `grants` obey the pinned-storage
  // promise of the strided initializer whenever it succeeds; the exact
  // geometry checks below make the formed byte and name slices the disjoint
  // offsets of each control page.
  @_semantics("tarwin.context.any")
  public init?(
    threadControlPages pages: UnsafeMutableRawBufferPointer,
    pageBytes: Int,
    threads: UnsafeMutableBufferPointer<KernelServiceThread>,
    grants: UnsafeMutableBufferPointer<ObjectGrant>
  ) {
    guard threads.count > 0, pageBytes >= KernelServiceAreaLayout.endOffset,
      pageBytes % 8 == 0,
      pages.count % pageBytes == 0, pages.count / pageBytes == threads.count,
      let base = pages.baseAddress,
      UInt(bitPattern: base) % 8 == 0
    else { return nil }
    let byteBase = unsafe base.advanced(by: KernelServiceAreaLayout.messageBytesOffset)
    let nameAddress = unsafe base.advanced(by: KernelServiceAreaLayout.messageNamesOffset)
    let nameBase = unsafe UnsafeMutablePointer<UInt64>(OpaquePointer(nameAddress))
    unsafe self.init(
      threads: threads,
      bytes: unsafe UnsafeMutableRawBufferPointer(
        start: byteBase, count: pages.count - KernelServiceAreaLayout.messageBytesOffset),
      names: unsafe UnsafeMutableBufferPointer(
        start: nameBase,
        count: (pages.count - KernelServiceAreaLayout.messageNamesOffset) / 8),
      grants: grants,
      byteStride: pageBytes,
      nameStride: pageBytes / 8)
  }

  /// Pinned, uninitialized memory that outlives the areas: one
  /// `KernelServiceThread` per thread slot, 128 bytes, four names and four
  /// handles in transit each. `byteStride` is in bytes and `nameStride` in
  /// `UInt64` elements; each must be at least one area. Their defaults are
  /// the compact kernel-memory layout.
  // Invariant: The caller's promise above; every slot's area is inside the
  // buffer at its stride, which the counts are checked for.
  @_semantics("tarwin.context.any")
  public init?(
    threads: UnsafeMutableBufferPointer<KernelServiceThread>,
    bytes: UnsafeMutableRawBufferPointer, names: UnsafeMutableBufferPointer<UInt64>,
    grants: UnsafeMutableBufferPointer<ObjectGrant>, byteStride: Int = 128, nameStride: Int = 4
  ) {
    guard threads.count > 0, byteStride >= 128, nameStride >= 4,
      bytes.count >= 128, names.count >= 4, grants.count == threads.count * 4,
      threads.count - 1 <= (bytes.count - 128) / byteStride,
      threads.count - 1 <= (names.count - 4) / nameStride
    else { return nil }
    unsafe threads.initialize(repeating: KernelServiceThread())
    for slot in 0..<threads.count {
      let start = slot * nameStride
      unsafe UnsafeMutableBufferPointer(rebasing: names[start..<(start + 4)]).initialize(repeating: 0)
    }
    unsafe self.bytes = bytes
    unsafe self.names = names
    unsafe self.grants = grants
    unsafe self.threads = threads
    self.byteStride = byteStride
    self.nameStride = nameStride
  }

  // Invariant: As for `bytes(_:)`. A slot's storage is initialized only in
  // its first `size.handles` places while a message with handles is there.
  @_semantics("tarwin.context.any")
  func grants(_ slot: Int) -> UnsafeMutableBufferPointer<ObjectGrant> {
    unsafe precondition(UInt(bitPattern: slot) < UInt(bitPattern: threads.count))
    return unsafe UnsafeMutableBufferPointer(start: grants.baseAddress! + slot * 4, count: 4)
  }

  /// Close the handles still in transit in the area of thread `slot` and
  /// forget the message they came with. The thread is not running a
  /// synchronous call and never will again with this state: it ended, or
  /// its slot is about to be given to another thread.
  // Invariant: The thread whose area this is does not run, so nothing else
  // reads or writes the slot.
  @_semantics("tarwin.context.any")
  public func discard(slot: Int, retire: (UnsafePointer<ObjectHeader>) -> Void) {
    let state = unsafe thread(slot)
    let size = unsafe state.pointee.size
    if size.bytes != 0, size.handles != 0 {
      unsafe ServiceTransit.drop(grants(slot), count: size.handles, retire: retire)
    }
    unsafe state.pointee.size = ChannelSize()
    if let header = unsafe state.pointee.request {
      unsafe state.pointee.request = nil
      if unsafe header.pointee.release() == .destroy { unsafe retire(header) }
    }
  }

  /// The transaction of the request in the area of thread `slot`.
  // Invariant: As for `bytes(_:)`.
  @_semantics("tarwin.context.any")
  func transaction(_ slot: Int) -> UInt64 {
    let bytes = unsafe bytes(slot)
    var transaction: UInt64 = 0
    for index in 0..<8 { unsafe transaction |= UInt64(bytes[index]) << UInt64(index * 8) }
    return transaction
  }

  // Invariant: `slot` is a thread slot of the machine the areas were sized
  // for; the regions formed are inside the buffers checked at `init`.
  @_semantics("tarwin.context.any")
  func bytes(_ slot: Int) -> UnsafeMutableRawBufferPointer {
    unsafe precondition(UInt(bitPattern: slot) < UInt(bitPattern: threads.count))
    let start = slot * byteStride
    return unsafe UnsafeMutableRawBufferPointer(rebasing: bytes[start..<(start + 128)])
  }

  @_semantics("tarwin.context.any")
  func names(_ slot: Int) -> UnsafeMutableBufferPointer<UInt64> {
    // Invariant: `threads` is the pinned per-thread slab the initializer
    // was promised; the precondition is arithmetic on counts only.
    unsafe precondition(UInt(bitPattern: slot) < UInt(bitPattern: threads.count))
    let start = slot * nameStride
    // Invariant: `slot` is inside `threads` as just checked, so the four
    // names at `start` are inside the pinned names slab it strides.
    return unsafe UnsafeMutableBufferPointer(rebasing: names[start..<(start + 4)])
  }

  @_semantics("tarwin.context.any")
  func thread(_ slot: Int) -> UnsafeMutablePointer<KernelServiceThread> {
    // Invariant: `threads` is the pinned per-thread slab the initializer
    // was promised; the precondition is arithmetic on counts only.
    unsafe precondition(UInt(bitPattern: slot) < UInt(bitPattern: threads.count))
    // Invariant: `slot` is inside `threads` as just checked, and a nonempty
    // slab formed from the promised buffer has a base address.
    return unsafe threads.baseAddress! + slot
  }
}

@_semantics("tarwin.context.any")
private func done() -> CallResult { CallResult() }

@_semantics("tarwin.context.any")
private func serviceError(_ status: ChannelStatus) -> ServiceCallError {
  switch status {
  case .shouldWait: return .shouldWait
  case .peerClosed: return .peerClosed
  case .outOfRange: return .outOfRange
  case .invalidHandle: return .invalidHandle
  case .accessDenied: return .accessDenied
  case .handleLimit: return .tooManyHandles
  case .invalidArgument: return .invalidArgument
  case .bufferTooSmall(let bytes, _): return .bufferTooSmall(requiredBytes: UInt64(bytes))
  case .ok, .transferFailed: return .internalError
  }
}

/// The kernel's context for the synchronous calls of one thread (Tarwin
/// §16.4): the blocking `Channel.call`, `Service.receive` and
/// `Service.reply` over a `KernelServiceSpace`. It conforms to the
/// providers' contexts, so they compose over it directly:
///
///     BlockingChannelCalls(context: services)
///     ServiceReceiveCalls(context: services)
///     ServiceReplyCalls(context: services)
///
/// A request or reply of up to 128 bytes and 4 handles goes straight into
/// the message area of a thread waiting on the same CPU, which the CPU
/// switches to (rule 2, rule 3). The table of the other process is never
/// locked (IP-065): the handles wait in the area in transit and the thread
/// that receives the message installs them in its own table when it runs
/// (IP-080). A larger message takes the channel path.
///
/// It is also the context of the channel and handle providers of a kernel
/// with synchronous calls, in place of `KernelChannelContext`:
///
///     ChannelCreateCalls(context: services)
///     ChannelWriteCalls(space: services, memory: ..., lifecycle: services.retirement(), ...)
///     ChannelReceiveCalls(space: services, memory: ...)
///     HandleCalls(context: services)
///
/// Every close of a channel end is then settled here, where the services
/// bound to the channel are torn down before anything else sees it closed:
/// receivers leave their wait and donated calls fail with PeerClosed
/// (§16.5). A path that releases channels outside these calls, and the
/// timer tick or idle CPU that finishes what a call left, call `settle`.
@safe
public struct KernelServiceContext<
  M: ServiceCallMachine, Memory: ChannelUserInput & ChannelUserOutput,
  Transfers: ChannelPageTransfers
> {
  public var calls: KernelCallContext<M>
  public let services: UnsafePointer<KernelServiceSpace<M.CPU>>
  public let areas: KernelServiceAreas
  public var memory: Memory
  public var transfers: Transfers
  public let settleLimit: Int
  /// The join to the kernel's asynchronous `Channel.call` transactions
  /// (`KernelCallRouting`), as for `KernelChannelContext.routing`: every
  /// pair a call of this context changes or closes is looked at for the
  /// replies and the closes its outstanding asynchronous calls wait for.
  public var routing: KernelCallRouting? = nil
  /// The calling process's buffer account, as for
  /// `KernelChannelContext.buffers`: a request or a reply that takes the
  /// channel path is charged to it while it is queued (Tarwin §13.13).
  public var buffers: UInt64 = 0

  /// Look at a pair this context changed, under its lock.
  // Invariant: The object space is pinned storage; the pair is locked.
  @_semantics("tarwin.context.any")
  private static func route(
    _ routing: KernelCallRouting?, _ pair: inout ChannelPair,
    _ objects: UnsafePointer<KernelObjectSpace>, _ machine: M, _ transfers: inout Transfers,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) {
    guard let routing else { return }
    unsafe routing.route(
      &pair, objects: objects, machine: machine, transfers: &transfers, retire: retire,
      notify: { unsafe publishChannelSignals(objects, machine, $0) })
  }

  /// `services` and the storage of `areas` are pinned kernel memory that
  /// outlives the call; `areas` has a slot for every thread slot of `M`.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>, services: UnsafePointer<KernelServiceSpace<M.CPU>>,
    areas: KernelServiceAreas, memory: Memory, transfers: Transfers, settleLimit: Int = 64
  ) {
    self.calls = calls
    unsafe self.services = services
    self.areas = areas
    self.memory = memory
    self.transfers = transfers
    self.settleLimit = settleLimit
  }

  public var userRange: Range<UInt64> { calls.userRange }

  /// Carry out pending channel closes, at most `settleLimit`, tearing down
  /// the service state of each closed end on this CPU and notifying the
  /// CPUs that hold the rest. The caller holds no table or channel lock.
  /// The transfer owner supplies the memory serialization for the whole
  /// settlement piece before the first channel lock. That serialization is
  /// entered and left inside the scheduler-state body, never across the
  /// direct switch `onCPU` may perform after the body returns. A
  /// serialization refusal leaves the work queued for a later settlement
  /// edge and reports zero.
  // Invariant: `services`, its channel space and the object space are the
  // pinned storage the initializers were promised. A notified or closed
  // header is a live end of a pair whose lock is held.
  @discardableResult
  public mutating func settle() -> Int {
    let services = unsafe self.services
    let channels = unsafe services.pointee.channels
    guard unsafe channels.pointee.pendingCount != 0 else { return 0 }
    let objects = unsafe calls.space
    let machine = calls.machine
    let limit = settleLimit
    let routing = self.routing
    var transfers = self.transfers
    var lifecycle = calls.withWriter { _, lifecycle in lifecycle }
    let settled = machine.onCPU(deadline: .max) { cpu, index in
      transfers.channelSettlementSerialized { owner in
        unsafe channels.pointee.settle(
          limit: limit, cpu: machine.cpuSlot, transfers: &owner,
          retire: { unsafe lifecycle.retire($0) },
          notify: { unsafe publishChannelSignals(objects, machine, $0) },
          closed: { header, pair, transfers in
            unsafe services.pointee.endpointClosed(
              header, pair: pair, cpu: &cpu, on: index, now: machine.monotonic(),
              retire: { unsafe lifecycle.retire($0) }, notify: { machine.notifyService(cpu: $0) })
            unsafe Self.route(
              routing, &pair, objects, machine, &transfers,
              retire: { unsafe lifecycle.retire($0) })
          })
      }
    }
    self.transfers = transfers
    guard let count = settled.0 else { return 0 }
    return count
  }

  /// The channel end `name` names in `table` with the rights `need`, which
  /// the table keeps referenced while its lock is held.
  // Invariant: The header comes from a name the locked table holds.
  @_semantics("tarwin.context.any")
  private static func end(
    _ name: UInt64, need: UInt64, _ table: borrowing HandleTable,
    _ lifecycle: inout KernelRetirement<M>
  ) -> (UnsafePointer<ObjectHeader>?, UInt32) {
    switch table.reader.pinWithinEpoch(name, kind: TarwinKind.channel, need: need) {
    case .invalidHandle: return (nil, 2)
    case .wrongType: return (nil, 3)
    case .accessDenied: return (nil, 4)
    case .found(let grant):
      let header = unsafe grant.header
      // The table's own reference stays under its lock.
      unsafe grant.drop { unsafe lifecycle.retire($0) }
      return unsafe (header, 0)
    }
  }

  /// End a reference this context took on `header`.
  // Invariant: `header` is live: the reference being ended is the caller's.
  @_semantics("tarwin.context.any")
  private static func release(
    _ header: UnsafePointer<ObjectHeader>, _ lifecycle: inout KernelRetirement<M>
  ) {
    if unsafe header.pointee.release() == .destroy { unsafe lifecycle.retire(header) }
  }

  private mutating func check(_ name: UInt64, need: UInt64) -> UInt32 {
    // Invariant: the writer's table and lifecycle are the call context's
    // own, exclusively held for the closure.
    calls.withWriter { table, lifecycle in unsafe Self.end(name, need: need, table, &lifecycle).1 }
  }

  @_semantics("tarwin.context.any")
  private static func error(_ code: UInt32) -> ServiceCallError {
    switch code {
    case 2: return .invalidHandle
    case 3: return .wrongType
    case 4: return .accessDenied
    default: return .internalError
    }
  }
}

// MARK: Channel.call

extension KernelServiceContext: BlockingChannelCallCaller {
  public mutating func authorizeChannel(_ name: UInt64) -> UInt32 {
    check(name, need: TarwinRights.read | TarwinRights.write)
  }

  /// Capture the request and start the call. When a receiver of another
  /// process is parked on this CPU and the request fits its message area,
  /// the CPU runs that receiver on the caller's scheduling context before
  /// this returns `.switched`: the caller is back, and the donation over,
  /// by the time it does.
  // Invariant: `services`, its channel space, the object space and the
  // thread's area are the pinned storage the initializers were promised.
  // The end is referenced by the locked table during the start and by this
  // call from then until `endCall`. Captured buffers live for the closure.
  public mutating func startCall(
    channel: UInt64, parameters: ChannelCallParameters, deadline: UInt64
  ) -> BlockingCallStart {
    let services = unsafe self.services
    let channels = unsafe services.pointee.channels
    let objects = unsafe calls.space
    let machine = calls.machine
    let slot = calls.threadSlot
    let state = unsafe areas.thread(slot)
    guard unsafe state.pointee.endpoint == nil else { return .failed(code: 23) }
    let areas = self.areas
    let output = unsafe BlockingCallOutput(
      bytes: .init(
        rebasing: areas.bytes(slot).prefix(Int(min(128, parameters.responseByteCapacity)))),
      names: .init(
        rebasing: areas.names(slot).prefix(Int(min(4, parameters.responseHandleCapacity)))),
      size: &state.pointee.size, transit: areas.grants(slot))
    var calls = self.calls
    let routing = self.routing
    let buffers = self.buffers
    var serviceTransfers = self.transfers
    var start = BlockingCallStart.failed(code: 1)
    var notify: UInt32? = nil
    let requestByteCount = parameters.requestByteCount <= UInt64(Int.max)
      ? Int(parameters.requestByteCount) : 0
    guard
      let byteSpan = userSpan(
        parameters.requestAddress, parameters.requestByteCount, within: memory.userRange)
    else {
      self.calls = calls
      settle()
      return .failed(code: 1)
    }
    let copyOnWrite = channelCopyOnWriteEligible(
      address: parameters.requestAddress, byteCount: requestByteCount,
      pageSize: serviceTransfers.pageSize)
    // A payload carried copy-on-write is not first copied into capture
    // storage. Its wire header alone is read for routing, exactly as the
    // asynchronous call path does. The capture itself may revoke translations
    // or copy fallback bytes inside the memory manager, so prepare it before
    // the CPU, handle-table, service and channel work below; the channel
    // commit consumes that one prepared token.
    var head: (UInt64, UInt64, UInt64) = (0, 0, 0)
    if copyOnWrite {
      let read = withUnsafeMutableBytes(of: &head) { raw in
        unsafe calls.readWords(
          from: parameters.requestAddress, into: raw.bindMemory(to: UInt64.self))
      }
      guard read else {
        self.calls = calls
        settle()
        return .failed(code: 1)
      }
      serviceTransfers.prepareChannelCapture(
        address: parameters.requestAddress, byteCount: requestByteCount)
    }
    let captured = unsafe memory.withCaptured(
      names: parameters.requestHandlesAddress..<parameters.requestHandlesAddress
        + parameters.requestHandleCount * 8,
      bytes: copyOnWrite ? nil : byteSpan
    ) { names, bytes in
      withUnsafeBytes(of: &head) { headerBytes in
        let messageBytes: UnsafeRawBufferPointer
        if copyOnWrite {
          unsafe messageBytes = headerBytes
        } else {
          guard let capturedBytes = unsafe bytes else { return done() }
          unsafe messageBytes = capturedBytes
        }
        let message = unsafe ServiceMessage(
          bytes: messageBytes, names: names,
          copyOnWriteAddress: copyOnWrite ? parameters.requestAddress : nil,
          byteCount: requestByteCount)
        // The call's deadline belongs to the direct operation itself. If the
        // body switches to a server, the operation remains outstanding with
        // the donated context; if it queues instead, the caller never leaves
        // its processor in this operation and the later object wait arms the
        // same deadline again.
        _ = machine.onCPU(deadline: deadline) { cpu, index in
          calls.withWriter { table, lifecycle in
            // A thread that still owes itself a retained request (IP-080) has
            // its message area in use: a reply could not be delivered there.
            guard
              unsafe !Self.owesRequest(areas, slot, services, index, &lifecycle)
            else {
              start = .failed(code: 23)
              return
            }
            let (found, code) = unsafe Self.end(
              channel, need: TarwinRights.read | TarwinRights.write, table, &lifecycle)
            guard let header = unsafe found else {
              start = .failed(code: code)
              return
            }
            guard unsafe header.pointee.retainIfLive() else {
              start = .failed(code: 2)
              return
            }
            let started = unsafe channels.pointee.withPair(header, writer: buffers) {
              pair -> KernelServiceStart in
              guard let end = unsafe pair.end(of: header) else { return .failed(code: 2) }
              let started = unsafe services.pointee.startCall(
                pair: &pair, from: end, caller: machine.thread, deadline: deadline,
                message: message, output: output, sender: &table, peer: nil,
                transfers: &serviceTransfers, cpu: &cpu, on: index,
                now: machine.monotonic(), invalidate: { lifecycle.invalidate($0) },
                retire: { unsafe lifecycle.retire($0) },
                notify: { unsafe publishChannelSignals(objects, machine, $0) })
              unsafe Self.route(
                routing, &pair, objects, machine, &serviceTransfers,
                retire: { unsafe lifecycle.retire($0) })
              return started
            }
            switch started {
            case .started(let how, let service, let other):
              unsafe state.pointee.endpoint = header
              unsafe state.pointee.service = service
              unsafe state.pointee.behind = false
              start = how
              notify = other
            case .failed(let code):
              start = .failed(code: code)
              unsafe Self.release(header, &lifecycle)
            case nil:
              start = .failed(code: 2)
              unsafe Self.release(header, &lifecycle)
            }
          }
          if let notify { machine.notifyService(cpu: notify) }
        }
        return done()
      }
    }
    if copyOnWrite { serviceTransfers.finishChannelCapture() }
    if captured == nil { start = .failed(code: 1) }
    // Publish the operation's call-machine and transfer-owner values before
    // settlement: the close work below can read or release captures itself
    // and must extend the same value state rather than overwrite either copy.
    self.calls = calls
    self.transfers = serviceTransfers
    settle()
    return start
  }

  /// A donated wait is over before `startCall` returns. A caller whose
  /// request was queued sleeps on its end of the channel until a message or
  /// the peer's close shows there, its deadline passes or it is stopped.
  // Invariant: The end is referenced by this call until `endCall`; the wait
  // table is the object space's pinned storage.
  public mutating func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake {
    guard !wait.donated else { return .resumed }
    let calls = self.calls
    let state = unsafe areas.thread(calls.threadSlot)
    guard let header = unsafe state.pointee.endpoint else { return .cancelled }
    // Behind a message that is not the reply there is nothing new to see
    // until that message is read; only the close ends the wait early.
    let mask =
      unsafe state.pointee.behind
      ? TarwinSignal.peerClosed : TarwinSignal.readable | TarwinSignal.peerClosed
    let armed = unsafe calls.objectWaits.pointee.armObject(
      slot: calls.threadSlot, key: WaitAddress(frame: header.pointee.koid, offset: 0),
      objectMask: mask, deadline: wait.deadline,
      load: { unsafe UInt64(header.pointee.signals) }, now: { calls.monotonic() },
      change: { calls.change($0, deadline: wait.deadline) })
    switch armed {
    case .ready: return .resumed
    case .timeout: return .timeout
    case .invalidArgument, .badState, .fault: return .cancelled
    case .blocked(let ticket):
      switch calls.park(ticket) {
      case .woken: return .resumed
      case .timeout: return .timeout
      case .cancelled: return .cancelled
      }
    }
  }

  // Invariant: As for `startCall`. The response buffers live for the closure.
  public mutating func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect {
    let services = unsafe self.services
    let channels = unsafe services.pointee.channels
    let objects = unsafe calls.space
    let machine = calls.machine
    let slot = calls.threadSlot
    let state = unsafe areas.thread(slot)
    guard let header = unsafe state.pointee.endpoint else { return .failed(code: 23, detail: 0) }
    let parameters = wait.parameters
    let inline = unsafe state.pointee.size
    if inline.bytes != 0 {
      // A direct reply is in the thread's message area: it goes to the
      // caller's response output now that the caller runs.
      let bytes = unsafe UnsafeRawBufferPointer(rebasing: areas.bytes(slot).prefix(inline.bytes))
      let names = unsafe UnsafeRawBufferPointer(
        UnsafeMutableBufferPointer(rebasing: areas.names(slot).prefix(inline.handles)))
      if inline.handles != 0 {
        // The reply's handles waited in transit: they enter the caller's
        // table now, or are closed with the reply the call could not take.
        let grants = unsafe areas.grants(slot)
        let areaNames = unsafe areas.names(slot)
        var calls = self.calls
        let installed = calls.withWriter { table, lifecycle in
          if unsafe ServiceTransit.install(
            grants, count: inline.handles, into: &table, names: areaNames)
          {
            return true
          }
          unsafe ServiceTransit.drop(
            grants, count: inline.handles, retire: { unsafe lifecycle.retire($0) })
          return false
        }
        self.calls = calls
        guard installed else {
          unsafe state.pointee.size = ChannelSize()
          return .failed(code: 33, detail: 0)
        }
        // The handles are the table's now, whatever becomes of the copy out.
        unsafe state.pointee.size = ChannelSize()
      }
      guard unsafe calls.writeBytes(to: parameters.responseAddress, from: bytes),
        unsafe inline.handles == 0
          || calls.writeBytes(to: parameters.responseHandlesAddress, from: names)
      else { return .failed(code: 1, detail: 0) }
      return .reply(bytes: inline.bytes, handles: inline.handles)
    }
    var calls = self.calls
    var transfers = self.transfers
    let routing = self.routing
    let buffers = self.buffers
    var result = BlockingCallCollect.failed(code: 1, detail: 0)
    _ = unsafe memory.withWritable(
      bytes: parameters.responseAddress..<parameters.responseAddress
        + parameters.responseByteCapacity,
      names: parameters.responseHandlesAddress..<parameters.responseHandlesAddress
        + parameters.responseHandleCapacity * 8
    ) { bytes, names in
      // The thread's own size is written only by a direct delivery: it says
      // what is in the message area, handles in transit included.
      var size = ChannelSize()
      let output = unsafe BlockingCallOutput(bytes: bytes, names: names, size: &size)
      calls.withWriter { table, lifecycle in
        let found: Void? = unsafe channels.pointee.withPair(header, writer: buffers) { pair in
          guard let end = unsafe pair.end(of: header) else { return }
          result = unsafe BlockingChannelCall<M.CPU>.collect(
            pair: &pair, at: end, transaction: wait.transaction, deadline: wait.deadline,
            now: machine.monotonic(), donated: wait.donated, output: output, table: &table,
            transfers: &transfers,
            notify: { unsafe publishChannelSignals(objects, machine, $0) })
          // A reply to an asynchronous call of the same end that stood
          // behind this call's reply is at the head now.
          unsafe Self.route(
            routing, &pair, objects, machine, &transfers,
            retire: { unsafe lifecycle.retire($0) })
          unsafe state.pointee.behind = result == .pending && pair.peek(at: end) != nil
        }
        if found == nil { result = .failed(code: 27, detail: 0) }
      }
      return done()
    }
    self.calls = calls
    self.transfers = transfers
    return result
  }

  // Invariant: As for `startCall`; the reference `startCall` took ends here.
  public mutating func endCall(_ wait: BlockingCallWait) {
    let services = unsafe self.services
    let state = unsafe areas.thread(calls.threadSlot)
    guard let header = unsafe state.pointee.endpoint else { return }
    let service = unsafe state.pointee.service
    calls.machine.withPropagation { graph, baseClass, apply in
      unsafe services.pointee.endCall(
        service: service, transaction: wait.transaction, graph: &graph, baseClass: baseClass,
        apply: apply)
    }
    // A direct reply the call ended without taking leaves nothing behind.
    let areas = self.areas
    let slot = calls.threadSlot
    calls.withWriter { _, lifecycle in
      unsafe areas.discard(slot: slot, retire: { unsafe lifecycle.retire($0) })
    }
    unsafe state.pointee = KernelServiceThread()
    calls.withWriter { _, lifecycle in unsafe Self.release(header, &lifecycle) }
    settle()
  }
}

// MARK: Service.receive

extension KernelServiceContext: ServiceReceiveContext {
  public mutating func preflightReceive(channel: UInt64) -> ServiceCallError? {
    let code = check(channel, need: TarwinRights.read)
    return code == 0 ? nil : Self.error(code)
  }

  /// Take the next queued request, or wait for one as a receiver of the
  /// end's service. A direct call arrives in the thread's message area while
  /// the thread is switched away and is copied to the request buffer when it
  /// runs again, on the caller's scheduling context.
  // Invariant: As for `startCall`. The request buffers live for the closure,
  // which the thread stays inside while it is parked.
  public mutating func receive(
    channel: UInt64, request: UInt64, requestCapacity: UInt64, requestHandles: UInt64,
    requestHandleCapacity: UInt32, deadline: UInt64
  ) -> ServiceReceiveOutcome {
    switch serve(
      channel: channel, replying: nil, request: request, requestCapacity: requestCapacity,
      requestHandles: requestHandles, requestHandleCapacity: requestHandleCapacity,
      deadline: deadline)
    {
    case .received(let transaction, let bytes, let handles):
      return .received(transaction: transaction, bytes: bytes, handles: handles)
    case .replied(let error), .failed(let error): return .failed(error)
    }
  }

  /// `receive`, after answering `replying` when given (IP-082). A reply to a
  /// call served on this CPU's donated context leaves the thread parked as
  /// a receiver in the same step when the service space can (`reply` with
  /// `wait`): the caller then runs with the server already waiting. After
  /// any other reply the thread receives as `receive` does.
  // Invariant: As for `receive`.
  private mutating func serve(
    channel: UInt64, replying: ServiceReplyOperands?, request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32, deadline: UInt64
  ) -> ServiceReplyReceiveOutcome {
    var input = memory
    var replyFailure: ServiceCallError? = nil
    let services = unsafe self.services
    let channels = unsafe services.pointee.channels
    let objects = unsafe calls.space
    let machine = calls.machine
    let slot = calls.threadSlot
    let areas = self.areas
    let state = unsafe areas.thread(slot)
    let areaBytes = unsafe areas.bytes(slot)
    let areaNames = unsafe areas.names(slot)
    let areaTransit = unsafe areas.grants(slot)
    var calls = self.calls
    let routing = self.routing
    let buffers = self.buffers
    var serviceTransfers = self.transfers
    var outcome: ServiceReceiveOutcome? = nil
    let written = unsafe memory.withWritable(
      bytes: request..<request + requestCapacity,
      names: requestHandles..<requestHandles + UInt64(requestHandleCapacity) * 8
    ) { bytes, names in
      // How the wait the reply left the thread in ended, when it left one.
      var parkedResume: ServiceResume? = nil
      if let replying {
        replyFailure = .invalidArgument
        let replyByteCount = replying.byteCount <= UInt64(Int.max) ? Int(replying.byteCount) : 0
        guard
          let byteSpan = userSpan(
            replying.bytes, replying.byteCount, within: input.userRange)
        else { return done() }
        let copyOnWrite = channelCopyOnWriteEligible(
          address: replying.bytes, byteCount: replyByteCount,
          pageSize: serviceTransfers.pageSize)
        var head: (UInt64, UInt64, UInt64) = (0, 0, 0)
        if copyOnWrite {
          let read = withUnsafeMutableBytes(of: &head) { raw in
            unsafe calls.readWords(from: replying.bytes, into: raw.bindMemory(to: UInt64.self))
          }
          guard read else { return done() }
          // The capture may revoke translations or copy fallback bytes in
          // the memory manager. Prepare it before the CPU, handle-table,
          // service and channel work below; the reply commit consumes this
          // one preparation without sleeping in that critical section.
          serviceTransfers.prepareChannelCapture(
            address: replying.bytes, byteCount: replyByteCount)
        }
        _ = unsafe input.withCaptured(
          names: replying.handles..<replying.handles + UInt64(replying.handleCount) * 8,
          bytes: copyOnWrite ? nil : byteSpan
        ) { replyNames, replyBytes in
          withUnsafeBytes(of: &head) { headerBytes in
            let messageBytes: UnsafeRawBufferPointer
            if copyOnWrite {
              unsafe messageBytes = headerBytes
            } else {
              guard let capturedBytes = unsafe replyBytes else { return done() }
              unsafe messageBytes = capturedBytes
            }
            let message = unsafe ServiceMessage(
              bytes: messageBytes, names: replyNames,
              copyOnWriteAddress: copyOnWrite ? replying.bytes : nil,
              byteCount: replyByteCount)
            var parked = false
          let (_, resume) = machine.onCPU(deadline: .max) { cpu, index in
            calls.withWriter { table, lifecycle in
              // Both halves' rights, before anything is replied.
              let (found, code) = unsafe Self.end(
                channel, need: TarwinRights.write | TarwinRights.read, table, &lifecycle)
              guard let header = unsafe found else {
                replyFailure = Self.error(code)
                return
              }
              // A thread that still owes itself a retained request takes
              // that one next: it does not wait.
              var wait: KernelServiceWait? = nil
              if unsafe !state.pointee.retained {
                unsafe state.pointee.size = ChannelSize()
                unsafe wait = KernelServiceWait(
                  bytes: bytes, names: names, size: &state.pointee.size, areaBytes: areaBytes,
                  areaNames: areaNames, areaTransit: areaTransit)
              }
              let replied = unsafe channels.pointee.withPair(header, writer: buffers) { pair in
                defer {
                  unsafe Self.route(
                    routing, &pair, objects, machine, &serviceTransfers,
                    retire: { unsafe lifecycle.retire($0) })
                }
                return unsafe services.pointee.reply(
                  endpoint: header, pair: &pair, transaction: replying.transaction,
                  message: message, sender: &table, receiver: nil,
                  transfers: &serviceTransfers, wait: wait, cpu: &cpu,
                  on: index, now: machine.monotonic(),
                  invalidate: { lifecycle.invalidate($0) },
                  retire: { unsafe lifecycle.retire($0) },
                  notify: { unsafe publishChannelSignals(objects, machine, $0) })
              }
              switch replied {
              case .switchedAndParked:
                replyFailure = nil
                parked = true
              case .switched, .queued: replyFailure = nil
              case .notFound: replyFailure = .notFound
              case .rejected: replyFailure = .invalidArgument
              case .wouldBlock: replyFailure = .shouldWait
              case .failed(let status): replyFailure = serviceError(status)
              case .inconsistent: replyFailure = .internalError
              case nil: replyFailure = .invalidHandle
              }
            }
          }
            if parked { parkedResume = resume }
            return done()
          }
        }
        if copyOnWrite { serviceTransfers.finishChannelCapture() }
        guard replyFailure == nil else { return done() }
      }
      while outcome == nil {
        var resume = ServiceResume.resumed
        if let ended = parkedResume {
          resume = ended
          parkedResume = nil
        } else {
          resume = machine.onCPU(deadline: deadline) { cpu, index in
          calls.withWriter { table, lifecycle in
            let (found, code) = unsafe Self.end(channel, need: TarwinRights.read, table, &lifecycle)
            guard let header = unsafe found else {
              outcome = .failed(Self.error(code))
              return
            }
            if unsafe Self.owesRequest(areas, slot, services, index, &lifecycle) {
              // The request this thread could not take the handles of is
              // still its next one, on the end it came through.
              guard unsafe header == state.pointee.request else {
                outcome = .failed(.badState)
                return
              }
              outcome = unsafe Self.takeArea(
                state, areaBytes, areaNames, areaTransit, bytes, names, &table, header,
                &lifecycle)
              return
            }
            unsafe state.pointee.size = ChannelSize()
            let received = unsafe channels.pointee.withPair(header, writer: buffers) { pair in
              defer {
                unsafe Self.route(
                  routing, &pair, objects, machine, &serviceTransfers,
                  retire: { unsafe lifecycle.retire($0) })
              }
              let result = machine.withPropagation { graph, baseClass, apply in
                let received = unsafe services.pointee.receive(
                  endpoint: header, pair: &pair, server: machine.thread, bytes: bytes,
                  names: names, size: &state.pointee.size, table: &table,
                  areaBytes: areaBytes, areaNames: areaNames, areaTransit: areaTransit,
                  transfers: &serviceTransfers, cpu: &cpu, on: index,
                  now: machine.monotonic(), graph: &graph, baseClass: baseClass, apply: apply,
                  notify: { unsafe publishChannelSignals(objects, machine, $0) })
                // IP-051: the moment an asynchronous request is dequeued its
                // serving thread is known. Record that thread as the producer
                // before the reply route below can end the same transaction.
                // This uses the propagation lock already held for receive;
                // re-entering the machine boundary here would deadlock it.
                if case .received(let transaction, _, _) = received,
                  let routing,
                  let waits = unsafe routing.completionWaits,
                  let serverEnd = unsafe pair.end(of: header)
                {
                  let callerEnd: ChannelEnd = serverEnd == .a ? .b : .a
                  let callerHeader = unsafe pair.header(of: callerEnd)
                  if let callerIndex = unsafe channels.pointee.end(of: callerHeader),
                    let work = unsafe routing.calls.pointee.completionWork(
                      end: callerIndex, transaction: transaction)
                  {
                    _ = unsafe waits.pointee.beginWork(
                      port: work.port, source: work.source, operation: work.transaction,
                      owner: machine.thread, graph: &graph,
                      baseClass: baseClass, apply: apply)
                  }
                }
                return received
              }
              return result
            }
            switch received {
            case .received(let transaction, let bytes, let handles):
              outcome = .received(
                transaction: transaction, bytes: UInt64(bytes), handles: UInt64(handles))
            case .parked: break
            case .ordinaryMessage: outcome = .failed(.badState)
            case .failed(let status): outcome = .failed(serviceError(status))
            case .exhausted: outcome = .failed(.outOfMemory)
            case nil: outcome = .failed(.invalidHandle)
            }
          }
          }.1
        }
        guard outcome == nil else { break }
        // The thread was parked and runs again.
        if unsafe state.pointee.size.bytes != 0 {
          // A direct call's request is in the message area. Its handles
          // enter this process's table now that one of its threads runs.
          outcome = calls.withWriter { table, lifecycle in
            // The end may have been closed while the thread was parked: the
            // request then has no end to stay with.
            let end = unsafe Self.end(channel, need: TarwinRights.read, table, &lifecycle).0
            return unsafe Self.takeArea(
              state, areaBytes, areaNames, areaTransit, bytes, names, &table, end, &lifecycle)
          }
        } else if resume == .timeout {
          outcome = .failed(.timeout)
        } else if resume == .cancelled {
          outcome = .failed(.cancelled)
        } else if deadline != .max && machine.monotonic() >= deadline {
          outcome = .failed(.timeout)
        }
      }
      return done()
    }
    if unsafe !state.pointee.retained { unsafe state.pointee.size = ChannelSize() }
    self.calls = calls
    // As in `startCall`, settlement below continues this owner's value state.
    self.transfers = serviceTransfers
    settle()
    if let replyFailure { return .failed(replyFailure) }
    switch outcome {
    case .received(let transaction, let bytes, let handles):
      return .received(transaction: transaction, bytes: bytes, handles: handles)
    case .failed(let error): return replying == nil ? .failed(error) : .replied(error)
    case nil:
      // The request buffers were refused before anything ran.
      _ = written
      return .failed(.invalidArgument)
    }
  }

  /// Give the running thread the request in its message area: install the
  /// handles that came in transit in `table`, its process's, and copy the
  /// message to its buffers. A table without room for the handles, or
  /// buffers too small for a request retained from an earlier receive,
  /// leave the request in the area for the thread's next Service.receive on
  /// `end`, the end it came through; without an end to keep it for (the
  /// name was closed meanwhile) the handles are closed with the request.
  // Invariant: `state` and the area buffers are the thread's own slot of the
  // pinned areas; `bytes` and `names` are the caller's pinned user buffers.
  // The first `size.handles` transit slots are initialized. `end`, when
  // given, is named by the locked `table`.
  @_semantics("tarwin.context.any")
  private static func takeArea(
    _ state: UnsafeMutablePointer<KernelServiceThread>,
    _ areaBytes: UnsafeMutableRawBufferPointer, _ areaNames: UnsafeMutableBufferPointer<UInt64>,
    _ transit: UnsafeMutableBufferPointer<ObjectGrant>,
    _ bytes: UnsafeMutableRawBufferPointer, _ names: UnsafeMutableBufferPointer<UInt64>,
    _ table: inout HandleTable, _ end: UnsafePointer<ObjectHeader>?,
    _ lifecycle: inout KernelRetirement<M>
  ) -> ServiceReceiveOutcome {
    let size = unsafe state.pointee.size
    let failure: ServiceCallError
    if size.bytes > bytes.count || size.handles > names.count {
      failure = .bufferTooSmall(requiredBytes: UInt64(size.bytes))
    } else if size.handles != 0,
      unsafe !ServiceTransit.install(transit, count: size.handles, into: &table, names: areaNames)
    {
      failure = .tooManyHandles
    } else {
      if let held = unsafe state.pointee.request {
        unsafe state.pointee.request = nil
        unsafe release(held, &lifecycle)
      }
      unsafe bytes.baseAddress!.copyMemory(from: areaBytes.baseAddress!, byteCount: size.bytes)
      for index in 0..<size.handles { unsafe names[index] = areaNames[index] }
      var transaction: UInt64 = 0
      for index in 0..<8 {
        unsafe transaction |= UInt64(areaBytes[index]) << UInt64(index * 8)
      }
      unsafe state.pointee.size = ChannelSize()
      return .received(
        transaction: transaction, bytes: UInt64(size.bytes), handles: UInt64(size.handles))
    }
    if unsafe state.pointee.request == nil {
      if let end = unsafe end, unsafe end.pointee.retainIfLive() {
        unsafe state.pointee.request = end
      } else {
        unsafe ServiceTransit.drop(
          transit, count: size.handles, retire: { unsafe lifecycle.retire($0) })
        unsafe state.pointee.size = ChannelSize()
      }
    }
    return .failed(failure)
  }

  /// Whether the thread of `slot` still has a retained request to take: the
  /// call it came with is still being served on this CPU. A retained
  /// request whose call ended (its caller's deadline passed, or either end
  /// closed) is discarded here, its handles closed.
  // Invariant: `services` is the pinned service space; the slot is the
  // running thread's own and its retained end is referenced by it.
  @_semantics("tarwin.context.any")
  private static func owesRequest(
    _ areas: KernelServiceAreas, _ slot: Int,
    _ services: UnsafePointer<KernelServiceSpace<M.CPU>>, _ index: UInt32,
    _ lifecycle: inout KernelRetirement<M>
  ) -> Bool {
    guard let header = unsafe areas.thread(slot).pointee.request else { return false }
    let transaction = areas.transaction(slot)
    let caller = unsafe services.pointee.channels.pointee.withPair(header) { pair in
      unsafe services.pointee.directCaller(
        endpoint: header, pair: pair, transaction: transaction, on: index)
    }
    if case .some(.some) = caller { return true }
    unsafe areas.discard(slot: slot, retire: { unsafe lifecycle.retire($0) })
    return false
  }
}

// MARK: Service.reply

/// The reply half of a Service.reply that waits.
private struct ServiceReplyOperands {
  var transaction: UInt64
  var bytes: UInt64
  var byteCount: UInt64
  var handles: UInt64
  var handleCount: UInt32
}

extension KernelServiceContext: ServiceReplyContext {
  public mutating func preflightReply(channel: UInt64) -> ServiceCallError? {
    let code = check(channel, need: TarwinRights.write)
    return code == 0 ? nil : Self.error(code)
  }

  /// Answer `transaction`. A call served on this CPU's donated context is
  /// answered into its caller's message area and the CPU runs the caller
  /// again before this returns; any other reply goes through the channel.
  // Invariant: As for `startCall`.
  public mutating func reply(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32
  ) -> ServiceReplyOutcome {
    let services = unsafe self.services
    let channels = unsafe services.pointee.channels
    let objects = unsafe calls.space
    let machine = calls.machine
    var calls = self.calls
    let routing = self.routing
    let buffers = self.buffers
    var serviceTransfers = self.transfers
    var outcome = ServiceReplyOutcome.failed(.invalidArgument)
    let responseByteCount = responseCount <= UInt64(Int.max) ? Int(responseCount) : 0
    guard let byteSpan = userSpan(response, responseCount, within: memory.userRange) else {
      self.calls = calls
      settle()
      return .failed(.invalidArgument)
    }
    let copyOnWrite = channelCopyOnWriteEligible(
      address: response, byteCount: responseByteCount,
      pageSize: serviceTransfers.pageSize)
    var head: (UInt64, UInt64, UInt64) = (0, 0, 0)
    if copyOnWrite {
      let read = withUnsafeMutableBytes(of: &head) { raw in
        unsafe calls.readWords(from: response, into: raw.bindMemory(to: UInt64.self))
      }
      guard read else {
        self.calls = calls
        settle()
        return .failed(.invalidArgument)
      }
      // As with a large request: the sleeping capture is prepared before
      // the CPU, handle-table, service and channel commit work, and the
      // commit consumes exactly this preparation.
      serviceTransfers.prepareChannelCapture(
        address: response, byteCount: responseByteCount)
    }
    let captured = unsafe memory.withCaptured(
      names: responseHandles..<responseHandles + UInt64(responseHandleCount) * 8,
      bytes: copyOnWrite ? nil : byteSpan
    ) { names, bytes in
      withUnsafeBytes(of: &head) { headerBytes in
        let messageBytes: UnsafeRawBufferPointer
        if copyOnWrite {
          unsafe messageBytes = headerBytes
        } else {
          guard let capturedBytes = unsafe bytes else { return done() }
          unsafe messageBytes = capturedBytes
        }
        let message = unsafe ServiceMessage(
          bytes: messageBytes, names: names,
          copyOnWriteAddress: copyOnWrite ? response : nil,
          byteCount: responseByteCount)
        _ = machine.onCPU(deadline: .max) { cpu, index in
          calls.withWriter { table, lifecycle in
            let (found, code) = unsafe Self.end(channel, need: TarwinRights.write, table, &lifecycle)
            guard let header = unsafe found else {
              outcome = .failed(Self.error(code))
              return
            }
            let replied = unsafe channels.pointee.withPair(header, writer: buffers) { pair in
              defer {
                unsafe Self.route(
                  routing, &pair, objects, machine, &serviceTransfers,
                  retire: { unsafe lifecycle.retire($0) })
              }
              return unsafe services.pointee.reply(
                endpoint: header, pair: &pair, transaction: transaction, message: message,
                sender: &table, receiver: nil, transfers: &serviceTransfers,
                cpu: &cpu, on: index, now: machine.monotonic(),
                invalidate: { lifecycle.invalidate($0) }, retire: { unsafe lifecycle.retire($0) },
                notify: { unsafe publishChannelSignals(objects, machine, $0) })
            }
            switch replied {
            case .switched, .switchedAndParked, .queued: outcome = .replied
            case .notFound: outcome = .failed(.notFound)
            case .rejected: outcome = .failed(.invalidArgument)
            case .wouldBlock: outcome = .failed(.shouldWait)
            case .failed(let status): outcome = .failed(serviceError(status))
            case .inconsistent: outcome = .failed(.internalError)
            case nil: outcome = .failed(.invalidHandle)
            }
          }
        }
        return done()
      }
    }
    if copyOnWrite { serviceTransfers.finishChannelCapture() }
    if captured == nil { outcome = .failed(.invalidArgument) }
    self.calls = calls
    // As in `startCall`, settlement below continues this owner's value state.
    self.transfers = serviceTransfers
    settle()
    return outcome
  }

  /// Answer `transaction` and wait for the next request in one system call
  /// (IP-082). The request buffers are made writable before the reply, so
  /// buffers that are not fail the call with nothing replied.
  // Invariant: As for `receive`.
  public mutating func replyAndReceive(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32,
    request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32
  ) -> ServiceReplyReceiveOutcome {
    serve(
      channel: channel,
      replying: ServiceReplyOperands(
        transaction: transaction, bytes: response, byteCount: responseCount,
        handles: responseHandles, handleCount: responseHandleCount),
      request: request, requestCapacity: requestCapacity, requestHandles: requestHandles,
      requestHandleCapacity: requestHandleCapacity, deadline: .max)
  }
}

// MARK: The channel and handle calls of a kernel with services

extension KernelServiceContext {
  // Invariant: `services` is the pinned space the initializer was promised.
  private var plain: KernelChannelContext<M, Transfers> {
    @_semantics("tarwin.context.any") get {
      var plain = unsafe KernelChannelContext(
        unsettled: calls, channels: services.pointee.channels, transfers: transfers)
      plain.routing = routing
      plain.buffers = buffers
      return plain
    }
  }

  /// Where the references a channel operation releases go.
  @_semantics("tarwin.context.any")
  public mutating func retirement() -> KernelRetirement<M> {
    calls.withWriter { _, lifecycle in lifecycle }
  }

  /// Preserve every mutable piece the unsettled channel context advanced.
  /// The transfer owner is value state at the large-message composition edge:
  /// losing its mutation here would drop capture-token accounting when a
  /// routed close releases copy-on-write payloads, even though the fixed
  /// object storage behind the owner is shared. Routing and buffer-account
  /// values are written back as one piece for the same reason.
  @_semantics("tarwin.context.any")
  private mutating func writeBackPlain(_ plain: KernelChannelContext<M, Transfers>) {
    calls = plain.calls
    transfers = plain.transfers
    routing = plain.routing
    buffers = plain.buffers
  }
}

extension KernelServiceContext: ChannelCreateContext {
  public mutating func withNewChannel(
    _ body: (UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, inout HandleTable) ->
      CallResult
  ) -> CallResult {
    unsafe withNewChannel(depth: .standard, body)
  }

  /// Channel.create through the service composition at the creator-selected
  /// queue depth, with the service context's exact close settlement.
  // Invariant: as `KernelChannelContext.withNewChannel(depth:_:)`.
  public mutating func withNewChannel(
    depth: KernelChannelQueueDepth,
    _ body: (UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, inout HandleTable) ->
      CallResult
  ) -> CallResult {
    var plain = self.plain
    // Invariant: `plain` is this context's own copy of the channel
    // machinery, exclusively held here.
    let result = unsafe plain.withNewChannel(depth: depth, body)
    writeBackPlain(plain)
    settle()
    return result
  }
}

extension KernelServiceContext: ChannelNamespace {
  public mutating func withPair(
    named name: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    var plain = self.plain
    // Invariant: `plain` is this context's own copy of the channel
    // machinery, exclusively held here.
    let result = unsafe plain.withPair(named: name, body)
    writeBackPlain(plain)
    settle()
    return result
  }
}

extension KernelServiceContext: HandleCallContext {
  // Invariant: `destination` is the provider's kernel scratch, handed on.
  public mutating func readWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe calls.readWords(from: address, into: destination)
  }

  // Invariant: `source` is the provider's kernel scratch, handed on.
  public mutating func writeBytes(to address: UInt64, from source: UnsafeRawBufferPointer) -> Bool {
    unsafe calls.writeBytes(to: address, from: source)
  }

  /// The native context's writer, then the channel and service work its
  /// closes left.
  public mutating func withWriter<R>(
    _ body: (inout HandleTable, inout KernelRetirement<M>) -> R
  ) -> R {
    let result = calls.withWriter(body)
    settle()
    return result
  }

  public mutating func withRead<R>(_ body: (HandleReadView, inout KernelRetirement<M>) -> R) -> R {
    let result = calls.withRead(body)
    settle()
    return result
  }
}


// MARK: Deferred settlement over the same service context

extension KernelServiceContext {
  /// `withNewChannel`, leaving pending close settlement to the caller. The
  /// settlement that follows a large-message leaf may cancel a donation and
  /// reach the scheduler boundary, so it runs outside that leaf's memory
  /// serialization.
  // Invariant: exactly `withNewChannel` except that close work is deferred.
  mutating func withNewChannelDeferringSettlement(
    _ body: (UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, inout HandleTable) ->
      CallResult
  ) -> CallResult {
    unsafe withNewChannelDeferringSettlement(depth: .standard, body)
  }

  /// `withNewChannel(depth:_:)`, leaving pending close settlement to the
  /// caller.
  // Invariant: exactly that operation except that close work is deferred.
  mutating func withNewChannelDeferringSettlement(
    depth: KernelChannelQueueDepth,
    _ body: (UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, inout HandleTable) ->
      CallResult
  ) -> CallResult {
    var plain = self.plain
    let result = unsafe plain.withNewChannel(depth: depth, body)
    writeBackPlain(plain)
    return result
  }

  /// `withPair`, leaving pending close settlement to the caller, as above.
  // Invariant: exactly `withPair` except that close work is deferred.
  mutating func withPairDeferringSettlement(
    named name: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    var plain = self.plain
    let result = unsafe plain.withPair(named: name, body)
    writeBackPlain(plain)
    return result
  }
}

/// A service context whose byte-channel, creation and handle-table leaf
/// operations defer close settlement while its synchronous service operations
/// keep their exact scheduler behavior.
///
/// This split exists for the large-message memory mutex. A byte write,
/// channel creation or handle close is nonblocking until its deferred close
/// settlement; cancelling a donated service call in that settlement can make
/// the scheduler boundary switch threads. A complete provider therefore runs
/// the leaf with settlement suppressed and calls
/// `settleDeferredChannelCloses` afterward, outside any memory serialization
/// the leaf used. Service.receive, Service.reply and
/// Channel.call forward to the underlying service context unchanged: their
/// capture work is serialized only at the memory edges and never across a
/// park or direct switch.
public struct KernelDeferredSettlementServiceContext<
  M: ServiceCallMachine, Memory: ChannelUserInput & ChannelUserOutput,
  Transfers: ChannelPageTransfers
> {
  /// The canonical synchronous-service context. All service and scheduler
  /// operations forward to this value in place.
  public var service: KernelServiceContext<M, Memory, Transfers>

  public init(service: KernelServiceContext<M, Memory, Transfers>) {
    self.service = service
  }

  /// The activation memory owner stored by the canonical context.
  public var memory: Memory {
    get { service.memory }
    set { service.memory = newValue }
  }

  /// The transfer owner stored by the canonical context.
  public var transfers: Transfers {
    get { service.transfers }
    set { service.transfers = newValue }
  }

  public var userRange: Range<UInt64> { service.userRange }

  /// Run the close settlement deferred by the leaf operations. Memory
  /// serialization inside this settlement is scoped by the transfer owner;
  /// this function itself is called outside any serialization the leaf used.
  @discardableResult
  public mutating func settleDeferredChannelCloses() -> Int {
    service.settle()
  }
}

extension KernelDeferredSettlementServiceContext: ChannelCreateContext {
  public mutating func withNewChannel(
    _ body: (UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, inout HandleTable) ->
      CallResult
  ) -> CallResult {
    unsafe service.withNewChannelDeferringSettlement(depth: .standard, body)
  }

  /// Channel.create at the creator-selected queue depth, with close
  /// settlement still deferred to this wrapper's explicit settlement edge.
  // Invariant: as `withNewChannelDeferringSettlement(depth:_:)`.
  public mutating func withNewChannel(
    depth: KernelChannelQueueDepth,
    _ body: (UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, inout HandleTable) ->
      CallResult
  ) -> CallResult {
    unsafe service.withNewChannelDeferringSettlement(depth: depth, body)
  }
}

extension KernelDeferredSettlementServiceContext: ChannelNamespace {
  public mutating func withPair(
    named name: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    unsafe service.withPairDeferringSettlement(named: name, body)
  }
}

extension KernelDeferredSettlementServiceContext: HandleCallContext {
  public mutating func readWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    unsafe service.calls.readWords(from: address, into: destination)
  }

  public mutating func writeBytes(to address: UInt64, from source: UnsafeRawBufferPointer) -> Bool {
    unsafe service.calls.writeBytes(to: address, from: source)
  }

  public mutating func withWriter<R>(
    _ body: (inout HandleTable, inout KernelRetirement<M>) -> R
  ) -> R {
    service.calls.withWriter(body)
  }

  public mutating func withRead<R>(
    _ body: (HandleReadView, inout KernelRetirement<M>) -> R
  ) -> R {
    service.calls.withRead(body)
  }
}

extension KernelDeferredSettlementServiceContext: BlockingChannelCallCaller {
  public mutating func authorizeChannel(_ name: UInt64) -> UInt32 {
    service.authorizeChannel(name)
  }

  public mutating func startCall(
    channel: UInt64, parameters: ChannelCallParameters, deadline: UInt64
  ) -> BlockingCallStart {
    service.startCall(channel: channel, parameters: parameters, deadline: deadline)
  }

  public mutating func parkCaller(_ wait: BlockingCallWait) -> BlockingCallWake {
    service.parkCaller(wait)
  }

  public mutating func collectCall(_ wait: BlockingCallWait) -> BlockingCallCollect {
    service.collectCall(wait)
  }

  public mutating func endCall(_ wait: BlockingCallWait) {
    service.endCall(wait)
  }
}

extension KernelDeferredSettlementServiceContext: ServiceReceiveContext {
  public mutating func preflightReceive(channel: UInt64) -> ServiceCallError? {
    service.preflightReceive(channel: channel)
  }

  public mutating func receive(
    channel: UInt64, request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32, deadline: UInt64
  ) -> ServiceReceiveOutcome {
    service.receive(
      channel: channel, request: request, requestCapacity: requestCapacity,
      requestHandles: requestHandles, requestHandleCapacity: requestHandleCapacity,
      deadline: deadline)
  }
}

extension KernelDeferredSettlementServiceContext: ServiceReplyContext {
  public mutating func preflightReply(channel: UInt64) -> ServiceCallError? {
    service.preflightReply(channel: channel)
  }

  public mutating func reply(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32
  ) -> ServiceReplyOutcome {
    service.reply(
      channel: channel, transaction: transaction, response: response,
      responseCount: responseCount, responseHandles: responseHandles,
      responseHandleCount: responseHandleCount)
  }

  public mutating func replyAndReceive(
    channel: UInt64, transaction: UInt64, response: UInt64, responseCount: UInt64,
    responseHandles: UInt64, responseHandleCount: UInt32,
    request: UInt64, requestCapacity: UInt64,
    requestHandles: UInt64, requestHandleCapacity: UInt32
  ) -> ServiceReplyReceiveOutcome {
    service.replyAndReceive(
      channel: channel, transaction: transaction, response: response,
      responseCount: responseCount, responseHandles: responseHandles,
      responseHandleCount: responseHandleCount,
      request: request, requestCapacity: requestCapacity,
      requestHandles: requestHandles, requestHandleCapacity: requestHandleCapacity)
  }
}
