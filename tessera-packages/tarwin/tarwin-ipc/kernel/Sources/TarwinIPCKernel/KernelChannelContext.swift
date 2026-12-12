import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyscall

@_semantics("tarwin.context.any")
private func failure(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 1)) }

/// The kernel's context for the channel calls of one thread: the native call
/// context of its process and the kernel's channel space. It conforms to the
/// channel providers' contexts, so they compose over it directly (Tarwin
/// §10.2):
///
///     ChannelCreateCalls(context: channels)
///     ChannelWriteCalls(space: channels, memory: ..., lifecycle: channels.retirement(), ...)
///     ChannelReceiveCalls(space: channels, memory: ...)
///     HandleCalls(context: channels)
///
/// It is also the handle calls' context, forwarding to the native one: a
/// close that releases a channel is then settled before the call returns, so
/// the peer sees `PEER_CLOSED` at once. A composition that releases channels
/// on another path (a process's exit, another object's destruction) calls
/// `settle` when that path has dropped its locks.
///
/// A kernel with synchronous calls composes these providers over
/// `KernelServiceContext` instead, whose settling also tears down the
/// services bound to a closed channel (Tarwin §16.4, §16.5).
///
/// The kernel's `CallMachine` routes a channel to the space: `destroy` to
/// `KernelChannelSpace.destroy` and `lastHandleClosed` to
/// `KernelChannelSpace.lastHandleClosed`.
@safe
public struct KernelChannelContext<M: CallMachine, Transfers: ChannelPageTransfers> {
  public var calls: KernelCallContext<M>
  public let channels: UnsafePointer<KernelChannelSpace>
  /// Releases the copy-on-write captures of unread messages when an end
  /// closes (Tarwin §16.1).
  public var transfers: Transfers
  /// The most pending closes one call carries out before it returns; what is
  /// left is the next call's or the timer tick's.
  public let settleLimit: Int
  /// False inside a `KernelServiceContext`, which settles for it: a close
  /// there also tears down the services bound to the channel.
  let settles: Bool
  /// The join to the asynchronous `Channel.call` transactions of the
  /// kernel (`KernelCallRouting`), for a kernel that has them: every pair
  /// this context changes or closes is then looked at for the replies and
  /// the closes its outstanding calls wait for. Nil in a kernel without
  /// asynchronous calls.
  public var routing: KernelCallRouting? = nil
  /// The calling process's buffer account (`ChannelBufferAccounts.open` of
  /// `channels.accounts`): the bytes its writes leave in a channel's kernel
  /// buffer are charged to it while they are queued (Tarwin §13.13). Zero
  /// charges nobody.
  public var buffers: UInt64 = 0

  /// `channels` is pinned kernel storage that outlives the call, built over
  /// the object space `calls` uses.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>, channels: UnsafePointer<KernelChannelSpace>,
    transfers: Transfers, settleLimit: Int = 64
  ) {
    self.calls = calls
    unsafe self.channels = channels
    self.transfers = transfers
    self.settleLimit = settleLimit
    settles = true
  }

  /// The channel context a service context forwards to; it never settles.
  // Invariant: As for the public initializer.
  @_semantics("tarwin.context.any")
  init(
    unsettled calls: KernelCallContext<M>, channels: UnsafePointer<KernelChannelSpace>,
    transfers: Transfers
  ) {
    self.calls = calls
    unsafe self.channels = channels
    self.transfers = transfers
    settleLimit = 0
    settles = false
  }

  /// Where the references a channel operation releases go, for the providers
  /// that take a `HandleRetirement` of their own.
  @_semantics("tarwin.context.any")
  public mutating func retirement() -> KernelRetirement<M> {
    calls.withWriter { _, lifecycle in lifecycle }
  }

  /// Carry out pending channel closes and destructions, at most
  /// `settleLimit` of them. The caller holds no handle-table or channel lock.
  /// The transfer owner supplies the memory serialization before the first
  /// channel lock; a refusal leaves the close work queued and reports zero.
  @_semantics("tarwin.context.any")
  @discardableResult
  public mutating func settle() -> Int {
    // Invariant: `channels` is the pinned space the initializer was promised.
    guard settles, unsafe channels.pointee.pendingCount != 0 else { return 0 }
    var lifecycle = retirement()
    return settle(&lifecycle)
  }

  // Invariant: `channels` and the object space are the pinned storage the
  // initializers were promised. A notified header is a live end of a pair
  // whose lock is held.
  @_semantics("tarwin.context.any")
  private mutating func settle(_ lifecycle: inout KernelRetirement<M>) -> Int {
    guard settles, unsafe channels.pointee.pendingCount != 0 else { return 0 }
    let objects = unsafe calls.space
    let machine = calls.machine
    var settlement = transfers
    guard let routing else {
      let settled = settlement.channelSettlementSerialized({ owner in
        unsafe channels.pointee.settle(
          limit: settleLimit, cpu: machine.cpuSlot, transfers: &owner,
          retire: { unsafe lifecycle.retire($0) },
          notify: { unsafe publishChannelSignals(objects, machine, $0) })
      })
      transfers = settlement
      return settled ?? 0
    }
    let settled = settlement.channelSettlementSerialized({ owner in
      unsafe channels.pointee.settle(
        limit: settleLimit, cpu: machine.cpuSlot, transfers: &owner,
        retire: { unsafe lifecycle.retire($0) },
        notify: { unsafe publishChannelSignals(objects, machine, $0) },
        closed: { _, pair, transfers in
          unsafe routing.route(
            &pair, objects: objects, machine: machine, transfers: &transfers,
            retire: { unsafe lifecycle.retire($0) },
            notify: { unsafe publishChannelSignals(objects, machine, $0) })
        })
    })
    transfers = settlement
    return settled ?? 0
  }
}

/// A channel end's signal word changed: wake the `Object.wait` sleepers the
/// new word satisfies, in arming order, then hand the end to its observers.
// Invariant: `objects` is the kernel's pinned object space and `header` a
// live channel end whose pair lock the caller holds.
@_semantics("tarwin.context.any")
func publishChannelSignals<M: CallMachine>(
  _ objects: UnsafePointer<KernelObjectSpace>, _ machine: M, _ header: UnsafePointer<ObjectHeader>
) {
  _ = unsafe wakeObjectWaiters(
    objects.pointee.objectWaits, object: header,
    change: { machine.schedule($0, deadline: .max) })
  unsafe machine.signalsChanged(header)
}

extension KernelChannelContext: ChannelCreateContext {
  /// Channel.create at its default queue depth.
  // Invariant: as the depth-taking form.
  public mutating func withNewChannel(
    _ body: (UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, inout HandleTable) ->
      CallResult
  ) -> CallResult {
    unsafe withNewChannel(depth: .standard, body)
  }

  /// Channel.create: a pooled pair charged to the caller's job. The table
  /// lock is held across `body`, which installs both ends; the creator's
  /// references end after it, so the handles then keep the ends alive and an
  /// end `body` did not install is destroyed.
  // Invariant: `channels` and the process state are the pinned storage the
  // initializers were promised; a fresh slot is the caller's alone until
  // its ends are installed.
  public mutating func withNewChannel(
    depth: KernelChannelQueueDepth,
    _ body: (UnsafePointer<ObjectHeader>, UnsafePointer<ObjectHeader>, inout HandleTable) ->
      CallResult
  ) -> CallResult {
    let channels = unsafe self.channels
    guard
      let slot = unsafe channels.pointee.create(
        ownerJob: calls.process.pointee.job, depth: depth)
    else {
      return failure(30)
    }
    let ends = unsafe channels.pointee.ends(of: slot)
    var kept: KernelRetirement<M>? = nil
    let result = calls.withWriter { table, lifecycle in
      let result = unsafe body(ends.a, ends.b, &table)
      unsafe channels.pointee.publish(slot, retire: { unsafe lifecycle.retire($0) })
      kept = lifecycle
      return result
    }
    if var lifecycle = kept { _ = settle(&lifecycle) }
    return result
  }
}

extension KernelChannelContext: ChannelCallNamespace {
  // Invariant: `channels`, the object space and the process state are the
  // pinned storage the initializers were promised. The header comes from a
  // name the locked table holds, so it stays referenced for the whole use.
  @inline(__always)
  private mutating func withPairInKernelOrder(
    named name: UInt64,
    authorizePort: (inout HandleTable) -> UInt32,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    let channels = unsafe self.channels
    let objects = unsafe calls.space
    let machine = calls.machine
    let routing = self.routing
    let buffers = self.buffers
    var transfers = self.transfers
    var kept: KernelRetirement<M>? = nil
    let result = calls.withWriter { table, lifecycle -> CallResult in
      kept = lifecycle
      let portStatus = authorizePort(&table)
      guard portStatus == 0 else { return failure(portStatus) }
      let header: UnsafePointer<ObjectHeader>
      switch table.reader.pinWithinEpoch(name, kind: TarwinKind.channel, need: 0) {
      case .invalidHandle: return failure(2)
      case .wrongType: return failure(3)
      case .accessDenied: return failure(4)
      case .found(let grant):
        unsafe header = grant.header
        // The table's own reference stays under its lock.
        unsafe grant.drop { unsafe lifecycle.retire($0) }
      }
      return unsafe channels.pointee.withPair(header, writer: buffers) { pair in
        let result = unsafe body(
          &pair, &table, { unsafe publishChannelSignals(objects, machine, $0) })
        if let routing {
          unsafe routing.route(
            &pair, objects: objects, machine: machine, transfers: &transfers,
            retire: { unsafe lifecycle.retire($0) },
            notify: { unsafe publishChannelSignals(objects, machine, $0) })
        }
        return result
      } ?? failure(3)
    }
    self.transfers = transfers
    if var lifecycle = kept { _ = settle(&lifecycle) }
    return result
  }

  /// Resolve `name` to one of the space's channels and run `body` on its
  /// pair, holding the caller's table lock and then the pair's lock. The
  /// providers check the end's rights themselves, under both.
  // Invariant: as `withPairInKernelOrder`.
  public mutating func withPair(
    named name: UInt64,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    withPairInKernelOrder(named: name, authorizePort: { _ in 0 }, body)
  }

  /// The asynchronous-call resolution order: the completion port's final
  /// handle evidence is consumed under the caller's table lock before the
  /// channel's final resolution, after which `body` runs under both the
  /// table and pair locks exactly as `withPair` runs it.
  // Invariant: as `withPairInKernelOrder`.
  public mutating func withPairForCall(
    named name: UInt64,
    authorizePort: (inout HandleTable) -> UInt32,
    _ body: (inout ChannelPair, inout HandleTable, (UnsafePointer<ObjectHeader>) -> Void) ->
      CallResult
  ) -> CallResult {
    withPairInKernelOrder(named: name, authorizePort: authorizePort, body)
  }
}

extension KernelChannelContext: HandleCallContext {
  public var userRange: Range<UInt64> { calls.userRange }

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

  /// The native context's writer, then the channel work its closes left.
  public mutating func withWriter<R>(
    _ body: (inout HandleTable, inout KernelRetirement<M>) -> R
  ) -> R {
    var kept: KernelRetirement<M>? = nil
    let result = calls.withWriter { table, lifecycle in
      let result = body(&table, &lifecycle)
      kept = lifecycle
      return result
    }
    if var lifecycle = kept { _ = settle(&lifecycle) }
    return result
  }

  public mutating func withRead<R>(_ body: (HandleReadView, inout KernelRetirement<M>) -> R) -> R {
    let result = calls.withRead(body)
    // A lookup that raced a close may have dropped an end's last reference.
    settle()
    return result
  }
}
