import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinChannelCalls
import TarwinIPC
import TarwinIPCChannels
import TarwinIPCKernel
import TarwinIPCObservers
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSched
import TarwinSyscall
import XCTest

typealias Services = KernelServiceContext<Host.Machine, Memory, ValueAccountingTransfers>

/// The synchronous calls of one kernel thread, composed over the kernel's
/// service context the way a kernel composes them. Each thread slot has its
/// own window of the user memory: what it sends at the start, what it
/// receives in the second half.
struct ServiceThread {
  let host: Host
  let slot: Int
  var calls: BlockingChannelCalls<Services>
  var receives: ServiceReceiveCalls<Services>
  var replies: ServiceReplyCalls<Services>
  var handles: HandleCalls<Services>
  var writes: ChannelWriteCalls<Services, Memory, KernelRetirement<Host.Machine>, ValueAccountingTransfers>
  var byteReads: ChannelReceiveCalls<Services, Memory>

  init(_ rig: ServiceRig, _ process: UnsafeMutablePointer<ProcessCallState>, slot: Int) {
    host = rig.host
    self.slot = slot
    var context = Services(
      calls: rig.host.context(process, thread: slot, objectWait: true),
      services: UnsafePointer(rig.services), areas: rig.areas, memory: Memory(host: rig.host),
      transfers: ValueAccountingTransfers(host: rig.host))
    calls = BlockingChannelCalls(context: context)
    receives = ServiceReceiveCalls(context: context)
    replies = ServiceReplyCalls(context: context)
    handles = HandleCalls(context: context)
    writes = ChannelWriteCalls(
      space: context, memory: Memory(host: rig.host), lifecycle: context.retirement(),
      transfers: ValueAccountingTransfers(host: rig.host))
    byteReads = ChannelReceiveCalls(space: context, memory: Memory(host: rig.host))
  }

  private var window: Int { slot * 4096 }
  private var memory: UnsafeMutableRawPointer { UnsafeMutableRawPointer(host.words) + window }
  private var address: UInt64 { Host.userBase + UInt64(window) }

  private func put(_ bytes: [UInt8], _ names: [UInt64]) {
    for (index, byte) in bytes.enumerated() {
      memory.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
    }
    for (index, name) in names.enumerated() {
      memory.storeBytes(of: name, toByteOffset: 1024 + index * 8, as: UInt64.self)
    }
  }

  private func got(_ bytes: UInt64, _ handles: UInt64) -> (bytes: [UInt8], names: [UInt64]) {
    ( (0..<Int(bytes)).map { memory.load(fromByteOffset: 2048 + $0, as: UInt8.self) },
      (0..<Int(handles)).map { memory.load(fromByteOffset: 3072 + $0 * 8, as: UInt64.self) })
  }

  struct Message: Equatable {
    var status: UInt64
    var transaction: UInt64 = 0
    var bytes: [UInt8] = []
    var names: [UInt64] = []
  }

  /// Channel.call: the reply, or the call's failure.
  mutating func call(
    _ channel: UInt64, _ request: [UInt8], handles names: [UInt64] = [], deadline: UInt64 = .max,
    capacity: UInt64 = 1024
  ) -> Message {
    put(request, names)
    let result = calls.call(
      TarwinCall.channelCall,
      [
        channel, address, UInt64(request.count), address + 1024, UInt64(names.count),
        address + 2048, capacity, address + 3072, 8, deadline, 0, 0,
      ])
    guard result.status == 0 else { return Message(status: result.status) }
    let reply = got(result.first, result.second)
    return Message(status: 0, bytes: reply.bytes, names: reply.names)
  }

  /// Service.receive: the next request, or the call's failure.
  mutating func receive(
    _ channel: UInt64, deadline: UInt64 = .max, capacity: UInt64 = 1024, handleCapacity: UInt64 = 8
  ) -> Message {
    let result = receives.call(
      TarwinCall.serviceReceive,
      [channel, address + 2048, capacity, address + 3072, handleCapacity, deadline])
    guard result.status == 0 else { return Message(status: result.status) }
    let request = got(result.second >> 32, result.second & 0xffff_ffff)
    return Message(
      status: 0, transaction: result.first, bytes: request.bytes, names: request.names)
  }

  mutating func reply(
    _ channel: UInt64, transaction: UInt64, _ response: [UInt8], handles names: [UInt64] = []
  ) -> UInt64 {
    put(response, names)
    return replies.call(
      TarwinCall.serviceReply,
      [channel, transaction, address, UInt64(response.count), address + 1024, UInt64(names.count)]
    ).status
  }

  /// Service.reply in its waiting form: the reply, then the next request in
  /// the same buffers. `status` is the call's; a reply that went out with no
  /// request after it has `transaction` 0 and the wait's error in `waited`.
  mutating func replyAndReceive(
    _ channel: UInt64, transaction: UInt64, _ response: [UInt8], handles names: [UInt64] = [],
    capacity: UInt64 = 1024, handleCapacity: UInt64 = 8
  ) -> (request: Message, waited: UInt64) {
    put(response, names)
    let result = replies.call(
      TarwinCall.serviceReply,
      [
        channel, transaction, address,
        ServiceReplyWait.byteWord(count: UInt64(response.count), capacity: capacity),
        address + 1024,
        ServiceReplyWait.handleWord(count: UInt64(names.count), capacity: handleCapacity),
      ])
    guard result.status == 0 else { return (Message(status: result.status), 0) }
    guard result.first != 0 else { return (Message(status: 0), result.second & 0xffff_ffff) }
    let bytes = (0..<Int(result.second >> 32)).map {
      memory.load(fromByteOffset: $0, as: UInt8.self)
    }
    let handles = (0..<Int(result.second & 0xffff_ffff)).map {
      memory.load(fromByteOffset: 1024 + $0 * 8, as: UInt64.self)
    }
    return (Message(status: 0, transaction: result.first, bytes: bytes, names: handles), 0)
  }

  /// Channel.write through the same composed kernel context. This is the
  /// one-way transport service events use; it is kept beside the synchronous
  /// service calls so kernel-integration tests do not duplicate the syscall
  /// routing.
  mutating func write(
    _ channel: UInt64, _ bytes: [UInt8], handles names: [UInt64] = []
  ) -> UInt64 {
    put(bytes, names)
    return writes.call(
      TarwinCall.channelWrite,
      [channel, address, UInt64(bytes.count), address + 1024, UInt64(names.count)]
    ).status
  }

  /// Channel.read through the same composed kernel context.
  mutating func take(
    _ channel: UInt64, capacity: UInt64 = 1024, handleCapacity: UInt64 = 8
  ) -> Message {
    let result = byteReads.call(
      TarwinCall.channelRead,
      [channel, address + 2048, capacity, address + 3072, handleCapacity])
    guard result.status == 0 else { return Message(status: result.status) }
    let message = got(result.first, result.second)
    return Message(status: 0, bytes: message.bytes, names: message.names)
  }

  mutating func close(_ name: UInt64) -> UInt64 {
    handles.call(TarwinCall.handleClose, [name]).status
  }
}

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 1) }

/// Two processes, a channel between them, and kernel threads on the rig's
/// CPUs: the server's threads use end B, the client's end A.
final class ServiceWorld {
  static let rights =
    TarwinRights.read | TarwinRights.write | TarwinRights.wait | TarwinRights.transfer
    | TarwinRights.duplicate
  let host: Host
  let rig: ServiceRig
  let client: UnsafeMutablePointer<ProcessCallState>
  let server: UnsafeMutablePointer<ProcessCallState>

  init(
    cpus: Int = 1, channels: Int = 8, bindings: Int = 8, queued: Int = 8,
    userWords: Int = 8 * 512, queueBytes: Int = 1024, channelTransfers: Bool = false,
    channelStandardMessages: Int? = nil
  ) {
    host = Host(
      channels: channels, messages: 4, queueBytes: queueBytes, userWords: userWords,
      channelTransfers: channelTransfers, channelStandardMessages: channelStandardMessages)
    rig = ServiceRig(host: host, cpus: cpus, bindings: bindings, queued: queued)
    client = host.process(handles: 16)
    server = host.process(handles: 16)
  }

  struct Channel {
    let a: UInt64
    let b: UInt64
    let endA: UnsafePointer<ObjectHeader>
    let endB: UnsafePointer<ObjectHeader>
  }

  /// A channel with end A named in `first` and end B in `second`. Called
  /// before the threads run.
  func channel(
    _ first: UnsafeMutablePointer<ProcessCallState>? = nil,
    _ second: UnsafeMutablePointer<ProcessCallState>? = nil
  ) -> Channel {
    let slot = host.channels.pointee.create(ownerJob: 1)!
    let ends = host.channels.pointee.ends(of: slot)
    func install(_ header: UnsafePointer<ObjectHeader>, _ process: UnsafeMutablePointer<ProcessCallState>)
      -> UInt64
    {
      var calls = host.context(process, thread: 7)
      return calls.withWriter { table, _ in
        guard case .installed(let name) = table.install(header, rights: Self.rights) else {
          XCTFail("a handle table was full")
          return 0
        }
        return name
      }
    }
    let a = install(ends.a, first ?? client)
    let b = install(ends.b, second ?? server)
    host.channels.pointee.publish(slot, retire: { _ in XCTFail("an installed end was destroyed") })
    return Channel(a: a, b: b, endA: ends.a, endB: ends.b)
  }

  /// Fill the handle table of `process` until `leaving` names are free.
  /// Returns the names it installed. Called before the threads run.
  func fill(_ process: UnsafeMutablePointer<ProcessCallState>, leaving: Int = 0) -> [UInt64] {
    var names: [UInt64] = []
    while true {
      var calls = host.context(process, thread: 7)
      let free = calls.withWriter { table, _ in table.freeCount }
      if free <= leaving { return names }
      if free - leaving >= 2 {
        let both = channel(process, process)
        names += [both.a, both.b]
      } else {
        names.append(channel(process, spare).a)
      }
    }
  }

  /// A third process that only holds the far ends `fill` has no room for.
  private(set) lazy var spare = host.process(handles: 16)

  /// The object `name` names in `process`.
  func koid(of name: UInt64, in process: UnsafeMutablePointer<ProcessCallState>) -> UInt64? {
    var calls = host.context(process, thread: 7)
    return calls.withWriter { table, lifecycle -> UInt64? in
      guard case .found(let grant) = table.reader.pinWithinEpoch(
        name, kind: TarwinKind.channel, need: 0)
      else { return nil }
      let koid = grant.header.pointee.koid
      grant.drop { lifecycle.retire($0) }
      return koid
    }
  }
}

final class ServiceContextTests: XCTestCase {
  private let server = 0
  private let client = 1
  private let other = 2

  /// Channel creation through the complete service context carries the
  /// creator-selected depth into the same channel objects the byte-call
  /// providers then use, including the context's exact settlement edge.
  func testCreatorSelectedQueueDepthThroughServiceContext() {
    let world = ServiceWorld(channels: 2, channelStandardMessages: 2)
    var context = Services(
      calls: world.host.context(world.client, thread: 7),
      services: UnsafePointer(world.rig.services), areas: world.rig.areas,
      memory: Memory(host: world.host),
      transfers: ValueAccountingTransfers(host: world.host))

    func installBoth(
      _ a: UnsafePointer<ObjectHeader>, _ b: UnsafePointer<ObjectHeader>,
      _ table: inout HandleTable
    ) -> CallResult {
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

    let standard = context.withNewChannel(installBoth)
    XCTAssertEqual(standard.status, 0)
    var thread = ServiceThread(world.rig, world.client, slot: client)
    XCTAssertEqual(thread.write(standard.first, [1]), 0)
    XCTAssertEqual(thread.write(standard.first, [2]), 0)
    XCTAssertEqual(thread.write(standard.first, [3]), status(24))

    var deferred = KernelDeferredSettlementServiceContext(service: context)
    let extended = deferred.withNewChannel(depth: .extended, installBoth)
    XCTAssertEqual(extended.status, 0)
    XCTAssertEqual(deferred.settleDeferredChannelCloses(), 0)
    for byte in 1...4 {
      XCTAssertEqual(thread.write(extended.first, [UInt8(byte)]), 0)
    }
    XCTAssertEqual(thread.write(extended.first, [5]), status(24))
    for byte in 1...4 {
      XCTAssertEqual(thread.take(extended.second).bytes, [UInt8(byte)])
    }
  }

  func testACallRunsAParkedReceiverOnTheCallersContextAndTheReplySwitchesBack() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let request = serviceWire(7, response: false, fill: 3)
    let answer = serviceWire(7, response: true, fill: 9)

    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> (ServiceThread.Message, UInt64, UInt64, UInt64) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let got = thread.receive(channel.b)
      // The server runs, charged to the caller's scheduling context.
      let running = rig.cpus[0].running
      let charged = rig.cpus[0].charging
      return (got, running, charged, thread.reply(channel.b, transaction: got.transaction, answer))
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> (ServiceThread.Message, UInt64) in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      let reply = thread.call(channel.a, request)
      return (reply, rig.cpus[0].charging)
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(
      served.0, ServiceThread.Message(status: 0, transaction: 7, bytes: request, names: []))
    XCTAssertEqual(served.1, 1)
    XCTAssertEqual(served.2, 2)
    XCTAssertEqual(served.3, 0)
    XCTAssertEqual(called.0, ServiceThread.Message(status: 0, bytes: answer, names: []))
    XCTAssertEqual(called.1, 2)
    // Server parks, client calls, server serves, client resumes with the
    // reply, and the server runs on once the client is done: nothing else.
    XCTAssertEqual(rig.ran(on: 0), [1, 2, 1, 2, 1])
    XCTAssertEqual(rig.services.pointee.queuedCount, 0)
    // IP-090: the direct message never went through a compact kernel-copy
    // area. The request arrived in the server thread's control-page area
    // and the reply in the client thread's, each at its layout offset.
    for index in 0..<request.count {
      let at = server * 4096 + KernelServiceAreaLayout.messageBytesOffset + index
      XCTAssertEqual(rig.areaPages.baseAddress!.load(fromByteOffset: at, as: UInt8.self), request[index])
    }
    for index in 0..<answer.count {
      let at = client * 4096 + KernelServiceAreaLayout.messageBytesOffset + index
      XCTAssertEqual(rig.areaPages.baseAddress!.load(fromByteOffset: at, as: UInt8.self), answer[index])
    }
  }

  func testLargeAlignedCallsAndRepliesAreSnapshottedWithoutAPayloadPrecapture() {
    let world = ServiceWorld(userWords: 24 * 512, queueBytes: 32 * 1024)
    let rig = world.rig
    let channel = world.channel()
    let count = 16 * 1024
    let request = serviceWire(9, response: false, byteCount: count, fill: 41)
    let answer = serviceWire(9, response: true, byteCount: count, fill: 87)
    let requestOffset = 0x8000
    let replyOffset = 0xC000
    func userAddress(_ offset: Int) -> UInt64 { Host.userBase + UInt64(offset) }
    func write(_ bytes: [UInt8], at offset: Int) {
      let base = UnsafeMutableRawPointer(world.host.words) + offset
      for (index, byte) in bytes.enumerated() {
        base.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
      }
    }
    write(request, at: requestOffset)
    write(answer, at: replyOffset)
    let scratch = userAddress(1024)

    let running = rig.thread(client, on: 0, qos: SchedClass.background) {
      var thread = ServiceThread(rig, world.client, slot: self.client)
      // Both calls are rejected after capture: no service is bound yet, and the
      // reply names no live transaction. The capture shape being checked is
      // before either lookup.
      let invalid = channel.a
      let call = thread.calls.call(
        TarwinCall.channelCall,
        [
          invalid, userAddress(requestOffset), UInt64(count), scratch, 0,
          userAddress(0x10000), UInt64(count), scratch, 0, UInt64.max, 0, 0,
        ])
      let reply = thread.replies.call(
        TarwinCall.serviceReply,
        [invalid, 9, userAddress(replyOffset), UInt64(count), scratch, 0])
      return (call.status, reply.status)
    }
    guard let result = running.result() else { return }
    XCTAssertNotEqual(result.0, 0)
    XCTAssertNotEqual(result.1, 0)
    XCTAssertFalse(world.host.payloadCaptures().contains(count))
  }

  /// §16.1 and §16.4: the blocking form prepares the sleeping capture of a
  /// large request before the service and channel commit and consumes that
  /// one preparation when the request is queued.
  func testLargeBlockingCallConsumesOnePreparedCapture() {
    let world = ServiceWorld(
      userWords: 24 * 512, queueBytes: 32 * 1024, channelTransfers: true)
    let rig = world.rig
    let channel = world.channel()
    let count = 16 * 1024
    let request = serviceWire(21, response: false, byteCount: count, fill: 43)
    let answer = serviceWire(21, response: true, byteCount: 64, fill: 89)
    let requestOffset = 0x8000
    let receiveOffset = 0x10000
    let responseOffset = 0x14000
    let scratchOffset = 0x15000
    func userAddress(_ offset: Int) -> UInt64 { Host.userBase + UInt64(offset) }
    let requestBase = UnsafeMutableRawPointer(world.host.words) + requestOffset
    for (index, byte) in request.enumerated() {
      requestBase.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
    }

    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.calls.call(
        TarwinCall.channelCall,
        [
          channel.a, userAddress(requestOffset), UInt64(count), userAddress(scratchOffset), 0,
          userAddress(responseOffset), 1024, userAddress(scratchOffset + 8), 0,
          UInt64.max, 0, 0,
        ])
    }
    waitUntil { world.host.isBlocked(self.client) }
    XCTAssertEqual(world.host.snapshotBox.events, ["prepare", "capture", "finish"])
    XCTAssertEqual(world.host.snapshotBox.snapshots.count, 1)

    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let received = thread.receives.call(
        TarwinCall.serviceReceive,
        [
          channel.b, userAddress(receiveOffset), UInt64(count),
          userAddress(scratchOffset + 16), 0, UInt64.max,
        ])
      let replied = thread.reply(channel.b, transaction: received.first, answer)
      return (received.status, received.first, received.second, replied)
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(served.0, 0)
    XCTAssertEqual(served.1, 21)
    XCTAssertEqual(served.2 >> 32, UInt64(count))
    XCTAssertEqual(served.3, 0)
    XCTAssertEqual(called.status, 0)
    XCTAssertEqual(called.first, 64)
    XCTAssertEqual(called.second, 0)
    XCTAssertTrue(world.host.snapshotBox.snapshots.isEmpty)
  }

  /// A malformed large request never reaches the channel commit: finishing
  /// the blocking call releases its unused prepared capture exactly once.
  func testLargeBlockingCallRefusalReleasesItsPreparedCapture() {
    let world = ServiceWorld(
      userWords: 24 * 512, queueBytes: 32 * 1024, channelTransfers: true)
    let rig = world.rig
    let channel = world.channel()
    let count = 16 * 1024
    let request = serviceWire(0, response: false, byteCount: count, fill: 44)
    let requestOffset = 0x8000
    let responseOffset = 0x14000
    let scratchOffset = 0x15000
    func userAddress(_ offset: Int) -> UInt64 { Host.userBase + UInt64(offset) }
    let requestBase = UnsafeMutableRawPointer(world.host.words) + requestOffset
    for (index, byte) in request.enumerated() {
      requestBase.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
    }

    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.calls.call(
        TarwinCall.channelCall,
        [
          channel.a, userAddress(requestOffset), UInt64(count), userAddress(scratchOffset), 0,
          userAddress(responseOffset), 1024, userAddress(scratchOffset + 8), 0,
          UInt64.max, 0, 0,
        ])
    }
    guard let called = calling.result() else { return }
    XCTAssertNotEqual(called.status, 0)
    XCTAssertEqual(world.host.snapshotBox.events, ["prepare", "finish"])
    XCTAssertTrue(world.host.snapshotBox.snapshots.isEmpty)
  }

  /// §16.1 and §16.4: a large reply's sleeping capture is prepared before
  /// the service reply operation and consumed exactly once by its channel
  /// commit.
  func testLargeServiceReplyConsumesOnePreparedCapture() {
    let world = ServiceWorld(
      userWords: 32 * 512, queueBytes: 32 * 1024, channelTransfers: true)
    let rig = world.rig
    let channel = world.channel()
    let count = 16 * 1024
    let request = serviceWire(31, response: false, byteCount: count, fill: 45)
    let answer = serviceWire(31, response: true, byteCount: count, fill: 91)
    let requestOffset = 0x8000
    let answerOffset = 0xC000
    let receiveOffset = 0x10000
    let responseOffset = 0x14000
    let scratchOffset = 0x18000
    func userAddress(_ offset: Int) -> UInt64 { Host.userBase + UInt64(offset) }
    for (offset, bytes) in [(requestOffset, request), (answerOffset, answer)] {
      let base = UnsafeMutableRawPointer(world.host.words) + offset
      for (index, byte) in bytes.enumerated() {
        base.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
      }
    }

    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.calls.call(
        TarwinCall.channelCall,
        [
          channel.a, userAddress(requestOffset), UInt64(count), userAddress(scratchOffset), 0,
          userAddress(responseOffset), UInt64(count), userAddress(scratchOffset + 8), 0,
          UInt64.max, 0, 0,
        ])
    }
    waitUntil { world.host.isBlocked(self.client) }

    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let received = thread.receives.call(
        TarwinCall.serviceReceive,
        [
          channel.b, userAddress(receiveOffset), UInt64(count),
          userAddress(scratchOffset + 16), 0, UInt64.max,
        ])
      world.host.snapshotBox.events.removeAll()
      let replied = thread.replies.call(
        TarwinCall.serviceReply,
        [
          channel.b, received.first, userAddress(answerOffset), UInt64(count),
          userAddress(scratchOffset + 24), 0,
        ])
      return (received.status, received.first, replied.status)
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(served.0, 0)
    XCTAssertEqual(served.1, 31)
    XCTAssertEqual(served.2, 0)
    XCTAssertEqual(called.status, 0)
    XCTAssertEqual(called.first, UInt64(count))
    XCTAssertEqual(world.host.snapshotBox.events, ["prepare", "capture", "finish"])
    XCTAssertTrue(world.host.snapshotBox.snapshots.isEmpty)
    let response = UnsafeMutableRawPointer(world.host.words) + responseOffset
    XCTAssertEqual(response.load(fromByteOffset: 24, as: UInt8.self), 91)
  }

  /// A service operation and the close settlement it carries out use one
  /// transfer-owner value state. The deferred close below leaves a routed
  /// large reply for settlement to classify; the failing large reply then
  /// prepares and finishes its own capture before that settlement. If the
  /// operation's writeback overwrote settlement, or settlement routed a copy
  /// of the owner, the value-local counters would lose one side of that
  /// sequence even though the snapshots themselves live in shared storage.
  func testServiceReplyPreservesTransferOwnerAcrossDeferredCloseSettlement() {
    let kernel = CallHost(
      channels: 2, queueBytes: 65_536, userWords: 12_288, channelTransfers: true)
    let rig = ServiceRig(host: kernel.host, cpus: 1)
    let process = kernel.host.process(handles: 16)
    let user = CallUser(kernel, process)
    let (a, b) = user.ring.kernel.createPair()
    let port = user.createPort()
    XCTAssertEqual(user.call(a, transaction: 51, port: port, key: 41), 0)
    XCTAssertEqual(user.call(a, transaction: 52, port: port, key: 42), 0)
    XCTAssertEqual(user.ring.kernel.take(b).status, 0)

    func userAddress(_ offset: Int) -> UInt64 { Host.userBase + UInt64(offset) }
    func writeMessage(_ bytes: [UInt8], at offset: Int) {
      let base = UnsafeMutableRawPointer(kernel.host.words) + offset
      for (index, byte) in bytes.enumerated() {
        base.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
      }
    }
    let queuedReplyAt = 0xC000
    let largeBytes = 16 * 1024
    writeMessage(CallUser.message(51, reply: true), at: queuedReplyAt)
    var writeSpace = KernelChannelContext<Host.Machine, HostSnapshotTransfers>(
      calls: kernel.host.context(process, thread: 0, objectWait: true),
      channels: UnsafePointer(kernel.host.channels),
      transfers: HostSnapshotTransfers(host: kernel.host))
    writeSpace.routing = kernel.routing
    var write = ChannelWriteCalls(
      space: writeSpace, memory: Memory(host: kernel.host),
      lifecycle: writeSpace.retirement(), transfers: HostSnapshotTransfers(host: kernel.host))
    XCTAssertEqual(
      write.call(
        TarwinCall.channelWrite,
        [b, userAddress(queuedReplyAt), UInt64(largeBytes), 0, 0]
      ).status, 0)
    XCTAssertEqual(kernel.host.snapshotBox.snapshots.count, 1)

    let responseAt = 0x10000
    writeMessage(serviceWire(77, response: true, byteCount: largeBytes, fill: 97), at: responseAt)

    // Close the serving end without settling it, then make the service reply
    // the operation whose exit settlement picks the close up. Both operations
    // run on one registered kernel thread: settlement enters the machine's
    // CPU boundary even when the operation itself never parks.
    let running = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> (UInt64, UInt64, ValueAccountingTransfers) in
      let deferredService = Services(
        calls: kernel.host.context(process, thread: self.server, objectWait: true),
        services: UnsafePointer(rig.services), areas: rig.areas, memory: Memory(host: kernel.host),
        transfers: ValueAccountingTransfers(host: kernel.host))
      let deferred = KernelDeferredSettlementServiceContext(service: deferredService)
      var closeHandles = HandleCalls(context: deferred)
      let closed = closeHandles.call(TarwinCall.handleClose, [b]).status

      var replyContext = Services(
        calls: kernel.host.context(process, thread: self.server, objectWait: true),
        services: UnsafePointer(rig.services), areas: rig.areas, memory: Memory(host: kernel.host),
        transfers: ValueAccountingTransfers(host: kernel.host))
      replyContext.routing = kernel.routing
      var replies = ServiceReplyCalls(context: replyContext)
      let replied = replies.call(
        TarwinCall.serviceReply,
        [a, 77, userAddress(responseAt), UInt64(largeBytes), 0, 0])
      return (closed, replied.status, replies.context.transfers)
    }
    guard let outcome = running.result() else { return XCTFail("the service thread did not finish") }

    XCTAssertEqual(outcome.0, 0)
    XCTAssertEqual(outcome.1, status(20))
    let transfers = outcome.2
    XCTAssertEqual(transfers.prepares, 1)
    XCTAssertEqual(transfers.finishes, 1)
    // One read classifies the queued reply in the service operation's own
    // routing pass; the second is the deferred close settlement's pass and
    // therefore runs inside the owner's settlement serialization.
    XCTAssertEqual(transfers.reads, 2)
    XCTAssertEqual(transfers.settlementEntries, 1)
    XCTAssertEqual(transfers.serializedReads, 1)
    XCTAssertEqual(kernel.host.snapshotBox.snapshots.count, 1)
  }

  /// The waiting form is the same reply operation: its large response is
  /// consumed once, and the call then takes the already queued next request
  /// in the buffers the response came from.
  func testLargeWaitingReplyConsumesOnePreparedCaptureAndTakesNextRequest() {
    let world = ServiceWorld(
      userWords: 40 * 512, queueBytes: 32 * 1024, channelTransfers: true)
    let rig = world.rig
    let channel = world.channel()
    let count = 16 * 1024
    let firstRequest = serviceWire(41, response: false, byteCount: count, fill: 51)
    let secondRequest = serviceWire(42, response: false, byteCount: 64, fill: 52)
    let answer = serviceWire(41, response: true, byteCount: count, fill: 93)
    let secondAnswer = serviceWire(42, response: true, byteCount: 64, fill: 94)
    let firstRequestOffset = 0x8000
    let secondRequestOffset = 0xC000
    let answerOffset = 0x10000
    let receiveOffset = 0x14000
    let firstResponseOffset = 0x18000
    let secondResponseOffset = 0x1C000
    let scratchOffset = 0x20000
    let secondAnswerOffset = 0x21000
    func userAddress(_ offset: Int) -> UInt64 { Host.userBase + UInt64(offset) }
    for (offset, bytes) in [
      (firstRequestOffset, firstRequest), (secondRequestOffset, secondRequest),
      (answerOffset, answer), (secondAnswerOffset, secondAnswer),
    ] {
      let base = UnsafeMutableRawPointer(world.host.words) + offset
      for (index, byte) in bytes.enumerated() {
        base.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
      }
    }

    let firstCalling = rig.thread(client, on: 0, qos: SchedClass.background) {
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.calls.call(
        TarwinCall.channelCall,
        [
          channel.a, userAddress(firstRequestOffset), UInt64(count),
          userAddress(scratchOffset), 0,
          userAddress(firstResponseOffset), UInt64(count), userAddress(scratchOffset + 8), 0,
          UInt64.max, 0, 0,
        ])
    }
    waitUntil { world.host.isBlocked(self.client) }
    let secondCalling = rig.thread(other, on: 0, qos: SchedClass.background) {
      var thread = ServiceThread(rig, world.client, slot: self.other)
      return thread.calls.call(
        TarwinCall.channelCall,
        [
          channel.a, userAddress(secondRequestOffset), 64, userAddress(scratchOffset + 32), 0,
          userAddress(secondResponseOffset), 1024, userAddress(scratchOffset + 40), 0,
          UInt64.max, 0, 0,
        ])
    }
    waitUntil { world.host.isBlocked(self.other) }

    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let received = thread.receives.call(
        TarwinCall.serviceReceive,
        [
          channel.b, userAddress(receiveOffset), UInt64(count),
          userAddress(scratchOffset + 64), 0, UInt64.max,
        ])
      world.host.snapshotBox.events.removeAll()
      let fused = thread.replies.call(
        TarwinCall.serviceReply,
        [
          channel.b, received.first, userAddress(answerOffset),
          ServiceReplyWait.byteWord(count: UInt64(count), capacity: 1024),
          userAddress(scratchOffset + 128),
          ServiceReplyWait.handleWord(count: 0, capacity: 0),
        ])
      let secondReplied = thread.replies.call(
        TarwinCall.serviceReply,
        [
          channel.b, fused.first, userAddress(secondAnswerOffset), 64,
          userAddress(scratchOffset + 192), 0,
        ])
      return (received.status, received.first, fused.status, fused.first, fused.second,
        secondReplied.status)
    }
    guard let served = serving.result(), let firstCalled = firstCalling.result(),
      let secondCalled = secondCalling.result()
    else { return }
    XCTAssertEqual(served.0, 0)
    XCTAssertEqual(served.1, 41)
    XCTAssertEqual(served.2, 0)
    XCTAssertEqual(served.3, 42)
    XCTAssertEqual(served.4 >> 32, 64)
    XCTAssertEqual(served.5, 0)
    XCTAssertEqual(firstCalled.status, 0)
    XCTAssertEqual(firstCalled.first, UInt64(count))
    XCTAssertEqual(secondCalled.status, 0)
    XCTAssertEqual(secondCalled.first, 64)
    XCTAssertEqual(world.host.snapshotBox.events, ["prepare", "capture", "finish"])
    XCTAssertTrue(world.host.snapshotBox.snapshots.isEmpty)
    let firstResponse = UnsafeMutableRawPointer(world.host.words) + firstResponseOffset
    XCTAssertEqual(firstResponse.load(fromByteOffset: 24, as: UInt8.self), 93)
  }

  /// A malformed large response never reaches the channel commit: finishing
  /// the waiting reply releases its unused prepared capture exactly once,
  /// and the live call can still be answered afterwards.
  func testLargeWaitingReplyRefusalReleasesItsPreparedCapture() {
    let world = ServiceWorld(
      userWords: 32 * 512, queueBytes: 32 * 1024, channelTransfers: true)
    let rig = world.rig
    let channel = world.channel()
    let count = 16 * 1024
    let request = serviceWire(43, response: false, byteCount: count, fill: 53)
    let malformed = serviceWire(0, response: true, byteCount: count, fill: 95)
    let answer = serviceWire(43, response: true, byteCount: 64, fill: 96)
    let requestOffset = 0x8000
    let malformedOffset = 0xC000
    let receiveOffset = 0x10000
    let responseOffset = 0x14000
    let scratchOffset = 0x18000
    let answerOffset = 0x19000
    func userAddress(_ offset: Int) -> UInt64 { Host.userBase + UInt64(offset) }
    for (offset, bytes) in [
      (requestOffset, request), (malformedOffset, malformed), (answerOffset, answer),
    ] {
      let base = UnsafeMutableRawPointer(world.host.words) + offset
      for (index, byte) in bytes.enumerated() {
        base.storeBytes(of: byte, toByteOffset: index, as: UInt8.self)
      }
    }

    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.calls.call(
        TarwinCall.channelCall,
        [
          channel.a, userAddress(requestOffset), UInt64(count), userAddress(scratchOffset), 0,
          userAddress(responseOffset), UInt64(count), userAddress(scratchOffset + 8), 0,
          UInt64.max, 0, 0,
        ])
    }
    waitUntil { world.host.isBlocked(self.client) }

    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let received = thread.receives.call(
        TarwinCall.serviceReceive,
        [
          channel.b, userAddress(receiveOffset), UInt64(count),
          userAddress(scratchOffset + 16), 0, UInt64.max,
        ])
      world.host.snapshotBox.events.removeAll()
      let refused = thread.replies.call(
        TarwinCall.serviceReply,
        [
          channel.b, received.first, userAddress(malformedOffset),
          ServiceReplyWait.byteWord(count: UInt64(count), capacity: 1024),
          userAddress(scratchOffset + 32),
          ServiceReplyWait.handleWord(count: 0, capacity: 0),
        ])
      let replied = thread.replies.call(
        TarwinCall.serviceReply,
        [
          channel.b, received.first, userAddress(answerOffset), 64,
          userAddress(scratchOffset + 64), 0,
        ])
      return (received.status, refused.status, replied.status)
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(served.0, 0)
    XCTAssertNotEqual(served.1, 0)
    XCTAssertEqual(served.2, 0)
    XCTAssertEqual(called.status, 0)
    XCTAssertEqual(called.first, 64)
    XCTAssertEqual(world.host.snapshotBox.events, ["prepare", "finish"])
    XCTAssertTrue(world.host.snapshotBox.snapshots.isEmpty)
  }

  func testACallWithNoReceiverWaitsAndItsServerInheritsTheCallersClass() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let request = serviceWire(4, response: false, byteCount: 40, fill: 1)
    let answer = serviceWire(4, response: true, byteCount: 32, fill: 2)

    let calling = rig.thread(client, on: 0, qos: SchedClass.interactive) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.call(channel.a, request)
    }
    waitUntil { world.host.isBlocked(self.client) }
    XCTAssertEqual(rig.services.pointee.queuedCount, 1)
    let serving = rig.thread(server, on: 0, qos: SchedClass.background) {
      () -> (ServiceThread.Message, UInt8?, UInt64) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let got = thread.receive(channel.b)
      let inherited = rig.inheritedClass(of: 1)
      return (got, inherited, thread.reply(channel.b, transaction: got.transaction, answer))
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(
      served.0, ServiceThread.Message(status: 0, transaction: 4, bytes: request, names: []))
    XCTAssertEqual(served.1, SchedClass.interactive)
    XCTAssertEqual(served.2, 0)
    XCTAssertEqual(called, ServiceThread.Message(status: 0, bytes: answer, names: []))
    XCTAssertEqual(rig.services.pointee.queuedCount, 0)
  }

  func testAMessageWithAHandleSwitchesDirectlyAndItsReceiverInstallsIt() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    // A second channel whose end B the client gives to the server, which
    // gives it back in its reply.
    let gift = world.channel(world.client, world.client)
    let giftKoid = world.koid(of: gift.b, in: world.client)
    XCTAssertNotNil(giftKoid)
    let request = serviceWire(9, response: false, fill: 5)
    let answer = serviceWire(9, response: true, fill: 6)

    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> (ServiceThread.Message, UInt64?, UInt64) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let got = thread.receive(channel.b)
      let koid = got.names.first.flatMap { world.koid(of: $0, in: world.server) }
      return (
        got, koid,
        thread.reply(channel.b, transaction: got.transaction, answer, handles: got.names)
      )
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.call(channel.a, request, handles: [gift.b])
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(served.0.status, 0)
    XCTAssertEqual(served.0.bytes, request)
    XCTAssertEqual(served.0.names.count, 1)
    XCTAssertEqual(served.1, giftKoid)
    XCTAssertEqual(served.2, 0)
    XCTAssertEqual(called.status, 0)
    XCTAssertEqual(called.bytes, answer)
    XCTAssertEqual(called.names.count, 1)
    XCTAssertEqual(called.names.first.flatMap { world.koid(of: $0, in: world.client) }, giftKoid)
    // The handle left each sender when it was sent.
    XCTAssertNil(world.koid(of: gift.b, in: world.client))
    XCTAssertNil(served.0.names.first.flatMap { world.koid(of: $0, in: world.server) })
    // The same switches as a call without handles, and nothing was queued.
    XCTAssertEqual(rig.ran(on: 0), [1, 2, 1, 2, 1])
    XCTAssertEqual(rig.services.pointee.queuedCount, 0)
  }

  func testFourHandlesTravelWithADirectCallInOrder() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let gifts = [world.channel(world.client, world.client), world.channel(world.client, world.client)]
    let sent = gifts.flatMap { [$0.a, $0.b] }
    let koids = sent.map { world.koid(of: $0, in: world.client) }
    let request = serviceWire(3, response: false, fill: 1)
    let answer = serviceWire(3, response: true, fill: 2)
    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> ([UInt64?], UInt64) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let got = thread.receive(channel.b)
      return (
        got.names.map { world.koid(of: $0, in: world.server) },
        thread.reply(channel.b, transaction: got.transaction, answer)
      )
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.call(channel.a, request, handles: sent)
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(served.0, koids)
    XCTAssertEqual(served.1, 0)
    XCTAssertEqual(called, ServiceThread.Message(status: 0, bytes: answer, names: []))
    XCTAssertEqual(rig.ran(on: 0), [1, 2, 1, 2, 1])
  }

  func testAReceiverWithoutRoomForTheHandlesKeepsTheRequestForItsNextReceive() {
    let world = ServiceWorld(channels: 24)
    let rig = world.rig
    let channel = world.channel()
    let elsewhere = world.channel()
    let gift = world.channel(world.client, world.client)
    let giftKoid = world.koid(of: gift.b, in: world.client)
    let filler = world.fill(world.server)
    let request = serviceWire(5, response: false, fill: 4)
    let answer = serviceWire(5, response: true, fill: 8)

    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> (UInt64, UInt64, UInt64, ServiceThread.Message, UInt64?, UInt64) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let refused = thread.receive(channel.b).status
      // The request is this thread's next one: no other end may be served
      // first, and a buffer it does not fit leaves it where it is.
      let other = thread.receive(elsewhere.b).status
      let small = thread.receive(channel.b, capacity: 8).status
      XCTAssertEqual(thread.close(filler[0]), 0)
      let got = thread.receive(channel.b)
      let koid = got.names.first.flatMap { world.koid(of: $0, in: world.server) }
      return (
        refused, other, small, got, koid,
        thread.reply(channel.b, transaction: got.transaction, answer)
      )
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.call(channel.a, request, handles: [gift.b])
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(served.0, status(33))
    XCTAssertEqual(served.1, status(23))
    XCTAssertEqual(served.2 & 0xffff_ffff, status(7) & 0xffff_ffff)
    XCTAssertEqual(served.3.status, 0)
    XCTAssertEqual(served.3.transaction, 5)
    XCTAssertEqual(served.3.bytes, request)
    XCTAssertEqual(served.4, giftKoid)
    XCTAssertEqual(served.5, 0)
    XCTAssertEqual(called, ServiceThread.Message(status: 0, bytes: answer, names: []))
  }

  func testACallerWithoutRoomForTheReplysHandlesFailsAndTheHandlesAreClosed() {
    let world = ServiceWorld(channels: 24)
    let rig = world.rig
    let channel = world.channel()
    let gift = world.channel(world.server, world.server)
    _ = world.fill(world.client)
    let request = serviceWire(6, response: false, fill: 4)
    let answer = serviceWire(6, response: true, fill: 8)

    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) { () -> UInt64 in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let got = thread.receive(channel.b)
      return thread.reply(channel.b, transaction: got.transaction, answer, handles: [gift.b])
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.call(channel.a, request)
    }
    guard let replied = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(replied, 0)
    XCTAssertEqual(called, ServiceThread.Message(status: status(33)))
    XCTAssertNil(world.koid(of: gift.b, in: world.server))
    // The end that was sent is closed: its peer hears so.
    let asking = rig.thread(other, on: 0, qos: SchedClass.normal) { () -> UInt64 in
      var thread = ServiceThread(rig, world.server, slot: self.other)
      return thread.call(gift.a, serviceWire(1, response: false)).status
    }
    XCTAssertEqual(asking.result(), status(27))
  }

  func testARetainedRequestWhoseCallEndedIsDroppedWithItsHandles() {
    let world = ServiceWorld(channels: 24)
    let rig = world.rig
    let channel = world.channel()
    let elsewhere = world.channel()
    let gift = world.channel(world.client, world.client)
    _ = world.fill(world.server)
    let request = serviceWire(8, response: false, fill: 4)

    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> (UInt64, UInt64, UInt64) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let refused = thread.receive(channel.b).status
      // Closing the service end ends the call the request came with.
      let closed = thread.close(channel.b)
      // The thread owes itself nothing now: it waits on another end.
      let waited = thread.receive(
        elsewhere.b, deadline: DispatchTime.now().uptimeNanoseconds + 20_000_000
      ).status
      return (refused, closed, waited)
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) { () -> (UInt64, UInt64) in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      let called = thread.call(channel.a, request, handles: [gift.b]).status
      // The end that travelled with the request was closed with it.
      return (called, thread.call(gift.a, serviceWire(1, response: false)).status)
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(served.0, status(33))
    XCTAssertEqual(served.1, 0)
    XCTAssertEqual(served.2, status(25))
    XCTAssertEqual(called.0, status(27))
    XCTAssertEqual(called.1, status(27))
  }

  func testThreadExitCompositionClosesTheHandlesItNeverTook() {
    let world = ServiceWorld(channels: 24)
    let rig = world.rig
    let channel = world.channel()
    let gift = world.channel(world.client, world.client)
    _ = world.fill(world.server)
    let request = serviceWire(8, response: false, fill: 4)

    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> (UInt64, KernelIPCThreadExitReport) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let refused = thread.receive(channel.b).status
      let machine = Host.Machine(
        host: world.host, threadSlot: self.server, cpuSlot: self.server, objectWait: true)
      let exit = KernelIPCThreadExit(
        services: UnsafePointer(rig.services), areas: rig.areas)
      let report = exit.exited(
        machine: machine, slot: self.server, retire: { machine.destroy($0) })
      return (refused, report)
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) { () -> (UInt64, UInt64) in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      let called = thread.call(
        channel.a, request, handles: [gift.b],
        deadline: DispatchTime.now().uptimeNanoseconds + 200_000_000
      ).status
      // The end that travelled with the request was closed with the area.
      return (called, thread.call(gift.a, serviceWire(1, response: false)).status)
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(served.0, status(33))
    XCTAssertEqual(served.1.resume, .resumed)
    XCTAssertFalse(served.1.completionOwnershipComposed)
    XCTAssertEqual(served.1.completionOperationsReleased, 0)
    // The request stayed retained because its handles never fitted the
    // server's table, but the server thread was still the call's server.
    // Its exit ends that donated call as Cancelled, exactly as a server
    // leaving without replying must.
    XCTAssertEqual(called.0, status(26))
    XCTAssertEqual(called.1, status(27))
  }

  func testThreadExitCompositionReportsRoutingWithoutCompletionLendingAsUncomposed() {
    let world = ServiceWorld()
    let rig = world.rig
    let kernel = CallHost(channels: 1)

    let exiting = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> KernelIPCThreadExitReport in
      let machine = Host.Machine(
        host: world.host, threadSlot: self.server, cpuSlot: self.server, objectWait: true)
      let exit = KernelIPCThreadExit(
        services: UnsafePointer(rig.services), areas: rig.areas, routing: kernel.routing)
      return exit.exited(machine: machine, slot: self.server, retire: { machine.destroy($0) })
    }
    guard let report = exiting.result() else { return }
    XCTAssertEqual(report.resume, .resumed)
    XCTAssertFalse(report.completionOwnershipComposed)
    XCTAssertEqual(report.completionOperationsReleased, 0)
  }

  func testThreadExitCompositionReleasesCompletionOwnershipExactlyOnce() {
    let world = ServiceWorld()
    let rig = world.rig
    let kernel = CallHost(channels: 1, completionLending: true)
    guard let waits = kernel.completionWaits else {
      XCTFail("completion lending storage was not initialized")
      return
    }
    let owner = UInt64(server + 1)
    let populated = rig.withPropagation { graph, baseClass, apply in
      let first = waits.pointee.beginWork(
        port: 71, source: 81, operation: 91, owner: owner,
        graph: &graph, baseClass: baseClass, apply: apply)
      let second = waits.pointee.beginWork(
        port: 71, source: 81, operation: 92, owner: owner,
        graph: &graph, baseClass: baseClass, apply: apply)
      return first == .done && second == .done
    }
    XCTAssertTrue(populated)

    let exiting = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> KernelIPCThreadExitReport in
      let machine = Host.Machine(
        host: world.host, threadSlot: self.server, cpuSlot: self.server, objectWait: true)
      let exit = KernelIPCThreadExit(
        services: UnsafePointer(rig.services), areas: rig.areas, routing: kernel.routing)
      return exit.exited(machine: machine, slot: self.server, retire: { machine.destroy($0) })
    }
    guard let report = exiting.result() else { return }
    XCTAssertEqual(report.resume, .resumed)
    XCTAssertTrue(report.completionOwnershipComposed)
    XCTAssertEqual(report.completionOperationsReleased, 2)

    let remaining = rig.withPropagation { graph, baseClass, apply in
      waits.pointee.releaseOwner(
        owner, graph: &graph, baseClass: baseClass, apply: apply)
    }
    XCTAssertEqual(remaining, 0)
  }

  func testAMessageLargerThanTheMessageAreaTakesTheChannelPath() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let request = serviceWire(11, response: false, byteCount: 300, fill: 7)
    let answer = serviceWire(11, response: true, byteCount: 400, fill: 8)
    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> (ServiceThread.Message, UInt64) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let got = thread.receive(channel.b)
      return (got, thread.reply(channel.b, transaction: got.transaction, answer))
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.call(channel.a, request)
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(
      served.0, ServiceThread.Message(status: 0, transaction: 11, bytes: request, names: []))
    XCTAssertEqual(served.1, 0)
    XCTAssertEqual(called, ServiceThread.Message(status: 0, bytes: answer, names: []))
  }

  func testALargeMessageWithAHandleTakesTheChannelPathAndItsReceiverInstallsIt() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let gift = world.channel(world.client, world.client)
    let giftKoid = world.koid(of: gift.b, in: world.client)
    let request = serviceWire(12, response: false, byteCount: 300, fill: 7)
    let answer = serviceWire(12, response: true, byteCount: 400, fill: 8)
    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> (ServiceThread.Message, UInt64?, UInt64) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let got = thread.receive(channel.b)
      let koid = got.names.first.flatMap { world.koid(of: $0, in: world.server) }
      return (
        got, koid,
        thread.reply(channel.b, transaction: got.transaction, answer, handles: got.names)
      )
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> (ServiceThread.Message, ServiceThread.Message) in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      let first = thread.call(channel.a, request, handles: [gift.b])
      // The thread's next call starts clean.
      return (
        first,
        thread.call(
          channel.a, request, deadline: DispatchTime.now().uptimeNanoseconds + 20_000_000)
      )
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(served.0.bytes, request)
    XCTAssertEqual(served.1, giftKoid)
    XCTAssertEqual(served.2, 0)
    XCTAssertEqual(called.0.status, 0)
    XCTAssertEqual(called.0.bytes, answer)
    XCTAssertEqual(called.0.names.first.flatMap { world.koid(of: $0, in: world.client) }, giftKoid)
    XCTAssertEqual(called.1, ServiceThread.Message(status: status(25)))
  }

  func testACallWithinOneProcessIsServedThroughTheChannel() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel(world.client, world.client)
    let request = serviceWire(2, response: false, fill: 1)
    let answer = serviceWire(2, response: true, fill: 2)
    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> (ServiceThread.Message, UInt64) in
      var thread = ServiceThread(rig, world.client, slot: self.server)
      let got = thread.receive(channel.b)
      return (got, thread.reply(channel.b, transaction: got.transaction, answer))
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.call(channel.a, request)
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(
      served.0, ServiceThread.Message(status: 0, transaction: 2, bytes: request, names: []))
    XCTAssertEqual(served.1, 0)
    XCTAssertEqual(called, ServiceThread.Message(status: 0, bytes: answer, names: []))
  }

  func testAReceiverParkedOnAnotherCPUIsWokenForTheRequest() {
    let world = ServiceWorld(cpus: 2)
    let rig = world.rig
    let channel = world.channel()
    let request = serviceWire(6, response: false, fill: 4)
    let answer = serviceWire(6, response: true, fill: 5)
    let serving = rig.thread(server, on: 1, qos: SchedClass.interactive) {
      () -> (ServiceThread.Message, UInt64) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let got = thread.receive(channel.b)
      return (got, thread.reply(channel.b, transaction: got.transaction, answer))
    }
    waitUntil { rig.parked(channel.endB, on: 1) == 1 }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.call(channel.a, request)
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(
      served.0, ServiceThread.Message(status: 0, transaction: 6, bytes: request, names: []))
    XCTAssertEqual(served.1, 0)
    XCTAssertEqual(called, ServiceThread.Message(status: 0, bytes: answer, names: []))
    XCTAssertEqual(rig.notified, [1])
    // Each thread ran on its own CPU only.
    XCTAssertEqual(Set(rig.ran(on: 1)), [1])
    XCTAssertEqual(Set(rig.ran(on: 0)), [2])
  }

  func testClosingTheServiceEndFailsAWaitingCallWithPeerClosed() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let calling = rig.thread(client, on: 0, qos: SchedClass.interactive) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.call(channel.a, serviceWire(3, response: false))
    }
    waitUntil { world.host.isBlocked(self.client) }
    let closing = rig.thread(server, on: 0, qos: SchedClass.background) { () -> UInt64 in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      return thread.close(channel.b)
    }
    XCTAssertEqual(closing.result(), 0)
    XCTAssertEqual(calling.result(), ServiceThread.Message(status: status(27)))
    XCTAssertEqual(rig.services.pointee.queuedCount, 0)
    XCTAssertEqual(rig.services.pointee.bindingCount, 0)
  }

  func testClosingTheCallersEndEndsAParkedReceiversWaitWithPeerClosed() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      return thread.receive(channel.b)
    }
    waitUntil { rig.parked(channel.endB, on: 0) == 1 }
    let closing = rig.thread(client, on: 0, qos: SchedClass.background) { () -> UInt64 in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.close(channel.a)
    }
    XCTAssertEqual(closing.result(), 0)
    XCTAssertEqual(serving.result(), ServiceThread.Message(status: status(27)))
  }

  func testAReceiveDeadlineEndsTheWaitAndTheReceiverIsNotSwitchedToAfterwards() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      return thread.receive(
        channel.b, deadline: DispatchTime.now().uptimeNanoseconds + 20_000_000)
    }
    XCTAssertEqual(serving.result(), ServiceThread.Message(status: status(25)))
    XCTAssertEqual(rig.parked(channel.endB, on: 0), 0)
    // A call after it finds nobody to switch to and times out in turn.
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.call(
        channel.a, serviceWire(8, response: false),
        deadline: DispatchTime.now().uptimeNanoseconds + 20_000_000)
    }
    XCTAssertEqual(calling.result(), ServiceThread.Message(status: status(25)))
    XCTAssertEqual(rig.services.pointee.queuedCount, 0)
  }

  func testADonatedCallDeadlineRevokesTheOutstandingDonation() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let request = serviceWire(9, response: false, fill: 6)
    let answer = serviceWire(9, response: true, fill: 7)
    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let got = thread.receive(channel.b)
      // Keep the service running without replying until the caller's
      // deadline has actually revoked the donation; real time alone would
      // make the ordering depend on the host's thread scheduling.
      waitUntil {
        rig.timerInterrupt(on: 0)
        return rig.services.pointee.nextDeadline(on: 0) == nil
      }
      _ = thread.reply(channel.b, transaction: got.transaction, answer)
      return got
    }
    waitUntil { rig.parked(channel.endB, on: 0) == 1 }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> ServiceThread.Message in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return thread.call(
        channel.a, request,
        deadline: DispatchTime.now().uptimeNanoseconds + 20_000_000)
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(served, ServiceThread.Message(status: 0, transaction: 9, bytes: request))
    XCTAssertEqual(called, ServiceThread.Message(status: status(25)))
    XCTAssertNil(rig.services.pointee.nextDeadline(on: 0))
    XCTAssertEqual(rig.services.pointee.queuedCount, 0)
  }

  func testAReplyThatWaitsAnswersOneCallAndReturnsTheNextInOneSystemCall() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let rounds = 6
    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> ([ServiceThread.Message], Int, UInt64) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      var seen = [thread.receive(channel.b)]
      var donated = rig.cpus[0].charging == 2 ? 1 : 0
      while seen.count < rounds, let last = seen.last, last.status == 0 {
        let next = thread.replyAndReceive(
          channel.b, transaction: last.transaction,
          serviceWire(last.transaction, response: true, fill: UInt8(last.transaction)))
        guard next.waited == 0 else { break }
        if rig.cpus[0].charging == 2 { donated += 1 }
        seen.append(next.request)
      }
      let last = seen.last!
      return (
        seen, donated,
        thread.reply(
          channel.b, transaction: last.transaction,
          serviceWire(last.transaction, response: true, fill: UInt8(last.transaction)))
      )
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> [ServiceThread.Message] in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      return (1...rounds).map {
        thread.call(channel.a, serviceWire(UInt64($0), response: false, fill: UInt8($0 + 40)))
      }
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(
      served.0,
      (1...rounds).map {
        ServiceThread.Message(
          status: 0, transaction: UInt64($0),
          bytes: serviceWire(UInt64($0), response: false, fill: UInt8($0 + 40)), names: [])
      })
    // Every request reached the server by a direct switch on the caller's
    // scheduling context; none went through the channel's queue.
    XCTAssertEqual(served.1, rounds)
    XCTAssertEqual(served.2, 0)
    XCTAssertEqual(
      called,
      (1...rounds).map {
        ServiceThread.Message(
          status: 0, bytes: serviceWire(UInt64($0), response: true, fill: UInt8($0)), names: [])
      })
    XCTAssertEqual(rig.services.pointee.queuedCount, 0)
  }

  func testAReplyThatWaitsCarriesHandlesBothWays() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let gift = world.channel(world.client, world.client).b
    let koid = world.koid(of: gift, in: world.client)
    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> (Int, Int, UInt64?, UInt64) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let first = thread.receive(channel.b)
      // The first request's handle goes back with its reply, and the second
      // request brings it again, into the buffers the reply left from.
      let second = thread.replyAndReceive(
        channel.b, transaction: first.transaction, serviceWire(1, response: true),
        handles: first.names)
      let seen = second.request.names.first.flatMap { world.koid(of: $0, in: world.server) }
      return (
        first.names.count, second.request.names.count, seen,
        thread.reply(
          channel.b, transaction: second.request.transaction, serviceWire(2, response: true),
          handles: second.request.names)
      )
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> (ServiceThread.Message, ServiceThread.Message) in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      let first = thread.call(channel.a, serviceWire(1, response: false), handles: [gift])
      let second = thread.call(channel.a, serviceWire(2, response: false), handles: first.names)
      return (first, second)
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    XCTAssertEqual(served.0, 1)
    XCTAssertEqual(served.1, 1)
    XCTAssertEqual(served.2, koid)
    XCTAssertEqual(served.3, 0)
    XCTAssertEqual(called.0.names.count, 1)
    XCTAssertEqual(called.1.names.count, 1)
    XCTAssertEqual(called.1.names.first.flatMap { world.koid(of: $0, in: world.client) }, koid)
  }

  func testAReplyThatWaitsReportsAnAcceptedReplyWhoseWaitEndedWithoutARequest() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let serving = rig.thread(server, on: 0, qos: SchedClass.interactive) {
      () -> (ServiceThread.Message, UInt64) in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      let got = thread.receive(channel.b)
      return thread.replyAndReceive(
        channel.b, transaction: got.transaction, serviceWire(got.transaction, response: true))
    }
    let calling = rig.thread(client, on: 0, qos: SchedClass.background) {
      () -> (ServiceThread.Message, UInt64) in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      let reply = thread.call(channel.a, serviceWire(5, response: false))
      return (reply, thread.close(channel.a))
    }
    guard let served = serving.result(), let called = calling.result() else { return }
    // The caller had its reply before its end closed; the server's call
    // succeeds, with no request and the reason its wait ended.
    XCTAssertEqual(called.0, ServiceThread.Message(status: 0, bytes: serviceWire(5, response: true), names: []))
    XCTAssertEqual(called.1, 0)
    XCTAssertEqual(served.0, ServiceThread.Message(status: 0))
    XCTAssertEqual(served.1, 27)
  }

  func testAReplyThatWaitsAndIsRefusedWaitsForNothing() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let running = rig.thread(server, on: 0, qos: SchedClass.normal) { () -> [UInt64] in
      var thread = ServiceThread(rig, world.server, slot: self.server)
      return [
        // A name that is no channel, and a reply to a call nobody made:
        // each returns at once instead of parking the thread.
        thread.replyAndReceive(0x7777, transaction: 1, serviceWire(1, response: true))
          .request.status,
        thread.replyAndReceive(channel.b, transaction: 99, serviceWire(99, response: true))
          .request.status,
      ]
    }
    guard let results = running.result() else { return }
    XCTAssertEqual(results[0], status(2))
    XCTAssertNotEqual(results[1], 0)
    XCTAssertEqual(rig.parked(channel.endB, on: 0), 0)
  }

  func testTheCallsRefuseANameThatIsNotAChannelTheyMayUse() {
    let world = ServiceWorld()
    let rig = world.rig
    let channel = world.channel()
    let running = rig.thread(client, on: 0, qos: SchedClass.normal) { () -> [UInt64] in
      var thread = ServiceThread(rig, world.client, slot: self.client)
      let request = serviceWire(1, response: false)
      return [
        thread.call(0x7777, request).status,
        thread.receive(0x7777).status,
        thread.reply(0x7777, transaction: 1, serviceWire(1, response: true)),
        // A reply to a call nobody made.
        thread.reply(channel.a, transaction: 99, serviceWire(99, response: true)),
      ]
    }
    guard let results = running.result() else { return }
    XCTAssertEqual(Array(results[0..<3]), [status(2), status(2), status(2)])
    XCTAssertNotEqual(results[3], 0)
  }
}
