import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private let v41ITS: UInt64 = 1 << 1 | 1 << 19 | 1 << 40
private let v41RD: UInt64 = 1 << 1 | 1 << 7

private func field(_ c: ItsCommand, _ word: Int, _ high: Int, _ low: Int) -> UInt64 {
  (c[word] >> UInt64(low)) & ((UInt64(1) << UInt64(high - low + 1)) &- 1)
}

private final class PhysicalITSRecording {
  var batches: [GICv4CommandBatch] = []
  var publishResult = true
  var completionResult = true
}

private struct PhysicalITSQueue: GICv4PhysicalCommandQueue {
  let recording: PhysicalITSRecording
  mutating func publish(_ batch: GICv4CommandBatch) -> Bool {
    guard recording.publishResult else { return false }
    recording.batches.append(batch)
    return true
  }
  mutating func waitForCompletion() -> Bool { recording.completionResult }
}

@Test func physicalItsCoordinatorSynchronizesMappingBeforeSoftwareState() throws {
  let recording = PhysicalITSRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: PhysicalITSQueue(recording: recording))
  var vpe = GICv4Vpe(id: 9, doorbell: 9000)
  let mapped = coordinator.mapVpe(
    &vpe, cpu: 2, redistributor: 0x20_0000, pendingTable: 0x40_0000,
    configurationTable: 0x60_0000, tableBits: 16, pendingTableZeroed: true)
  #expect(mapped)
  #expect(vpe.residency == .parked)
  let batch = try #require(recording.batches.first)
  #expect(batch.count == 2)
  #expect(field(batch.commands[0], 0, 7, 0) == 0x29)
  #expect(field(batch.commands[1], 0, 7, 0) == 0x25)
  // Once mapped, a second mapping is refused before touching the queue.
  let published = recording.batches.count
  let remapped = coordinator.mapVpe(
    &vpe, cpu: 2, redistributor: 0x20_0000, pendingTable: 0x40_0000,
    configurationTable: 0x60_0000, tableBits: 16, pendingTableZeroed: true)
  #expect(!remapped)
  #expect(recording.batches.count == published)
}


@Test func physicalItsRouteInvalidationUsesPhysicalInvAndVpeVsync() throws {
  let recording = PhysicalITSRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: PhysicalITSQueue(recording: recording))
  let vpe = GICv4Vpe(id: 6, doorbell: 9000)

  #expect(coordinator.invalidateRoute(device: 0xabcd, event: 5, vpe: vpe))
  let batch = try #require(recording.batches.first)
  #expect(batch.count == 2)
  #expect(field(batch.commands[0], 0, 7, 0) == 0x0c)
  #expect(field(batch.commands[0], 0, 63, 32) == 0xabcd)
  #expect(field(batch.commands[0], 1, 31, 0) == 5)
  // There is no distinct VINV opcode. The virtual completion evidence is the
  // ordinary physical INV followed by VSYNC naming the route's vPE.
  #expect(field(batch.commands[1], 0, 7, 0) == 0x25)
  #expect(field(batch.commands[1], 1, 47, 32) == 6)
}

@Test func physicalItsUnknownCompletionQuarantinesUntilExplicitRecovery() throws {
  let recording = PhysicalITSRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: PhysicalITSQueue(recording: recording))
  var vpe = GICv4Vpe(id: 3, doorbell: 9000)
  recording.completionResult = false
  let failedMap = coordinator.mapVpe(
    &vpe, cpu: 0, redistributor: 0, pendingTable: 0x20_0000,
    configurationTable: 0x40_0000, tableBits: 16, pendingTableZeroed: true)
  #expect(!failedMap)
  #expect(vpe.residency == .unmapped)
  #expect(coordinator.completionEvidenceLost)
  recording.completionResult = true
  let quarantinedRoute = coordinator.mapRoute(device: 1, event: 2, vpe: vpe, intid: 8192)
  #expect(!quarantinedRoute)
  let prematureRecovery = coordinator.recoverAfterQueueReset(vPEsQuiesced: false)
  #expect(!prematureRecovery)
  #expect(coordinator.completionEvidenceLost)
  let recovered = coordinator.recoverAfterQueueReset(vPEsQuiesced: true)
  #expect(recovered)
  let recoveredMap = coordinator.mapVpe(
    &vpe, cpu: 0, redistributor: 0, pendingTable: 0x20_0000,
    configurationTable: 0x40_0000, tableBits: 16, pendingTableZeroed: true)
  #expect(recoveredMap)
}

@Test func physicalItsPublicationFailureDoesNotLatchUnknownHardwareState() throws {
  let recording = PhysicalITSRecording()
  recording.publishResult = false
  var coordinator = GICv4DirectInjectionCoordinator(queue: PhysicalITSQueue(recording: recording))
  var vpe = GICv4Vpe(id: 4, doorbell: 9000)
  let unpublished = coordinator.mapVpe(
    &vpe, cpu: 0, redistributor: 0, pendingTable: 0x20_0000,
    configurationTable: 0x40_0000, tableBits: 16, pendingTableZeroed: true)
  #expect(!unpublished)
  #expect(!coordinator.completionEvidenceLost)
  recording.publishResult = true
  let published = coordinator.mapVpe(
    &vpe, cpu: 0, redistributor: 0, pendingTable: 0x20_0000,
    configurationTable: 0x40_0000, tableBits: 16, pendingTableZeroed: true)
  #expect(published)
}

@Test func physicalItsMovePublicationMatchesRunPathLoadClosure() throws {
  let recording = PhysicalITSRecording()
  var coordinator = GICv4DirectInjectionCoordinator(queue: PhysicalITSQueue(recording: recording))
  var vpe = GICv4Vpe(id: 12, doorbell: 9000)
  let mappedVpe = vpe.mapped(cpu: 0)
  #expect(mappedVpe)
  let loaded = vpe.load(
    cpu: 1, redistributor: 0x2_0000, itsList: 1, group0: false, group1: true
  ) { command in
    coordinator.synchronizeVpeMove(command, vpeID: 12, doorbell: 9000)
  }
  let pendingBase = try #require(loaded)
  #expect(pendingBase & UInt64(12) == 12)
  #expect(vpe.residency == .resident(cpu: 1))
  #expect(recording.batches.count == 1)
  let batch = recording.batches[0]
  #expect(batch.count == 2)
  #expect(field(batch.commands[0], 0, 7, 0) == 0x22)
  #expect(field(batch.commands[0], 1, 47, 32) == 12)
  #expect(field(batch.commands[1], 0, 7, 0) == 0x25)

  // A corrupted closure command is not a migration of this vPE and must not
  // reach the physical queue under the migration transaction's authority.
  var corrupted = batch.commands[0]
  corrupted[3] = 9001
  let accepted = coordinator.synchronizeVpeMove(corrupted, vpeID: 12, doorbell: 9000)
  #expect(!accepted)
  #expect(recording.batches.count == 1)

  // The coordinator's load convenience uses that same checked primitive for
  // a later migration, with the vPE's own doorbell rather than a caller copy.
  let quiet = vpe.put(readback: 12)
  #expect(quiet == false)
  let convenienceLoad = coordinator.loadVpe(
    &vpe, cpu: 2, redistributor: 0x4_0000, itsList: 1, group0: false, group1: true)
  let convenienceBase = try #require(convenienceLoad)
  #expect(convenienceBase & 0xffff == 12)
  #expect(vpe.residency == .resident(cpu: 2))
  #expect(recording.batches.count == 2)
  let migration = recording.batches[1]
  #expect(field(migration.commands[0], 0, 7, 0) == 0x22)
  #expect(field(migration.commands[0], 2, 51, 16) == 4)
  #expect(field(migration.commands[0], 3, 31, 0) == 9000)
  #expect(field(migration.commands[1], 0, 7, 0) == 0x25)
}

@Test func directInjectionIsOfferedOnlyOnGICv41() {
  #expect(GICv4Capabilities(itsTyper: v41ITS, redistributorTyper: v41RD, vpeBits: 16) != nil)
  // A processor-number-target ITS cannot consume these physical-redistributor
  // command encodings; without PTA the capability must fail closed.
  #expect(GICv4Capabilities(itsTyper: v41ITS & ~(1 << 19), redistributorTyper: v41RD, vpeBits: 16) == nil)
  // GICv3 only, GICv4.0 (no VMAPP form / no RVPEID), and a mixed machine
  // whose redistributors do not all support it.
  #expect(GICv4Capabilities(itsTyper: 1, redistributorTyper: 0, vpeBits: 16) == nil)
  #expect(GICv4Capabilities(itsTyper: 1 << 1, redistributorTyper: 1 << 1, vpeBits: 16) == nil)
  #expect(GICv4Capabilities(itsTyper: v41ITS, redistributorTyper: 1 << 1, vpeBits: 16) == nil)
  #expect(GICv4Capabilities(itsTyper: 1 << 40, redistributorTyper: v41RD, vpeBits: 16) == nil)
  #expect(GICv4Capabilities(itsTyper: v41ITS, redistributorTyper: v41RD, vpeBits: 0) == nil)
  let sgi = GICv4Capabilities(itsTyper: v41ITS, redistributorTyper: v41RD | 1 << 26, vpeBits: 8)
  #expect(sgi?.directSGI == true && sgi?.vpeLimit == 256)
  // RVPEID is itself architectural evidence of the virtual-LPI direct
  // invalidation lane; CTLR.IR, which this discovery input does not carry,
  // covers only physical LPIs and must not be conflated with it.
  #expect(sgi?.directLpiInvalidation == true)
}

@Test func vpeIdentifiersAreUniqueBoundedAndReusable() throws {
  let caps = try #require(
    GICv4Capabilities(itsTyper: v41ITS, redistributorTyper: v41RD, vpeBits: 7))
  var ids = GICv4VpeIDs(capabilities: caps)
  var seen = Set<UInt16>()
  while let id = ids.allocate() {
    #expect(seen.insert(id).inserted && UInt32(id) < caps.vpeLimit)
  }
  #expect(seen.count == Int(caps.vpeLimit) && ids.inUse == caps.vpeLimit)
  let released = ids.release(77)
  let twice = ids.release(77)
  let reused = ids.allocate()
  let outOfRange = ids.release(200)
  #expect(released && !twice && reused == 77 && !outOfRange)
}

@Test func commandsCarryTheirOperandsInTheArchitecturalFields() throws {
  let map = try #require(
    GICv4Command.mapVpe(
      vpe: 0x1234, redistributor: 0x8_0000, pendingTable: 0x4_5000_0000,
      configurationTable: 0x4_6000_0000, tableBits: 16, doorbell: 9000, pendingTableZeroed: true))
  #expect(field(map, 0, 7, 0) == 0x29 && field(map, 0, 51, 16) == 0x4_6000_0000 >> 16)
  #expect(field(map, 0, 8, 8) == 1 && field(map, 0, 9, 9) == 1)
  #expect(field(map, 1, 47, 32) == 0x1234 && field(map, 1, 31, 0) == 9000)
  #expect(field(map, 2, 63, 63) == 1 && field(map, 2, 51, 16) == 0x8)
  #expect(field(map, 3, 51, 16) == 0x4_5000_0000 >> 16 && field(map, 3, 4, 0) == 15)
  // Misaligned tables, an SPI as doorbell and an INTID space with no LPIs.
  #expect(
    GICv4Command.mapVpe(
      vpe: 1, redistributor: 0, pendingTable: 0x1000, configurationTable: 0, tableBits: 16,
      doorbell: 9000, pendingTableZeroed: true) == nil)
  #expect(
    GICv4Command.mapVpe(
      vpe: 1, redistributor: 0, pendingTable: 0, configurationTable: 0, tableBits: 16,
      doorbell: 100, pendingTableZeroed: true) == nil)
  #expect(
    GICv4Command.mapVpe(
      vpe: 1, redistributor: 0, pendingTable: 0, configurationTable: 0, tableBits: 13,
      doorbell: 9000, pendingTableZeroed: true) == nil)

  let unmap = GICv4Command.unmapVpe(vpe: 7, last: true)
  #expect(field(unmap, 2, 63, 63) == 0 && field(unmap, 1, 47, 32) == 7)
  #expect(field(unmap, 0, 8, 8) == 1)
  #expect(field(GICv4Command.unmapVpe(vpe: 7, last: false), 0, 8, 8) == 0)

  let route = try #require(
    GICv4Command.mapInterrupt(device: 0xabcd, event: 5, vpe: 9, intid: 8200))
  #expect(field(route, 0, 7, 0) == 0x2a && field(route, 0, 63, 32) == 0xabcd)
  #expect(field(route, 1, 31, 0) == 5 && field(route, 1, 47, 32) == 9)
  #expect(field(route, 2, 31, 0) == 8200 && field(route, 2, 63, 32) == 1023)
  #expect(GICv4Command.mapInterrupt(device: 1, event: 1, vpe: 1, intid: 100) == nil)
  #expect(GICv4Command.mapInterrupt(device: 1, event: 1, vpe: 1, intid: 0x0100_0000) == nil)

  let move = GICv4Command.moveInterrupt(device: 3, event: 4, vpe: 2)
  #expect(field(move, 0, 7, 0) == 0x21 && field(move, 1, 47, 32) == 2)
  // The operand is the v4.1 no-doorbell selector, and bit zero marks that
  // doorbell field present. Clearing the valid bit would encode a different
  // command rather than "no doorbell".
  #expect(field(move, 2, 0, 0) == 1 && field(move, 2, 63, 32) == 1023)

  let vmovp = try #require(
    GICv4Command.moveVpe(vpe: 6, redistributor: 0x30_0000, sequence: 3, itsList: 1, doorbell: 8500))
  #expect(field(vmovp, 0, 7, 0) == 0x22 && field(vmovp, 0, 47, 32) == 3)
  #expect(field(vmovp, 1, 15, 0) == 1 && field(vmovp, 1, 47, 32) == 6)
  #expect(field(vmovp, 2, 51, 16) == 0x30 && field(vmovp, 2, 63, 63) == 1)
  #expect(field(vmovp, 3, 31, 0) == 8500)

  #expect(field(GICv4Command.sync(vpe: 5), 1, 47, 32) == 5)
  #expect(field(GICv4Command.invalidateAll(vpe: 5), 0, 7, 0) == 0x2d)
  let routeInvalidate = GICv4Command.invalidateInterrupt(device: 0xabcd, event: 5)
  #expect(field(routeInvalidate, 0, 7, 0) == 0x0c)
  #expect(field(routeInvalidate, 0, 63, 32) == 0xabcd)
  #expect(field(routeInvalidate, 1, 31, 0) == 5)
  #expect(routeInvalidate[2] == 0 && routeInvalidate[3] == 0)
  let inv = try #require(GICv4Command.invalidateRegister(vpe: 5, intid: 8300))
  #expect(inv >> 63 == 1 && (inv >> 32) & 0xffff == 5 && inv & 0xffff_ffff == 8300)
  #expect(GICv4Command.invalidateRegister(vpe: 5, intid: 100) == nil)
  #expect(GICv4Command.invalidateRegister(vpe: 5, intid: 0x0100_0000) == nil)
}

@Test func vpeIsResidentOnlyWhileItsVcpuRunsAndMovesWithItsThread() throws {
  var vpe = GICv4Vpe(id: 42, doorbell: 9001)
  var moves: [ItsCommand] = []
  let record: (ItsCommand) -> Bool = { moves.append($0); return true }
  // Not mapped: nothing to make resident.
  let early = vpe.load(
    cpu: 0, redistributor: 0, itsList: 1, group0: false, group1: true, move: record)
  #expect(early == nil)
  let mapped = vpe.mapped(cpu: 0)
  let mappedTwice = vpe.mapped(cpu: 0)
  #expect(mapped && !mappedTwice)

  let firstLoad = vpe.load(
    cpu: 0, redistributor: 0, itsList: 1, group0: false, group1: true, move: record)
  let first = try #require(firstLoad)
  #expect(first >> 63 == 1 && first & 0xffff == 42 && first & (1 << 58) != 0)
  #expect(first & (1 << 59) == 0 && moves.isEmpty)
  // Already resident: a second load is refused rather than double-scheduled.
  let second = vpe.load(
    cpu: 0, redistributor: 0, itsList: 1, group0: false, group1: true, move: record)
  #expect(second == nil)

  // Leaving: the redistributor is still parsing the pending table.
  let dirty = vpe.put(readback: (UInt64(1) << 60) | 42)
  #expect(dirty == nil && vpe.residency == .resident(cpu: 0))
  let wrongVpe = vpe.put(readback: 43)
  #expect(wrongVpe == nil && vpe.residency == .resident(cpu: 0))
  let stillValid = vpe.put(readback: (UInt64(1) << 63) | 42)
  #expect(stillValid == nil && vpe.residency == .resident(cpu: 0))
  let quiet = vpe.put(readback: 42)
  #expect(quiet == false && vpe.residency == .parked)

  // The thread migrated: the vPE follows before it becomes resident.
  let moved = vpe.load(
    cpu: 1, redistributor: 0x2_0000, itsList: 1, group0: false, group1: true, move: record)
  let onOne = try #require(moved)
  #expect(onOne >> 63 == 1 && moves.count == 1 && vpe.cpu == 1)
  #expect(field(moves[0], 2, 51, 16) == 2 && field(moves[0], 1, 47, 32) == 42)

  // Pending vLPIs at exit keep a blocking vCPU awake.
  let pending = vpe.put(readback: (UInt64(1) << 61) | 42)
  #expect(pending == true && vpe.pendingWhileParked)

  // A failed move leaves the vPE parked on its old CPU.
  let failed = vpe.load(
    cpu: 2, redistributor: 0x4_0000, itsList: 1, group0: false, group1: true,
    move: { _ in false })
  #expect(failed == nil && vpe.cpu == 1 && vpe.residency == .parked)
  let unmapped = vpe.unmapped()
  #expect(unmapped && vpe.residency == .unmapped)
}

@Test func doorbellWakesOnlyAParkedVpe() throws {
  var vpe = GICv4Vpe(id: 1, doorbell: 9000)
  let unmappedBell = vpe.doorbellFired()
  _ = vpe.mapped(cpu: 0)
  let parkedBell = vpe.doorbellFired()
  #expect(!unmappedBell && parkedBell && vpe.pendingWhileParked)
  _ = vpe.load(cpu: 0, redistributor: 0, itsList: 1, group0: false, group1: true) { _ in true }
  let residentBell = vpe.doorbellFired()
  #expect(!residentBell && !vpe.pendingWhileParked)
  // Only a blocking vCPU asks for the doorbell; a runnable vPE is parked in
  // the architecture's pending-last/no-doorbell state rather than zero.
  #expect(GICv4Vpe.nonResidentValue(requestDoorbell: true) == UInt64(1) << 62)
  #expect(GICv4Vpe.nonResidentValue(requestDoorbell: false) == UInt64(1) << 61)

  // Live parking is a read-modify-write transition preserving the resident
  // vPE and group fields, never a control-only word that forgets them.
  let resident = UInt64(1) << 63 | UInt64(1) << 59 | UInt64(1) << 58 | 7
  let blockedPark = try #require(GICv4Vpe.putTransition(currentReadback: resident, blocking: true))
  #expect(blockedPark == UInt64(1) << 62 | UInt64(1) << 59 | UInt64(1) << 58 | 7)
  let preemptedPark = try #require(
    GICv4Vpe.putTransition(currentReadback: resident | UInt64(1) << 62, blocking: false))
  #expect(preemptedPark == UInt64(1) << 61 | UInt64(1) << 59 | UInt64(1) << 58 | 7)
  #expect(GICv4Vpe.putTransition(currentReadback: resident | UInt64(1) << 60, blocking: true) == nil)
  #expect(GICv4Vpe.putTransition(currentReadback: 7, blocking: true) == nil)
}

@Test func routeFallsBackToSoftwareWheneverHardwareCannotInject() throws {
  let caps = GICv4Capabilities(itsTyper: v41ITS, redistributorTyper: v41RD, vpeBits: 16)
  var its = try #require(VGicv3ITS(cpuCount: 2, lpiLimit: 8192 + 64))
  let device = its.mapDevice(1, eventBits: 4)
  let collection = its.mapCollection(0, cpu: 1)
  let interrupt = its.mapInterrupt(device: 1, event: 2, collection: 0, intid: 8200)
  #expect(device && collection && interrupt)
  let t = try #require(its.translation(device: 1, event: 2))
  func route(_ c: GICv4Capabilities?, assigned: Bool = true, vpe: Bool = true, bits: UInt8 = 16)
    -> GICv4Route
  {
    gicv4Route(
      capabilities: c, assignedDevice: assigned, vpeMapped: vpe, translation: t, tableBits: bits)
  }
  #expect(route(caps) == .direct)
  #expect(route(nil) == .software)  // GICv3 or GICv4.0 hardware
  #expect(route(caps, assigned: false) == .software)  // VMM-emulated device
  #expect(route(caps, vpe: false) == .software)
  #expect(route(caps, bits: 13) == .software)  // INTID outside the vPE tables

  let widestUsable = VGicItsTranslation(
    device: 1, event: 3, collection: 0, intid: 0x00ff_ffff, cpu: 1, priority: 0x80)
  let beyondArchitectural = VGicItsTranslation(
    device: 1, event: 4, collection: 0, intid: 0x0100_0000, cpu: 1, priority: 0x80)
  #expect(
    gicv4Route(
      capabilities: caps, assignedDevice: true, vpeMapped: true,
      translation: widestUsable, tableBits: 32) == .direct)
  #expect(
    gicv4Route(
      capabilities: caps, assignedDevice: true, vpeMapped: true,
      translation: beyondArchitectural, tableBits: 32) == .software)
}

/// vPE scheduling is on every guest entry and exit: its cost must not depend
/// on how many vPEs exist or how many entries came before.
@Test func vpeSchedulingAndIdentifierCostDoesNotGrowAtScale() throws {
  func now() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }
  let caps = try #require(
    GICv4Capabilities(itsTyper: v41ITS, redistributorTyper: v41RD, vpeBits: 16))
  var ids = GICv4VpeIDs(capabilities: caps)
  // A nearly full identifier space: 60,000 vPEs live.
  for _ in 0..<60_000 { _ = ids.allocate() }
  let own = ids.allocate()
  var vpe = GICv4Vpe(id: try #require(own), doorbell: 9000)
  _ = vpe.mapped(cpu: 0)
  var times: [UInt64] = []
  var entries = 0
  let batch = 20_000
  for round in 0..<10 {
    let start = now()
    for i in 0..<batch {
      let cpu = UInt32((round * batch + i) / 64 & 7)
      if vpe.load(
        cpu: cpu, redistributor: UInt64(cpu) << 17, itsList: 1, group0: false, group1: true,
        move: { _ in true }) != nil
      { entries += 1 }
      _ = vpe.put(readback: 0)
      if let id = ids.allocate() { _ = ids.release(id) }
    }
    times.append(now() - start)
  }
  print("gicv4 vPE batch times (ns per \(batch)): \(times)")
  #expect(entries == 10 * batch && ids.inUse == 60_001)
  let early = times[..<5].sorted()[2]
  let late = times[5...].sorted()[2]
  #expect(late <= max(early * 2, 2_000_000))
}
