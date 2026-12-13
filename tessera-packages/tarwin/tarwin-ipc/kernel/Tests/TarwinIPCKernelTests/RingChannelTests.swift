import Foundation
import Synchronization
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinObject
import TarwinSyscall
import XCTest

typealias RingPorts = KernelRingPortContext<
  Host.Machine, Channels, Memory, KernelRetirement<Host.Machine>, ChannelWriteNoPageTransfers
>
typealias SnapshotRingPorts = KernelRingPortContext<
  Host.Machine, Channels, Memory, KernelRetirement<Host.Machine>, HostSnapshotTransfers
>
typealias ValueRingPorts = KernelRingPortContext<
  Host.Machine, Channels, ValueAccountingMemory, KernelRetirement<Host.Machine>,
  ChannelWriteNoPageTransfers
>

func snapshotRingPorts(
  _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int,
  routing: KernelCallRouting? = nil
) -> SnapshotRingPorts {
  var channels = Channels(
    calls: host.context(process, thread: thread, objectWait: true),
    channels: UnsafePointer(host.channels), transfers: ChannelWriteNoPageTransfers())
  channels.routing = routing
  var context = SnapshotRingPorts(
    ports: Ports(
      calls: host.context(process, thread: thread, objectWait: true),
      ports: UnsafePointer(host.ports), polling: host.polling.map { UnsafePointer($0) }),
    space: channels, memory: Memory(host: host), lifecycle: channels.retirement(),
    transfers: HostSnapshotTransfers(host: host))
  if let routing { context.join(routing) }
  return context
}

func snapshotRingEnter(
  _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0,
  routing: KernelCallRouting? = nil
) -> PortEnterCalls<SnapshotRingPorts> {
  PortEnterCalls(
    context: snapshotRingPorts(host, process, thread: thread, routing: routing))
}

func valueRingEnter(
  _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0,
  routing: KernelCallRouting? = nil
) -> PortEnterCalls<ValueRingPorts> {
  var channels = Channels(
    calls: host.context(process, thread: thread, objectWait: true),
    channels: UnsafePointer(host.channels), transfers: ChannelWriteNoPageTransfers())
  channels.routing = routing
  var context = ValueRingPorts(
    ports: Ports(
      calls: host.context(process, thread: thread, objectWait: true),
      ports: UnsafePointer(host.ports), polling: host.polling.map { UnsafePointer($0) }),
    space: channels, memory: ValueAccountingMemory(host: host),
    lifecycle: channels.retirement(), transfers: ChannelWriteNoPageTransfers())
  if let routing { context.join(routing) }
  return PortEnterCalls(context: context)
}

/// One completion as the process reads it from its completion ring.
struct RingCompletion: Equatable {
  var key: UInt64
  var error: UInt32
  var result0: UInt64
  var result1: UInt64
  var detail: UInt64
  var subsystem: UInt16 = 0
  var errorFlags: UInt16 = 0
}

/// A process with a ring-backed port in a kernel whose `Port.enter` carries
/// channel operations, composed the way a kernel composes it: over the same
/// channel context, user memory and transfers as the channel calls.
final class ChannelRingUser {
  static let entries: UInt32 = 64
  static var length: UInt64 { PortRingCreate.requiredLength(count: entries, stride: 64)! }
  /// Where this user keeps message bytes and handle names in user memory.
  static let bytesAt = 1024
  static let namesAt = 3072
  let host: Host
  var kernel: Kernel
  var ports: PortKernel
  var enterCalls: PortEnterCalls<RingPorts>
  var port: UInt64 = 0
  var submit: RingEndpoint
  var complete: RingEndpoint

  init(
    _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0,
    routing: KernelCallRouting? = nil
  ) {
    self.host = host
    kernel = Kernel(host, process, thread: thread, routing: routing)
    ports = PortKernel(host, process, thread: thread)
    enterCalls = Self.enterCalls(host, process, thread: thread, routing: routing)
    let memory = host.memory(bytes: Int(Self.length), in: process)
    let shared = UnsafeBufferPointer(memory.bytes.bindMemory(to: Atomic<UInt32>.self))
    let base = thread * 64
    let descriptor: [UInt64] = [memory.name, 0, Self.length, UInt64(Self.entries), 64, 0]
    for (index, word) in descriptor.enumerated() { host.words[base + index] = word }
    let made = ports.call(TarwinCall.portCreate, [Host.userBase + UInt64(base * 8)])
    XCTAssertEqual(made.status, 0)
    port = made.first
    submit = RingEndpoint(fresh: shared, completion: false, producer: true)!
    complete = RingEndpoint(fresh: shared, completion: true, producer: false)!
  }

  static func enterCalls(
    _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int,
    routing: KernelCallRouting? = nil
  ) -> PortEnterCalls<RingPorts> {
    PortEnterCalls(context: ringPorts(host, process, thread: thread, routing: routing))
  }

  /// The ring port context of one thread, joined to the kernel's
  /// asynchronous calls when there is a `routing`.
  static func ringPorts(
    _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int,
    routing: KernelCallRouting? = nil
  ) -> RingPorts {
    var channels = Channels(
      calls: host.context(process, thread: thread, objectWait: true),
      channels: UnsafePointer(host.channels), transfers: ChannelWriteNoPageTransfers())
    channels.routing = routing
    var context = RingPorts(
      ports: Ports(
        calls: host.context(process, thread: thread, objectWait: true),
        ports: UnsafePointer(host.ports), polling: host.polling.map { UnsafePointer($0) }),
      space: channels, memory: Memory(host: host), lifecycle: channels.retirement(),
      transfers: ChannelWriteNoPageTransfers())
    if let routing { context.join(routing) }
    return context
  }

  func enter(deadline: UInt64 = 0) -> UInt64 {
    enterCalls.call(TarwinCall.portEnter, [port, deadline]).status
  }

  func push(
    _ opcode: PortSubmissionOpcode, key: UInt64, channel: UInt64, _ a: UInt64, _ b: UInt64,
    _ c: UInt64, _ d: UInt64, deadline: UInt64 = 0, file: StaticString = #filePath,
    line: UInt = #line
  ) {
    let frame = PortSubmissionFrame(
      key: key, opcode: opcode.rawValue, object: channel, deadline: deadline,
      argument0: a, argument1: b, argument2: c, argument3: d)
    guard case .transferred = submit.push(frame.record()) else {
      return XCTFail("the submission ring refused a record", file: file, line: line)
    }
  }

  /// Submit a `Channel.write` of the `count` bytes at byte `offset` of user
  /// memory, carrying the handles named in `names`.
  func write(
    key: UInt64, _ channel: UInt64, offset: Int = ChannelRingUser.bytesAt, count: Int,
    names: [UInt64] = [], namesAt: Int = ChannelRingUser.namesAt,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    let memory = UnsafeMutableRawPointer(host.words)
    for (index, name) in names.enumerated() {
      memory.storeBytes(of: name, toByteOffset: namesAt + index * 8, as: UInt64.self)
    }
    push(
      .channelWrite, key: key, channel: channel, Host.userBase + UInt64(offset), UInt64(count),
      Host.userBase + UInt64(namesAt), UInt64(names.count), file: file, line: line)
  }

  /// Submit a `Channel.read` into `capacity` bytes at byte `offset`.
  func read(
    key: UInt64, _ channel: UInt64, offset: Int, capacity: Int,
    namesAt: Int = ChannelRingUser.namesAt, handles: Int = 0,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    push(
      .channelRead, key: key, channel: channel, Host.userBase + UInt64(offset), UInt64(capacity),
      Host.userBase + UInt64(namesAt), UInt64(handles), file: file, line: line)
  }

  func store(_ bytes: [UInt8], at offset: Int = ChannelRingUser.bytesAt) {
    let memory = UnsafeMutableRawPointer(host.words)
    for (index, byte) in bytes.enumerated() {
      memory.storeBytes(of: byte, toByteOffset: offset + index, as: UInt8.self)
    }
  }

  func load(_ count: Int, at offset: Int) -> [UInt8] {
    let memory = UnsafeMutableRawPointer(host.words)
    return (0..<count).map { memory.load(fromByteOffset: offset + $0, as: UInt8.self) }
  }

  /// Every completion in the completion ring now, oldest first.
  func completions() -> [RingCompletion] {
    var record = RingRecord()
    var seen: [RingCompletion] = []
    func pair(_ word: Int) -> UInt64 {
      UInt64(record.words[word]) | UInt64(record.words[word + 1]) << 32
    }
    while case .transferred = complete.pop(into: &record) {
      seen.append(
        RingCompletion(
          key: pair(0), error: record.words[2], result0: pair(8), result1: pair(10),
          detail: pair(4), subsystem: UInt16(truncatingIfNeeded: record.words[3]),
          errorFlags: UInt16(truncatingIfNeeded: record.words[3] >> 16)))
    }
    return seen
  }
}

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 1) }

final class RingChannelTests: XCTestCase {
  /// Tarwin §10.5 rule 2 and §16.1: a `Channel.write` and a `Channel.read`
  /// written to a port's submission ring are carried out by `Port.enter`,
  /// in the order they were submitted, and each completes in the completion
  /// ring with the counts the call would have returned.
  func testAMessageIsWrittenAndReadThroughTheRing() {
    let host = Host(channels: 2)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    user.store([7, 8, 9, 10, 11])
    user.write(key: 1, a, count: 5)
    user.read(key: 2, b, offset: 1536, capacity: 64)
    // A caller that may not sleep still learns of the operations it
    // carried out itself.
    XCTAssertEqual(user.enter(), 0)
    XCTAssertEqual(
      user.completions(),
      [
        RingCompletion(key: 1, error: 0, result0: 5, result1: 0, detail: 0),
        RingCompletion(key: 2, error: 0, result0: 5, result1: 0, detail: 0),
      ])
    XCTAssertEqual(user.load(5, at: 1536), [7, 8, 9, 10, 11])
    // The message went to the channel itself: the call sees the same queue.
    user.store([1, 2])
    user.write(key: 3, b, count: 2)
    XCTAssertEqual(user.enter(), 0)
    XCTAssertEqual(user.completions().map(\.error), [0])
    XCTAssertEqual(user.kernel.take(a).bytes, [1, 2])
    XCTAssertEqual(user.enter(), timedOut)
  }

  /// Ring writes and reads run on copies of the context's user-memory owner
  /// because capture and pinning are operation scoped. Their mutations are
  /// still value state of the canonical context: the write's capture count
  /// and the read's output-pin count survive the drain and accumulate in one
  /// owner rather than disappearing with either operation copy.
  func testRingOperationsWriteBackValueMemoryState() {
    let host = Host(channels: 2)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    var enterCalls = valueRingEnter(host, process)
    user.store([7, 8, 9, 10, 11])
    user.write(key: 1, a, count: 5)
    user.read(key: 2, b, offset: 1536, capacity: 64)

    let words: [UInt64] = [user.port, 0]
    let entered = words.withUnsafeBufferPointer {
      enterCalls.invoke(number: TarwinCall.portEnter, words: $0)
    }

    XCTAssertEqual(entered.status, 0)
    XCTAssertEqual(user.completions().map(\.error), [0, 0])
    XCTAssertEqual(enterCalls.context.memory.captures, 1)
    XCTAssertEqual(enterCalls.context.memory.writables, 1)
  }

  /// §16.1: a copy-on-write ring write prepares its sleeping capture before
  /// the channel commit, consumes that preparation exactly once, and releases
  /// the operation state after the completion is published.
  func testRingCopyOnWriteWriteConsumesOnePreparedCapture() {
    let host = Host(
      channels: 2, messages: 4, queueBytes: 65_536, userWords: 8192, channelTransfers: true)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    var enterCalls = snapshotRingEnter(host, process)
    let (a, b) = user.kernel.createPair()
    user.write(key: 1, a, offset: 4096, count: 16 * 1024)
    user.read(key: 2, b, offset: 40_960, capacity: 16 * 1024)

    let words: [UInt64] = [user.port, 0]
    let status = words.withUnsafeBufferPointer {
      enterCalls.invoke(number: TarwinCall.portEnter, words: $0)
    }.status

    XCTAssertEqual(status, 0)
    XCTAssertEqual(
      user.completions(),
      [
        RingCompletion(key: 1, error: 0, result0: 16 * 1024, result1: 0, detail: 0),
        RingCompletion(key: 2, error: 0, result0: 16 * 1024, result1: 0, detail: 0),
      ])
    XCTAssertEqual(host.snapshotBox.events, ["prepare", "capture", "finish"])
  }

  /// A write refused after its preparation — here by a handle without the
  /// Transfer right — never consumes the prepared capture; finishing the
  /// operation releases it exactly once.
  func testRingCopyOnWriteRefusalReleasesItsPreparedCapture() {
    let host = Host(
      channels: 2, messages: 4, queueBytes: 65_536, userWords: 8192, channelTransfers: true)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    var enterCalls = snapshotRingEnter(host, process)
    let (a, _) = user.kernel.createPair()
    user.write(key: 1, a, offset: 4096, count: 16 * 1024, names: [0])

    let words: [UInt64] = [user.port, 0]
    let status = words.withUnsafeBufferPointer {
      enterCalls.invoke(number: TarwinCall.portEnter, words: $0)
    }.status

    XCTAssertEqual(status, 0)
    XCTAssertEqual(
      user.completions(), [RingCompletion(key: 1, error: 2, result0: 0, result1: 0, detail: 0)])
    XCTAssertEqual(host.snapshotBox.events, ["prepare", "finish"])
    XCTAssertTrue(host.snapshotBox.snapshots.isEmpty)
  }

  /// §16.1: messages of one channel arrive in the order they were written,
  /// and the ring keeps the order of its submissions per object, so writes
  /// and reads interleaved in one batch pair up exactly.
  func testABatchKeepsTheOrderOfItsSubmissions() {
    let host = Host(channels: 2, messages: 4, portCapacity: 16)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    for index in 0..<4 {
      user.store([UInt8(index + 1)], at: 1024 + index)
      user.write(key: UInt64(index), a, offset: 1024 + index, count: 1)
    }
    for index in 0..<4 {
      user.read(key: UInt64(10 + index), b, offset: 1600 + index, capacity: 1)
    }
    XCTAssertEqual(user.enter(), 0)
    let done = user.completions()
    XCTAssertEqual(done.map(\.key), [0, 1, 2, 3, 10, 11, 12, 13])
    XCTAssertEqual(done.map(\.error), Array(repeating: 0, count: 8))
    XCTAssertEqual(user.load(4, at: 1600), [1, 2, 3, 4])
  }

  /// §16.1: a message's handles leave the writer's table and are installed
  /// in the reader's, through the ring as through the calls.
  func testHandlesMoveWithARingMessage() {
    let host = Host(channels: 3)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    let (c, d) = user.kernel.createPair()
    user.store([5])
    user.write(key: 1, a, count: 1, names: [c])
    XCTAssertEqual(user.enter(), 0)
    XCTAssertEqual(
      user.completions(), [RingCompletion(key: 1, error: 0, result0: 1, result1: 1, detail: 0)])
    // The name is gone from the writer's table.
    XCTAssertNotEqual(user.kernel.send(c, [1]).status, 0)

    user.read(key: 2, b, offset: 1536, capacity: 8, namesAt: 3200, handles: 4)
    XCTAssertEqual(user.enter(), 0)
    let done = user.completions()
    XCTAssertEqual(done.map(\.error), [0])
    XCTAssertEqual(done.first?.result1, 1)
    // The received name is the moved end: what it writes, `d` reads.
    let moved = UnsafeMutableRawPointer(host.words).load(fromByteOffset: 3200, as: UInt64.self)
    XCTAssertEqual(user.kernel.send(moved, [42]).status, 0)
    XCTAssertEqual(user.kernel.take(d).bytes, [42])
  }

  /// A ring operation fails the way the call fails, in its completion, and
  /// a failure does not stop the operations after it.
  func testFailuresCompleteWithTheCallsErrors() {
    let host = Host(channels: 2, messages: 2, portCapacity: 16)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    let plain = user.ports.create()
    user.store([1, 2, 3, 4])
    user.read(key: 1, b, offset: 1536, capacity: 8)  // nothing queued
    user.write(key: 2, 0xdead_0000, count: 1)  // no such handle
    user.write(key: 3, plain, count: 1)  // not a channel
    user.write(key: 4, a, offset: 1 << 40, count: 4)  // not user memory
    user.write(key: 5, a, count: 4)
    user.read(key: 6, b, offset: 1536, capacity: 2)  // too small for 4 bytes
    user.write(key: 7, a, count: 4)
    user.write(key: 8, a, count: 4)  // the queue holds two messages
    user.write(key: 9, a, count: 1, names: [0xdead_0000])  // no such handle to move
    XCTAssertEqual(user.enter(), 0)
    // Completions keep their order per object; an operation refused before
    // it reaches a channel may complete ahead of ones that did.
    var done = user.completions()
    XCTAssertEqual(done.map(\.key).filter { ![2, 3].contains($0) }, [1, 4, 5, 6, 7, 8, 9])
    done.sort { $0.key < $1.key }
    XCTAssertEqual(done[0].error, 24)
    XCTAssertEqual(done[1].error, 2)
    XCTAssertEqual(done[2].error, 3)
    XCTAssertNotEqual(done[3].error, 0)
    XCTAssertEqual(done[4].error, 0)
    // BufferTooSmall says what the message needs and leaves it queued.
    XCTAssertEqual(done[5].error, 7)
    XCTAssertEqual(done[5].detail, 4)
    XCTAssertEqual(done[6].error, 0)
    XCTAssertEqual(done[7].error, 24)
    XCTAssertEqual(done[8].error, 2)
    XCTAssertEqual(user.kernel.take(b).bytes, [1, 2, 3, 4])

    // A closed peer is reported to the writer.
    user.kernel.close(b)
    user.write(key: 20, a, count: 1)
    XCTAssertEqual(user.enter(), 0)
    done = user.completions()
    XCTAssertEqual(done.map(\.error), [27])
  }

  /// §9.3.2: a ring operation needs the right the call needs.
  func testARingOperationNeedsTheCallsRight() {
    let host = Host(channels: 2)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    let readOnly = user.kernel.call(
      TarwinCall.handleDuplicate, [a, UInt64(TarwinRights.read)])
    XCTAssertEqual(readOnly.status, 0)
    user.store([1])
    user.write(key: 1, readOnly.first, count: 1)
    user.read(key: 2, b, offset: 1536, capacity: 8)
    XCTAssertEqual(user.enter(), 0)
    XCTAssertEqual(user.completions().map(\.error), [4, 24])
  }

  /// §10.5 rule 4: nothing is lost when a batch is larger than the port can
  /// hold completions for. The records wait in the submission ring and
  /// every one completes, in order, as the process reads completions.
  func testABatchLargerThanThePortCompletesWhole() {
    let host = Host(channels: 2, messages: 4, portCapacity: 4)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    let total = 24
    for index in 0..<total {
      user.store([UInt8(index)], at: 1024 + index)
      if index % 2 == 0 {
        user.write(key: UInt64(index), a, offset: 1024 + index, count: 1)
      } else {
        user.read(key: UInt64(index), b, offset: 1600 + index, capacity: 1)
      }
    }
    var done: [RingCompletion] = []
    var turns = 0
    while done.count < total, turns < 100 {
      _ = user.enter()
      done += user.completions()
      turns += 1
    }
    XCTAssertEqual(done.map(\.key), (0..<total).map(UInt64.init))
    XCTAssertEqual(done.map(\.error), Array(repeating: 0, count: total))
    for index in stride(from: 1, to: total, by: 2) {
      XCTAssertEqual(user.load(1, at: 1600 + index), [UInt8(index - 1)])
    }
  }

  /// A thread asleep in `Port.enter` is woken by a channel operation another
  /// thread's turn carries out, and an entering thread that would sleep is
  /// woken by its own.
  func testChannelCompletionsWakeEnter() {
    let host = Host(channels: 2)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    user.store([3, 4])
    user.write(key: 1, a, count: 2)
    XCTAssertEqual(user.enter(deadline: .max), 0)
    XCTAssertEqual(user.completions().map(\.key), [1])

    let port = user.port
    let sleeper = Running { () -> UInt64 in
      var calls = ChannelRingUser.enterCalls(host, process, thread: 1)
      return calls.call(TarwinCall.portEnter, [port, .max]).status
    }
    waitUntil { host.isBlocked(1) }
    user.read(key: 2, b, offset: 1536, capacity: 8)
    XCTAssertEqual(user.enter(), 0)
    XCTAssertEqual(sleeper.result(), 0)
    XCTAssertEqual(
      user.completions(), [RingCompletion(key: 2, error: 0, result0: 2, result1: 0, detail: 0)])
    XCTAssertEqual(user.load(2, at: 1536), [3, 4])
  }

  /// Two threads entering one port at once carry out each operation exactly
  /// once, and the messages of the channel keep the order of the ring.
  func testConcurrentEntersCarryOutEachOperationOnce() {
    let host = Host(channels: 2, messages: 4, portCapacity: 8)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    let port = user.port
    let stop = Atomic<Bool>(false)
    let other = Running { () -> Int in
      var calls = ChannelRingUser.enterCalls(host, process, thread: 1)
      var turns = 0
      while !stop.load(ordering: .relaxed) {
        _ = calls.call(TarwinCall.portEnter, [port, 0])
        turns += 1
      }
      return turns
    }
    var received: [UInt8] = []
    var writes = 0
    let rounds = 300
    for round in 0..<rounds {
      user.store([UInt8(truncatingIfNeeded: round)], at: 1024)
      user.write(key: UInt64(round), a, offset: 1024, count: 1)
      user.read(key: UInt64(1000 + round), b, offset: 1536, capacity: 1)
      var seen = 0
      let limit = Date(timeIntervalSinceNow: 20)
      while seen < 2, Date() < limit {
        _ = user.enter()
        for completion in user.completions() {
          seen += 1
          XCTAssertEqual(completion.error, 0)
          if completion.key < 1000 {
            writes += 1
          } else {
            received += user.load(1, at: 1536)
          }
        }
      }
    }
    stop.store(true, ordering: .relaxed)
    XCTAssertNotNil(other.result())
    XCTAssertEqual(writes, rounds)
    XCTAssertEqual(received, (0..<rounds).map { UInt8(truncatingIfNeeded: $0) })
  }

  /// Closing the handle name an operation was submitted on, or the port,
  /// leaves nothing behind: the port and the channel return to their pools.
  func testClosingReleasesEverything() {
    let host = Host(channels: 2)
    let process = host.process(handles: 16)
    let user = ChannelRingUser(host, process)
    let (a, b) = user.kernel.createPair()
    user.store([1])
    user.write(key: 1, a, count: 1)
    XCTAssertEqual(user.enter(), 0)
    user.kernel.close(a)
    user.read(key: 2, b, offset: 1536, capacity: 8)
    user.write(key: 3, a, count: 1)  // the name is closed
    XCTAssertEqual(user.enter(), 0)
    let done = user.completions().sorted { $0.key < $1.key }
    XCTAssertEqual(done.map(\.error), [0, 0, 2])
    user.kernel.close(b)
    user.kernel.close(user.port)
    XCTAssertEqual(user.enter(), status(2))
    user.ports.ports.settle()
    user.kernel.reclaimAll()
    XCTAssertEqual(host.channels.pointee.channelCount, 0)
    XCTAssertEqual(host.ringPinCount, 0)
  }
}
