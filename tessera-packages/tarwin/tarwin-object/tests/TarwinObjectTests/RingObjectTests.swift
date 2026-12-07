import Dispatch
import Synchronization
import XCTest

@testable import TarwinObject

/// Cache-line-aligned shared memory with every atomic word initialized. The
/// fixture deliberately allocates the exact Appendix A.4 extent so attach
/// tests exercise both the header and the entry-storage bounds.
private final class ObjectRingSharedMemory: @unchecked Sendable {
  let raw: UnsafeMutableRawPointer
  let cells: UnsafeMutableBufferPointer<Atomic<UInt32>>
  let bytes: Int
  var view: UnsafeBufferPointer<Atomic<UInt32>> { UnsafeBufferPointer(cells) }

  init(count: UInt32 = 64, stride: UInt32 = 64, publish: Bool = true) {
    bytes = Int(ObjectRingFormat.records) + 2 * Int(count) * Int(stride)
    raw = .allocate(byteCount: bytes, alignment: 4096)
    cells = .init(
      start: raw.bindMemory(to: Atomic<UInt32>.self, capacity: bytes / 4), count: bytes / 4)
    for i in cells.indices { cells.initializeElement(at: i, to: Atomic(0)) }
    if publish {
      precondition(ObjectRingWire.initialize(memory: cells, count: count, stride: stride) != nil)
    }
  }

  func resetPairIndices(_ start: UInt32) {
    for base in [ObjectRingFormat.requestProducer, ObjectRingFormat.completionProducer] {
      cells[Int(base / 4)].store(start, ordering: .relaxed)
      cells[Int(base / 4) + 16].store(start, ordering: .relaxed)
    }
  }

  deinit {
    cells.deinitialize()
    raw.deallocate()
  }
}

private func ringHeader(_ source: borrowing KoidSource, rights: UInt64 = 0xffff)
  -> UnsafeMutablePointer<ObjectHeader>
{
  let p = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
  p.initialize(
    to: KernelRingObject.createHeader(source: source, ownerJob: 7, maximumRights: rights)!)
  return p
}

private func expectRecord(
  _ record: ObjectRingRecord, first: UInt32, last: UInt32, stride: UInt32,
  _ message: String = ""
) {
  XCTAssertEqual(record.words[0], first, message)
  XCTAssertEqual(record.words[Int(stride / 4) - 1], last, message)
  if stride == 64 {
    XCTAssertEqual(record.words[31], 0, "a narrow record copies no bytes outside its stride")
  }
}

private func withRingJobTree(_ body: (borrowing JobTree, borrowing KoidSource) -> Void) {
  let jobs = UnsafeMutableBufferPointer<JobNode>.allocate(capacity: 4)
  let members = UnsafeMutableBufferPointer<JobMember>.allocate(capacity: 1)
  jobs.initialize(repeating: JobNode())
  members.initialize(repeating: JobMember())
  defer {
    jobs.deinitialize()
    members.deinitialize()
    jobs.deallocate()
    members.deallocate()
  }
  let source = KoidSource()
  let root = ObjectHeader(source: source, ownerJob: 0, kind: TarwinKind.job, maximumRights: 0)!
  let limits = JobLimits(
    processes: 2, threadsPerProcess: 2, handlesPerProcess: 16, footprint: .max,
    cpuShare: 100, maxQos: 1, jetsamBand: 1, ioRank: 1, entitlements: 0,
    denials: 0, killOnClose: false)
  let tree = JobTree(jobs: jobs, members: members, root: root, limits: limits)!
  body(tree, source)
}

final class RingObjectTests: XCTestCase {
  /// The ring object mechanism now owns the Appendix A.4 constants and
  /// rejects every geometry outside the wire contract before publication.
  func testWireGeometryAndFreshPublicationMatchAppendixA4() {
    XCTAssertEqual(ObjectRingFormat.magic, 0x474e_5254)
    XCTAssertEqual(ObjectRingFormat.version, 1)
    XCTAssertEqual(ObjectRingFormat.requestProducer, 64)
    XCTAssertEqual(ObjectRingFormat.requestConsumer, 128)
    XCTAssertEqual(ObjectRingFormat.requestProducerIdle, 192)
    XCTAssertEqual(ObjectRingFormat.requestConsumerIdle, 256)
    XCTAssertEqual(ObjectRingFormat.completionProducer, 320)
    XCTAssertEqual(ObjectRingFormat.completionConsumer, 384)
    XCTAssertEqual(ObjectRingFormat.completionProducerIdle, 448)
    XCTAssertEqual(ObjectRingFormat.completionConsumerIdle, 512)
    XCTAssertEqual(ObjectRingFormat.records, 4096)

    for count: UInt32 in [64, 128, 1024, 65_536] {
      XCTAssertTrue(ObjectRingGeometry(count: count, stride: 64).valid())
      XCTAssertTrue(ObjectRingGeometry(count: count, stride: 128).valid())
    }
    for count: UInt32 in [0, 1, 32, 63, 96, 65_537, 131_072] {
      XCTAssertFalse(ObjectRingGeometry(count: count, stride: 64).valid())
    }
    XCTAssertFalse(ObjectRingGeometry(count: 64, stride: 32).valid())
    XCTAssertFalse(ObjectRingGeometry(count: 64, stride: 65).valid())
    XCTAssertFalse(ObjectRingGeometry(count: 64, stride: 256).valid())
    XCTAssertEqual(ObjectRingGeometry(count: 64, stride: 64).byteCount(), 4096 + 2 * 64 * 64)
    XCTAssertEqual(ObjectRingGeometry(count: 1024, stride: 128).byteCount(), 4096 + 2 * 1024 * 128)
    XCTAssertEqual(ObjectRingGeometry(count: 96, stride: 64).byteCount(), 0)
    XCTAssertTrue(ObjectRingGeometry(count: 64, stride: 64).fits(4096 + 2 * 64 * 64))
    XCTAssertFalse(ObjectRingGeometry(count: 64, stride: 64).fits(4096 + 2 * 64 * 64 - 1))

    let memory = ObjectRingSharedMemory(count: 64, stride: 64)
    defer { withExtendedLifetime(memory) {} }
    XCTAssertEqual(memory.cells[0].load(ordering: .relaxed), ObjectRingFormat.magic)
    XCTAssertEqual(memory.cells[1].load(ordering: .relaxed), UInt32(ObjectRingFormat.version))
    XCTAssertEqual(memory.cells[2].load(ordering: .relaxed), 64)
    XCTAssertEqual(memory.cells[3].load(ordering: .relaxed), 64)
    for base in [ObjectRingFormat.requestProducer, ObjectRingFormat.completionProducer] {
      for line in 0..<4 {
        XCTAssertEqual(memory.cells[Int(base / 4) + 16 * line].load(ordering: .relaxed), 0)
      }
    }

    let source = KoidSource()
    guard let header = KernelRingObject.createHeader(
      source: source, ownerJob: 7, maximumRights: 0xffff)
    else { return XCTFail("ring object header was not created") }
    XCTAssertEqual(header.kind, TarwinKind.ring)
    XCTAssertEqual(header.ownerJob, 7)
    XCTAssertEqual(header.maximumRights, 0xffff)
    if case .some(_) = KernelRingObject.createHeader(
      source: source, ownerJob: 7, maximumRights: UInt64(1) << 32)
    { XCTFail("high rights bits escaped object-header validation") }
  }

  /// A port-oriented Ring object binds kernel-object identity to the wire:
  /// the kernel consumes requests and produces completions, while each
  /// transferred record reports exactly the peer-idle notification evidence.
  func testPortRingObjectRoundTripsRequestsAndCompletionsInOppositeDirections() {
    let memory = ObjectRingSharedMemory(count: 64, stride: 64)
    defer { withExtendedLifetime(memory) {} }
    let ids = KoidSource()
    let header = ringHeader(ids)
    defer {
      header.deinitialize(count: 1)
      header.deallocate()
    }
    guard var object = KernelRingObject(
      header: UnsafePointer(header), memory: memory.view, kernelProducesRequests: false)
    else { return XCTFail("ring object did not attach") }
    guard var userRequests = ObjectRingEndpoint(
      fresh: memory.view, completion: false, producer: true),
      var userCompletions = ObjectRingEndpoint(
        fresh: memory.view, completion: true, producer: false)
    else { return XCTFail("user endpoints did not attach") }

    var record = ObjectRingRecord()
    record.words[0] = 0x5150_0001
    record.words[15] = 0xdead_beef
    var received = ObjectRingRecord()

    XCTAssertEqual(object.consume(into: &received), .wait)
    XCTAssertEqual(userRequests.push(record), .transferred(notifyPeer: true))
    XCTAssertEqual(object.consume(into: &received), .transferred(notifyPeer: false))
    expectRecord(received, first: 0x5150_0001, last: 0xdead_beef, stride: 64)
    XCTAssertEqual(object.kernelObjectIdentifier, header.pointee.koid)
    XCTAssertEqual(object.geometry, ObjectRingGeometry(count: 64, stride: 64))

    var completion = ObjectRingRecord()
    completion.words[0] = 0xc001
    completion.words[15] = 7
    XCTAssertEqual(userCompletions.pop(into: &received), .wait)
    XCTAssertEqual(object.produce(completion), .transferred(notifyPeer: true))
    XCTAssertEqual(userCompletions.pop(into: &received), .transferred(notifyPeer: false))
    expectRecord(received, first: 0xc001, last: 7, stride: 64)

    // The independent direction was not advanced by request traffic.
    XCTAssertEqual(memory.cells[Int(ObjectRingFormat.completionProducer / 4)].load(ordering: .relaxed), 1)
    XCTAssertEqual(memory.cells[Int(ObjectRingFormat.completionConsumer / 4)].load(ordering: .relaxed), 1)
    XCTAssertEqual(memory.cells[Int(ObjectRingFormat.requestProducer / 4)].load(ordering: .relaxed), 1)
    XCTAssertEqual(memory.cells[Int(ObjectRingFormat.requestConsumer / 4)].load(ordering: .relaxed), 1)
  }

  /// The one-edge constructor publishes the wire, initializes caller-pinned
  /// object storage and binds exactly that type-29 header before the peer can
  /// observe either half.
  func testCreateConstructsHeaderWireAndBindingAsOneEdge() {
    let memory = ObjectRingSharedMemory(count: 128, stride: 64, publish: false)
    defer { withExtendedLifetime(memory) {} }
    let storage = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    guard var object = KernelRingObject.create(
      into: storage, source: KoidSource(), ownerJob: 9,
      maximumRights: TarwinRights.defaultCreated,
      memory: memory.cells, count: 128, stride: 64, kernelProducesRequests: false)
    else {
      storage.deallocate()
      return XCTFail("one-edge ring creation failed")
    }
    defer {
      storage.deinitialize(count: 1)
      storage.deallocate()
    }
    XCTAssertEqual(object.kernelObjectIdentifier, storage.pointee.koid)
    XCTAssertEqual(storage.pointee.kind, TarwinKind.ring)
    XCTAssertEqual(object.geometry, ObjectRingGeometry(count: 128, stride: 64))
    XCTAssertEqual(memory.cells[0].load(ordering: .relaxed), ObjectRingFormat.magic)

    guard var user = ObjectRingEndpoint(fresh: memory.view, completion: false, producer: true)
    else { return XCTFail("user endpoint did not attach") }
    var sent = ObjectRingRecord()
    sent.words[0] = 5150
    var received = ObjectRingRecord()
    XCTAssertEqual(object.consume(into: &received), .wait)
    XCTAssertEqual(user.push(sent), .transferred(notifyPeer: true))
    XCTAssertEqual(object.consume(into: &received), .transferred(notifyPeer: false))
    XCTAssertEqual(received.words[0], 5150)
  }

  /// Accounted Ring creation charges exactly the header plus fixed kernel
  /// endpoint state to its owning job, leaves shared-ring backing memory out
  /// of that charge, reverses the charge once at object storage reclamation
  /// and publishes no wire or memory charge when the job ceiling refuses it.
  func testCreateAccountedChargesAndReclaimsRingObjectMemoryExactly() {
    withRingJobTree { tree, ids in
      let memory = ObjectRingSharedMemory(count: 64, stride: 64, publish: false)
      defer { withExtendedLifetime(memory) {} }
      let storage = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      let rootBefore = tree.usage(tree.root)!.kernelMemory
      guard var object = KernelRingObject.createAccounted(
        into: storage, source: ids, tree: tree, ownerJob: tree.root.id,
        maximumRights: TarwinRights.defaultCreated,
        memory: memory.cells, count: 64, stride: 64, kernelProducesRequests: false)
      else {
        storage.deallocate()
        return XCTFail("accounted ring creation was refused inside the memory ceiling")
      }
      let charged = storage.pointee.chargedKernelMemory
      XCTAssertEqual(
        charged,
        UInt64(MemoryLayout<ObjectHeader>.stride + MemoryLayout<KernelRingObject>.stride))
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, rootBefore + charged)
      var received = ObjectRingRecord()
      XCTAssertEqual(object.consume(into: &received), .wait)

      XCTAssertEqual(storage.pointee.release(), .destroy)
      XCTAssertEqual(ObjectLifetime.reclaimMemory(of: storage.pointee, in: tree), .released(charged))
      XCTAssertEqual(tree.usage(tree.root)?.kernelMemory, rootBefore)
      storage.deinitialize(count: 1)
      storage.deallocate()
    }
  }

  /// A job-ceiling refusal is an all-or-nothing creation edge: the private
  /// wire publication is rewound and the constrained owner's accounting is
  /// unchanged, so neither half of the failed Ring object remains visible.
  func testCreateAccountedMemoryRefusalRollsBackWirePublication() {
    withRingJobTree { tree, ids in
      var tiny = tree.policy(tree.root)!
      tiny.footprint = 1
      let constrained = tree.create(
        ObjectHeader(source: ids, ownerJob: tree.root.id, kind: TarwinKind.job, maximumRights: 0)!,
        under: tree.root, policy: tiny)!
      let memory = ObjectRingSharedMemory(count: 64, stride: 64, publish: false)
      defer { withExtendedLifetime(memory) {} }
      let storage = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
      defer { storage.deallocate() }
      if let object = KernelRingObject.createAccounted(
        into: storage, source: ids, tree: tree, ownerJob: constrained.id,
        maximumRights: TarwinRights.defaultCreated,
        memory: memory.cells, count: 64, stride: 64, kernelProducesRequests: false)
      {
        XCTFail("ring creation crossed the owning job's memory ceiling")
        _ = object
        XCTAssertEqual(storage.pointee.release(), .destroy)
        _ = ObjectLifetime.reclaimMemory(of: storage.pointee, in: tree)
        storage.deinitialize(count: 1)
      }
      XCTAssertEqual(tree.usage(constrained)?.kernelMemory, 0)
      XCTAssertEqual(memory.cells[0].load(ordering: .relaxed), 0)
    }
  }

  /// Invalid geometry is refused before the caller-pinned object header is
  /// initialized, so a failed creation edge publishes neither half.
  func testCreateFailureInitializesNoObjectHeader() {
    let memory = ObjectRingSharedMemory(count: 64, stride: 64, publish: false)
    defer { withExtendedLifetime(memory) {} }
    let storage = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    defer { storage.deallocate() }
    if case .some(_) = KernelRingObject.create(
      into: storage, source: KoidSource(), ownerJob: 9,
      maximumRights: TarwinRights.defaultCreated,
      memory: memory.cells, count: 96, stride: 64, kernelProducesRequests: false)
    { XCTFail("invalid ring geometry was accepted") }
    XCTAssertEqual(memory.cells[0].load(ordering: .relaxed), 0)
  }

  /// Header-construction failure after valid wire publication rewinds the
  /// still-private wire: creation is all-or-nothing even when koid or rights
  /// validation is the half that fails.
  func testCreateHeaderFailureRollsBackWirePublication() {
    let memory = ObjectRingSharedMemory(count: 64, stride: 64, publish: false)
    defer { withExtendedLifetime(memory) {} }
    let storage = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    defer { storage.deallocate() }
    if case .some(_) = KernelRingObject.create(
      into: storage, source: KoidSource(), ownerJob: 9,
      maximumRights: UInt64(1) << 32,
      memory: memory.cells, count: 64, stride: 64, kernelProducesRequests: false)
    { XCTFail("invalid object maximum rights were accepted") }
    for word in 0..<4 {
      XCTAssertEqual(memory.cells[word].load(ordering: .relaxed), 0)
    }
    for ring in 0..<2 {
      let base = Int(
        (ring == 0 ? ObjectRingFormat.requestProducer : ObjectRingFormat.completionProducer) / 4)
      for line in 0..<4 {
        XCTAssertEqual(memory.cells[base + 16 * line].load(ordering: .relaxed), 0)
      }
    }
  }

  /// Type 29 is a real capability type, not only a header constant: a Ring
  /// object installed in a process table resolves by exact kind and rights,
  /// with wrong-type and missing-right failures kept distinct.
  func testRingObjectIsHandleResolvableByExactKindAndRights() {
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 1)
    defer {
      storage.deinitialize()
      storage.deallocate()
    }
    guard var table = HandleTable(storage: storage, salt: 0x5d)
    else { return XCTFail("table did not initialize") }
    let ids = KoidSource()
    let ring = ringHeader(ids, rights: TarwinRights.read | TarwinRights.write)
    defer {
      ring.deinitialize(count: 1)
      ring.deallocate()
    }
    guard case .installed(let name) = table.install(
      ring, rights: TarwinRights.read | TarwinRights.write)
    else { return XCTFail("ring handle did not install") }
    XCTAssertEqual(ring.pointee.release(), .stillLive)

    guard case .found(let pin) = table.reader.pinWithinEpoch(
      name, kind: TarwinKind.ring, need: TarwinRights.write)
    else { return XCTFail("ring handle did not resolve") }
    XCTAssertEqual(pin.rights, TarwinRights.read | TarwinRights.write)
    XCTAssertEqual(unsafe pin.header.pointee.koid, ring.pointee.koid)
    pin.drop { _ in XCTFail("the table still owns the ring object") }
    if case .wrongType = table.reader.pinWithinEpoch(
      name, kind: TarwinKind.port, need: TarwinRights.write)
    {} else { XCTFail("wrong object type was not distinguished") }
    if case .accessDenied = table.reader.pinWithinEpoch(
      name, kind: TarwinKind.ring, need: TarwinRights.manage)
    {} else { XCTFail("missing ring right was not distinguished") }

    var retired = false
    table.drain { header in
      XCTAssertEqual(header, UnsafePointer(ring))
      retired = true
    }
    XCTAssertTrue(retired)
  }

  /// Driver rings invert responsibility but not the object-facing API: the
  /// kernel's `produce` is a request and its `consume` is a completion.
  func testDriverRingOrientationUsesOppositeWireEndpoints() {
    let memory = ObjectRingSharedMemory(count: 64, stride: 128)
    defer { withExtendedLifetime(memory) {} }
    let ids = KoidSource()
    let header = ringHeader(ids)
    defer {
      header.deinitialize(count: 1)
      header.deallocate()
    }
    guard var object = KernelRingObject(
      header: UnsafePointer(header), memory: memory.view, kernelProducesRequests: true),
      var driverRequests = ObjectRingEndpoint(
        fresh: memory.view, completion: false, producer: false),
      var driverCompletions = ObjectRingEndpoint(
        fresh: memory.view, completion: true, producer: true)
    else { return XCTFail("endpoints did not attach") }

    var request = ObjectRingRecord()
    request.words[0] = 11
    request.words[31] = 22
    var received = ObjectRingRecord()
    XCTAssertEqual(driverRequests.pop(into: &received), .wait)
    XCTAssertEqual(object.produce(request), .transferred(notifyPeer: true))
    XCTAssertEqual(driverRequests.pop(into: &received), .transferred(notifyPeer: false))
    expectRecord(received, first: 11, last: 22, stride: 128)

    var completion = ObjectRingRecord()
    completion.words[0] = 33
    completion.words[31] = 44
    XCTAssertEqual(object.consume(into: &received), .wait)
    XCTAssertEqual(driverCompletions.push(completion), .transferred(notifyPeer: true))
    XCTAssertEqual(object.consume(into: &received), .transferred(notifyPeer: false))
    expectRecord(received, first: 33, last: 44, stride: 128)
  }

  /// Attach captures geometry once. Rewriting the shared header afterwards
  /// cannot shrink, enlarge or reshape either ring under live endpoints.
  func testCapturedGeometrySurvivesPeerHeaderOverwrite() {
    let memory = ObjectRingSharedMemory(count: 64, stride: 128)
    defer { withExtendedLifetime(memory) {} }
    guard var producer = ObjectRingEndpoint(fresh: memory.view, completion: false, producer: true),
      var consumer = ObjectRingEndpoint(fresh: memory.view, completion: false, producer: false)
    else { return XCTFail("endpoints did not attach") }
    memory.cells[2].store(.max, ordering: .relaxed)
    memory.cells[3].store(4, ordering: .relaxed)

    var sent = ObjectRingRecord()
    sent.words[0] = 99
    sent.words[31] = 100
    var received = ObjectRingRecord()
    XCTAssertEqual(producer.push(sent), .transferred(notifyPeer: false))
    XCTAssertEqual(consumer.pop(into: &received), .transferred(notifyPeer: false))
    expectRecord(received, first: 99, last: 100, stride: 128)
  }

  /// Both legal strides hold exactly `count` entries. The producer waits on
  /// the next one until the consumer publishes space, and payload order is
  /// exact throughout.
  func testBothStridesApplyExactBackpressureAndPayloadOrder() {
    for stride: UInt32 in [64, 128] {
      let memory = ObjectRingSharedMemory(count: 64, stride: stride)
      defer { withExtendedLifetime(memory) {} }
      guard var producer = ObjectRingEndpoint(fresh: memory.view, completion: true, producer: true),
        var consumer = ObjectRingEndpoint(fresh: memory.view, completion: true, producer: false)
      else { return XCTFail("endpoints did not attach") }
      var record = ObjectRingRecord()
      XCTAssertEqual(consumer.pop(into: &record), .wait)
      for i: UInt32 in 1...64 {
        record.words[0] = i
        record.words[Int(stride / 4) - 1] = i &+ 100
        XCTAssertEqual(producer.push(record), .transferred(notifyPeer: true))
      }
      XCTAssertEqual(producer.push(record), .wait)
      for i: UInt32 in 1...64 {
        XCTAssertEqual(consumer.pop(into: &record), .transferred(notifyPeer: true))
        expectRecord(record, first: i, last: i &+ 100, stride: stride)
      }
      XCTAssertEqual(consumer.pop(into: &record), .wait)
      XCTAssertEqual(producer.push(record), .transferred(notifyPeer: true))
    }
  }

  /// A peer cursor that overfills the ring is terminal evidence of contract
  /// violation; later repairing the shared word never revives the endpoint.
  func testInvalidPeerCursorPermanentlyFailsClosed() {
    let memory = ObjectRingSharedMemory(count: 64, stride: 64)
    defer { withExtendedLifetime(memory) {} }
    guard var consumer = ObjectRingEndpoint(fresh: memory.view, completion: false, producer: false)
    else { return XCTFail("consumer did not attach") }
    var record = ObjectRingRecord()
    memory.cells[Int(ObjectRingFormat.requestProducer / 4)].store(65, ordering: .releasing)
    XCTAssertEqual(consumer.pop(into: &record), .invalidPeer)
    memory.cells[Int(ObjectRingFormat.requestProducer / 4)].store(1, ordering: .releasing)
    XCTAssertEqual(consumer.pop(into: &record), .invalidPeer)
    XCTAssertEqual(
      memory.cells[Int(ObjectRingFormat.requestConsumerIdle / 4)].load(ordering: .relaxed), 0)
  }

  /// Busy polling is not idleness: it suppresses notification, while the
  /// ordinary publish-idle-then-recheck sequence re-enables exactly one
  /// notification edge for a later transfer.
  func testBusyPollingAndIdlePublicationControlNotificationEvidence() {
    let memory = ObjectRingSharedMemory(count: 64, stride: 64)
    defer { withExtendedLifetime(memory) {} }
    guard var producer = ObjectRingEndpoint(fresh: memory.view, completion: false, producer: true),
      var consumer = ObjectRingEndpoint(fresh: memory.view, completion: false, producer: false)
    else { return XCTFail("endpoints did not attach") }
    var record = ObjectRingRecord()

    consumer.setBusy(true)
    XCTAssertEqual(consumer.pop(into: &record), .wait)
    XCTAssertEqual(
      memory.cells[Int(ObjectRingFormat.requestConsumerIdle / 4)].load(ordering: .relaxed), 0)
    XCTAssertEqual(producer.push(record), .transferred(notifyPeer: false))

    consumer.setBusy(false)
    XCTAssertEqual(consumer.pop(into: &record), .transferred(notifyPeer: false))
    XCTAssertEqual(consumer.pop(into: &record), .wait)
    XCTAssertEqual(
      memory.cells[Int(ObjectRingFormat.requestConsumerIdle / 4)].load(ordering: .relaxed), 1)
    XCTAssertEqual(producer.push(record), .transferred(notifyPeer: true))
  }

  /// Free-running indices retain order and exact backpressure across 2^32;
  /// ring positions are masked only when selecting an entry, never stored.
  func testFreeRunningIndicesKeepOrderAndBackpressureAcrossTheWrap() {
    let memory = ObjectRingSharedMemory(count: 64, stride: 64)
    let start = UInt32.max &- 39
    memory.resetPairIndices(start)
    defer { withExtendedLifetime(memory) {} }
    guard var producer = ObjectRingEndpoint(
      memory.view, completion: false, producer: true, at: start),
      var consumer = ObjectRingEndpoint(
        memory.view, completion: false, producer: false, at: start)
    else { return XCTFail("wrapped endpoints did not attach") }

    var record = ObjectRingRecord()
    var sent: UInt32 = 0
    var received: UInt32 = 0
    for _ in 0..<3 {
      while true {
        record.words[0] = sent
        record.words[15] = ~sent
        let step = producer.push(record)
        if step == .wait { break }
        guard case .transferred = step else { return XCTFail("push \(step)") }
        sent &+= 1
      }
      XCTAssertEqual(sent &- received, 64)
      while true {
        let step = consumer.pop(into: &record)
        if step == .wait { break }
        guard case .transferred = step else { return XCTFail("pop \(step)") }
        XCTAssertEqual(record.words[0], received)
        XCTAssertEqual(record.words[15], ~received)
        received &+= 1
      }
      XCTAssertEqual(received, sent)
    }
    XCTAssertEqual(sent, 192)
    XCTAssertEqual(
      memory.cells[Int(ObjectRingFormat.requestProducer / 4)].load(ordering: .relaxed),
      start &+ 192)
    XCTAssertEqual(
      memory.cells[Int(ObjectRingFormat.requestConsumer / 4)].load(ordering: .relaxed),
      start &+ 192)
  }

  /// The largest legal ring uses the same fixed endpoint path as the
  /// smallest: geometry capture, one transfer and one acknowledgement do
  /// not visit entries or scan the mapping.
  func testLargestLegalRingTransfersAtFullScale() {
    let memory = ObjectRingSharedMemory(count: 65_536, stride: 128)
    defer { withExtendedLifetime(memory) {} }
    guard var producer = ObjectRingEndpoint(fresh: memory.view, completion: false, producer: true),
      var consumer = ObjectRingEndpoint(fresh: memory.view, completion: false, producer: false)
    else { return XCTFail("largest legal endpoints did not attach") }
    measureKernelOperations {
      var record = ObjectRingRecord()
      record.words[0] = 0x1_0000
      record.words[31] = 77
      XCTAssertEqual(producer.push(record), .transferred(notifyPeer: false))
      XCTAssertEqual(consumer.pop(into: &record), .transferred(notifyPeer: false))
      expectRecord(record, first: 0x1_0000, last: 77, stride: 128)
    }
    XCTAssertEqual(producer.publishedThrough, 10)
    XCTAssertEqual(consumer.publishedThrough, 10)
  }

  /// Only a Ring header may be bound to a ring pair; another kind cannot be
  /// laundered into type 29 by presenting valid shared memory.
  func testRingObjectBindingRefusesAnotherObjectKind() {
    let memory = ObjectRingSharedMemory(count: 64, stride: 64)
    defer { withExtendedLifetime(memory) {} }
    let ids = KoidSource()
    let wrong = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    wrong.initialize(
      to: ObjectHeader(
        source: ids, ownerJob: 7, kind: TarwinKind.port, maximumRights: 0xffff)!)
    defer {
      wrong.deinitialize(count: 1)
      wrong.deallocate()
    }
    if case .some(_) = KernelRingObject(
      header: UnsafePointer(wrong), memory: memory.view, kernelProducesRequests: false)
    { XCTFail("a non-ring object header was bound to a ring pair") }
  }

  /// Single-producer/single-consumer publication is multicore machinery:
  /// concurrent endpoints carry thousands of ordered records, and the idle
  /// edge is sufficient to wake either side without losing one transfer.
  func testConcurrentPublicationAndWakeupsAcrossRepeatedOperations() {
    let memory = ObjectRingSharedMemory(count: 64, stride: 64)
    let producerReady = DispatchSemaphore(value: 0)
    let consumerReady = DispatchSemaphore(value: 0)
    let data = DispatchSemaphore(value: 0)
    let space = DispatchSemaphore(value: 0)
    let group = DispatchGroup()

    DispatchQueue.global().async(group: group) {
      guard var producer = ObjectRingEndpoint(
        fresh: memory.view, completion: false, producer: true)
      else { return XCTFail("producer did not attach") }
      producerReady.signal()
      guard consumerReady.wait(timeout: .now() + 5) == .success
      else { return XCTFail("consumer attach timed out") }
      var record = ObjectRingRecord()
      for i: UInt32 in 1...4096 {
        record.words[0] = i
        record.words[15] = ~i
        while true {
          switch producer.push(record) {
          case .transferred(let notify):
            if notify { data.signal() }
          case .wait:
            guard space.wait(timeout: .now() + 3) == .success
            else { return XCTFail("lost space wake") }
            continue
          default:
            return XCTFail("producer cursor rejected")
          }
          break
        }
      }
    }

    DispatchQueue.global().async(group: group) {
      guard var consumer = ObjectRingEndpoint(
        fresh: memory.view, completion: false, producer: false)
      else { return XCTFail("consumer did not attach") }
      consumerReady.signal()
      guard producerReady.wait(timeout: .now() + 5) == .success
      else { return XCTFail("producer attach timed out") }
      var record = ObjectRingRecord()
      for i: UInt32 in 1...4096 {
        while true {
          switch consumer.pop(into: &record) {
          case .transferred(let notify):
            if notify { space.signal() }
          case .wait:
            guard data.wait(timeout: .now() + 3) == .success
            else { return XCTFail("lost data wake") }
            continue
          default:
            return XCTFail("consumer cursor rejected")
          }
          break
        }
        XCTAssertEqual(record.words[0], i)
        XCTAssertEqual(record.words[15], ~i)
      }
    }

    XCTAssertEqual(group.wait(timeout: .now() + 15), .success)
    withExtendedLifetime(memory) {}
  }

  /// Initialization is a creation edge, not a cursor reset: once the fixed
  /// wire header or any control word is nonzero, the same mapping cannot be
  /// republished as another ring while old protocol state may still exist.
  func testInitializationRefusesToRepublishNonzeroWireState() {
    let memory = ObjectRingSharedMemory(count: 64, stride: 64)
    defer { withExtendedLifetime(memory) {} }
    XCTAssertNil(ObjectRingWire.initialize(memory: memory.cells, count: 64, stride: 64))
    for word in 0..<4 { memory.cells[word].store(0, ordering: .relaxed) }
    memory.cells[Int(ObjectRingFormat.requestProducer / 4)].store(1, ordering: .relaxed)
    XCTAssertNil(
      ObjectRingWire.initialize(memory: memory.cells, count: 64, stride: 64),
      "a nonzero cursor is still live protocol state")
  }
}
