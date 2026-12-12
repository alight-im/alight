import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall
import XCTest

typealias Context = KernelCallContext<Host.Machine>
typealias Channels = KernelChannelContext<Host.Machine, ChannelWriteNoPageTransfers>

/// The channel and handle providers composed over the kernel's channel
/// context the way a kernel composes them, for one thread of one process.
struct Kernel {
  let host: Host
  var channels: Channels
  var handles: HandleCalls<Channels>
  var create: ChannelCreateCalls<Channels>
  var write: ChannelWriteCalls<
    Channels, Memory, KernelRetirement<Host.Machine>, ChannelWriteNoPageTransfers
  >
  var receive: ChannelReceiveCalls<Channels, Memory>
  var waits: ObjectWaitCalls<Context>

  init(
    _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0,
    routing: KernelCallRouting? = nil, buffers: UInt64 = 0
  ) {
    self.host = host
    channels = Channels(
      calls: host.context(process, thread: thread, objectWait: true),
      channels: UnsafePointer(host.channels), transfers: ChannelWriteNoPageTransfers())
    channels.routing = routing
    channels.buffers = buffers
    handles = HandleCalls(context: channels)
    create = ChannelCreateCalls(context: channels)
    write = ChannelWriteCalls(
      space: channels, memory: Memory(host: host), lifecycle: channels.retirement(),
      transfers: ChannelWriteNoPageTransfers())
    receive = ChannelReceiveCalls(space: channels, memory: Memory(host: host))
    waits = ObjectWaitCalls(context: host.context(process, thread: thread, objectWait: true))
  }

  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    switch number {
    case TarwinCall.channelCreate: return create.call(number, arguments)
    case TarwinCall.channelWrite: return write.call(number, arguments)
    case TarwinCall.channelRead, TarwinCall.channelPeek: return receive.call(number, arguments)
    case TarwinCall.objectWait: return waits.call(number, arguments)
    default: return handles.call(number, arguments)
    }
  }

  // The thread's user memory: bytes at the start, handle names after them.
  static let bytesAt = Host.userBase
  static let namesAt = Host.userBase + 2048

  mutating func createPair(file: StaticString = #filePath, line: UInt = #line) -> (UInt64, UInt64) {
    let made = call(TarwinCall.channelCreate, [])
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return (made.first, made.second)
  }

  /// A pair whose creator explicitly chose its queue depth. This uses the
  /// kernel context's depth-taking creation edge directly; the system-call
  /// provider's zero-argument form above is the standard-depth edge.
  mutating func createPair(
    depth: KernelChannelQueueDepth, file: StaticString = #filePath, line: UInt = #line
  ) -> (UInt64, UInt64) {
    let made = channels.withNewChannel(depth: depth) { a, b, table in
      guard table.freeCount >= 2 else { return CallResult(status: syscallStatus(33, 1)) }
      switch table.install(a, rights: a.pointee.maximumRights) {
      case .installed(let first):
        switch table.install(b, rights: b.pointee.maximumRights) {
        case .installed(let second): return CallResult(first: first, second: second)
        default:
          _ = table.close(first) { _ in }
          return CallResult(status: syscallStatus(23, 1))
        }
      default: return CallResult(status: syscallStatus(23, 1))
      }
    }
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return (made.first, made.second)
  }

  mutating func send(_ channel: UInt64, _ bytes: [UInt8], handles names: [UInt64] = []) -> CallResult {
    let memory = UnsafeMutableRawPointer(host.words)
    for (index, byte) in bytes.enumerated() {
      memory.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
    }
    for (index, name) in names.enumerated() {
      memory.storeBytes(of: name, toByteOffset: 2048 + index * 8, as: UInt64.self)
    }
    return call(
      TarwinCall.channelWrite,
      [channel, Self.bytesAt, UInt64(bytes.count), Self.namesAt, UInt64(names.count)])
  }

  /// The next message's bytes and the names its handles were installed
  /// under, or the call's failure.
  mutating func take(_ channel: UInt64) -> (status: UInt64, bytes: [UInt8], names: [UInt64]) {
    let memory = UnsafeMutableRawPointer(host.words)
    let result = call(TarwinCall.channelRead, [channel, Self.bytesAt, 1024, Self.namesAt, 64])
    guard result.status == 0 else { return (result.status, [], []) }
    return (
      0, (0..<Int(result.first)).map { memory.load(fromByteOffset: $0, as: UInt8.self) },
      (0..<Int(result.second)).map { memory.load(fromByteOffset: 2048 + $0 * 8, as: UInt64.self) }
    )
  }

  mutating func close(_ name: UInt64, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(call(TarwinCall.handleClose, [name]).status, 0, file: file, line: line)
  }

  /// The signals of the object `name` names, as Object.wait reports them
  /// satisfied: true when every bit of `mask` is asserted now.
  mutating func asserted(_ name: UInt64, _ mask: UInt32) -> Bool {
    call(TarwinCall.objectWait, [name, UInt64(mask), 1]).status == 0
  }

  /// Carry the read epoch forward until no destroyed channel is waiting.
  func reclaimAll(file: StaticString = #filePath, line: UInt = #line) {
    waitUntil({
      host.channels.pointee.reclaim()
      return host.channels.pointee.retiredCount == 0
    }, file: file, line: line)
  }
}

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 1) }

final class ChannelSpaceTests: XCTestCase {
  /// Tarwin §16.1: a channel made by Channel.create carries messages both
  /// ways in order, signals `READABLE` while one is unread, and returns its
  /// storage to the pool when both ends are closed.
  func testAChannelLivesAndDiesThroughTheCalls() {
    let host = Host(channels: 4)
    var kernel = Kernel(host, host.process(handles: 16))
    let (a, b) = kernel.createPair()
    XCTAssertEqual(host.channels.pointee.channelCount, 1)
    XCTAssertFalse(kernel.asserted(b, TarwinSignal.readable))
    XCTAssertTrue(kernel.asserted(a, TarwinSignal.writable))

    XCTAssertEqual(kernel.send(a, [1, 2, 3]).status, 0)
    XCTAssertEqual(kernel.send(a, [4]).status, 0)
    XCTAssertEqual(kernel.send(b, [9, 9]).status, 0)
    XCTAssertTrue(kernel.asserted(b, TarwinSignal.readable))
    XCTAssertEqual(kernel.take(b).bytes, [1, 2, 3])
    XCTAssertEqual(kernel.take(b).bytes, [4])
    XCTAssertFalse(kernel.asserted(b, TarwinSignal.readable))
    XCTAssertEqual(kernel.take(b).status, status(24))
    XCTAssertEqual(kernel.take(a).bytes, [9, 9])

    kernel.close(a)
    kernel.close(b)
    XCTAssertEqual(host.channels.pointee.channelCount, 0)
    XCTAssertEqual(host.channels.pointee.pendingCount, 0)
    kernel.reclaimAll()
  }

  /// The asynchronous-call namespace consumes completion-port evidence
  /// before final channel resolution under one table serialization. A port
  /// refusal therefore cannot be masked by a channel name that raced invalid.
  func testCallPairAuthorizesPortBeforeChannelResolution() {
    let host = Host(channels: 1)
    var kernel = Kernel(host, host.process(handles: 4))
    var bodyRan = false
    let refused = kernel.channels.withPairForCall(
      named: 0xdead_beef,
      authorizePort: { _ in 4 },
      { _, _, _ in
        bodyRan = true
        return CallResult()
      })
    XCTAssertEqual(refused.status, status(4))
    XCTAssertFalse(bodyRan)

    let invalidChannel = kernel.channels.withPairForCall(
      named: 0xdead_beef,
      authorizePort: { _ in 0 },
      { _, _, _ in CallResult() })
    XCTAssertEqual(invalidChannel.status, status(2))
  }

  /// Tarwin §16.1: a full queue refuses the write with `ShouldWait`, and
  /// `WRITABLE` is asserted again when a read frees space.
  func testAFullQueueRefusesUntilARead() {
    let host = Host(channels: 2, messages: 2)
    var kernel = Kernel(host, host.process(handles: 16))
    let (a, b) = kernel.createPair()
    XCTAssertEqual(kernel.send(a, [1]).status, 0)
    XCTAssertEqual(kernel.send(a, [2]).status, 0)
    XCTAssertEqual(kernel.send(a, [3]).status, status(24))
    XCTAssertFalse(kernel.asserted(a, TarwinSignal.writable))
    XCTAssertEqual(kernel.take(b).bytes, [1])
    XCTAssertTrue(kernel.asserted(a, TarwinSignal.writable))
    XCTAssertEqual(kernel.send(a, [3]).status, 0)
    XCTAssertEqual(kernel.take(b).bytes, [2])
    XCTAssertEqual(kernel.take(b).bytes, [3])
  }

  /// Tarwin §32: a channel creator selects the standard or extended queue
  /// depth. Selection uses a fixed prefix of the slot's maximum-depth queue
  /// storage, so a slot reused after either form carries exactly the depth its
  /// new creator selected.
  func testCreatorSelectedQueueDepths() {
    let host = Host(
      channels: 2, messages: 4, queueBytes: 64, channelStandardMessages: 2)
    var kernel = Kernel(host, host.process(handles: 16))

    let (standardA, standardB) = kernel.createPair()
    XCTAssertEqual(kernel.send(standardA, [1]).status, 0)
    XCTAssertEqual(kernel.send(standardA, [2]).status, 0)
    XCTAssertEqual(kernel.send(standardA, [3]).status, status(24))
    XCTAssertEqual(kernel.take(standardB).bytes, [1])
    XCTAssertEqual(kernel.take(standardB).bytes, [2])
    kernel.close(standardA)
    kernel.close(standardB)
    kernel.reclaimAll()

    let (extendedA, extendedB) = kernel.createPair(depth: .extended)
    for byte in 1...4 {
      XCTAssertEqual(kernel.send(extendedA, [UInt8(byte)]).status, 0)
    }
    XCTAssertEqual(kernel.send(extendedA, [5]).status, status(24))
    for byte in 1...4 {
      XCTAssertEqual(kernel.take(extendedB).bytes, [UInt8(byte)])
    }
    kernel.close(extendedA)
    kernel.close(extendedB)
    kernel.reclaimAll()

    let (reusedA, reusedB) = kernel.createPair()
    XCTAssertEqual(kernel.send(reusedA, [1]).status, 0)
    XCTAssertEqual(kernel.send(reusedA, [2]).status, 0)
    XCTAssertEqual(kernel.send(reusedA, [3]).status, status(24))
    kernel.close(reusedA)
    kernel.close(reusedB)
    kernel.reclaimAll()
  }

  /// In a specification-sized space the zero-argument creation form is the
  /// section 32 default without the composition passing test geometry: the
  /// queue admits exactly 1,024 messages before backpressure. The extended
  /// depth remains the creator-selected form covered above.
  func testSpecificationSizedCreationDefaultsTo1024Messages() {
    let host = Host(
      channels: 1, messages: ChannelQueue.maxMessages, queueBytes: 4096)
    var kernel = Kernel(host, host.process(handles: 16))
    let (a, b) = kernel.createPair()
    for byte in 0..<1024 {
      XCTAssertEqual(kernel.send(a, [UInt8(truncatingIfNeeded: byte)]).status, 0)
    }
    XCTAssertEqual(kernel.send(a, [0]).status, status(24))
    kernel.close(a)
    kernel.close(b)
    kernel.reclaimAll()
  }

  /// Tarwin §9.6: closing the last handle to one end asserts `PEER_CLOSED`
  /// on the other before the close returns. What was already sent can still
  /// be read; after it the read and every write report the closed peer.
  func testClosingAnEndTellsThePeer() {
    let host = Host(channels: 2)
    var kernel = Kernel(host, host.process(handles: 16))
    let (a, b) = kernel.createPair()
    XCTAssertEqual(kernel.send(a, [7]).status, 0)
    XCTAssertFalse(kernel.asserted(b, TarwinSignal.peerClosed))
    kernel.close(a)
    XCTAssertTrue(kernel.asserted(b, TarwinSignal.peerClosed))
    XCTAssertEqual(host.channels.pointee.channelCount, 1)
    XCTAssertEqual(kernel.take(b).bytes, [7])
    XCTAssertEqual(kernel.take(b).status, status(27))
    XCTAssertEqual(kernel.send(b, [1]).status, status(27))
    kernel.close(b)
    XCTAssertEqual(host.channels.pointee.channelCount, 0)
  }

  /// A duplicate keeps the end open: the peer is told only when the last
  /// handle goes.
  func testADuplicateKeepsTheEndOpen() {
    let host = Host(channels: 2)
    var kernel = Kernel(host, host.process(handles: 16))
    let (a, b) = kernel.createPair()
    let copy = kernel.call(TarwinCall.handleDuplicate, [a, UInt64.max])
    XCTAssertEqual(copy.status, 0)
    kernel.close(a)
    XCTAssertFalse(kernel.asserted(b, TarwinSignal.peerClosed))
    XCTAssertEqual(kernel.send(copy.first, [5]).status, 0)
    kernel.close(copy.first)
    XCTAssertTrue(kernel.asserted(b, TarwinSignal.peerClosed))
  }

  /// A thread sleeping in Object.wait on an end wakes when a message
  /// arrives, and one waiting for `PEER_CLOSED` when the peer closes.
  func testASleepingWaiterWakesOnAMessageAndOnPeerClose() {
    let host = Host(channels: 2)
    let process = host.process(handles: 16)
    var kernel = Kernel(host, process)
    let (a, b) = kernel.createPair()
    for (mask, act) in [
      (TarwinSignal.readable, { (kernel: inout Kernel) in _ = kernel.send(a, [1]) }),
      (TarwinSignal.peerClosed, { (kernel: inout Kernel) in kernel.close(a) }),
    ] {
      let sleeper = Running { () -> UInt64 in
        var other = Kernel(host, process, thread: 1)
        return other.call(TarwinCall.objectWait, [b, UInt64(mask), .max]).status
      }
      waitUntil { host.isBlocked(1) }
      act(&kernel)
      XCTAssertEqual(sleeper.result(), 0)
    }
  }

  /// Tarwin §16.1: a write moves handles out of the sender's table and a
  /// read installs them in the receiver's. An end sent through a channel
  /// works under its new name, in another process.
  func testAnEndMovesThroughAChannelToAnotherProcess() {
    let host = Host(channels: 4)
    let first = host.process(handles: 16)
    let second = host.process(handles: 16)
    var one = Kernel(host, first)
    var two = Kernel(host, second, thread: 1)
    // The kernel starts the second process with one end of a channel.
    let (near, far) = one.createPair()
    let machine = one.channels.calls.machine
    let moved: UInt64? = {
      guard
        case .value(let name) = one.channels.calls.withObject(
          named: far, need: 0,
          { header in
            second.pointee.withTable(space: UnsafePointer(host.space), machine: machine) {
              table, _ -> UInt64 in
              guard case .installed(let name) = table.install(header, rights: header.pointee.maximumRights)
              else { return 0 }
              return name
            }
          })
      else { return nil }
      return name
    }()
    guard let inbox = moved, inbox != 0 else { return XCTFail("the end was not installed") }
    one.close(far)

    let (x, y) = one.createPair()
    XCTAssertEqual(one.send(near, [1], handles: [y]).status, 0)
    // The name left the sender's table.
    XCTAssertEqual(one.send(y, [1]).status, status(2))
    let got = two.take(inbox)
    XCTAssertEqual(got.bytes, [1])
    guard got.names.count == 1 else { return XCTFail("no handle arrived") }
    XCTAssertEqual(one.send(x, [42]).status, 0)
    XCTAssertEqual(two.take(got.names[0]).bytes, [42])

    // The second process exits: its table is drained outside any call, and
    // the composition settles what that released.
    second.pointee.withTable(space: UnsafePointer(host.space), machine: two.channels.calls.machine) {
      table, lifecycle in
      table.drainDetailed(
        invalidate: { lifecycle.invalidate($0) }, retire: { lifecycle.retire($0) },
        lastHandle: { lifecycle.lastHandleClosed(koid: $0, kind: $1) })
    }
    two.channels.settle()
    XCTAssertTrue(one.asserted(x, TarwinSignal.peerClosed))
    XCTAssertTrue(one.asserted(near, TarwinSignal.peerClosed))
  }

  /// An end that is closed while a message holding another channel's end is
  /// unread closes that end too: its peer is told, and nothing is leaked.
  func testAnUnreadEndIsClosedWithItsMessage() {
    let host = Host(channels: 4)
    var kernel = Kernel(host, host.process(handles: 16))
    let (a, b) = kernel.createPair()
    let (x, y) = kernel.createPair()
    XCTAssertEqual(kernel.send(a, [1], handles: [y]).status, 0)
    XCTAssertFalse(kernel.asserted(x, TarwinSignal.peerClosed))
    kernel.close(b)
    XCTAssertTrue(kernel.asserted(x, TarwinSignal.peerClosed))
    XCTAssertEqual(host.channels.pointee.channelCount, 2)
    kernel.close(a)
    kernel.close(x)
    XCTAssertEqual(host.channels.pointee.channelCount, 0)
  }

  /// Channels sent through channels to any depth are torn down by one
  /// close without recursion: each call settles a bounded part and the
  /// timer's settling finishes the rest.
  func testADeepChainOfChannelsIsTornDownInBoundedSteps() {
    let depth = 2_000
    let host = Host(channels: depth + 1, messages: 1, queueBytes: 8)
    var kernel = Kernel(host, host.process(handles: 16))
    // Each new channel swallows both ends of the one before it.
    var (a, b) = kernel.createPair()
    for _ in 0..<depth {
      let (c, d) = kernel.createPair()
      XCTAssertEqual(kernel.send(c, [0], handles: [a, b]).status, 0)
      (a, b) = (c, d)
    }
    XCTAssertEqual(host.channels.pointee.channelCount, depth + 1)
    kernel.close(a)
    kernel.close(b)
    // The outermost is closed at once; the tail is pending, not lost.
    XCTAssertLessThan(host.channels.pointee.channelCount, depth + 1)
    XCTAssertGreaterThan(host.channels.pointee.pendingCount, 0)
    waitUntil {
      kernel.channels.settle()
      return host.channels.pointee.pendingCount == 0
    }
    XCTAssertEqual(host.channels.pointee.channelCount, 0)
    kernel.reclaimAll()
  }

  /// The pool is finite and recycled: creation fails when every slot is in
  /// use and succeeds again once a channel is closed, for many more
  /// channels than the pool holds.
  func testThePoolIsRecycledThroughTheReadEpoch() {
    let host = Host(channels: 3)
    var kernel = Kernel(host, host.process(handles: 32))
    var held: [(UInt64, UInt64)] = []
    for _ in 0..<3 { held.append(kernel.createPair()) }
    XCTAssertNotEqual(kernel.call(TarwinCall.channelCreate, []).status, 0)
    for round in 0..<200 {
      let (a, b) = held.removeFirst()
      kernel.close(round & 1 == 0 ? a : b)
      kernel.close(round & 1 == 0 ? b : a)
      let made = kernel.call(TarwinCall.channelCreate, [])
      XCTAssertEqual(made.status, 0)
      XCTAssertEqual(kernel.send(made.first, [UInt8(truncatingIfNeeded: round)]).status, 0)
      XCTAssertEqual(kernel.take(made.second).bytes, [UInt8(truncatingIfNeeded: round)])
      held.append((made.first, made.second))
    }
    XCTAssertEqual(host.channels.pointee.channelCount, 3)
  }

  /// A name that is not a channel is refused, and so is one that was closed.
  func testOnlyChannelNamesReachAPair() {
    let host = Host(channels: 2)
    var kernel = Kernel(host, host.process(handles: 16))
    let (a, b) = kernel.createPair()
    XCTAssertEqual(kernel.send(0x1234_5678, [1]).status, status(2))
    kernel.close(a)
    XCTAssertEqual(kernel.send(a, [1]).status, status(2))
    XCTAssertEqual(kernel.take(a).status, status(2))
    kernel.close(b)
  }

  /// Four processes on four threads create, use and close channels from one
  /// pool at once, each also sending ends through its own channels. Every
  /// message arrives intact and the pool ends empty.
  func testProcessesShareThePoolConcurrently() {
    let host = Host(channels: 24, userWords: 4 * 1024)
    let workers = (0..<4).map { thread in
      Running { () -> Int in
        // Each thread's user memory is its own page of the host's words.
        var kernel = Kernel(host, host.process(handles: 64), thread: thread)
        var failures = 0
        for round in 0..<3_000 {
          let outer = kernel.call(TarwinCall.channelCreate, [])
          let inner = kernel.call(TarwinCall.channelCreate, [])
          guard outer.status == 0, inner.status == 0 else {
            // The pool was momentarily all in use or waiting out an epoch.
            if outer.status == 0 { kernel.close(outer.first); kernel.close(outer.second) }
            if inner.status == 0 { kernel.close(inner.first); kernel.close(inner.second) }
            host.channels.pointee.reclaim()
            continue
          }
          let mark = UInt8(truncatingIfNeeded: round &+ thread)
          host.withUserLock {
            if kernel.send(outer.first, [mark], handles: [inner.second]).status != 0 { failures += 1 }
          }
          var names: [UInt64] = []
          host.withUserLock {
            let got = kernel.take(outer.second)
            if got.bytes != [mark] || got.names.count != 1 { failures += 1 }
            names = got.names
          }
          host.withUserLock {
            if kernel.send(inner.first, [mark, mark]).status != 0 { failures += 1 }
          }
          if let name = names.first {
            host.withUserLock {
              if kernel.take(name).bytes != [mark, mark] { failures += 1 }
            }
            kernel.close(name)
          }
          kernel.close(inner.first)
          kernel.close(outer.first)
          kernel.close(outer.second)
        }
        return failures
      }
    }
    for worker in workers { XCTAssertEqual(worker.result(), 0) }
    var kernel = Kernel(host, host.process(handles: 4))
    waitUntil {
      kernel.channels.settle()
      return host.channels.pointee.pendingCount == 0
    }
    XCTAssertEqual(host.channels.pointee.channelCount, 0)
    kernel.reclaimAll()
  }
}
