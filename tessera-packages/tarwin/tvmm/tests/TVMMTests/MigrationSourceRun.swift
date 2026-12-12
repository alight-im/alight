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

private final class MigrationSourceRunMachine: HostMigrationSourceMachine, @unchecked Sendable {
  let rig: ConfidentialEndpointRig
  let storagePlanValue: MigrationStoragePlan
  let storageBytes: [UInt8]
  let storageExtents: [MigrationStorageExtent]
  private(set) var dirtyTrackingEnded = false
  private(set) var captureAttempts = 0
  // Definite machine/backend failure injection. Each is set before the run
  // starts and never mutated concurrently: the orchestration under test is
  // what turns these into exact failure results rather than retries.
  var failPrecopyController = false
  var precopyFailure: MigrationPrecopyFailure?
  var failCapture = false
  var failStorageEmission = false

  init(
    rig: ConfidentialEndpointRig,
    storagePlan: MigrationStoragePlan = .empty,
    storageBytes: [UInt8] = [],
    storageExtents: [MigrationStorageExtent] = []
  ) {
    self.rig = rig
    storagePlanValue = storagePlan
    self.storageBytes = storageBytes
    self.storageExtents = storageExtents
  }

  func migrationPrecopyController(
    policy: MigrationPrecopyPolicy
  ) -> MigrationPrecopyController? {
    guard !failPrecopyController else { return nil }
    return MigrationPrecopyController(pageCount: 4, policy: policy)
  }

  func driveMigrationPrecopy(
    over connection: MigrationNetworkSourceConnection,
    controller: inout MigrationPrecopyController,
    cancellation: @escaping () -> Bool
  ) -> Result<MigrationPrecopyOutcome, MigrationPrecopyFailure>? {
    if let precopyFailure { return .failure(precopyFailure) }
    return connection.drivePrecopy(
      controller: &controller,
      sampleDirty: { merge in merge(0, [0]) },
      read: { self.rig.readMemory($0) },
      cancellation: cancellation)
  }

  func stopAndCaptureMigration(
    over connection: MigrationNetworkSourceConnection,
    controller: inout MigrationPrecopyController,
    destinationMemoryDurable: Bool,
    cancellation: @escaping () -> Bool
  ) -> Bool {
    captureAttempts += 1
    guard !failCapture else { return false }
    return connection.stopAndCaptureBlocking(
      cpusExited: true,
      dmaDrained: true,
      inputsFrozen: true,
      dirtyWords: [0],
      irqTimerSaved: true,
      destinationMemoryDurable: destinationMemoryDurable,
      readMemory: { self.rig.readMemory($0) },
      cpuState: { index in [0xc0, UInt8(index)] },
      deviceState: { index in [0xd0, UInt8(index)] },
      cancellation: cancellation)
  }

  func migrationStoragePlan() -> MigrationStoragePlan? { storagePlanValue }

  func emitMigrationStorage(
    over connection: MigrationNetworkSourceConnection,
    cancellation: @escaping () -> Bool
  ) -> Bool {
    guard !failStorageEmission else { return false }
    guard let object = storagePlanValue.objects.first, storagePlanValue.objects.count == 1
    else { return storagePlanValue.objects.isEmpty }
    return connection.emitStorageBlocking(
      extents: { requested in requested == object ? storageExtents : nil },
      read: { requested, offset, count in
        guard requested == object, offset <= UInt64(storageBytes.count),
          count <= storageBytes.count - Int(offset)
        else { return nil }
        return Array(storageBytes[Int(offset)..<(Int(offset) + count)])
      },
      cancellation: cancellation)
  }

  @discardableResult func endMigrationDirtyTracking() -> Bool {
    dirtyTrackingEnded = true
    return true
  }
}

private func sourceRunWaitFor(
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

private func sourceRunLoopbackPair() throws -> (
  listener: MigrationNetworkListener, client: MigrationNetworkStream, server: MigrationNetworkStream
) {
  let listener = try #require(MigrationNetworkListener.listen(host: "127.0.0.1", service: "0"))
  let service = try #require(listener.localService)
  let client = try #require(MigrationNetworkStream.connect(host: "127.0.0.1", service: service))
  let server = try #require(listener.accept())
  return (listener, client, server)
}


private final class MigrationStorageMemoryBacking: @unchecked Sendable {
  let object: MigrationStorageObject
  private let lock = NSLock()
  private var bytes: [UInt8]
  private(set) var writeCount = 0
  var onFirstWrite: (@Sendable () -> Void)?

  init(object: MigrationStorageObject) {
    self.object = object
    bytes = [UInt8](repeating: 0, count: Int(object.byteCount))
  }

  func write(offset: UInt64, data: [UInt8]) -> Bool {
    lock.lock()
    guard offset <= UInt64(bytes.count), data.count <= bytes.count - Int(offset) else {
      lock.unlock()
      return false
    }
    bytes.replaceSubrange(Int(offset)..<(Int(offset) + data.count), with: data)
    writeCount += 1
    let action = writeCount == 1 ? onFirstWrite : nil
    lock.unlock()
    action?()
    return true
  }

  func zero(offset: UInt64, length: UInt64) -> Bool {
    lock.lock()
    guard length <= UInt64(Int.max), offset <= UInt64(bytes.count),
      Int(length) <= bytes.count - Int(offset)
    else {
      lock.unlock()
      return false
    }
    if length != 0 {
      bytes.replaceSubrange(Int(offset)..<(Int(offset) + Int(length)), with: repeatElement(0, count: Int(length)))
    }
    lock.unlock()
    return true
  }

  var contents: [UInt8] {
    lock.lock()
    defer { lock.unlock() }
    return bytes
  }

  var writes: Int {
    lock.lock()
    defer { lock.unlock() }
    return writeCount
  }
}

private final class MigrationReplacementDestinationBox: @unchecked Sendable {
  private let lock = NSLock()
  private var connection: MigrationNetworkDestinationConnection?

  func install(_ connection: MigrationNetworkDestinationConnection) {
    lock.lock()
    self.connection = connection
    lock.unlock()
  }

  func current() -> MigrationNetworkDestinationConnection? {
    lock.lock()
    defer { lock.unlock() }
    return connection
  }
}

private func makeStorageSourceRunConnections(
  keys: MigrationProvisionedKeys,
  destinationRig: ConfidentialEndpointRig,
  storagePlan: MigrationStoragePlan,
  backing: MigrationStorageMemoryBacking
) throws -> (
  source: MigrationNetworkSourceConnection,
  destination: MigrationNetworkDestinationConnection,
  listener: MigrationNetworkListener
) {
  let sourceTransfer = try #require(
    MigrationSourceTransfer(
      epoch: keys.epoch, memoryBytes: 4 * 4096, pageShift: 12,
      cpuCount: 2, requiredDevices: 0b10))
  let destinationTransfer = try #require(
    MigrationDestinationTransfer(
      epoch: keys.epoch, memoryBytes: 4 * 4096, pageShift: 12,
      cpuCount: 2, requiredDevices: 0b10, storagePlan: storagePlan))
  let sourceEndpoint = try #require(
    MigrationConfidentialSourceEndpoint(
      transfer: sourceTransfer, keys: keys, storagePlan: storagePlan))
  let destinationEndpoint = try #require(
    MigrationConfidentialDestinationEndpoint(transfer: destinationTransfer, keys: keys))
  let pair = try sourceRunLoopbackPair()
  let destinationConnection = MigrationNetworkDestinationConnection(
    endpoint: destinationEndpoint,
    stream: pair.server,
    writeMemory: { destinationRig.writeMemory($0, $1) },
    applyState: { destinationRig.applyState($0) },
    writeStorage: { backing.write(offset: $1, data: $2) },
    zeroStorage: { backing.zero(offset: $1, length: $2) })
  let destination = try #require(destinationConnection)
  let source = try #require(
    MigrationNetworkSourceConnection(endpoint: sourceEndpoint, stream: pair.client))
  return (source, destination, pair.listener)
}

private func makeSourceRunConnections(
  keys: MigrationProvisionedKeys,
  destinationRig: ConfidentialEndpointRig
) throws -> (
  sourceEndpoint: MigrationConfidentialSourceEndpoint,
  destinationEndpoint: MigrationConfidentialDestinationEndpoint,
  source: MigrationNetworkSourceConnection,
  destination: MigrationNetworkDestinationConnection,
  listener: MigrationNetworkListener
) {
  let (sourceEndpoint, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let pair = try sourceRunLoopbackPair()
  let destinationConnection = MigrationNetworkDestinationConnection(
    endpoint: destinationEndpoint,
    stream: pair.server,
    writeMemory: { destinationRig.writeMemory($0, $1) },
    applyState: { destinationRig.applyState($0) })
  let destination = try #require(destinationConnection)
  let source = try #require(
    MigrationNetworkSourceConnection(endpoint: sourceEndpoint, stream: pair.client))
  return (sourceEndpoint, destinationEndpoint, source, destination, pair.listener)
}

@Test func hostedSourceMigrationRunsCaptureCommitAndRetirementOverTcp() throws {
  let keys = try confidentialEndpointKeys()
  let sourceRig = ConfidentialEndpointRig()
  let destinationRig = ConfidentialEndpointRig()
  let machine = MigrationSourceRunMachine(rig: sourceRig)
  let endpoints = try makeSourceRunConnections(keys: keys, destinationRig: destinationRig)
  defer { _ = endpoints.listener.close() }
  var source = endpoints.source
  let destination = endpoints.destination
  defer {
    source.close()
    destination.close()
  }

  let acknowledger = Thread {
    if sourceRunWaitFor({
      destination.inspectEndpoint { $0.endpoint.session.control.phase == .committed }
    }) {
      _ = destination.finishCommitAcknowledgement(decisionDurable: { true })
    }
  }
  acknowledger.start()

  let result = HostMigrationSource.run(
    machine: machine,
    connection: &source,
    policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0),
    destinationMemoryDurable: { true },
    decisionDurable: { true })

  #expect(result == .migrated(MigrationPrecopyOutcome(
    completedPasses: 0, dirtyPages: 0, converged: true)))
  #expect(destinationRig.destination == sourceRig.source)
  #expect(destinationRig.appliedState.count == 4)
  #expect(machine.captureAttempts == 1)
  #expect(!machine.dirtyTrackingEnded)
  #expect(source.inspectEndpoint {
    $0.endpoint.session.transfer.checkpoint.phase == .retired
  })
}

@Test func hostedSourceMigrationReplacementConnectionCarriesTheWholeRun() throws {
  let keys = try confidentialEndpointKeys()
  let sourceRig = ConfidentialEndpointRig()
  let destinationRig = ConfidentialEndpointRig()
  let machine = MigrationSourceRunMachine(rig: sourceRig)
  let first = try makeSourceRunConnections(keys: keys, destinationRig: destinationRig)
  defer { _ = first.listener.close() }

  // Close both halves before any migration byte moves. The replacement then
  // has to establish its positions frontier before the runner may emit data.
  first.source.close()
  first.destination.close()

  let secondPair = try sourceRunLoopbackPair()
  defer { _ = secondPair.listener.close() }
  let replacementDestinationEndpoint = try #require(
    first.destination.inspectEndpoint {
      $0.replacementConnection(transport: keys.transport)
    })
  let replacementDestinationConnection = MigrationNetworkDestinationConnection(
    endpoint: replacementDestinationEndpoint,
    stream: secondPair.server,
    writeMemory: { destinationRig.writeMemory($0, $1) },
    applyState: { destinationRig.applyState($0) })
  let replacementDestination = try #require(replacementDestinationConnection)
  defer { replacementDestination.close() }

  var source = first.source
  defer { source.close() }
  let acknowledger = Thread {
    if sourceRunWaitFor({
      replacementDestination.inspectEndpoint { $0.endpoint.session.control.phase == .committed }
    }) {
      _ = replacementDestination.finishCommitAcknowledgement(decisionDurable: { true })
    }
  }
  acknowledger.start()

  let replacement: HostMigrationSource.Replacement = { current, _ in
    current.replacementConnection(transport: keys.transport, stream: secondPair.client)
  }
  let result = HostMigrationSource.run(
    machine: machine,
    connection: &source,
    policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0),
    destinationMemoryDurable: { true },
    decisionDurable: { true },
    replacement: replacement)

  #expect(result == .migrated(MigrationPrecopyOutcome(
    completedPasses: 0, dirtyPages: 0, converged: true)))
  #expect(destinationRig.destination == sourceRig.source)
  #expect(destinationRig.appliedState.count == 4)
  #expect(source.inspectEndpoint {
    $0.endpoint.session.transfer.checkpoint.phase == .retired
  })
}

@Test func hostedSourceMigrationCancellationAbortsBeforeTheGuestStops() throws {
  let keys = try confidentialEndpointKeys()
  let sourceRig = ConfidentialEndpointRig()
  let destinationRig = ConfidentialEndpointRig()
  let machine = MigrationSourceRunMachine(rig: sourceRig)
  let endpoints = try makeSourceRunConnections(keys: keys, destinationRig: destinationRig)
  defer { _ = endpoints.listener.close() }
  var source = endpoints.source
  let destination = endpoints.destination
  defer {
    source.close()
    destination.close()
  }

  let result = HostMigrationSource.run(
    machine: machine,
    connection: &source,
    policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0),
    destinationMemoryDurable: { true },
    decisionDurable: { true },
    cancellation: { true })

  guard case .cancelled(let sourceStopped, let abortQueued) = result else {
    Issue.record("cancellation did not produce the pre-commit cancelled result")
    return
  }
  #expect(!sourceStopped)
  #expect(abortQueued)
  #expect(machine.dirtyTrackingEnded)
  #expect(destinationRig.destination.allSatisfy { $0 == 0 })
  #expect(destinationRig.appliedState.isEmpty)
  // Queueing is not delivery, but over a healthy loopback the authenticated
  // abort must resolve the destination epoch itself: the destination control
  // plane treats the source's pre-commit abort as its own abandonment.
  #expect(sourceRunWaitFor {
    destination.inspectEndpoint { $0.endpoint.session.control.phase == .abandoned }
  })
}
@Test func hostedSourceMigrationReportsAndFinishesCommittedAwaitingRetirement() throws {
  let keys = try confidentialEndpointKeys()
  let sourceRig = ConfidentialEndpointRig()
  let destinationRig = ConfidentialEndpointRig()
  let machine = MigrationSourceRunMachine(rig: sourceRig)
  let endpoints = try makeSourceRunConnections(keys: keys, destinationRig: destinationRig)
  defer { _ = endpoints.listener.close() }
  var source = endpoints.source
  let destination = endpoints.destination
  let originalSource = source
  defer {
    source.close()
    destination.close()
  }

  // Close exactly after the destination accepted commit but before any
  // acknowledgement exists. Retirement is then recoverable ownership evidence,
  // never a reason to make the stopped source runnable again.
  let closer = Thread {
    if sourceRunWaitFor({
      destination.inspectEndpoint { $0.endpoint.session.control.phase == .committed }
    }) {
      originalSource.close()
      destination.close()
    }
  }
  closer.start()

  let outcome = MigrationPrecopyOutcome(completedPasses: 0, dirtyPages: 0, converged: true)
  let result = HostMigrationSource.run(
    machine: machine,
    connection: &source,
    policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0),
    destinationMemoryDurable: { true },
    decisionDurable: { true })
  #expect(result == .committedAwaitingRetirement(outcome))
  #expect(source.inspectEndpoint {
    $0.endpoint.session.transfer.checkpoint.phase == .committed
  })

  let secondPair = try sourceRunLoopbackPair()
  defer { _ = secondPair.listener.close() }
  let replacementDestinationEndpoint = try #require(
    destination.inspectEndpoint {
      $0.replacementConnection(transport: keys.transport)
    })
  let replacementDestinationConnection = MigrationNetworkDestinationConnection(
    endpoint: replacementDestinationEndpoint,
    stream: secondPair.server,
    writeMemory: { destinationRig.writeMemory($0, $1) },
    applyState: { destinationRig.applyState($0) })
  let replacementDestination = try #require(replacementDestinationConnection)
  defer { replacementDestination.close() }
  let replacementSourceEndpoint = try #require(
    source.inspectEndpoint {
      $0.replacementConnection(transport: keys.transport)
    })
  var replacementSource = try #require(
    MigrationNetworkSourceConnection(endpoint: replacementSourceEndpoint, stream: secondPair.client))
  defer { replacementSource.close() }

  let acknowledger = Thread {
    if sourceRunWaitFor({
      replacementDestination.inspectEndpoint { $0.endpoint.session.control.phase == .committed }
    }) {
      _ = replacementDestination.finishCommitAcknowledgement(decisionDurable: { true })
    }
  }
  acknowledger.start()

  #expect(HostMigrationSource.finishRetirement(connection: &replacementSource))
  #expect(replacementSource.inspectEndpoint {
    $0.endpoint.session.transfer.checkpoint.phase == .retired
  })
}

@Test func hostedSourceMigrationStorageResumesExactlyAfterConnectionLoss() throws {
  let keys = try confidentialEndpointKeys()
  let sourceRig = ConfidentialEndpointRig()
  let destinationRig = ConfidentialEndpointRig()
  let object = try #require(MigrationStorageObject(kind: .disk, index: 0, byteCount: 3 * 1024 * 1024))
  let plan = try #require(MigrationStoragePlan(objects: [object]))
  let extent = try #require(MigrationStorageExtent(offset: 0, length: object.byteCount))
  let storageBytes = (0..<Int(object.byteCount)).map {
    UInt8(truncatingIfNeeded: ($0 / 4096) &+ ($0 % 251))
  }
  let machine = MigrationSourceRunMachine(
    rig: sourceRig, storagePlan: plan, storageBytes: storageBytes, storageExtents: [extent])
  let backing = MigrationStorageMemoryBacking(object: object)
  let first = try makeStorageSourceRunConnections(
    keys: keys, destinationRig: destinationRig, storagePlan: plan, backing: backing)
  defer { _ = first.listener.close() }
  var source = first.source
  let destination = first.destination
  let originalSource = source
  defer {
    source.close()
    destination.close()
  }

  let secondPair = try sourceRunLoopbackPair()
  defer { _ = secondPair.listener.close() }
  let replacementBox = MigrationReplacementDestinationBox()

  // The first accepted storage write is the uncertainty point: bytes after it
  // may or may not have left the source output queue. Closing both halves
  // there forces positions, not transport guesses, to select the resume byte.
  backing.onFirstWrite = {
    originalSource.close()
    destination.close()
  }

  let recovery = Thread {
    guard sourceRunWaitFor({ destination.status.closed }) else { return }
    guard let replacementDestinationEndpoint = destination.inspectEndpoint({
      $0.replacementConnection(transport: keys.transport)
    }), let replacementDestination = MigrationNetworkDestinationConnection(
      endpoint: replacementDestinationEndpoint,
      stream: secondPair.server,
      writeMemory: { destinationRig.writeMemory($0, $1) },
      applyState: { destinationRig.applyState($0) },
      writeStorage: { backing.write(offset: $1, data: $2) },
      zeroStorage: { backing.zero(offset: $1, length: $2) })
    else { return }
    replacementBox.install(replacementDestination)
    if sourceRunWaitFor({
      replacementDestination.inspectEndpoint { $0.endpoint.session.control.phase == .committed }
    }) {
      _ = replacementDestination.finishCommitAcknowledgement(decisionDurable: { true })
    }
  }
  recovery.start()

  let replacement: HostMigrationSource.Replacement = { current, _ in
    guard sourceRunWaitFor({ replacementBox.current() != nil })
    else { return nil }
    return current.replacementConnection(transport: keys.transport, stream: secondPair.client)
  }
  let result = HostMigrationSource.run(
    machine: machine,
    connection: &source,
    policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0),
    destinationMemoryDurable: { true },
    decisionDurable: { true },
    replacement: replacement)

  #expect(result == .migrated(MigrationPrecopyOutcome(
    completedPasses: 0, dirtyPages: 0, converged: true)))
  #expect(backing.contents == storageBytes)
  #expect(backing.writes == 3)
  #expect(destinationRig.destination == sourceRig.source)
  #expect(source.inspectEndpoint {
    $0.endpoint.session.transfer.checkpoint.phase == .retired
  })
  replacementBox.current()?.close()
}

@Test func hostedSourceMigrationDirtyLogFailureAbortsBeforeTheGuestStops() throws {
  let keys = try confidentialEndpointKeys()
  let sourceRig = ConfidentialEndpointRig()
  let destinationRig = ConfidentialEndpointRig()
  let machine = MigrationSourceRunMachine(rig: sourceRig)
  machine.precopyFailure = .dirtyLog
  let endpoints = try makeSourceRunConnections(keys: keys, destinationRig: destinationRig)
  defer { _ = endpoints.listener.close() }
  var source = endpoints.source
  let destination = endpoints.destination
  defer {
    source.close()
    destination.close()
  }

  let result = HostMigrationSource.run(
    machine: machine,
    connection: &source,
    policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0),
    destinationMemoryDurable: { true },
    decisionDurable: { true })

  // A destructive dirty log that cannot be sampled is definite machine
  // evidence, not a network artifact: the migration fails while the source
  // keeps ownership with its guest never stopped, the abort record enters
  // the still healthy connection's queue and dirty ownership is released.
  #expect(result == .failed(.dirtyLog, sourceStopped: false, abortQueued: true))
  #expect(machine.dirtyTrackingEnded)
  #expect(machine.captureAttempts == 0)
  #expect(destinationRig.destination.allSatisfy { $0 == 0 })
  #expect(destinationRig.appliedState.isEmpty)
}

@Test func hostedSourceMigrationMemoryEmissionFailureIsNotNetworkEvidence() throws {
  let keys = try confidentialEndpointKeys()
  let sourceRig = ConfidentialEndpointRig()
  let destinationRig = ConfidentialEndpointRig()
  let machine = MigrationSourceRunMachine(rig: sourceRig)
  machine.precopyFailure = .dirtyPass
  let endpoints = try makeSourceRunConnections(keys: keys, destinationRig: destinationRig)
  defer { _ = endpoints.listener.close() }
  var source = endpoints.source
  let destination = endpoints.destination
  defer {
    source.close()
    destination.close()
  }

  let result = HostMigrationSource.run(
    machine: machine,
    connection: &source,
    policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0),
    destinationMemoryDurable: { true },
    decisionDurable: { true })

  // The connection is healthy and its frontier exact when the machine
  // reports the failed pass, so the failure is memory emission evidence
  // rather than connection loss: there is nothing a replacement connection
  // could recover that this one cannot.
  #expect(result == .failed(.memoryEmission, sourceStopped: false, abortQueued: true))
  #expect(machine.dirtyTrackingEnded)
  #expect(machine.captureAttempts == 0)
}

@Test func hostedSourceMigrationCaptureFailureLeavesTheSourceRunnable() throws {
  let keys = try confidentialEndpointKeys()
  let sourceRig = ConfidentialEndpointRig()
  let destinationRig = ConfidentialEndpointRig()
  let machine = MigrationSourceRunMachine(rig: sourceRig)
  machine.failCapture = true
  let endpoints = try makeSourceRunConnections(keys: keys, destinationRig: destinationRig)
  defer { _ = endpoints.listener.close() }
  var source = endpoints.source
  let destination = endpoints.destination
  defer {
    source.close()
    destination.close()
  }

  let result = HostMigrationSource.run(
    machine: machine,
    connection: &source,
    policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0),
    destinationMemoryDurable: { true },
    decisionDurable: { true })

  // Terminal capture failure is the one stop-and-copy outcome after which
  // the machine adapter resumes the guest: the result must say the source
  // is not stopped even though ownership never moved.
  #expect(result == .failed(.capture, sourceStopped: false, abortQueued: true))
  #expect(machine.captureAttempts == 1)
  #expect(machine.dirtyTrackingEnded)
  #expect(destinationRig.appliedState.isEmpty)
}

@Test func hostedSourceMigrationUnavailableMachineFailsBeforeAnyEmission() throws {
  let keys = try confidentialEndpointKeys()
  let sourceRig = ConfidentialEndpointRig()
  let destinationRig = ConfidentialEndpointRig()
  let machine = MigrationSourceRunMachine(rig: sourceRig)
  machine.failPrecopyController = true
  let endpoints = try makeSourceRunConnections(keys: keys, destinationRig: destinationRig)
  defer { _ = endpoints.listener.close() }
  var source = endpoints.source
  let destination = endpoints.destination
  defer {
    source.close()
    destination.close()
  }

  let result = HostMigrationSource.run(
    machine: machine,
    connection: &source,
    policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0),
    destinationMemoryDurable: { true },
    decisionDurable: { true })

  #expect(result == .failed(.machineUnavailable, sourceStopped: false, abortQueued: true))
  #expect(machine.dirtyTrackingEnded)
  #expect(machine.captureAttempts == 0)
  #expect(destinationRig.destination.allSatisfy { $0 == 0 })
}

@Test func hostedSourceMigrationStorageFailureIsReportedWithTheGuestFenced() throws {
  let keys = try confidentialEndpointKeys()
  let sourceRig = ConfidentialEndpointRig()
  let destinationRig = ConfidentialEndpointRig()
  let object = try #require(MigrationStorageObject(kind: .disk, index: 0, byteCount: 3 * 1024 * 1024))
  let plan = try #require(MigrationStoragePlan(objects: [object]))
  let extent = try #require(MigrationStorageExtent(offset: 0, length: object.byteCount))
  let storageBytes = (0..<Int(object.byteCount)).map {
    UInt8(truncatingIfNeeded: ($0 / 4096) &+ ($0 % 251))
  }
  let machine = MigrationSourceRunMachine(
    rig: sourceRig, storagePlan: plan, storageBytes: storageBytes, storageExtents: [extent])
  machine.failStorageEmission = true
  let backing = MigrationStorageMemoryBacking(object: object)
  let endpoints = try makeStorageSourceRunConnections(
    keys: keys, destinationRig: destinationRig, storagePlan: plan, backing: backing)
  defer { _ = endpoints.listener.close() }
  var source = endpoints.source
  let destination = endpoints.destination
  defer {
    source.close()
    destination.close()
  }

  let result = HostMigrationSource.run(
    machine: machine,
    connection: &source,
    policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0),
    destinationMemoryDurable: { true },
    decisionDurable: { true })

  // Storage emission happens after terminal capture: the failure is exact,
  // but the source guest can never run again even though ownership has not
  // committed — `sourceStopped` is the fencing evidence the caller must
  // honour whichever way it resolves the machine afterwards.
  guard case .failed(let failure, let sourceStopped, _) = result else {
    Issue.record("storage failure did not produce the pre-commit failed result")
    return
  }
  #expect(failure == .storage)
  #expect(sourceStopped)
  #expect(machine.captureAttempts == 1)
  #expect(backing.contents.allSatisfy { $0 == 0 })
}

@Test func hostedSourceMigrationUnreplaceableConnectionLossKeepsSourceOwnership() throws {
  let keys = try confidentialEndpointKeys()
  let sourceRig = ConfidentialEndpointRig()
  let destinationRig = ConfidentialEndpointRig()
  let machine = MigrationSourceRunMachine(rig: sourceRig)
  let endpoints = try makeSourceRunConnections(keys: keys, destinationRig: destinationRig)
  defer { _ = endpoints.listener.close() }
  var source = endpoints.source
  let destination = endpoints.destination

  // Both halves are gone before any migration byte moves and the caller has
  // no replacement to offer. Ownership therefore stays with the source
  // exactly where it was; the abort could not even enter a queue, which the
  // result must say rather than claim.
  source.close()
  destination.close()

  let result = HostMigrationSource.run(
    machine: machine,
    connection: &source,
    policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0),
    destinationMemoryDurable: { true },
    decisionDurable: { true })

  #expect(result == .failed(.connectionUnavailable, sourceStopped: false, abortQueued: false))
  #expect(machine.dirtyTrackingEnded)
  #expect(machine.captureAttempts == 0)
  #expect(destinationRig.destination.allSatisfy { $0 == 0 })
  #expect(destinationRig.appliedState.isEmpty)
}

#endif
