#if os(macOS) || os(Linux)
import Foundation
import Testing

#if os(Linux)
import Glibc
#elseif os(macOS)
import Darwin
#endif

@testable import TVMM
@testable import TVMMLinux

private final class MigrationDestinationMachineRig: @unchecked Sendable {
  private let lock = NSLock()
  private var memory: [UInt8]
  private var devices: [(index: Int, payload: [UInt8])] = []
  private let source: [UInt8]

  init(pages: Int = 4) {
    source = (0..<UInt64(pages)).flatMap { page in
      [UInt8](repeating: UInt8(truncatingIfNeeded: page + 1), count: 4096)
    }
    memory = [UInt8](repeating: 0, count: pages * 4096)
  }

  func readMemory(_ page: UInt64) -> [UInt8]? {
    lock.lock()
    defer { lock.unlock() }
    guard page < UInt64(source.count / 4096) else { return nil }
    let first = Int(page) * 4096
    return Array(source[first..<(first + 4096)])
  }

  func writeMemory(_ offset: UInt64, _ bytes: [UInt8]) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard offset <= UInt64(memory.count), bytes.count <= memory.count - Int(offset)
    else { return false }
    memory.replaceSubrange(Int(offset)..<(Int(offset) + bytes.count), with: bytes)
    return true
  }

  func installDevice(_ index: Int, _ payload: [UInt8]) -> Bool {
    lock.lock()
    devices.append((index, payload))
    lock.unlock()
    return true
  }

  func memoryMatchesSource() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return memory == source
  }

  func memorySlice(offset: Int, count: Int) -> [UInt8] {
    lock.lock()
    defer { lock.unlock() }
    return Array(memory[offset..<(offset + count)])
  }

  func installedDevices() -> [(index: Int, payload: [UInt8])] {
    lock.lock()
    defer { lock.unlock() }
    return devices
  }
}

private final class MigrationDestinationFakeBacking: MigrationStorageBacking, @unchecked Sendable {
  let object: MigrationStorageObject
  private var bytes: [UInt8]
  private(set) var synchronizeCalls = 0

  init(object: MigrationStorageObject) {
    self.object = object
    bytes = [UInt8](repeating: 0, count: Int(object.byteCount))
  }

  func extents() -> [MigrationStorageExtent]? {
    [MigrationStorageExtent(offset: 0, length: object.byteCount)].compactMap { $0 }
  }

  func read(offset: UInt64, count: Int) -> [UInt8]? {
    guard offset <= object.byteCount, UInt64(count) <= object.byteCount - offset else { return nil }
    return Array(bytes[Int(offset)..<(Int(offset) + count)])
  }

  func write(offset: UInt64, bytes input: [UInt8]) -> Bool {
    guard offset <= object.byteCount, UInt64(input.count) <= object.byteCount - offset
    else { return false }
    bytes.replaceSubrange(Int(offset)..<(Int(offset) + input.count), with: input)
    return true
  }

  func zero(offset: UInt64, length: UInt64) -> Bool {
    guard offset <= object.byteCount, length <= object.byteCount - offset else { return false }
    for index in 0..<Int(length) { bytes[Int(offset) + index] = 0 }
    return true
  }

  func synchronize() -> Bool {
    synchronizeCalls += 1
    return true
  }
}

private final class MigrationDestinationThread {
  private final class State: @unchecked Sendable {
    let condition = NSCondition()
    var finished = false
  }

  private let state = State()
  private let thread: Thread

  init(_ run: @escaping @Sendable () -> Void) {
    thread = Thread { [state] in
      run()
      state.condition.lock()
      state.finished = true
      state.condition.signal()
      state.condition.unlock()
    }
    thread.start()
  }

  func join() {
    state.condition.lock()
    while !state.finished { state.condition.wait() }
    state.condition.unlock()
  }
}

private final class MigrationDestinationAnswerBox: @unchecked Sendable {
  private let lock = NSLock()
  private var answer: MigrationDestinationStartResult?

  func put(_ value: MigrationDestinationStartResult) {
    lock.lock()
    answer = value
    lock.unlock()
  }

  func take() -> MigrationDestinationStartResult? {
    lock.lock()
    defer { lock.unlock() }
    return answer
  }
}

private final class MigrationDestinationBoolBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false

  func put(_ newValue: Bool) {
    lock.lock()
    value = newValue
    lock.unlock()
  }

  func get() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

private final class MigrationDestinationBoolResultBox: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Bool?

  func put(_ newValue: Bool) {
    lock.lock()
    value = newValue
    lock.unlock()
  }

  func take() -> Bool? {
    lock.lock()
    defer { lock.unlock() }
    return value
  }
}

private func migrationDestinationLoopbackPair() throws -> (
  listener: MigrationNetworkListener, client: MigrationNetworkStream, server: MigrationNetworkStream
) {
  let listener = try #require(MigrationNetworkListener.listen(host: "127.0.0.1", service: "0"))
  let service = try #require(listener.localService)
  let client = try #require(MigrationNetworkStream.connect(host: "127.0.0.1", service: service))
  let server = try #require(listener.accept())
  return (listener, client, server)
}

private func migrationDestinationWaitFor(
  _ predicate: @escaping () -> Bool, milliseconds: Int = 5000
) -> Bool {
  var remaining = milliseconds
  while remaining >= 0 {
    if predicate() { return true }
    usleep(5000)
    remaining -= 5
  }
  return false
}

private func migrationDestinationMachineShape(
  memoryBytes: UInt64 = 4 * 4096, cpuCount: Int = 2, requiredDevices: UInt64 = 0b10
) throws -> TvmmSnapshotShape {
  try #require(
    TvmmSnapshotShape(
      memoryBytes: memoryBytes, pageShift: 12, cpuCount: cpuCount,
      requiredDevices: requiredDevices))
}

private func migrationDestinationMachineTarget(
  shape: TvmmSnapshotShape,
  storage: MigrationStorageBackingSet? = nil,
  rig: MigrationDestinationMachineRig
) throws -> MigrationDestinationMachine {
  let backing: MigrationStorageBackingSet
  if let storage {
    backing = storage
  } else {
    backing = try #require(MigrationStorageBackingSet(objects: []))
  }
  return try #require(
    MigrationDestinationMachine(
      shape: shape,
      storage: backing,
      writeMemory: { rig.writeMemory($0, $1) },
      installDevice: { rig.installDevice($0, $1) }))
}

@Test func migrationDestinationMachineMemoryBoundaryIsExact() throws {
  let shape = try migrationDestinationMachineShape()
  let rig = MigrationDestinationMachineRig()
  let target = try migrationDestinationMachineTarget(shape: shape, rig: rig)
  let page = [UInt8](repeating: 0xa5, count: 4096)

  #expect(target.writeMemory(4096, page))
  #expect(rig.memorySlice(offset: 4096, count: 4) == [0xa5, 0xa5, 0xa5, 0xa5])
  #expect(target.writeMemory(4096, [UInt8](repeating: 0, count: 4096)))
  #expect(rig.memorySlice(offset: 4096, count: 4) == [0, 0, 0, 0])
  #expect(target.writeMemory(4096, page))
  #expect(!target.writeMemory(1, page))
  #expect(!target.writeMemory(0, Array(page.dropLast())))
  #expect(!target.writeMemory(0, []))
  #expect(!target.writeMemory(3 * 4096, page + page))
  #expect(!target.writeMemory(4 * 4096, page))
  #expect(!target.installationComplete)
}

@Test func migrationDestinationMachineRefusesPartialStorageShape() throws {
  let shape = try #require(
    TvmmSnapshotShape(
      memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 1,
      requiredDevices: 0, disks: 1))
  let backing = try #require(MigrationStorageBackingSet(objects: []))
  #expect(
    MigrationDestinationMachine(
      shape: shape,
      storage: backing,
      writeMemory: { _, _ in true },
      installDevice: { _, _ in true }) == nil)
}

@Test func migrationDestinationMachineRetainsCpuStateAndInstallsRequiredDevicesExactlyOnce() throws {
  let shape = try migrationDestinationMachineShape()
  let rig = MigrationDestinationMachineRig()
  let target = try migrationDestinationMachineTarget(shape: shape, rig: rig)

  #expect(target.applyState(.finish))
  #expect(!target.installationComplete)
  #expect(target.applyState(.cpu(index: 1, payload: [0xc1])))
  #expect(!target.applyState(.cpu(index: 1, payload: [0xc1])))
  #expect(!target.applyState(.cpu(index: 2, payload: [0xc2])))
  #expect(!target.applyState(.device(index: 0, payload: [0xd0])))
  #expect(target.applyState(.device(index: 1, payload: [0xd1])))
  #expect(!target.applyState(.device(index: 1, payload: [0xd1])))
  #expect(!target.installationComplete)

  #expect(target.applyState(.cpu(index: 0, payload: [0xc0])))
  #expect(target.installationComplete)
  #expect(target.cpuState(0) == [0xc0])
  #expect(target.cpuState(1) == [0xc1])
  #expect(target.cpuState(2) == nil)
  #expect(target.installedDevices == 0b10)
  #expect(rig.installedDevices().count == 1)
  #expect(rig.installedDevices()[0].index == 1)
  #expect(rig.installedDevices()[0].payload == [0xd1])
}

@Test func migrationDestinationMachineSerializesExactStorageOperationsAndDurability() throws {
  let object = try #require(MigrationStorageObject(kind: .disk, index: 0, byteCount: 8192))
  let backing = MigrationDestinationFakeBacking(object: object)
  let storage = try #require(MigrationStorageBackingSet(objects: [backing]))
  let shape = try #require(
    TvmmSnapshotShape(
      memoryBytes: 4 * 4096, pageShift: 12, cpuCount: 2,
      requiredDevices: 0b10, disks: 1))
  let rig = MigrationDestinationMachineRig()
  let target = try migrationDestinationMachineTarget(shape: shape, storage: storage, rig: rig)

  #expect(target.storagePlan.objects == [object])
  #expect(target.writeStorage(object: object, offset: 4097, bytes: [1, 2, 3]))
  #expect(backing.read(offset: 4096, count: 5) == [0, 1, 2, 3, 0])
  #expect(target.zeroStorage(object: object, offset: 4098, length: 2))
  #expect(backing.read(offset: 4096, count: 5) == [0, 1, 0, 0, 0])
  #expect(target.synchronizeStorage())
  #expect(backing.synchronizeCalls == 1)

  let wrongSize = try #require(MigrationStorageObject(kind: .disk, index: 0, byteCount: 4096))
  #expect(!target.writeStorage(object: wrongSize, offset: 0, bytes: [0]))
  #expect(!target.zeroStorage(object: wrongSize, offset: 0, length: 1))
}

@Test func migrationDestinationConnectionRefusesMachineShapeMismatch() throws {
  let keys = try confidentialEndpointKeys()
  let shape = try migrationDestinationMachineShape(memoryBytes: 8 * 4096)
  let rig = MigrationDestinationMachineRig(pages: 8)
  let target = try migrationDestinationMachineTarget(shape: shape, rig: rig)
  let (_, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let pair = try migrationDestinationLoopbackPair()
  defer {
    _ = pair.client.close()
    _ = pair.server.close()
    _ = pair.listener.close()
  }

  #expect(target.makeConnection(endpoint: destinationEndpoint, stream: pair.server) == nil)
}

@Test func migrationDestinationCancellationBeforeCommitAbandonsWithoutOwnership() throws {
  let keys = try confidentialEndpointKeys()
  let shape = try migrationDestinationMachineShape()
  let rig = MigrationDestinationMachineRig()
  let target = try migrationDestinationMachineTarget(shape: shape, rig: rig)
  let (_, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let pair = try migrationDestinationLoopbackPair()
  defer {
    _ = pair.client.close()
    _ = pair.listener.close()
  }

  let destination = try #require(
    target.makeConnection(endpoint: destinationEndpoint, stream: pair.server))
  let answer = destination.waitForMachineStart(
    machine: target,
    decisionDurable: { true },
    cancellation: { true },
    pollMicroseconds: 100)
  #expect(answer == .cancelled)
  #expect(!target.ownershipIsCommitted)
  #expect(target.ownershipIsAbandoned)
}

@Test func migrationDestinationMachineComposesTcpConnectionAndWaitsForCommittedStart() throws {
  let keys = try confidentialEndpointKeys()
  let shape = try migrationDestinationMachineShape()
  let rig = MigrationDestinationMachineRig()
  let target = try migrationDestinationMachineTarget(shape: shape, rig: rig)
  let (sourceEndpoint, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let pair = try migrationDestinationLoopbackPair()
  defer { _ = pair.listener.close() }

  let destination = try #require(
    target.makeConnection(endpoint: destinationEndpoint, stream: pair.server))
  let source = try #require(
    MigrationNetworkSourceConnection(endpoint: sourceEndpoint, stream: pair.client))
  defer {
    source.close()
    destination.close()
  }

  let answer = MigrationDestinationAnswerBox()
  let waiter = MigrationDestinationThread {
    answer.put(
      destination.waitForMachineStart(
        machine: target,
        decisionDurable: { true },
        pollMicroseconds: 1_000))
  }

  #expect(migrationDestinationWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.lastPositions != nil }
  })
  #expect(source.beginPrecopy(read: { rig.readMemory($0) }))
  #expect(migrationDestinationWaitFor { rig.memoryMatchesSource() })
  #expect(
    source.stopAndCaptureBlocking(
      cpusExited: true,
      dmaDrained: true,
      inputsFrozen: true,
      dirtyWords: [0],
      irqTimerSaved: true,
      destinationMemoryDurable: true,
      readMemory: { rig.readMemory($0) },
      cpuState: { index in [0xc0, UInt8(index)] },
      deviceState: { index in [0xd0, UInt8(index)] }))
  #expect(migrationDestinationWaitFor { target.installationComplete })
  #expect(migrationDestinationWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.preparedReceived }
  })

  #expect(source.commit(sourceFenced: true, decisionDurable: true))
  #expect(migrationDestinationWaitFor { answer.take() != nil })
  if answer.take() == nil { destination.close() }
  waiter.join()

  #expect(answer.take() == .committed(commitAcknowledgementQueued: true))
  #expect(target.ownershipIsCommitted)
  #expect(!target.ownershipIsAbandoned)
  #expect(rig.memoryMatchesSource())
  #expect(rig.installedDevices().count == 1)
  #expect(migrationDestinationWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.canRetire }
  })
  #expect(source.retire())
}

@Test func migrationDestinationAcknowledgementFollowsDelayedDurableDecision() throws {
  let keys = try confidentialEndpointKeys()
  let shape = try migrationDestinationMachineShape()
  let rig = MigrationDestinationMachineRig()
  let target = try migrationDestinationMachineTarget(shape: shape, rig: rig)
  let (sourceEndpoint, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let pair = try migrationDestinationLoopbackPair()
  defer { _ = pair.listener.close() }

  let destination = try #require(
    target.makeConnection(endpoint: destinationEndpoint, stream: pair.server))
  let source = try #require(
    MigrationNetworkSourceConnection(endpoint: sourceEndpoint, stream: pair.client))
  defer {
    source.close()
    destination.close()
  }

  let durable = MigrationDestinationBoolBox()
  let answer = MigrationDestinationAnswerBox()
  let waiter = MigrationDestinationThread {
    answer.put(
      destination.waitForMachineStart(
        machine: target,
        decisionDurable: { durable.get() },
        pollMicroseconds: 1_000))
  }

  #expect(migrationDestinationWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.lastPositions != nil }
  })
  #expect(source.beginPrecopy(read: { rig.readMemory($0) }))
  #expect(migrationDestinationWaitFor { rig.memoryMatchesSource() })
  #expect(
    source.stopAndCaptureBlocking(
      cpusExited: true,
      dmaDrained: true,
      inputsFrozen: true,
      dirtyWords: [0],
      irqTimerSaved: true,
      destinationMemoryDurable: true,
      readMemory: { rig.readMemory($0) },
      cpuState: { index in [0xc0, UInt8(index)] },
      deviceState: { index in [0xd0, UInt8(index)] }))
  #expect(migrationDestinationWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.preparedReceived }
  })

  #expect(source.commit(sourceFenced: true, decisionDurable: true))
  #expect(migrationDestinationWaitFor { answer.take() != nil })
  if answer.take() == nil { destination.close() }
  waiter.join()
  #expect(answer.take() == .committed(commitAcknowledgementQueued: false))
  #expect(target.ownershipIsCommitted)

  let finished = MigrationDestinationBoolResultBox()
  let acknowledger = MigrationDestinationThread {
    finished.put(
      destination.finishCommitAcknowledgement(
        decisionDurable: { durable.get() }, pollMicroseconds: 1_000))
  }
  usleep(20_000)
  #expect(finished.take() == nil)
  durable.put(true)
  #expect(migrationDestinationWaitFor { finished.take() != nil })
  if finished.take() == nil { destination.close() }
  acknowledger.join()

  #expect(finished.take() == true)
  #expect(migrationDestinationWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.canRetire }
  })
  #expect(source.retire())
}

@Test func migrationDestinationCancellationAfterPreparedCannotCrossACommit() throws {
  let keys = try confidentialEndpointKeys()
  let shape = try migrationDestinationMachineShape()
  let rig = MigrationDestinationMachineRig()
  let target = try migrationDestinationMachineTarget(shape: shape, rig: rig)
  let (sourceEndpoint, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let pair = try migrationDestinationLoopbackPair()
  defer { _ = pair.listener.close() }

  let destination = try #require(
    target.makeConnection(endpoint: destinationEndpoint, stream: pair.server))
  let source = try #require(
    MigrationNetworkSourceConnection(endpoint: sourceEndpoint, stream: pair.client))
  defer {
    source.close()
    destination.close()
  }

  let cancelled = MigrationDestinationBoolBox()
  let answer = MigrationDestinationAnswerBox()
  let waiter = MigrationDestinationThread {
    answer.put(
      destination.waitForMachineStart(
        machine: target,
        decisionDurable: { true },
        cancellation: { cancelled.get() },
        pollMicroseconds: 1_000))
  }

  #expect(migrationDestinationWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.lastPositions != nil }
  })
  #expect(source.beginPrecopy(read: { rig.readMemory($0) }))
  #expect(
    source.stopAndCaptureBlocking(
      cpusExited: true,
      dmaDrained: true,
      inputsFrozen: true,
      dirtyWords: [0],
      irqTimerSaved: true,
      destinationMemoryDurable: true,
      readMemory: { rig.readMemory($0) },
      cpuState: { index in [0xc0, UInt8(index)] },
      deviceState: { index in [0xd0, UInt8(index)] }))
  #expect(migrationDestinationWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.preparedReceived }
  })

  // Cancellation now arrives after the prepared promise. It must neither
  // close the stream nor abandon the installation: a commit may already be
  // in flight, and only that commit or the source's abort may resolve prepared.
  cancelled.put(true)
  usleep(30_000)
  #expect(answer.take() == nil)
  #expect(!destination.status.closed)
  #expect(!target.ownershipIsAbandoned)
  #expect(destination.inspectEndpoint {
    $0.endpoint.session.control.phase == .prepared
  })

  #expect(source.commit(sourceFenced: true, decisionDurable: true))
  #expect(migrationDestinationWaitFor { answer.take() != nil })
  if answer.take() == nil { destination.close() }
  waiter.join()

  #expect(answer.take() == .committed(commitAcknowledgementQueued: true))
  #expect(target.ownershipIsCommitted)
  #expect(!target.ownershipIsAbandoned)
  #expect(rig.memoryMatchesSource())
}

@Test func migrationDestinationMachineCarriesInstallationAcrossReplacementConnection() throws {
  let keys = try confidentialEndpointKeys()
  let shape = try migrationDestinationMachineShape()
  let rig = MigrationDestinationMachineRig()
  let target = try migrationDestinationMachineTarget(shape: shape, rig: rig)
  let (sourceEndpoint, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let firstPair = try migrationDestinationLoopbackPair()
  defer { _ = firstPair.listener.close() }

  let firstDestination = try #require(
    target.makeConnection(endpoint: destinationEndpoint, stream: firstPair.server))
  let firstSource = try #require(
    MigrationNetworkSourceConnection(endpoint: sourceEndpoint, stream: firstPair.client))
  #expect(migrationDestinationWaitFor {
    firstSource.inspectEndpoint { $0.endpoint.session.control.lastPositions != nil }
  })
  #expect(firstSource.beginPrecopy(read: { rig.readMemory($0) }))
  #expect(migrationDestinationWaitFor { rig.memoryMatchesSource() })

  // Construct both replacements while their endpoint positions are still the
  // same migration facts, then close the uncertain old streams exactly once.
  // The replacement destination must carry this machine's installation
  // closures rather than asking the embedding machine composer for another
  // copy of them.
  let secondPair = try migrationDestinationLoopbackPair()
  defer { _ = secondPair.listener.close() }
  let destination = try #require(
    firstDestination.replacementConnection(transport: keys.transport, stream: secondPair.server))
  let source = try #require(
    firstSource.replacementConnection(transport: keys.transport, stream: secondPair.client))
  firstSource.close()
  firstDestination.close()
  defer {
    source.close()
    destination.close()
  }

  let answer = MigrationDestinationAnswerBox()
  let waiter = MigrationDestinationThread {
    answer.put(
      destination.waitForMachineStart(
        machine: target,
        decisionDurable: { true },
        pollMicroseconds: 1_000))
  }

  #expect(migrationDestinationWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.lastPositions != nil }
  })
  #expect(
    source.stopAndCaptureBlocking(
      cpusExited: true,
      dmaDrained: true,
      inputsFrozen: true,
      dirtyWords: [0],
      irqTimerSaved: true,
      destinationMemoryDurable: true,
      readMemory: { rig.readMemory($0) },
      cpuState: { index in [0xc0, UInt8(index)] },
      deviceState: { index in [0xd0, UInt8(index)] }))
  #expect(migrationDestinationWaitFor { target.installationComplete })
  #expect(migrationDestinationWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.preparedReceived }
  })

  #expect(source.commit(sourceFenced: true, decisionDurable: true))
  #expect(migrationDestinationWaitFor { answer.take() != nil })
  if answer.take() == nil { destination.close() }
  waiter.join()

  #expect(answer.take() == .committed(commitAcknowledgementQueued: true))
  #expect(target.ownershipIsCommitted)
  #expect(rig.memoryMatchesSource())
  #expect(rig.installedDevices().count == 1)
  #expect(migrationDestinationWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.canRetire }
  })
  #expect(source.retire())
}

@Test func migrationDestinationConnectionLossBeforeCommitMovesNoOwnership() throws {
  let keys = try confidentialEndpointKeys()
  let shape = try migrationDestinationMachineShape()
  let rig = MigrationDestinationMachineRig()
  let target = try migrationDestinationMachineTarget(shape: shape, rig: rig)
  let (sourceEndpoint, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let pair = try migrationDestinationLoopbackPair()
  defer { _ = pair.listener.close() }

  let destination = try #require(
    target.makeConnection(endpoint: destinationEndpoint, stream: pair.server))
  let source = try #require(
    MigrationNetworkSourceConnection(endpoint: sourceEndpoint, stream: pair.client))
  defer { destination.close() }

  let answer = MigrationDestinationAnswerBox()
  let waiter = MigrationDestinationThread {
    answer.put(
      destination.waitForMachineStart(
        machine: target,
        decisionDurable: { true },
        pollMicroseconds: 500))
  }

  // The source vanishes before any migration byte moves. Before commit the
  // source still owns the machine, so the partial installation — here an
  // untouched one — must neither run nor be torn down as abandoned: the
  // terminal answer is exactly the connection evidence, and ownership state
  // is for a replacement connection's recovery to decide.
  source.close()
  #expect(migrationDestinationWaitFor { answer.take() != nil })
  let result = answer.take()
  if result == nil { destination.close() }
  waiter.join()

  guard let result, case .connectionFailed = result else {
    Issue.record("pre-commit connection loss did not produce the connectionFailed result")
    return
  }
  #expect(!target.ownershipIsCommitted)
  #expect(!target.ownershipIsAbandoned)
  #expect(!target.installationComplete)
  #expect(rig.installedDevices().isEmpty)
}
#endif
