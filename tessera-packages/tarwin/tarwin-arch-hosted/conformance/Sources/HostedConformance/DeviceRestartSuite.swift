import TarwinBlock
import TarwinBlockWire
import TarwinDevice
import TarwinDeviceKernel
import TarwinDeviceRestartPaths
import TarwinIPC
import TarwinIoCompletion
import TarwinNet
import TarwinNetWire

// `device.restart-under-load`: transparent driver restart carried through
// the production restart coordinator, restart table and data-path adapter,
// with real block and network queues holding work across the failure. The
// case runs on a hosted virtual CPU so the kernel locking and preemption
// boundaries are the machine's; the queues and restart records are the same
// pinned-storage compositions a linked kernel uses. Hosted evidence remains
// development evidence under HS-017.

/// Storage that lives as long as one restart rig, in the shape of the
/// kernel's pinned slabs. The conformance process is the composition here:
/// it allocates once, hands the memory to the production tables and queues,
/// and releases it only after they are gone.
private final class HostedRestartArena {
  private var frees: [() -> Void] = []

  func slab<T: ~Copyable>(
    _ type: T.Type, _ count: Int, _ make: () -> T
  ) -> UnsafeMutableBufferPointer<T> {
    let buffer = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
    for index in buffer.indices {
      buffer.baseAddress!.advanced(by: index).initialize(to: make())
    }
    frees.append { buffer.deallocate() }
    return buffer
  }

  func raw(_ count: Int) -> UnsafeMutableBufferPointer<Int> {
    let buffer = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
    buffer.initialize(repeating: 0)
    frees.append { buffer.deallocate() }
    return buffer
  }

  func ring(producer: Bool) -> RingEndpoint {
    let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096 + 8192, alignment: 4096)
    frees.append { memory.deallocate() }
    return IoRingMapping(initializing: memory, count: 64, stride: 64)!.endpoint(
      completion: false, producer: producer)!
  }

  func one<T: ~Copyable>(_ value: consuming T) -> UnsafeMutablePointer<T> {
    let pointer = UnsafeMutablePointer<T>.allocate(capacity: 1)
    pointer.initialize(to: value)
    frees.append { pointer.deallocate() }
    return pointer
  }

  deinit {
    for free in frees.reversed() { free() }
  }
}

/// The block layer, network stack and stream owner of this composition:
/// real production queues found by the name their path was attached with.
/// Its events are the machine-owner evidence the restart adapter itself
/// cannot fabricate.
private final class HostedRestartMachine: DeviceDataPathMachine {
  var clock: UInt64 = 0
  var block: [UInt64: UnsafeMutablePointer<PortBlockQueue>] = [:]
  var interfaces: [UInt64: UnsafeMutablePointer<InterfaceRegistration>] = [:]
  var transmit: [UInt64: UnsafeMutablePointer<InterfaceTxQueue>] = [:]
  var receive: [UInt64: [UnsafeMutablePointer<InterfaceRxQueue>]] = [:]
  var attached: Set<UInt64> = []
  var gapReady = true
  var events: [String] = []
  var retired: [(key: UInt64, pin: UInt64, result: TxDisposition)] = []
  var reclaimed: [UInt64] = []
  var diagnostics: [DeviceDiagnostic] = []
  var reports: [(group: UInt64, epoch: UInt64, report: DeviceRestartReport)] = []

  func now() -> UInt64 { clock }

  func withBlockQueue(_ name: UInt64, _ body: (inout PortBlockQueue) -> Bool) -> Bool {
    guard let queue = block[name] else { return false }
    return body(&queue.pointee)
  }

  func blockAttached(_ name: UInt64) -> Bool { attached.contains(name) }
  func blockResumed(_ name: UInt64) { events.append("block-resumed-\(name)") }
  func blockEnded(_ name: UInt64) { events.append("block-ended-\(name)") }

  func withInterface(
    _ name: UInt64, _ body: (inout InterfaceRegistration) -> Bool
  ) -> Bool {
    guard let interface = interfaces[name] else { return false }
    return body(&interface.pointee)
  }

  func withTransmitQueue(
    _ name: UInt64,
    _ body: (inout InterfaceTxQueue, (UInt64, UInt64, TxDisposition) -> Void) -> Bool
  ) -> Bool {
    guard let queue = transmit[name] else { return false }
    return body(&queue.pointee) { self.retired.append(($0, $1, $2)) }
  }

  func withReceiveQueue(
    _ name: UInt64, queue: UInt32,
    _ body: (inout InterfaceRxQueue, (UInt64) -> Void) -> Bool
  ) -> Bool {
    guard let queues = receive[name], Int(queue) < queues.count else { return false }
    return body(&queues[Int(queue)].pointee) { self.reclaimed.append($0) }
  }

  func networkAttached(_ name: UInt64) -> Bool { attached.contains(name) }
  func networkResumed(_ name: UInt64) { events.append("net-resumed-\(name)") }
  func networkEnded(_ name: UInt64) { events.append("net-ended-\(name)") }

  func signalStreamGap(group: UInt64) -> Bool {
    events.append("gap-\(group)")
    return gapReady
  }

  func streamEnded(_ name: UInt64, kind: DeviceDataPathKind) {
    events.append("stream-ended-\(name)-\(kind)")
  }

  func report(_ diagnostic: DeviceDiagnostic) { diagnostics.append(diagnostic) }

  func resumed(group: UInt64, epoch: UInt64, report: DeviceRestartReport) {
    reports.append((group, epoch, report))
  }
}

/// The composition's own fencing teardown, recording that the production
/// restart teardown ran the registry steps in order before replacement.
private struct HostedRestartFence: GroupTeardown {
  let machine: HostedRestartMachine

  mutating func maskInterrupts(group: UInt64) -> Bool { note("mask", group) }
  mutating func revokeMaps(group: UInt64) -> Bool { note("maps", group) }
  mutating func retireDma(group: UInt64) -> Bool { note("dma", group) }
  mutating func reset(group: UInt64) -> Bool { note("reset", group) }

  private func note(_ step: String, _ group: UInt64) -> Bool {
    machine.events.append("\(step)-\(group)")
    return true
  }
}

private struct HostedRestartPorts: IoPorts, ~Copyable {
  var port: CompletionPort

  mutating func retainPort(_ koid: UInt64) -> Bool { koid == 7 }

  mutating func withLockedPort(_ koid: UInt64, _ visit: (inout CompletionPort) -> Void) {
    precondition(koid == 7)
    visit(&port)
  }

  mutating func releasePort(_ koid: UInt64) {}
  mutating func wakePort(_ koid: UInt64, count: Int) {}
}

/// The production restart table, production data-path table and real queues
/// of one hosted restart composition.
private final class HostedRestartRig {
  let arena = HostedRestartArena()
  let machine = HostedRestartMachine()
  let restarts: UnsafeMutablePointer<KernelDeviceRestarts>
  let paths: UnsafeMutablePointer<DeviceDataPaths>
  var hardware: DeviceDataPathHardware<HostedRestartMachine>

  init?() {
    var buckets = 1
    while buckets < 32 { buckets *= 2 }
    guard
      let restartTable = KernelDeviceRestarts(
        records: arena.slab(DeviceRestartRecord.self, 8) { DeviceRestartRecord() },
        groupIndex: arena.raw(buckets), nodeIndex: arena.raw(buckets)),
      let pathTable = DeviceDataPaths(
        records: arena.slab(DeviceDataPathRecord.self, 16) { DeviceDataPathRecord() },
        groupIndex: arena.raw(buckets))
    else { return nil }
    restarts = arena.one(restartTable)
    paths = arena.one(pathTable)
    hardware = DeviceDataPathHardware(paths: UnsafePointer(paths), machine: machine)
  }

  func lease(_ group: UInt64, _ epoch: UInt64) -> GroupLease {
    GroupLease(node: group + 100, group: group, process: epoch, epoch: epoch)
  }

  func admit(_ group: UInt64, epoch: UInt64) -> RestartAdmission {
    restarts.pointee.admit(
      lease(group, epoch), koid: 1_000 + epoch,
      budget: paths.pointee.budget(of: group) ?? .other(100), hardware: &hardware)
  }

  func tearDown(_ group: UInt64) -> Bool {
    var teardown = RestartTeardown(
      restarts: UnsafePointer(restarts), inner: HostedRestartFence(machine: machine),
      hardware: hardware)
    return teardown.maskInterrupts(group: group)
      && teardown.revokeMaps(group: group)
      && teardown.retireDma(group: group)
      && teardown.reset(group: group)
  }

  func poll() {
    _ = restarts.pointee.poll(limit: 16, hardware: &hardware)
  }

  func blockQueue(_ name: UInt64, group: UInt64, depth: Int = 8) -> DeviceDataPath? {
    guard
      let limits = BlockLimits(
        capacity: 1 << 20, blockBytes: 512, maxVectors: 4, flush: true, fua: false,
        discard: false, zero: false, readOnly: false),
      let queue = PortBlockQueue(
        limits: limits, queueCount: 1, depth: UInt32(depth),
        slots: arena.slab(BlockPortSlot.self, depth) { BlockPortSlot() })
    else { return nil }
    machine.block[name] = arena.one(queue)
    return paths.pointee.attachBlock(group: group, name: name)
  }

  func ports(capacity: Int = 16) -> HostedRestartPorts {
    HostedRestartPorts(
      port: CompletionPort(storage: arena.slab(PortSlot.self, capacity) { PortSlot() })!)
  }

  func interface(_ name: UInt64, group: UInt64, receiveQueues: Int = 2) -> DeviceDataPath? {
    guard
      let registration = InterfaceRegistration(
        index: UInt32(name), kind: .hardware, hardwareAddress: LinkAddress(0x02_00_00_00_00_01),
        mtuRange: 68...1500, queueCount: UInt32(receiveQueues))
    else { return nil }
    machine.interfaces[name] = arena.one(registration)
    machine.transmit[name] = arena.one(
      InterfaceTxQueue(
        packets: arena.slab(TxSlot.self, 16) { TxSlot() },
        flows: arena.slab(TxFlow.self, 16) { TxFlow() }))
    machine.receive[name] = (0..<receiveQueues).map {
      arena.one(
        InterfaceRxQueue(
          queue: UInt32($0), maximum: 1514, slots: arena.slab(RxSlot.self, 8) { RxSlot() })!)
    }
    return paths.pointee.attachNetwork(
      group: group, name: name, receiveQueues: UInt32(receiveQueues))
  }
}

private func restartBlockRead(_ lba: UInt64) -> BlockCommand {
  BlockCommand(op: .read, lba: lba, blocks: 1, qos: .interactive, queue: 0)
}

private func restartPacket(_ flow: UInt64) -> TxPacket {
  TxPacket(
    process: 1, flow: flow, memory: 5, offset: 0, bytes: 100, notBefore: 0,
    background: false)
}

/// Publish everything the block queue will give now, in ring order, with
/// the epochs the production queue put on those publications.
private func publishRestartBlock(
  _ queue: UnsafeMutablePointer<PortBlockQueue>, ring: inout RingEndpoint
) -> (ids: [UInt64], epochs: Set<UInt64>) {
  var ids: [UInt64] = []
  var epochs: Set<UInt64> = []
  while true {
    let step = queue.pointee.publish(
      queue: 0,
      payload: { id, epoch in
        ids.append(id)
        epochs.insert(epoch)
        return BlockPayload(list: 0x1000, vectors: 1)
      }, ring: &ring)
    guard case .ring(.transferred) = step else { break }
  }
  return (ids, epochs)
}

private func restartEvidence(
  _ rows: inout [String], _ failures: inout [String], behavior: String, passed: Bool
) {
  rows.append("device-restart\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
  if !passed { failures.append(behavior) }
}

private func runDeviceRestartUnderLoad() -> (outcome: HostedCaseOutcome?, failure: String?) {
  guard let rig = HostedRestartRig() else {
    return (nil, "the production restart tables or their pinned storage could not be built")
  }
  guard let blockPath = rig.blockQueue(40, group: 7),
    let networkPath = rig.interface(3, group: 7),
    let blockQueue = rig.machine.block[40],
    let tx = rig.machine.transmit[3],
    let rx = rig.machine.receive[3],
    let registration = rig.machine.interfaces[3]
  else {
    return (nil, "the production block or network queues could not be built")
  }

  var rows: [String] = []
  var failures: [String] = []
  var ports = rig.ports()
  var ring = rig.arena.ring(producer: true)

  guard rig.admit(7, epoch: 1) == .tracked else {
    return (nil, "the production restart table refused the first lease")
  }
  restartEvidence(
    &rows, &failures, behavior: "storage-path-shortest-budget",
    passed: rig.paths.pointee.budget(of: 7) == .storage)

  let ids = (0..<4).map {
    blockQueue.pointee.submit(
      restartBlockRead(UInt64($0)), object: 9, key: 100 + UInt64($0), port: 7,
      ports: &ports)
  }
  for _ in 0..<2 {
    _ = blockQueue.pointee.publish(
      queue: 0, payload: { _, _ in BlockPayload(list: 0x1000, vectors: 1) }, ring: &ring)
  }
  let blockEpochBefore = blockQueue.pointee.epoch
  let firstCompleted =
    !ids.isEmpty
    && blockQueue.pointee.receive(
      queue: 0,
      record: BlockCompletion(id: ids[0], epoch: blockEpochBefore, queue: 0, status: .ok).record()
    ) == ids[0]
    && blockQueue.pointee.release(
      id: ids[0], at: 1, ports: &ports, retireBuffers: { _ in true })
    && ports.port.take()?.key == 100

  let packetKeys = (1...3).map { flow in
    tx.pointee.enqueue(restartPacket(UInt64(flow)), allowed: { _, _ in true }) { _, _, _, _ in
      UInt64(500 + flow)
    }
  }
  var sent: [UInt64] = []
  _ = tx.pointee.dispatch(now: 0, congested: false) { _, key, _, _ in
    sent.append(key)
    return true
  }
  var receiveRing = rig.arena.ring(producer: true)
  var postedBuffers = rx.count == 2
  if postedBuffers {
    if case .transferred = rx[0].pointee.post(pin: 71, iova: 71 << 12, ring: &receiveRing) {
    } else { postedBuffers = false }
  }
  if postedBuffers {
    if case .transferred = rx[0].pointee.post(pin: 72, iova: 72 << 12, ring: &receiveRing) {
    } else { postedBuffers = false }
  }
  if postedBuffers {
    if case .transferred = rx[1].pointee.post(pin: 73, iova: 73 << 12, ring: &receiveRing) {
    } else { postedBuffers = false }
  }
  let networkEpochsBefore = (
    registration.pointee.epoch, tx.pointee.epoch, rx.map { $0.pointee.epoch })

  rig.machine.clock = 1_000
  let teardownPassed = rig.tearDown(7)
  let teardownEvents = Array(rig.machine.events.prefix(4))
  restartEvidence(
    &rows, &failures, behavior: "teardown-order-and-preservation",
    passed: firstCompleted && postedBuffers && teardownPassed
      && teardownEvents == ["mask-7", "maps-7", "dma-7", "reset-7"]
      && rig.paths.pointee.phase(of: blockPath) == .kept
      && rig.paths.pointee.phase(of: networkPath) == .kept
      && rig.restarts.pointee.phase(of: 7) == .awaitingReplacement)

  var outageRing = rig.arena.ring(producer: true)
  let outagePublication = publishRestartBlock(blockQueue, ring: &outageRing)
  let outageTransmit = tx.pointee.dispatch(now: 1, congested: false) { _, _, _, _ in true }
  let late = blockQueue.pointee.submit(
    restartBlockRead(9), object: 9, key: 109, port: 7, ports: &ports)
  restartEvidence(
    &rows, &failures, behavior: "outage-accepts-but-never-completes",
    passed: outagePublication.ids.isEmpty && !outageTransmit && late != 0
      && ports.port.take() == nil)

  rig.machine.clock = 1_200
  let admissionBeforeAttach = rig.admit(7, epoch: 2)
  rig.machine.attached.insert(40)
  rig.poll()
  let blockOnlyResumed =
    rig.paths.pointee.phase(of: blockPath) == .running
    && rig.paths.pointee.phase(of: networkPath) == .kept
    && rig.machine.reports.isEmpty
  rig.machine.attached.insert(3)
  rig.poll()
  rig.poll()
  restartEvidence(
    &rows, &failures, behavior: "replacement-attachment-gate",
    passed: admissionBeforeAttach == .resuming && blockOnlyResumed
      && rig.paths.pointee.phase(of: networkPath) == .running
      && rig.restarts.pointee.phase(of: 7) == .running)

  var replacementRing = rig.arena.ring(producer: true)
  let replayed = publishRestartBlock(blockQueue, ring: &replacementRing)
  let expectedReplay = ids.count == 4 ? [ids[1], ids[2], ids[3], late] : []
  let replayEpochsExact =
    replayed.epochs.count == 1 && replayed.epochs.first == blockQueue.pointee.epoch
    && blockQueue.pointee.epoch > blockEpochBefore
  let staleCompletionRefused = ids.count == 4
    && blockQueue.pointee.receive(
      queue: 0,
      record: BlockCompletion(id: ids[1], epoch: blockEpochBefore, queue: 0, status: .ok).record()
    ) == nil
  var blockAnswers: [PortPacket] = []
  var replayCompletionsExact = replayed.ids.count == 4 && staleCompletionRefused
  if replayCompletionsExact {
    for id in replayed.ids {
      let completed = blockQueue.pointee.receive(
        queue: 0,
        record: BlockCompletion(id: id, epoch: blockQueue.pointee.epoch, queue: 0, status: .ok)
          .record()) == id
        && blockQueue.pointee.release(
          id: id, at: 2, ports: &ports, retireBuffers: { _ in true })
      if !completed {
        replayCompletionsExact = false
        break
      }
    }
    while let packet = ports.port.take() { blockAnswers.append(packet) }
    replayCompletionsExact = replayCompletionsExact
      && blockAnswers.map(\.key) == [101, 102, 103, 109]
      && blockAnswers.allSatisfy { $0.error == 0 }
  }
  restartEvidence(
    &rows, &failures, behavior: "block-replay-order-and-epoch",
    passed: replayed.ids == expectedReplay && replayEpochsExact && replayCompletionsExact)

  let networkEpochsAfter = (
    registration.pointee.epoch, tx.pointee.epoch, rx.map { $0.pointee.epoch })
  let epochsAdvancedOnce =
    networkEpochsAfter.0 == networkEpochsBefore.0 + 1
    && networkEpochsAfter.1 == networkEpochsBefore.1 + 1
    && networkEpochsAfter.2.count == networkEpochsBefore.2.count
    && zip(networkEpochsAfter.2, networkEpochsBefore.2).allSatisfy { pair in pair.0 == pair.1 + 1 }
  var after: [UInt64] = []
  while tx.pointee.dispatch(
    now: 2, congested: false,
    publish: { _, key, _, _ in
      after.append(key)
      return true
    })
  {}
  let unsentKeys = packetKeys.filter { !sent.contains($0) }
  let receiveStillOpen: Bool = {
    guard case .transferred = rx[0].pointee.post(pin: 74, iova: 74 << 12, ring: &receiveRing)
    else { return false }
    return true
  }()
  restartEvidence(
    &rows, &failures, behavior: "network-loss-and-resume",
    passed: epochsAdvancedOnce
      && rig.machine.retired.map(\.key) == sent
      && rig.machine.retired.allSatisfy { $0.result == .inFlightLost }
      && rig.machine.reclaimed.sorted() == [71, 72, 73]
      && after.sorted() == unsentKeys.sorted() && after.count == 2
      && receiveStillOpen
      && rig.machine.events.filter { $0 == "net-resumed-3" }.count == 1)

  let report = rig.machine.reports.first
  restartEvidence(
    &rows, &failures, behavior: "restart-report-and-diagnostic",
    passed: rig.machine.reports.count == 1 && report?.group == 7 && report?.epoch == 2
      && report?.report.failure == .terminated
      && report?.report.startedAt == 1_000 && report?.report.resumedAt == 1_200
      && report?.report.elapsedMilliseconds == 200 && report?.report.missedBudget == false
      && rig.machine.diagnostics.map(\.code) == [.driverRestart]
      && rig.machine.diagnostics.first?.group == 7
      && rig.machine.events.filter { $0 == "gap-7" }.count == 1)

  return (HostedCaseOutcome(
    status: failures.isEmpty ? .pass : .fail,
    summary: failures.isEmpty
      ? "block and network work survived one replacement in order"
      : failures.joined(separator: ","),
    rows: rows), nil)
}

/// The acceptance-keyed hosted restart case. It exercises the production
/// §19.6 sequencing rather than a model of it: preservation happens before
/// fencing, replacement admission waits for attachment, kept block requests
/// replay in acceptance order under one fresh epoch, the network path loses
/// only what the dead instance held, and the report is budgeted exactly.
func makeDeviceRestartUnderLoadCase() -> HostedCase {
  HostedCase(
    key: "device.restart-under-load", suite: HostedSuiteName.devices,
    title: "transparent driver restart with block and network work under load",
    cpuCount: 1
  ) { context in
    guard let result = context.onCPU(0, { runDeviceRestartUnderLoad() }) else {
      return .notVerified("the machine refused the cpu entry")
    }
    if let failure = result.failure {
      return .notVerified(failure)
    }
    guard var outcome = result.outcome else {
      return .notVerified("the restart case produced no outcome")
    }
    let machineOutcome = deviceOutcome(
      "restart-under-load", outcome.status == .pass ? [] : [outcome.summary],
      machineFaults: context.machine.frameFaultCount)
    outcome = HostedCaseOutcome(
      status: machineOutcome.status, summary: machineOutcome.summary,
      rows: machineOutcome.rows + outcome.rows)
    return outcome
  }
}
