import TarwinDevice
import TarwinDeviceKit
import XCTest

#if canImport(Glibc)
  import Glibc
#else
  import Darwin
#endif

private enum ReaderCapabilityRecord: Equatable {
  case prepare(HardwareRemovalBatchCall)
  case stopRemoved(HardwareRemovalBatchCall)
  case probe(node: UInt64, package: String, driver: String)
  case stopDriver(node: UInt64)
}

private final class ReaderCapabilityRecorder: DeviceKitHotplugShellCapabilities, @unchecked Sendable {
  private(set) var records: [ReaderCapabilityRecord] = []
  func invokePrepareForRemoval(_ call: HardwareRemovalBatchCall) { records.append(.prepare(call)) }
  func invokeStopRemoved(_ call: HardwareRemovalBatchCall) { records.append(.stopRemoved(call)) }
  func probe(node: UInt64, package: String, driver: String) {
    records.append(.probe(node: node, package: package, driver: driver))
  }
  func start(node: UInt64, restartOrdinal: UInt32) {}
  func suspendDriver(node: UInt64, target: NodePowerState) {}
  func resumeDriver(node: UInt64) {}
  func stopDriver(node: UInt64) { records.append(.stopDriver(node: node)) }
  func killDriver(node: UInt64) {}
  func restartScheduled(node: UInt64, afterMilliseconds: UInt64) {}
  func markUnavailable(node: UInt64) {}
  func reportUnmatched(node: UInt64) {}
  func sendPing(process: DriverProcessKey, generation: UInt64) {}
  func armRestartTimer(_ timer: ManagerRestartTimer) {}
}

private struct MemoryDeviceRootTransport: DeviceRootInventoryTransport {
  var revision: UInt64
  var snapshots: [UInt64: [RegistryNode]]
  var deltas: [UInt64: [RegistryEvent]] = [:]
  /// Test-only transport corruption: answer a delta even before the reader
  /// has a baseline. The real kernel never does this; the reader must reject it.
  var offersInitialDelta = false
  private(set) var changeCalls = 0
  private(set) var nodeReads = 0
  private(set) var eventReads = 0

  mutating func change(after: UInt64?)
    -> Result<DeviceRootChangeSummary, DeviceRootTransportFailure>
  {
    changeCalls += 1
    if offersInitialDelta, after == nil, let events = deltas[revision] {
      return .success(
        DeviceRootChangeSummary(kind: .changes, revision: revision, count: UInt64(events.count)))
    }
    if let after, after == revision {
      return .success(DeviceRootChangeSummary(kind: .unchanged, revision: revision, count: 0))
    }
    if let after, after + 1 == revision, let events = deltas[revision] {
      return .success(
        DeviceRootChangeSummary(kind: .changes, revision: revision, count: UInt64(events.count)))
    }
    let nodes = snapshots[revision] ?? []
    return .success(
      DeviceRootChangeSummary(kind: .snapshot, revision: revision, count: UInt64(nodes.count)))
  }

  private static func copy(
    _ bytes: [UInt8], into output: UnsafeMutableRawBufferPointer
  ) -> Result<Void, DeviceRootTransportFailure> {
    guard output.count >= bytes.count else { return .failure(.truncatedOutput) }
    bytes.withUnsafeBytes { source in output.copyMemory(from: source) }
    return .success(())
  }

  mutating func snapshotNode(
    revision: UInt64, index: UInt64, into output: UnsafeMutableRawBufferPointer
  ) -> Result<Void, DeviceRootTransportFailure> {
    guard revision == self.revision else { return .failure(.badState) }
    guard let nodes = snapshots[revision], index < UInt64(nodes.count) else { return .failure(.badIndex) }
    nodeReads += 1
    return Self.copy(DeviceKitDeviceRootReaderFixtures.nodeBytes(nodes[Int(index)]), into: output)
  }

  mutating func changeEvent(
    revision: UInt64, index: UInt64, into output: UnsafeMutableRawBufferPointer
  ) -> Result<Void, DeviceRootTransportFailure> {
    guard revision == self.revision else { return .failure(.badState) }
    guard let events = deltas[revision], index < UInt64(events.count) else { return .failure(.badIndex) }
    eventReads += 1
    return Self.copy(DeviceKitDeviceRootReaderFixtures.eventBytes(events[Int(index)]), into: output)
  }
}

private enum DeviceKitDeviceRootReaderFixtures {
  static func bytes<S: Sequence>(of words: S) -> [UInt8] where S.Element == UInt64 {
    var bytes: [UInt8] = []
    for word in words {
      for shift in stride(from: 0, through: 56, by: 8) {
        bytes.append(UInt8(truncatingIfNeeded: word >> UInt64(shift)))
      }
    }
    return bytes
  }

  static func nodeBytes(_ node: RegistryNode) -> [UInt8] {
    var words = InlineArray<64, UInt64>(repeating: 0)
    DeviceRootRecord.encode(node: node, into: &words)
    var raw: [UInt64] = []
    for index in 0..<DeviceRootRecord.nodeWords { raw.append(words[index]) }
    return bytes(of: raw)
  }

  static func eventBytes(_ event: RegistryEvent) -> [UInt8] {
    var words = InlineArray<66, UInt64>(repeating: 0)
    DeviceRootRecord.encode(event: event, into: &words)
    var raw: [UInt64] = []
    for index in 0..<DeviceRootRecord.eventWords { raw.append(words[index]) }
    return bytes(of: raw)
  }

  static func hardware(
    _ seed: UInt64, requester: UInt16? = nil,
    mmio: [MmioAperture] = []
  ) -> HardwareDevice {
    HardwareDevice(
      location: requester.map { .pci(segment: 0, requester: $0) } ?? .firmware(seed),
      parent: nil, stable: StableDeviceID(high: 7, low: seed + 1_000),
      identity: 0x0001_1af4_0201_1af4, deviceClass: 0x010802, revision: 0x42,
      group: seed + 100, mmio: mmio, wiredInterrupts: 1,
      powerStates: DevicePowerState.d0.bit, wakeCapable: true)
  }

  static func node(
    _ id: UInt64, parent: UInt64 = 0, requester: UInt16? = nil,
    mmio: [MmioAperture] = []
  ) -> RegistryNode {
    RegistryNode(
      id: id, parentID: parent,
      device: hardware(id, requester: requester, mmio: mmio))
  }
}

/// Behavioral and scale tests for strict DeviceRoot wire decoding, revision
/// consumption and the canonical serialized hot-plug consumer.
final class DeviceKitDeviceRootReaderTests: XCTestCase {
  private typealias F = DeviceKitDeviceRootReaderFixtures

  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func decodeNode(_ bytes: [UInt8]) -> Result<RegistryNode, DeviceRootNodeRecordRejection> {
    bytes.withUnsafeBytes { DeviceRootWire.decodeNode($0) }
  }

  private func decodeEvent(_ bytes: [UInt8]) -> Result<RegistryEvent, DeviceRootEventRecordRejection> {
    bytes.withUnsafeBytes { DeviceRootWire.decodeEvent($0) }
  }

  private func transport(
    revision: UInt64, snapshot: [RegistryNode], deltas: [UInt64: [RegistryEvent]] = [:]
  ) -> MemoryDeviceRootTransport {
    MemoryDeviceRootTransport(revision: revision, snapshots: [revision: snapshot], deltas: deltas)
  }

  private func candidate() -> MatchCandidate {
    MatchCandidate(
      package: "vendor-package", driver: "VendorNvme",
      dictionary: MatchDictionary(
        forms: [
          ("pci.vendor", .scalar(.u64(0x1af4))),
          ("pci.device", .scalar(.u64(0x0201))),
        ], score: 900)!,
      driverAPI: DriverAPICatalog.firstVersion)
  }

  private func discovery() -> DeviceKitHotplugDiscoveryInput {
    DeviceKitHotplugDiscoveryInput(
      installedCandidates: [candidate()], driverAPIWindowEnd: DriverAPICatalog.firstVersion)
  }

  func testNodeAndEventRecordsRoundTripExactly() {
    let apertures = [
      MmioAperture(range: DeviceRange(base: 0x1000, length: 0x1000), frameBuffer: false),
      MmioAperture(range: DeviceRange(base: 0x2000, length: 0x1000), frameBuffer: true),
    ]
    let child = F.node(2, parent: 1, requester: 0x0200, mmio: apertures)
    switch decodeNode(F.nodeBytes(child)) {
    case .success(let decoded): XCTAssertEqual(decoded, child)
    case .failure(let rejection): XCTFail("node rejected: \(rejection)")
    }

    switch decodeEvent(F.eventBytes(.added(child))) {
    case .success(let event): XCTAssertEqual(event, .added(child))
    case .failure(let rejection): XCTFail("addition rejected: \(rejection)")
    }
    switch decodeEvent(F.eventBytes(.removed(2, .surprise))) {
    case .success(let event): XCTAssertEqual(event, .removed(2, .surprise))
    case .failure(let rejection): XCTFail("removal rejected: \(rejection)")
    }
  }

  func testNodeDecodeRejectsMalformedFieldsAndReservedDataWithoutPartialEvidence() {
    let aperture = MmioAperture(
      range: DeviceRange(base: 0x1000, length: 0x1000), frameBuffer: false)
    var bytes = F.nodeBytes(F.node(1, mmio: [aperture]))
    XCTAssertNotNil(bytes.withUnsafeBytes { bytes in
      if case .failure(.truncated) = DeviceRootWire.decodeNode(
        UnsafeRawBufferPointer(rebasing: bytes[..<(DeviceRootRecord.nodeBytes - 1)]))
      { return true }
      return nil
    })

    func rejection(after mutate: (inout [UInt8]) -> Void) -> DeviceRootNodeRecordRejection? {
      var copy = bytes
      mutate(&copy)
      if case .failure(let rejection) = decodeNode(copy) { return rejection }
      return nil
    }
    func put(_ word: UInt64, at index: Int, into copy: inout [UInt8]) {
      for byte in 0..<8 { copy[index * 8 + byte] = UInt8(truncatingIfNeeded: word >> UInt64(byte * 8)) }
    }

    XCTAssertEqual(
      rejection(after: { put(99, at: 0, into: &$0) }), .unsupportedVersion(99))
    XCTAssertEqual(rejection(after: { put(0, at: 1, into: &$0) }), .zeroNode)
    XCTAssertEqual(rejection(after: { put(1, at: 2, into: &$0) }), .selfParent(1))
    XCTAssertEqual(rejection(after: { put(7, at: 3, into: &$0) }), .unknownLocation(7))
    XCTAssertEqual(rejection(after: { put(0, at: 13, into: &$0) }), .missingD0(0))
    XCTAssertEqual(rejection(after: { put(2, at: 14, into: &$0) }), .invalidWakeFlags(2))
    XCTAssertEqual(
      rejection(after: { put(1, at: 16 + 3, into: &$0) }), .nonzeroTrailingAperture(index: 1))

    // Two overlapping valid apertures in one function are invalid even though
    // each aperture independently has a valid shape.
    let overlapping = [
      aperture,
      MmioAperture(range: DeviceRange(base: 0x1800, length: 0x1000), frameBuffer: false),
    ]
    if case .failure(let rejection) = decodeNode(F.nodeBytes(F.node(1, mmio: overlapping))) {
      XCTAssertEqual(rejection, .overlappingApertures(first: 0, second: 1))
    } else { XCTFail("overlapping apertures decoded") }
  }

  func testEventDecodeRejectsReservedPayloadsAndMalformedNodes() {
    var removal = F.eventBytes(.removed(4, .orderly))
    removal[2 * 8] = 1
    if case .failure(let rejection) = decodeEvent(removal) {
      XCTAssertEqual(rejection, .nonzeroReservedWord(index: 2))
    } else { XCTFail("nonzero removal payload decoded") }

    var addition = F.eventBytes(.added(F.node(4)))
    addition[0] = 99
    if case .failure(let rejection) = decodeEvent(addition) {
      XCTAssertEqual(rejection, .unknownKind(99))
    } else { XCTFail("unknown event kind decoded") }
  }

  func testReaderAssemblesASnapshotAndDoesNotConsumeItBeforeCommit() {
    let parent = F.node(1)
    let child = F.node(2, parent: 1)
    var io = transport(revision: 7, snapshot: [parent, child])
    var reader = DeviceRootInventoryReader()

    let first = reader.read(transport: &io)
    guard case .success(.snapshot(7, let nodes)) = first else {
      return XCTFail("snapshot read failed: \(first)")
    }
    XCTAssertEqual(nodes, [parent, child])
    XCTAssertEqual(io.changeCalls, 1)
    XCTAssertEqual(io.nodeReads, 2)
    XCTAssertEqual(reader.outstandingRevision, 7)
    XCTAssertEqual(
      reader.read(transport: &io), .failure(.outstandingBatch(revision: 7)))
    XCTAssertFalse(reader.commit(revision: 6))
    XCTAssertTrue(reader.commit(revision: 7))
    XCTAssertEqual(reader.consumedRevision, 7)
    XCTAssertEqual(reader.read(transport: &io), .success(.unchanged(revision: 7)))
  }

  func testReaderAssemblesOneDeltaThenFallsBackToSnapshotWhenLapped() {
    let initial = F.node(1)
    let replacement = F.node(2)
    var io = MemoryDeviceRootTransport(
      revision: 1, snapshots: [1: [initial], 3: [replacement]],
      deltas: [2: [.removed(1, .orderly), .added(replacement)]])
    var reader = DeviceRootInventoryReader()
    guard case .success(.snapshot(1, _)) = reader.read(transport: &io) else {
      return XCTFail("initial snapshot failed")
    }
    XCTAssertTrue(reader.commit(revision: 1))

    io.revision = 2
    io.snapshots[2] = [replacement]
    guard case .success(.changes(2, let events)) = reader.read(transport: &io) else {
      return XCTFail("delta read failed")
    }
    XCTAssertEqual(events, [.removed(1, .orderly), .added(replacement)])
    XCTAssertEqual(io.eventReads, 2)
    XCTAssertTrue(reader.commit(revision: 2))

    // Revision three is already gone from the transport. The reader must not
    // invent it; it consumes a complete newer snapshot and continues from its
    // exact revision.
    io.revision = 3
    guard case .success(.snapshot(3, let snapshot)) = reader.read(transport: &io) else {
      return XCTFail("lapped snapshot read failed")
    }
    XCTAssertEqual(snapshot, [replacement])
  }

  func testReaderRejectsMalformedBatchWithoutMarkingItOutstanding() {
    let first = F.node(1)
    let duplicate = F.node(1)
    var io = transport(revision: 1, snapshot: [first, duplicate])
    var reader = DeviceRootInventoryReader()
    guard case .failure(.snapshotBatch(.duplicateNode(index: 1, earlier: 0))) =
      reader.read(transport: &io)
    else { return XCTFail("duplicate snapshot accepted") }
    XCTAssertNil(reader.outstandingRevision)

    let childBeforeParent = [F.node(2, parent: 1), first]
    io = transport(revision: 1, snapshot: childBeforeParent)
    guard case .failure(.snapshotBatch(.parentNotYetPublished(index: 0, parent: 1))) =
      reader.read(transport: &io)
    else { return XCTFail("child-before-parent snapshot accepted") }

    let addition = F.node(3)
    var events: [RegistryEvent] = [.added(addition), .removed(1, .surprise)]
    io = transport(revision: 1, snapshot: [], deltas: [1: events])
    io.offersInitialDelta = true
    // A changes summary is only legal after a consumed revision.
    guard case .failure(.malformedSummary) = reader.read(transport: &io) else {
      return XCTFail("initial delta without a baseline accepted")
    }

    events = [.removed(1, .surprise), .added(addition)]
    XCTAssertEqual(DeviceRootWireBatch.validateEvents(events), nil)
    events = [.added(addition), .removed(1, .surprise)]
    XCTAssertEqual(
      DeviceRootWireBatch.validateEvents(events), .additionBeforeRemoval(index: 1))
  }

  func testConsumerPublishesAnImmediateSnapshotAdditionAndConsumesItsRevision() {
    let addition = F.node(1, requester: 0x0100)
    var io = transport(revision: 1, snapshot: [addition])
    let capabilities = ReaderCapabilityRecorder()
    var consumer = DeviceRootHotplugConsumer(capabilities: capabilities)
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()

    let result = consumer.synchronize(
      transport: &io, runtime: &runtime, updates: &updates, registry: &registry,
      discovery: discovery(), at: 10)

    guard case .success(.started(1, let outcome, true)) = result else {
      return XCTFail("consumer did not start and finish the addition: \(result)")
    }
    XCTAssertEqual(outcome.publication?.committed, true)
    XCTAssertEqual(
      capabilities.records,
      [.probe(node: 1, package: "vendor-package", driver: "VendorNvme")])
    XCTAssertEqual(consumer.consumedRevision, 1)
    XCTAssertNil(consumer.outstandingTransactionRevision)
    XCTAssertEqual(consumer.mirroredNodes, [1])
  }

  func testConsumerSerializesRemovalBarrierBeforeConsumingReplacementDelta() {
    let old = F.node(1, requester: 0x0100)
    let replacement = F.node(2, requester: 0x0200)
    var io = MemoryDeviceRootTransport(
      revision: 1, snapshots: [1: [old], 2: [replacement]],
      deltas: [2: [.removed(1, .surprise), .added(replacement)]])
    let capabilities = ReaderCapabilityRecorder()
    var consumer = DeviceRootHotplugConsumer(capabilities: capabilities)
    var registry = DeviceKitRegistry(nodeLimit: 16)!
    var runtime = DeviceKitManagerRuntime()
    var updates = DeviceKitDriverUpdateCenter()
    let input = discovery()
    _ = consumer.synchronize(
      transport: &io, runtime: &runtime, updates: &updates, registry: &registry,
      discovery: input, at: 1)
    XCTAssertEqual(consumer.consumedRevision, 1)
    let callsBefore = io.changeCalls

    io.revision = 2
    let started = consumer.synchronize(
      transport: &io, runtime: &runtime, updates: &updates, registry: &registry,
      discovery: input, at: 2)
    guard case .success(.started(2, let start, false)) = started else {
      return XCTFail("removal delta did not start: \(started)")
    }
    XCTAssertEqual(start.calls.count, 1)
    XCTAssertEqual(start.calls[0].step, .stopRemoved(node: 1))
    XCTAssertNotNil(registry.node(1))
    XCTAssertNil(registry.node(2))
    XCTAssertEqual(
      consumer.synchronize(
        transport: &io, runtime: &runtime, updates: &updates, registry: &registry,
        discovery: input, at: 3),
      .success(.active(revision: 2)))
    XCTAssertEqual(io.changeCalls, callsBefore + 1, "the active transaction must not read ahead")

    let completed = consumer.complete(
      start.calls[0], result: .success(()), runtime: &runtime, updates: &updates,
      registry: &registry, discovery: input, at: 4)
    guard case .success(let completion) = completed else {
      return XCTFail("completion rejected")
    }
    XCTAssertEqual(completion.batch, .finished)
    XCTAssertEqual(consumer.consumedRevision, 2)
    XCTAssertNil(registry.node(1))
    XCTAssertEqual(registry.node(2)?.state, .matching)
    XCTAssertEqual(
      capabilities.records.last,
      .probe(node: 2, package: "vendor-package", driver: "VendorNvme"))
  }

  /// Snapshot assembly is deliberately linear in the records it answers. The
  /// benchmark proves per-node cost stays flat as the machine reaches the
  /// kernel registry ceiling; it must not become a scan per record.
  func testSnapshotReaderBenchmarkAtMachineScale() {
    func nodes(_ count: UInt64) -> [RegistryNode] {
      (UInt64(1)...count).map { F.node($0) }
    }
    func measure(_ count: UInt64, iterations: Int) -> UInt64 {
      var best = UInt64.max
      for _ in 0..<2 {
        let start = Self.nanoseconds()
        for _ in 0..<iterations {
          var io = transport(revision: 1, snapshot: nodes(count))
          var reader = DeviceRootInventoryReader()
          guard case .success(.snapshot(1, let decoded)) = reader.read(transport: &io) else {
            XCTFail("benchmark snapshot failed")
            return UInt64.max
          }
          XCTAssertEqual(decoded.count, Int(count))
        }
        let end = Self.nanoseconds()
        best = min(best, end - start)
      }
      return best
    }
    let iterations = 8
    let smallCount = UInt64(512)
    let largeCount = UInt64(4096)
    let small = measure(smallCount, iterations: iterations)
    let large = measure(largeCount, iterations: iterations)
    let smallPerNode = small / (UInt64(iterations) * smallCount)
    let largePerNode = large / (UInt64(iterations) * largeCount)
    print(
      "DeviceRoot snapshot reader benchmark: \(smallPerNode) ns/node at 512, \(largePerNode) ns/node at 4,096")
    XCTAssertLessThanOrEqual(
      largePerNode, smallPerNode * 4 + 500,
      "snapshot assembly per-node cost grew toward a scan per record")
  }
}
