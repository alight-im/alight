import TarwinABI
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall

/// A large-message transfer owner whose operation-scoped capture preparation
/// carries its memory serialization with it. Channel machinery can then ask
/// for preparation through `ChannelPageTransfers` without knowing which
/// memory composition the owner belongs to. This is what port-ring drains
/// use: the ring implementation prepares before channel and port locks, and
/// this owner performs that preparation under the memory serialization.
@safe
public struct SerializedLargeMessagePrecapturingTransfers<
  Base: ChannelPageTransfers, Serialization: LargeMessageSerialization
>: LargeMessagePrecaptureOwner {
  public var precaptured: LargeMessagePrecapturingTransfers<Base>
  public let serialization: Serialization

  // Invariant: `state` is the pinned, exclusively owned precapture cell the
  // caller promised for the whole life of this value.
  public init(
    base: Base, state: UnsafeMutablePointer<LargeMessageTransferPrecaptureState>,
    serialization: Serialization
  ) {
    self.precaptured = unsafe LargeMessagePrecapturingTransfers(base: base, state: state)
    self.serialization = serialization
  }

  /// The persistent base owner. Copies of this value still share the pinned
  /// operation state, exactly as `LargeMessagePrecapturingTransfers` does.
  public var base: Base {
    get { precaptured.base }
    set { precaptured.base = newValue }
  }

  public var pageSize: UInt64 { precaptured.pageSize }

  @discardableResult
  public mutating func prepareLargeMessageCapture<S: LargeMessageSerialization>(
    address: UInt64, byteCount: Int, serialization: S
  ) -> ChannelCaptureResult? {
    precaptured.prepareLargeMessageCapture(
      address: address, byteCount: byteCount, serialization: serialization)
  }

  public mutating func finishLargeMessageCapture<S: LargeMessageSerialization>(
    serialization: S
  ) {
    precaptured.finishLargeMessageCapture(serialization: serialization)
  }

  /// The channel machinery's operation boundary. Unlike the explicit
  /// preparation entry points above, this one uses the serialization stored
  /// in the owner, so the ring implementation does not have to know the
  /// memory composition's type.
  public mutating func prepareChannelCapture(address: UInt64, byteCount: Int) {
    precaptured.prepareLargeMessageCapture(
      address: address, byteCount: byteCount, serialization: serialization)
  }

  public mutating func finishChannelCapture() {
    precaptured.finishLargeMessageCapture(serialization: serialization)
  }

  /// Close settlement is the one place channel machinery itself cannot know
  /// the memory composition. The owner carries that edge precisely so a
  /// deferred close can release its captures with the sleeping mutex held
  /// before the settlement walks channel locks. The mutex is reentrant when
  /// settlement is reached from an already serialized memory-work edge.
  public mutating func channelSettlementSerialized<R>(_ body: (inout Self) -> R) -> R? {
    serialization.largeMessageSerialized({ body(&self) })
  }

  public mutating func captureCopyOnWrite(address: UInt64, byteCount: Int) -> ChannelCaptureResult {
    precaptured.captureCopyOnWrite(address: address, byteCount: byteCount)
  }

  public mutating func readCopyOnWrite(
    _ token: UInt64, byteCount: Int, into output: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe precaptured.readCopyOnWrite(token, byteCount: byteCount, into: output)
  }

  public mutating func releaseCopyOnWrite(_ token: UInt64) {
    precaptured.releaseCopyOnWrite(token)
  }
}

/// `Port.enter` beneath the memory serialization of section 16.1 large
/// messages. The ring turn itself only parks channel operations; draining
/// them pins user memory, prepares or consumes captures and releases message
/// state. Serializing the whole entry keeps the memory mutex outside the
/// handle-table, channel and port locks taken anywhere in that sequence.
///
/// `park` is deliberately passed through unchanged. A blocked outcome has
/// already left this boundary when the caller parks, and the sleeping memory
/// mutex must never be held while the entering thread itself sleeps.
public struct SerializedLargePortEnterCaller<
  C: PortEnterCaller, Serialization: LargeMessageSerialization
>: PortEnterCaller {
  public typealias Work = C.Work
  public typealias Scheduler = C.Scheduler

  public var context: C
  public let serialization: Serialization

  public init(context: C, serialization: Serialization) {
    self.context = context
    self.serialization = serialization
  }

  @_semantics("tarwin.context.sleepable")
  public mutating func withPort(
    named name: UInt64,
    _ body: (
      inout PortObject, inout HandleTable, UInt64, inout Work, inout Scheduler, UInt64
    ) -> PortEnterOutcome<Scheduler.Ticket>
  ) -> PortEnterOutcome<Scheduler.Ticket> {
    var context = self.context
    guard
      let result = serialization.largeMessageSerialized({
        context.withPort(named: name, body)
      })
    else { return .completed(CallResult(status: syscallStatus(90, 1))) }
    self.context = context
    return result
  }

  /// Never serialize the park. Readiness work done before enrollment has
  /// already left the memory boundary.
  public mutating func park(_ ticket: Scheduler.Ticket) -> PortWaitEnd {
    context.park(ticket)
  }
}

/// A dedicated ring-polling machine beneath the same memory serialization.
/// `withPolledPort` includes both the ring turn and the channel drain that
/// follows it in the kernel's channel poller; neither parks the polling CPU.
/// The polling directory is not serialized: it is a leaf table and touches
/// no user memory or message captures.
public struct SerializedLargeRingPollMachine<
  M: RingPollMachine, Serialization: LargeMessageSerialization
>: RingPollMachine {
  public typealias Work = M.Work

  public var machine: M
  public let serialization: Serialization

  public init(machine: M, serialization: Serialization) {
    self.machine = machine
    self.serialization = serialization
  }

  public mutating func withDirectory<R>(_ body: (inout RingPollDirectory) -> R) -> R {
    machine.withDirectory(body)
  }

  @_semantics("tarwin.context.sleepable")
  public mutating func withPolledPort(
    _ port: UInt64, process: UInt64,
    _ body: (inout PortObject, inout HandleTable, inout Work, UInt64) -> RingPollTurn
  ) -> RingPollTurn? {
    var machine = self.machine
    guard
      let result = serialization.largeMessageSerialized({
        machine.withPolledPort(port, process: process, body)
      })
    else {
      // A correct polling composition always has a serialized owner. If it
      // does not, fail the turn closed rather than carrying out channel work
      // with the memory lock below IPC locks.
      return RingPollTurn(decision: .error(90), consumed: 0)
    }
    self.machine = machine
    return result
  }
}
