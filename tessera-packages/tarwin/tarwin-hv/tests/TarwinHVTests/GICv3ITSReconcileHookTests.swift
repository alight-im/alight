import Testing

@testable import TarwinHV

private struct ReconcileCommandMemory: VGicv3ITSCommandMemory, VGicv3LpiTableMemory {
  var commands: [UInt64: ItsCommand] = [:]
  var bytes: [UInt64: UInt8] = [:]

  mutating func readCommand(physical: UInt64) -> ItsCommand? {
    if let command = commands[physical] { return command }
    return [0x05, 0, 0, 0]  // SYNC targeting processor zero
  }

  mutating func readByte(physical: UInt64) -> UInt8? { bytes[physical] ?? 0 }
}

private typealias ReconcileLpiEnvironment = VGicv3LpiConfigurationTables<ReconcileCommandMemory>

private final class ReconcileScopes {
  var scopes: [VGicItsReconcileScope] = []
  var translationsAtCommit: [VGicItsTranslation?] = []
}

private func reconcileFixture()
  -> (
    VGicv3ITS, VGicv3ITSCommandQueue, ReconcileCommandMemory, ReconcileLpiEnvironment,
    ReconcileScopes
  )
{
  let memory = ReconcileCommandMemory()
  return (
    VGicv3ITS(cpuCount: 4, lpiLimit: 65536)!,
    VGicv3ITSCommandQueue(),
    memory,
    ReconcileLpiEnvironment(cpuCount: 4, memory: memory)!,
    ReconcileScopes()
  )
}

private func write(
  _ queue: inout VGicv3ITSCommandQueue, offset: UInt64, width: Int, value: UInt64,
  its: inout VGicv3ITS, memory: inout ReconcileCommandMemory,
  lpiConfiguration: inout ReconcileLpiEnvironment, scopes: ReconcileScopes
) -> Bool {
  queue.writeRegister(
    offset: offset, width: width, value: value,
    its: &its, memory: &memory, lpiConfiguration: &lpiConfiguration
  ) { table, scope in
    scopes.scopes.append(scope)
    if case .key(let device, let event) = scope {
      scopes.translationsAtCommit.append(table.translation(device: device, event: event))
    }
  }
}

private func enableReconcileQueue(
  _ queue: inout VGicv3ITSCommandQueue, its: inout VGicv3ITS,
  memory: inout ReconcileCommandMemory, lpiConfiguration: inout ReconcileLpiEnvironment,
  scopes: ReconcileScopes, base: UInt64 = 0x4_0000
) {
  #expect(
    write(
      &queue, offset: VGicv3ITSCommandQueue.commandBaseOffset, width: 8,
      value: UInt64(1) << 63 | base, its: &its, memory: &memory,
      lpiConfiguration: &lpiConfiguration, scopes: scopes))
  #expect(
    write(
      &queue, offset: VGicv3ITSCommandQueue.controlOffset, width: 4, value: 1,
      its: &its, memory: &memory, lpiConfiguration: &lpiConfiguration, scopes: scopes))
}

private func publish(
  _ queue: inout VGicv3ITSCommandQueue, bytes: UInt64,
  its: inout VGicv3ITS, memory: inout ReconcileCommandMemory,
  lpiConfiguration: inout ReconcileLpiEnvironment, scopes: ReconcileScopes
) {
  #expect(
    write(
      &queue, offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: bytes,
      its: &its, memory: &memory, lpiConfiguration: &lpiConfiguration, scopes: scopes))
}

@Test func reconcileHookReportsExactScopesAfterEachCommit() throws {
  var (table, queue, memory, lpiConfiguration, scopes) = reconcileFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = [0x08 | UInt64(3) << 32, 1, UInt64(1) << 63, 0]  // MAPD device 3
  memory.commands[base + 32] = [0x09, 0, UInt64(4) | 1 << 16 | UInt64(1) << 63, 0]  // MAPC
  memory.commands[base + 64] = [0x09, 0, UInt64(5) | 2 << 16 | UInt64(1) << 63, 0]  // MAPC
  memory.commands[base + 96] = [0x0a | UInt64(3) << 32, 1 | UInt64(8200) << 32, 4, 0]  // MAPTI
  memory.commands[base + 128] = [0x01 | UInt64(3) << 32, 1, 5, 0]  // MOVI to collection 5
  memory.commands[base + 160] = [0x0f | UInt64(3) << 32, 1, 0, 0]  // DISCARD
  enableReconcileQueue(
    &queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration,
    scopes: scopes, base: base)
  publish(
    &queue, bytes: 192, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration,
    scopes: scopes)

  #expect(!queue.stalled)
  #expect(
    scopes.scopes == [
      .device(3),
      .collection(4),
      .collection(5),
      .key(device: 3, event: 1),
      .key(device: 3, event: 1),
      .key(device: 3, event: 1),
    ])
  // The hook runs after the command's virtual commit: the MAPTI scope
  // already observes the installed translation, while the DISCARD scope
  // observes its removal.
  #expect(scopes.translationsAtCommit.count == 3)
  #expect(scopes.translationsAtCommit[0]?.intid == 8200)
  #expect(scopes.translationsAtCommit[1]?.collection == 5)
  #expect(scopes.translationsAtCommit[2] == nil)
}

@Test func reconcileHookIgnoresCommandsWithoutRoutingEffect() throws {
  var (table, queue, memory, lpiConfiguration, scopes) = reconcileFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = [0x08 | UInt64(3) << 32, 1, UInt64(1) << 63, 0]
  memory.commands[base + 32] = [0x09, 0, UInt64(4) | 1 << 16 | UInt64(1) << 63, 0]
  memory.commands[base + 64] = [0x0a | UInt64(3) << 32, 1 | UInt64(8200) << 32, 4, 0]
  memory.commands[base + 96] = [0x04 | UInt64(3) << 32, 1, 0, 0]  // CLEAR
  memory.commands[base + 128] = [0x03 | UInt64(3) << 32, 1, 0, 0]  // INT
  memory.commands[base + 160] = [0x05, 0, 1 << 16, 0]  // SYNC
  memory.commands[base + 192] = [0x0c | UInt64(3) << 32, 1, 0, 0]  // INV
  memory.commands[base + 224] = [0x0d, 0, 4, 0]  // INVALL
  enableReconcileQueue(
    &queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration,
    scopes: scopes, base: base)
  publish(
    &queue, bytes: 256, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration,
    scopes: scopes)

  #expect(!queue.stalled)
  // Only MAPD, MAPC and MAPTI have routing effect; cache synchronization
  // and edge commands pass silently.
  #expect(scopes.scopes == [.device(3), .collection(4), .key(device: 3, event: 1)])
}

@Test func reconcileHookReportsFailedMapdBecauseInvalidationIsArchitectural() throws {
  var (table, queue, memory, lpiConfiguration, scopes) = reconcileFixture()
  let base = UInt64(0x4_0000)
  // Device 2 owns a small table; device 1 then occupies the aligned second
  // half of the fixed pool. Remapping device 2 to a whole-pool table
  // destroys its existing translations and then fails allocation, because
  // no naturally aligned 4096-entry run remains.
  memory.commands[base] = [0x08 | UInt64(2) << 32, 0, UInt64(1) << 63, 0]  // 2 entries
  memory.commands[base + 32] = [0x09, 0, UInt64(4) | 1 << 16 | UInt64(1) << 63, 0]
  memory.commands[base + 64] = [0x0a | UInt64(2) << 32, 1 | UInt64(8200) << 32, 4, 0]
  memory.commands[base + 96] = [0x08 | UInt64(1) << 32, 10, UInt64(1) << 63, 0]  // 2048 entries
  memory.commands[base + 128] = [0x08 | UInt64(2) << 32, 11, UInt64(1) << 63, 0]  // 4096: fails
  enableReconcileQueue(
    &queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration,
    scopes: scopes, base: base)
  publish(
    &queue, bytes: 160, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration,
    scopes: scopes)

  // The failed replacement stalls the queue, but its invalidation of the
  // old table is architectural rather than rolled back: the hook must
  // still report the device scope exactly once for it, so physical
  // mirroring does not keep injecting translations the guest lost.
  #expect(queue.stalled)
  #expect(table.translation(device: 2, event: 1) == nil)
  #expect(
    scopes.scopes == [
      .device(2),
      .collection(4),
      .key(device: 2, event: 1),
      .device(1),
      .device(2),
    ])
}

@Test func reconcileHookReportsMovallRetargetEvidence() throws {
  var (table, queue, memory, lpiConfiguration, scopes) = reconcileFixture()
  let base = UInt64(0x4_0000)
  memory.commands[base] = [0x0e, 0, 1 << 16, 2 << 16]  // MOVALL cpu 1 to cpu 2
  enableReconcileQueue(
    &queue, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration,
    scopes: scopes, base: base)
  publish(
    &queue, bytes: 32, its: &table, memory: &memory, lpiConfiguration: &lpiConfiguration,
    scopes: scopes)

  #expect(!queue.stalled)
  #expect(scopes.scopes == [.retargeted(from: 1, to: 2)])
}

@Test func reconcileScopeClassificationMatchesWireOperands() {
  #expect(
    VGicv3ITS.reconcileScope(of: [0x0a | UInt64(7) << 32, 3 | UInt64(8300) << 32, 0, 0])
      == .key(device: 7, event: 3))
  #expect(VGicv3ITS.reconcileScope(of: [0x08 | UInt64(7) << 32, 0, 0, 0]) == .device(7))
  #expect(VGicv3ITS.reconcileScope(of: [0x09, 0, 9, 0]) == .collection(9))
  #expect(VGicv3ITS.reconcileScope(of: [0x01 | UInt64(7) << 32, 3, 0, 0]) == .key(device: 7, event: 3))
  #expect(VGicv3ITS.reconcileScope(of: [0x0f | UInt64(7) << 32, 3, 0, 0]) == .key(device: 7, event: 3))
  #expect(VGicv3ITS.reconcileScope(of: [0x0e, 0, 2 << 16, 3 << 16]) == .retargeted(from: 2, to: 3))
  #expect(VGicv3ITS.reconcileScope(of: [0x04 | UInt64(7) << 32, 3, 0, 0]) == nil)
  #expect(VGicv3ITS.reconcileScope(of: [0x03 | UInt64(7) << 32, 3, 0, 0]) == nil)
  #expect(VGicv3ITS.reconcileScope(of: [0x0c | UInt64(7) << 32, 3, 0, 0]) == nil)
  #expect(VGicv3ITS.reconcileScope(of: [0x0d, 0, 0, 0]) == nil)
  #expect(VGicv3ITS.reconcileScope(of: [0x05, 0, 0, 0]) == nil)
}
