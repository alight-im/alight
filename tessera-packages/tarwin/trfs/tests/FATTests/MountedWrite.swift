import TRFS
import TarwinDevice
import TarwinFsWire
import TarwinIPC
import TarwinIoCompletion
import TarwinObject
import TarwinSyscall
import XCTest

private struct WritePorts: IoPorts, ~Copyable {
  let koid: UInt64
  var port: CompletionPort, refs = 0, wakes = 0
  mutating func retainPort(_ k: UInt64) -> Bool {
    guard k == koid else { return false }
    refs += 1
    return true
  }
  mutating func releasePort(_ k: UInt64) { refs -= 1 }
  mutating func wakePort(_ k: UInt64, count: Int) { wakes += count }
  mutating func withLockedPort(_ k: UInt64, _ visit: (inout CompletionPort) -> Void) {
    visit(&port)
  }
}

final class MountedWriteTests: XCTestCase {
  func testWriteUsesReadOnlyStagingShareAndCompletesShortCountAfterRevocation() {
    let ids = KoidSource()
    func object(_ kind: UInt32, _ rights: UInt64, job: UInt64) -> UnsafeMutablePointer<ObjectHeader> {
      let ptr = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      ptr.initialize(to: ObjectHeader(source: ids, ownerJob: job, kind: kind, maximumRights: rights)!)
      return ptr
    }
    let root = object(TarwinKind.job, 0, job: 0)
    let job = root.pointee.koid
    let process = object(TarwinKind.process, 0, job: job)
    let file = object(TarwinKind.file, 15, job: job)
    let port = object(TarwinKind.port, 8, job: job)
    let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 1)
    let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
    let threads = UnsafeMutableBufferPointer<ThreadSlot>.allocate(capacity: 1)
    jobs.initialize(repeating: JobNode())
    members.initialize(repeating: JobMember())
    threads.initialize(repeating: ThreadSlot())
    let tree = JobTree(
      jobs: jobs, members: members, root: root.pointee,
      limits: JobLimits(
        processes: 1, threadsPerProcess: 1, handlesPerProcess: 8, footprint: 1024, cpuShare: 1,
        maxQos: 2, jetsamBand: 1, ioRank: 1, entitlements: 0, denials: 0, killOnClose: false))!
    let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 8)
    let pbuf = UnsafeMutableBufferPointer<PortSlot>.allocate(capacity: 1)
    pbuf.initialize(repeating: PortSlot())
    var caller = ProcessExecution(
      header: UnsafePointer(process), job: tree.root, tree: tree, slots: threads, cells: cells,
      salt: 2)!
    var ports = WritePorts(koid: port.pointee.koid, port: CompletionPort(storage: pbuf)!)
    func install(_ result: HandleMutation) -> UInt64 {
      guard case .installed(let n) = result else { XCTFail(); return 0 }
      return n
    }
    let (write, readOnly, sink) = caller.withHandles(tree: tree) { table in
      let source = install(table.install(file, rights: 15))
      return (
        install(table.derive(source, rights: 8, duplicate: true)),
        install(table.derive(source, rights: 4, duplicate: true)),
        install(table.install(port, rights: 8))
      )
    }!
    func retire(_ h: UnsafePointer<ObjectHeader>) {}
    defer {
      caller.withHandles(tree: tree) { $0.drain(retire: retire) }
      XCTAssertTrue(tree.detach(caller.member))
      XCTAssertEqual(process.pointee.release(), .destroy)
      XCTAssertEqual(root.pointee.release(), .destroy)
      XCTAssertEqual(port.pointee.release(), .destroy)
      XCTAssertEqual(file.pointee.release(), .destroy)
      for h in [file, port, process, root] {
        h.deinitialize(count: 1)
        h.deallocate()
      }
      pbuf.deinitialize()
      pbuf.deallocate()
      cells.deinitialize()
      cells.deallocate()
      jobs.deinitialize()
      jobs.deallocate()
      members.deinitialize()
      members.deallocate()
      threads.deinitialize()
      threads.deallocate()
    }

    let length: UInt32 = 11
    let share = FsShare(volume: 9, id: 91, backing: 77, offset: 0, length: length, writable: false)
    let writableShare = FsShare(
      volume: 9, id: 91, backing: 77, offset: 0, length: length, writable: true)
    func begin(
      _ name: UInt64, stage: FsShare?, call: UInt64 = TarwinCall.fileWrite,
      offset: UInt64 = .max
    ) -> FileWriteStart {
      MountedWrite.begin(
        call: call, name: name, port: sink, key: 42, offset: offset, length: length, stage: stage,
        caller: caller, ports: &ports,
        resolve: { h in
          h == UnsafePointer(file) ? MountedFile(volume: 9, epoch: 17, node: 55) : nil
        },
        retire: retire)
    }
    guard case .denied = begin(readOnly, stage: share),
      case .invalid = begin(write, stage: writableShare),
      case .invalid = begin(write, stage: share, offset: .max - 10),
      case .unsupported = begin(write, stage: share, call: TarwinCall.fileRead)
    else { return XCTFail("capability, range or share-direction check") }
    guard case .ready(var op) = begin(write, stage: share) else { return XCTFail("not ready") }

    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 4)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var session = FsRingSession(
      volume: 9, epoch: 17, slots: slots,
      requests: mapping.endpoint(completion: false, producer: true)!,
      replies: mapping.endpoint(completion: true, producer: false)!)!
    var serverRequests = mapping.endpoint(completion: false, producer: false)!
    var serverReplies = mapping.endpoint(completion: true, producer: true)!

    guard case .ring(.transferred) = op.publish(to: &session) else { return XCTFail("not published") }
    var wire = RingRecord()
    guard case .transferred = serverRequests.pop(into: &wire),
      let request = FsRecord(record: wire)
    else { return XCTFail("server did not receive exactly one request") }
    XCTAssertEqual(request.op, .write)
    XCTAssertEqual(request.node, 55)
    XCTAssertEqual(request.offset, UInt64.max)
    XCTAssertEqual(request.input, 91)
    XCTAssertEqual(request.inputBytes, length)
    XCTAssertEqual(request.output, 0)
    XCTAssertEqual(request.outputBytes, 0)

    // A write reply carries consumed input bytes, not output-share bytes.
    let short = length - 4
    let reply = FsReply(epoch: 17, id: request.id, status: .ok, produced: short)!
    guard case .transferred = serverReplies.push(reply.record()) else { return XCTFail("reply full") }
    var receipt: FsReceipt?
    XCTAssertEqual(
      session.pollRetired(
        signalSpace: {},
        revoke: { record in
          XCTAssertEqual(record.input, 91)
          XCTAssertEqual(record.output, 0)
          return true
        },
        deliver: { receipt = $0 }),
      .completed)
    XCTAssertEqual(receipt?.count, short)
    var releases = 0
    XCTAssertTrue(
      op.finish(receipt!, at: 3, ports: &ports, release: { releases += 1 }, retire: retire))
    XCTAssertEqual(releases, 1)
    let packet = ports.port.take()
    XCTAssertEqual(packet?.kind, 3)
    XCTAssertEqual(packet?.key, 42)
    XCTAssertEqual(packet?.error, 0)
    XCTAssertEqual(packet?.result0, UInt64(short))
    XCTAssertEqual(ports.refs, 0)

    // A write count is bounded by its input share even though the request has
    // no output share at all. An excess count is a protocol fault, not a
    // fabricated successful length.
    guard case .ring(.transferred) = session.submit(
      .write, node: VolumeNode(volume: 9, node: 55), other: VolumeNode(volume: 0, node: 0),
      offset: 0, input: 91, inputBytes: length, output: 0, outputBytes: 0,
      resolveShare: { _ in share })
    else { return XCTFail("second write rejected") }
    guard case .transferred = serverRequests.pop(into: &wire),
      let excessRequest = FsRecord(record: wire)
    else { return XCTFail("missing second write") }
    let excess = FsReply(epoch: 17, id: excessRequest.id, status: .ok, produced: length + 1)!
    guard case .transferred = serverReplies.push(excess.record())
    else { return XCTFail("reply full") }
    XCTAssertEqual(
      session.pollRetired(signalSpace: {}, revoke: { _ in true }, deliver: { _ in XCTFail() }),
      .invalidReply)
  }
}
