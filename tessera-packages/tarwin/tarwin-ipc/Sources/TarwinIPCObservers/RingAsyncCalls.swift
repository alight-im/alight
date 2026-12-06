import TarwinIPC
import TarwinObject

/// The type-erased invocation half of one asynchronous ring-call handler.
///
/// Arguments are C-representable so an adapter can be a non-capturing C
/// function pointer: no closure context or heap allocation enters an Embedded
/// Swift kernel. In order they are the pinned backend context, process, the
/// eight submission words (key, call, deadline and operands zero through
/// four), handle table, time, port, completion port and the initialized
/// `RingCallOutcome` output. The object pointers are the live values the ring
/// interpreter already holds exclusively for the turn; backend state belongs
/// behind the first pointer, whose owner is fixed kernel storage.
public typealias PortRingAsyncCallInvoke = @convention(c) (
  UnsafeMutableRawPointer?, UInt64,
  UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
  UnsafeMutableRawPointer?, UInt64, UInt64, UnsafeMutableRawPointer?,
  UnsafeMutableRawPointer?
) -> Void

/// One registered asynchronous system call of a port-ring backend. The entry
/// is a small copyable value; the state it invokes is not copied and must
/// remain pinned for every turn that can use the table containing the entry.
@safe
public struct PortRingAsyncCallEntry: @unchecked Sendable {
  let call: UInt64
  let context: UnsafeMutableRawPointer
  let invoke: PortRingAsyncCallInvoke

  // Invariant: `context` names pinned, initialized backend storage which
  // outlives every use of the entry, and `invoke` is the entry's thin
  // dispatcher for exactly that storage.
  /// Make one routing entry. `invoke` must be a non-capturing C-function
  /// adapter written for the concrete backend it casts `context` to; a
  /// generic closure cannot be such a function in Embedded Swift. A package
  /// that owns asynchronous calls provides that adapter beside its backend,
  /// so IPC does not depend on the package and no type-erasing allocation
  /// exists.
  // Invariant: the caller's pinning promise is carried by the entry.
  @_semantics("tarwin.context.any")
  public init?(call: UInt64, context: UnsafeMutableRawPointer, invoke: PortRingAsyncCallInvoke) {
    guard call != 0, call <= 0x00ff_ffff else { return nil }
    self.call = call
    unsafe self.context = context
    unsafe self.invoke = invoke
  }
}

/// Caller-pinned fixed storage of a `PortRingAsyncCallTable`. Its contents
/// are implementation state: allocate the buffer uninitialized and pass it to
/// the table initializer, which initializes every slot.
public struct PortRingAsyncCallSlot {
  fileprivate var entry: PortRingAsyncCallEntry? = nil
}

/// The fixed-capacity router of namespace-one port-ring calls.
///
/// `PortRingAsyncCallBackend` is deliberately one boundary: file, network,
/// stream, GPU, fence and service-backed asynchronous calls are owned by
/// their own kernel packages. This table is how a composition joins those
/// owners without giving IPC a dependency on any of them. Registration is a
/// boot-time operation in storage pinned by the composition; submission is
/// an open-addressed probe of that fixed storage and never scans unrelated
/// operations or allocates.
///
/// Register every handler before publishing the table to ring backends. A
/// table value is copyable so a kernel can give each port turn the same
/// pinned routing state; copies share the storage, while the registration
/// count is part of the value and therefore must already be final.
@safe
public struct PortRingAsyncCallTable: PortRingAsyncCallBackend, @unchecked Sendable {
  private let slots: UnsafeMutableBufferPointer<PortRingAsyncCallSlot>
  private var registered = 0

  /// The number of handlers registered in this table value.
  public var count: Int { registered }

  // Invariant: `storage` is pinned, uninitialized storage that outlives the
  // table and every copy of it; no outside writer touches it while a turn
  // may use the table. Every element is initialized here.
  @_semantics("tarwin.context.any")
  public init?(storage: UnsafeMutableBufferPointer<PortRingAsyncCallSlot>) {
    guard !storage.isEmpty else { return nil }
    unsafe storage.initialize(repeating: PortRingAsyncCallSlot())
    unsafe self.slots = storage
  }

  /// Probe the table for `call`, returning either the exact slot or the
  /// first empty slot on its probe chain. -1 means the fixed table is full.
  // Invariant: `slots` is the pinned initialized storage of init.
  @_semantics("tarwin.context.any")
  private func probe(_ call: UInt64) -> Int {
    let count = unsafe slots.count
    var slot = fixedBucket(call, slots: count)
    for _ in 0..<count {
      guard let entry = unsafe slots[slot].entry else { return slot }
      if entry.call == call { return slot }
      slot = slot + 1 == count ? 0 : slot + 1
    }
    return -1
  }

  /// Register `entry`. False means the call was already registered or the
  /// fixed storage is full. Registration is intentionally not a ring-turn
  /// operation; it is for boot composition.
  // Invariant: as for `probe`.
  @_semantics("tarwin.context.any")
  public mutating func register(_ entry: PortRingAsyncCallEntry) -> Bool {
    guard entry.call != 0, entry.call <= 0x00ff_ffff else { return false }
    let slot = probe(entry.call)
    guard slot >= 0, unsafe slots[slot].entry == nil else { return false }
    unsafe slots[slot].entry = entry
    registered += 1
    return true
  }

  /// Route one namespace-one submission to the owner registered for its
  /// train call number. Unknown numbers complete Unsupported without any
  /// owner being invoked.
  // Invariant: `slots` is the pinned initialized storage of init; every
  // entry's context is alive by the registration contract. `table` and
  // `queue` are the interpreter's live objects for this turn.
  @_semantics("tarwin.context.any")
  public mutating func submitCall(
    process: UInt64, call: PortCallSubmission, table: inout HandleTable,
    at now: UInt64, port: UInt64, queue: inout CompletionPort
  ) -> RingCallOutcome {
    let slot = probe(call.call)
    guard slot >= 0, let entry = unsafe slots[slot].entry else { return .unsupported(call.call) }
    var outcome = RingCallOutcome.unsupported(call.call)
    unsafe withUnsafeMutablePointer(to: &table) { tablePointer in
      unsafe withUnsafeMutablePointer(to: &queue) { queuePointer in
        unsafe withUnsafeMutablePointer(to: &outcome) { output in
          unsafe entry.invoke(
            entry.context, process,
            call.key, call.call, call.deadline, call.operand0, call.operand1,
            call.operand2, call.operand3, call.operand4,
            UnsafeMutableRawPointer(tablePointer), now, port,
            UnsafeMutableRawPointer(queuePointer), UnsafeMutableRawPointer(output))
        }
      }
    }
    return outcome
  }
}
