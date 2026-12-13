import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private final class MirrorStorage {
  let buffer: UnsafeMutableRawBufferPointer
  init?(byteCount: Int) {
    guard byteCount > 0 else { return nil }
    buffer = UnsafeMutableRawBufferPointer.allocate(
      byteCount: byteCount, alignment: max(16, GICv4DirectRoutes.storageAlignment))
  }
  deinit { buffer.deallocate() }
}

private final class MirrorQueueRecording {
  var batches: [GICv4CommandBatch] = []
  var publishResult = true
  var completionResult = true
}

private struct MirrorQueue: GICv4PhysicalCommandQueue {
  let recording: MirrorQueueRecording
  mutating func publish(_ batch: GICv4CommandBatch) -> Bool {
    guard recording.publishResult else { return false }
    recording.batches.append(batch)
    return true
  }
  mutating func waitForCompletion() -> Bool { recording.completionResult }
}

private struct MirrorFixture {
  var mirror: GICv4RouteMirror
  var routes: GICv4DirectRoutes
  let storage: MirrorStorage
  let recording: MirrorQueueRecording
}

private let mirrorV41ITS: UInt64 = 1 << 1 | 1 << 19 | 1 << 40
private let mirrorV41RD: UInt64 = 1 << 1 | 1 << 7

private func mirrorFixture(capacity: Int = 8, capabilities: Bool = true) -> MirrorFixture? {
  guard let bytes = GICv4DirectRoutes.storageBytes(capacity: capacity),
    let storage = MirrorStorage(byteCount: bytes),
    let routes = GICv4DirectRoutes(storage: storage.buffer, capacity: capacity)
  else { return nil }
  let caps =
    capabilities
    ? GICv4Capabilities(itsTyper: mirrorV41ITS, redistributorTyper: mirrorV41RD, vpeBits: 16)
    : nil
  guard let mirror = GICv4RouteMirror(capabilities: caps, tableBits: 16) else { return nil }
  return MirrorFixture(
    mirror: mirror, routes: routes, storage: storage, recording: MirrorQueueRecording())
}

private func mirrorVpe(id: UInt16, cpu: UInt32 = 0) -> GICv4Vpe {
  var vpe = GICv4Vpe(id: id, doorbell: 9000 + UInt32(id))
  _ = vpe.mapped(cpu: cpu)
  return vpe
}

private func mirrorTranslation(
  device: UInt32 = 4, event: UInt32 = 2, intid: UInt32 = 8300, cpu: Int = 1
) -> VGicItsTranslation {
  VGicItsTranslation(
    device: device, event: event, collection: UInt32(cpu), intid: intid, cpu: cpu,
    priority: 0x80)
}

private func mirrorField(_ command: ItsCommand, _ word: Int, _ high: Int, _ low: Int) -> UInt64 {
  (command[word] >> UInt64(low)) & ((UInt64(1) << UInt64(high - low + 1)) &- 1)
}

@Test func mirrorRejectsInvalidTableWidth() {
  let caps = GICv4Capabilities(itsTyper: mirrorV41ITS, redistributorTyper: mirrorV41RD, vpeBits: 16)
  #expect(GICv4RouteMirror(capabilities: caps, tableBits: 13) == nil)
  #expect(GICv4RouteMirror(capabilities: caps, tableBits: 33) == nil)
  #expect(GICv4RouteMirror(capabilities: caps, tableBits: 14) != nil)
  #expect(GICv4RouteMirror(capabilities: nil, tableBits: 16) != nil)
}

@Test func mirrorEstablishesDirectRouteForAssignedTranslation() throws {
  let fixture = try #require(mirrorFixture())
  var routes = fixture.routes
  var coordinator = GICv4DirectInjectionCoordinator(
    queue: MirrorQueue(recording: fixture.recording))
  let vpe = mirrorVpe(id: 5)

  let outcome = fixture.mirror.reconcile(
    translation: mirrorTranslation(intid: 8300, cpu: 1),
    physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator)
  #expect(outcome == .coherent)
  #expect(routes.routesInUse == 1)
  let route = try #require(routes.route(device: 0x60, event: 2))
  #expect(route.vpeID == 5 && route.vpeSlot == 1 && route.intid == 8300)
  #expect(route.state == .direct)
  let batch = try #require(fixture.recording.batches.first)
  #expect(mirrorField(batch.commands[0], 0, 7, 0) == 0x2a)

  // Reconciling an already coherent key publishes nothing more.
  let published = fixture.recording.batches.count
  let again = fixture.mirror.reconcile(
    translation: mirrorTranslation(intid: 8300, cpu: 1),
    physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator)
  #expect(again == .coherent)
  #expect(fixture.recording.batches.count == published)
}

@Test func mirrorKeepsSoftwareLaneExactWithoutDirectEvidence() throws {
  let fixture = try #require(mirrorFixture())
  var routes = fixture.routes
  var coordinator = GICv4DirectInjectionCoordinator(
    queue: MirrorQueue(recording: fixture.recording))
  let vpe = mirrorVpe(id: 5)

  // No translation, no assignment, no vPE and a negative slot are all
  // software-lane evidence: none may emit a physical command.
  let unassigned = fixture.mirror.reconcile(
    translation: mirrorTranslation(), physicalDevice: nil, physicalEvent: nil,
    vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator)
  let targetless = fixture.mirror.reconcile(
    translation: nil, physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator)
  let noVpe = fixture.mirror.reconcile(
    translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: nil, vpe: nil, routes: &routes, coordinator: &coordinator)
  let negativeSlot = fixture.mirror.reconcile(
    translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: -1, vpe: vpe, routes: &routes, coordinator: &coordinator)
  let unmapped = GICv4Vpe(id: 8, doorbell: 9008)
  let unmappedVpe = fixture.mirror.reconcile(
    translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: 4, vpe: unmapped, routes: &routes, coordinator: &coordinator)
  #expect(unassigned == .coherent)
  #expect(targetless == .coherent)
  #expect(noVpe == .coherent)
  #expect(negativeSlot == .coherent)
  #expect(unmappedVpe == .coherent)
  #expect(routes.routesInUse == 0 && fixture.recording.batches.isEmpty)

  // A machine without GICv4.1 capabilities never mirrors either.
  let incapable = try #require(mirrorFixture(capabilities: false))
  var incapableRoutes = incapable.routes
  var incapableCoordinator = GICv4DirectInjectionCoordinator(
    queue: MirrorQueue(recording: incapable.recording))
  let softwareOnly = incapable.mirror.reconcile(
    translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: 1, vpe: vpe, routes: &incapableRoutes, coordinator: &incapableCoordinator)
  #expect(softwareOnly == .coherent)
  #expect(incapableRoutes.routesInUse == 0 && incapable.recording.batches.isEmpty)
}

@Test func mirrorRetargetsWithVmoviAndRemapsChangedLpi() throws {
  let fixture = try #require(mirrorFixture())
  var routes = fixture.routes
  var coordinator = GICv4DirectInjectionCoordinator(
    queue: MirrorQueue(recording: fixture.recording))
  let first = mirrorVpe(id: 5)
  let second = mirrorVpe(id: 9)

  #expect(
    fixture.mirror.reconcile(
      translation: mirrorTranslation(intid: 8300, cpu: 1),
      physicalDevice: 0x60, physicalEvent: 2,
      vpeSlot: 1, vpe: first, routes: &routes, coordinator: &coordinator) == .coherent)

  // Same vLPI, different target vPE: one VMOVI transaction.
  #expect(
    fixture.mirror.reconcile(
      translation: mirrorTranslation(intid: 8300, cpu: 2),
      physicalDevice: 0x60, physicalEvent: 2,
      vpeSlot: 2, vpe: second, routes: &routes, coordinator: &coordinator) == .coherent)
  #expect(routes.route(device: 0x60, event: 2)?.vpeID == 9)
  #expect(routes.route(vpeSlot: 1, intid: 8300) == nil)
  #expect(routes.route(vpeSlot: 2, intid: 8300)?.device == 0x60)
  #expect(mirrorField(fixture.recording.batches[1].commands[0], 0, 7, 0) == 0x21)

  // A changed vLPI cannot be retargeted: the stale route is discarded and
  // the desired one mapped, in that order.
  #expect(
    fixture.mirror.reconcile(
      translation: mirrorTranslation(intid: 8400, cpu: 2),
      physicalDevice: 0x60, physicalEvent: 2,
      vpeSlot: 2, vpe: second, routes: &routes, coordinator: &coordinator) == .coherent)
  let route = try #require(routes.route(device: 0x60, event: 2))
  #expect(route.intid == 8400 && route.vpeID == 9)
  #expect(mirrorField(fixture.recording.batches[2].commands[0], 0, 7, 0) == 0x0f)
  #expect(mirrorField(fixture.recording.batches[3].commands[0], 0, 7, 0) == 0x2a)
  #expect(routes.routesInUse == 1)
}

@Test func mirrorDiscardsWhenSoftwareBecomesDesired() throws {
  let fixture = try #require(mirrorFixture())
  var routes = fixture.routes
  var coordinator = GICv4DirectInjectionCoordinator(
    queue: MirrorQueue(recording: fixture.recording))
  let vpe = mirrorVpe(id: 5)

  #expect(
    fixture.mirror.reconcile(
      translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
      vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator) == .coherent)
  #expect(routes.routesInUse == 1)

  // The translation going away ends direct delivery through one DISCARD.
  #expect(
    fixture.mirror.reconcile(
      translation: nil, physicalDevice: 0x60, physicalEvent: 2,
      vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator) == .coherent)
  #expect(routes.routesInUse == 0)
  #expect(mirrorField(fixture.recording.batches[1].commands[0], 0, 7, 0) == 0x0f)
}

@Test func mirrorCleanPublicationFailureIsRetriableInBothDirections() throws {
  let fixture = try #require(mirrorFixture())
  var routes = fixture.routes
  var coordinator = GICv4DirectInjectionCoordinator(
    queue: MirrorQueue(recording: fixture.recording))
  let vpe = mirrorVpe(id: 5)

  // A refused map publishes nothing: the software lane remains exact while
  // the desired direct lane is still owed.
  fixture.recording.publishResult = false
  let refused = fixture.mirror.reconcile(
    translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator)
  #expect(refused == .retryPending)
  #expect(routes.routesInUse == 0)

  fixture.recording.publishResult = true
  let converged = fixture.mirror.reconcile(
    translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator)
  #expect(converged == .coherent)
  #expect(routes.routesInUse == 1)

  // A refused discard leaves the physical route published; delivery stays
  // single-laned through hardware until the retried discard completes.
  fixture.recording.publishResult = false
  let stuck = fixture.mirror.reconcile(
    translation: nil, physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator)
  #expect(stuck == .retryPending)
  #expect(routes.route(device: 0x60, event: 2)?.state == .direct)

  fixture.recording.publishResult = true
  let released = fixture.mirror.reconcile(
    translation: nil, physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator)
  #expect(released == .coherent)
  #expect(routes.routesInUse == 0)
}

@Test func mirrorLostCompletionIsInconsistentAndUntouchable() throws {
  let fixture = try #require(mirrorFixture())
  var routes = fixture.routes
  var coordinator = GICv4DirectInjectionCoordinator(
    queue: MirrorQueue(recording: fixture.recording))
  let vpe = mirrorVpe(id: 5)

  fixture.recording.completionResult = false
  let uncertain = fixture.mirror.reconcile(
    translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator)
  #expect(uncertain == .inconsistent)
  #expect(routes.route(device: 0x60, event: 2)?.state == .quarantined)

  // Neither direct-wanted nor software-wanted reconciliation may touch a
  // key whose hardware state is unknowable.
  let directWanted = fixture.mirror.reconcile(
    translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator)
  let softwareWanted = fixture.mirror.reconcile(
    translation: nil, physicalDevice: 0x60, physicalEvent: 2,
    vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator)
  #expect(directWanted == .inconsistent)
  #expect(softwareWanted == .inconsistent)
  #expect(routes.quarantinedRoutes == 1)
}

private struct MirrorMemory: GICv4VpeConfigurationMemory {
  var writes: [(physical: UInt64, value: UInt8)] = []
  var result = true
  mutating func publishConfigurationByte(physical: UInt64, value: UInt8) -> Bool {
    if result { writes.append((physical, value)) }
    return result
  }
}

@Test func mirrorPublishesConfigurationBeforeAnyRouteExists() throws {
  let fixture = try #require(mirrorFixture())
  let table = try #require(GICv4VpeConfigurationTable(base: 0x2_0000, identifierBits: 16))
  var memory = MirrorMemory()
  let byte = VGicv3LpiConfigurationByte(0xa1)

  // Even without any direct route the vPE table mirror is maintained, so a
  // later-established route finds the current byte already in place.
  #expect(
    fixture.mirror.publishConfiguration(
      intid: 8300, configuration: byte, table: table, memory: &memory))
  #expect(memory.writes.count == 1)
  #expect(memory.writes[0].physical == 0x2_0000 + UInt64(8300 - 8192))
  #expect(memory.writes[0].value == byte.physicalValue)

  memory.result = false
  #expect(
    !fixture.mirror.publishConfiguration(
      intid: 8300, configuration: byte, table: table, memory: &memory))
}

@Test func mirrorDirectInvalidationFollowsRouteExistence() throws {
  let fixture = try #require(mirrorFixture())
  var routes = fixture.routes
  var coordinator = GICv4DirectInjectionCoordinator(
    queue: MirrorQueue(recording: fixture.recording))
  let vpe = mirrorVpe(id: 5)

  // Without a direct route the physical invalidation is a completed no-op.
  let published = fixture.recording.batches.count
  #expect(
    fixture.mirror.invalidateDirectRoute(
      vpeSlot: 1, intid: 8300, routes: &routes, coordinator: &coordinator))
  #expect(fixture.recording.batches.count == published)

  #expect(
    fixture.mirror.reconcile(
      translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
      vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator) == .coherent)
  let beforeInvalidate = fixture.recording.batches.count
  #expect(
    fixture.mirror.invalidateDirectRoute(
      vpeSlot: 1, intid: 8300, routes: &routes, coordinator: &coordinator))
  #expect(fixture.recording.batches.count == beforeInvalidate + 1)
  let invBatch = try #require(fixture.recording.batches.last)
  #expect(mirrorField(invBatch.commands[0], 0, 7, 0) == 0x0c)

  // A clean refusal means hardware may still cache the stale byte: the
  // virtual invalidation fails rather than manufacturing a sync point.
  fixture.recording.publishResult = false
  #expect(
    !fixture.mirror.invalidateDirectRoute(
      vpeSlot: 1, intid: 8300, routes: &routes, coordinator: &coordinator))
}

@Test func mirrorTeardownDiscardReleasesOnlyProvenKeys() throws {
  let fixture = try #require(mirrorFixture())
  var routes = fixture.routes
  var coordinator = GICv4DirectInjectionCoordinator(
    queue: MirrorQueue(recording: fixture.recording))
  let vpe = mirrorVpe(id: 5)

  // Teardown of a never-mirrored key is complete already.
  #expect(
    fixture.mirror.discardRouteAtTeardown(
      physicalDevice: 0x60, physicalEvent: 2, routes: &routes, coordinator: &coordinator))

  #expect(
    fixture.mirror.reconcile(
      translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
      vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator) == .coherent)
  #expect(
    fixture.mirror.discardRouteAtTeardown(
      physicalDevice: 0x60, physicalEvent: 2, routes: &routes, coordinator: &coordinator))
  #expect(routes.routesInUse == 0)

  // Lost completion evidence is not retriable teardown: the key stays
  // owned until the physical ITS reset boundary.
  #expect(
    fixture.mirror.reconcile(
      translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
      vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator) == .coherent)
  fixture.recording.completionResult = false
  #expect(
    !fixture.mirror.discardRouteAtTeardown(
      physicalDevice: 0x60, physicalEvent: 2, routes: &routes, coordinator: &coordinator))
  #expect(routes.route(device: 0x60, event: 2)?.state == .quarantined)
}

@Test func mirrorSynchronizePublishesByteBeforeOrderingReload() throws {
  let fixture = try #require(mirrorFixture())
  var routes = fixture.routes
  var coordinator = GICv4DirectInjectionCoordinator(
    queue: MirrorQueue(recording: fixture.recording))
  let vpe = mirrorVpe(id: 5)
  let table = try #require(GICv4VpeConfigurationTable(base: 0x2_0000, identifierBits: 16))
  var memory = MirrorMemory()
  let byte = VGicv3LpiConfigurationByte(0xa1)

  #expect(
    fixture.mirror.reconcile(
      translation: mirrorTranslation(), physicalDevice: 0x60, physicalEvent: 2,
      vpeSlot: 1, vpe: vpe, routes: &routes, coordinator: &coordinator) == .coherent)
  let batchesBefore = fixture.recording.batches.count

  #expect(
    fixture.mirror.synchronizeDirectRoute(
      intid: 8300, configuration: byte, table: table, memory: &memory, vpeSlot: 1,
      routes: &routes, coordinator: &coordinator))
  // The byte reached the vPE table before the physical INV was published:
  // reversing that order would reload the stale configuration the
  // invalidation exists to drop.
  #expect(memory.writes.count == 1)
  #expect(fixture.recording.batches.count == batchesBefore + 1)
  let invBatch = try #require(fixture.recording.batches.last)
  #expect(mirrorField(invBatch.commands[0], 0, 7, 0) == 0x0c)

  // A failed publication orders no reload at all.
  memory.result = false
  let beforeFailure = fixture.recording.batches.count
  #expect(
    !fixture.mirror.synchronizeDirectRoute(
      intid: 8300, configuration: byte, table: table, memory: &memory, vpeSlot: 1,
      routes: &routes, coordinator: &coordinator))
  #expect(fixture.recording.batches.count == beforeFailure)
}
