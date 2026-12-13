import Testing

@testable import TarwinHV

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

// §23.4 end-to-end composition evidence: a machine that owns a virtual ITS
// command queue, the reconciliation hook, the mirror policy, the physical
// route table and a recording physical command ring. The wiring inside
// `ComposedMachine.reconcile` is the exact shape a kernel composition uses;
// the tests prove interrupt-lane coherence rather than restating it.

private final class ComposedRouteStorage {
  let buffer: UnsafeMutableRawBufferPointer
  init?(byteCount: Int) {
    guard byteCount > 0 else { return nil }
    buffer = UnsafeMutableRawBufferPointer.allocate(
      byteCount: byteCount, alignment: max(16, GICv4DirectRoutes.storageAlignment))
  }
  deinit { buffer.deallocate() }
}

private struct ComposedCommandMemory: VGicv3ITSCommandMemory, VGicv3LpiTableMemory {
  var commands: [UInt64: ItsCommand] = [:]
  mutating func readCommand(physical: UInt64) -> ItsCommand? {
    commands[physical] ?? [0x05, 0, 0, 0]
  }
  mutating func readByte(physical: UInt64) -> UInt8? { 0 }
}

private final class ComposedQueueRecording {
  var batches: [GICv4CommandBatch] = []
  var publishResult = true
  var completionResult = true
}

private struct ComposedQueue: GICv4PhysicalCommandQueue {
  let recording: ComposedQueueRecording
  mutating func publish(_ batch: GICv4CommandBatch) -> Bool {
    guard recording.publishResult else { return false }
    recording.batches.append(batch)
    return true
  }
  mutating func waitForCompletion() -> Bool { recording.completionResult }
}

private let composedV41ITS: UInt64 = 1 << 1 | 1 << 19 | 1 << 40
private let composedV41RD: UInt64 = 1 << 1 | 1 << 7

private final class ComposedScopeBox {
  var scopes: [VGicItsReconcileScope] = []
}

private struct ComposedMachine {
  var its: VGicv3ITS
  var queue: VGicv3ITSCommandQueue
  var memory: ComposedCommandMemory
  var lpiConfiguration: VGicv3LpiConfigurationTables<ComposedCommandMemory>
  var routes: GICv4DirectRoutes
  let storage: ComposedRouteStorage
  let recording: ComposedQueueRecording
  var mirror: GICv4RouteMirror
  var coordinator: GICv4DirectInjectionCoordinator<ComposedQueue>
  /// vCPU index to machine slot and vPE identity. Every vCPU of this
  /// fixture owns a mapped vPE.
  var vpes: [Int: (slot: Int, vpe: GICv4Vpe)]
  /// The assignment binding: virtual device 3 is the assigned physical
  /// device 0x60 with an identity event mapping; everything else is
  /// unassigned composition-owned emulation.
  let assignedDevice: UInt32 = 3
  let physicalDevice: UInt32 = 0x60

  /// The composition's reconcile driver, fed by the queue's hook at every
  /// routing-changing commit. Key scopes reconcile exactly their key;
  /// device scopes iterate the device's whole assigned event namespace
  /// because an unmapped device leaves no translations to enumerate;
  /// collection and retarget evidence iterates the fixed translation pool.
  mutating func reconcile(scope: VGicItsReconcileScope) {
    switch scope {
    case .key(let device, let event):
      reconcileKey(device: device, event: event)
    case .device(let device):
      guard device == assignedDevice else { return }
      // The fixture grants assigned devices an eight-bit event namespace.
      for event in UInt32(0)..<256 { reconcileKey(device: device, event: event) }
    case .collection, .retargeted:
      var keys: [(UInt32, UInt32)] = []
      for cpu in 0..<its.cpuCount {
        its.forEachTranslation(cpu: cpu) { translation in
          if translation.device == assignedDevice {
            keys.append((translation.device, translation.event))
          }
        }
      }
      for (device, event) in keys { reconcileKey(device: device, event: event) }
    }
  }

  private mutating func reconcileKey(device: UInt32, event: UInt32) {
    let translation = its.translation(device: device, event: event)
    let bound = device == assignedDevice ? (physicalDevice, event) : nil
    let target = translation.flatMap { vpes[$0.cpu] }
    _ = mirror.reconcile(
      translation: translation,
      physicalDevice: bound?.0, physicalEvent: bound?.1,
      vpeSlot: target?.slot, vpe: target?.vpe,
      routes: &routes, coordinator: &coordinator)
  }

  mutating func writeRegister(offset: UInt64, width: Int, value: UInt64) -> Bool {
    let box = ComposedScopeBox()
    let result = queue.writeRegister(
      offset: offset, width: width, value: value,
      its: &its, memory: &memory, lpiConfiguration: &lpiConfiguration
    ) { _, scope in
      box.scopes.append(scope)
    }
    for scope in box.scopes { reconcile(scope: scope) }
    return result
  }
}

private func composedMachine() -> ComposedMachine? {
  guard let bytes = GICv4DirectRoutes.storageBytes(capacity: 16),
    let storage = ComposedRouteStorage(byteCount: bytes),
    let routes = GICv4DirectRoutes(storage: storage.buffer, capacity: 16),
    let its = VGicv3ITS(cpuCount: 2, lpiLimit: 65536)
  else { return nil }
  let memory = ComposedCommandMemory()
  guard let lpiConfiguration = VGicv3LpiConfigurationTables(cpuCount: 2, memory: memory),
    let capabilities = GICv4Capabilities(
      itsTyper: composedV41ITS, redistributorTyper: composedV41RD, vpeBits: 16),
    let mirror = GICv4RouteMirror(capabilities: capabilities, tableBits: 16)
  else { return nil }
  func vpe(_ id: UInt16) -> GICv4Vpe {
    var vpe = GICv4Vpe(id: id, doorbell: 9100 + UInt32(id))
    _ = vpe.mapped(cpu: UInt32(id))
    return vpe
  }
  let recording = ComposedQueueRecording()
  return ComposedMachine(
    its: its, queue: VGicv3ITSCommandQueue(), memory: memory,
    lpiConfiguration: lpiConfiguration, routes: routes, storage: storage,
    recording: recording, mirror: mirror,
    coordinator: GICv4DirectInjectionCoordinator(queue: ComposedQueue(recording: recording)),
    vpes: [0: (slot: 0, vpe: vpe(1)), 1: (slot: 1, vpe: vpe(2))])
}

private func composedEnable(_ machine: inout ComposedMachine, base: UInt64 = 0x4_0000) {
  #expect(
    machine.writeRegister(
      offset: VGicv3ITSCommandQueue.commandBaseOffset, width: 8,
      value: UInt64(1) << 63 | base))
  #expect(machine.writeRegister(offset: VGicv3ITSCommandQueue.controlOffset, width: 4, value: 1))
}

private func composedOpcode(_ batch: GICv4CommandBatch?) -> UInt64? {
  guard let batch, batch.count != 0 else { return nil }
  return batch.commands[0][0] & 0xff
}

@Test func composedMirrorRoutesAssignedInterruptsDirectlyEndToEnd() throws {
  var machine = try #require(composedMachine())
  let base = UInt64(0x4_0000)
  machine.memory.commands[base] = [0x08 | UInt64(3) << 32, 1, UInt64(1) << 63, 0]
  machine.memory.commands[base + 32] = [0x09, 0, UInt64(4) | 1 << 16 | UInt64(1) << 63, 0]
  machine.memory.commands[base + 64] = [0x0a | UInt64(3) << 32, 1 | UInt64(8200) << 32, 4, 0]
  composedEnable(&machine, base: base)
  _ = machine.writeRegister(offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 96)

  // The guest's MAPTI of the assigned device's event reaches the physical
  // ITS as a VMAPTI before the queue write completes.
  #expect(machine.queue.commandReaderValue == 96 && !machine.queue.stalled)
  #expect(machine.routes.route(device: 0x60, event: 1)?.intid == 8200)
  #expect(machine.routes.route(device: 0x60, event: 1)?.state == .direct)
  #expect(composedOpcode(machine.recording.batches.last) == 0x2a)

  // The guest's DISCARD ends hardware injection through one physical
  // DISCARD; no ownership remains as machine history.
  machine.memory.commands[base + 96] = [0x0f | UInt64(3) << 32, 1, 0, 0]
  let published = machine.recording.batches.count
  _ = machine.writeRegister(offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 128)
  #expect(machine.routes.route(device: 0x60, event: 1) == nil)
  #expect(machine.recording.batches.count == published + 1)
  #expect(composedOpcode(machine.recording.batches.last) == 0x0f)
}

@Test func composedMirrorLeavesUnassignedDevicesInSoftware() throws {
  var machine = try #require(composedMachine())
  let base = UInt64(0x4_0000)
  // Device 2 is composition-emulated, never assigned: its identical
  // programming must not consume any physical command.
  machine.memory.commands[base] = [0x08 | UInt64(2) << 32, 1, UInt64(1) << 63, 0]
  machine.memory.commands[base + 32] = [0x09, 0, UInt64(4) | 1 << 16 | UInt64(1) << 63, 0]
  machine.memory.commands[base + 64] = [0x0a | UInt64(2) << 32, 1 | UInt64(8200) << 32, 4, 0]
  composedEnable(&machine, base: base)
  _ = machine.writeRegister(offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 96)

  #expect(!machine.queue.stalled)
  #expect(machine.its.translation(device: 2, event: 1)?.intid == 8200)
  #expect(machine.routes.routesInUse == 0 && machine.recording.batches.isEmpty)
}

@Test func composedMirrorRetargetsPhysicalRouteWithGuestCollectionMove() throws {
  var machine = try #require(composedMachine())
  let base = UInt64(0x4_0000)
  machine.memory.commands[base] = [0x08 | UInt64(3) << 32, 1, UInt64(1) << 63, 0]
  machine.memory.commands[base + 32] = [0x09, 0, UInt64(4) | 0 << 16 | UInt64(1) << 63, 0]
  machine.memory.commands[base + 64] = [0x09, 0, UInt64(5) | 1 << 16 | UInt64(1) << 63, 0]
  machine.memory.commands[base + 96] = [0x0a | UInt64(3) << 32, 1 | UInt64(8200) << 32, 4, 0]
  machine.memory.commands[base + 128] = [0x01 | UInt64(3) << 32, 1, 5, 0]  // MOVI to coll 5
  composedEnable(&machine, base: base)
  _ = machine.writeRegister(offset: VGicv3ITSCommandQueue.commandWriterOffset, width: 4, value: 160)

  #expect(!machine.queue.stalled)
  // The guest's retarget becomes exactly one VMOVI: the physical route now
  // targets the second vCPU's vPE with the same vLPI.
  let route = try #require(machine.routes.route(device: 0x60, event: 1))
  #expect(route.vpeID == 2 && route.intid == 8200)
  #expect(composedOpcode(machine.recording.batches.last) == 0x21)
  #expect(machine.routes.route(vpeSlot: 1, intid: 8200)?.device == 0x60)
}
