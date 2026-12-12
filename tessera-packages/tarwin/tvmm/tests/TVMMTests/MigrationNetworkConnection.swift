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

private final class MigrationNetworkConnectionRig: @unchecked Sendable {
  private let lock = NSLock()
  private var source: [UInt8]
  private var destination: [UInt8]
  private var states: [MigrationStateFrameContent] = []

  init(pages: Int = 4) {
    source = (0..<UInt64(pages)).flatMap { page in
      [UInt8](repeating: UInt8(truncatingIfNeeded: page + 1), count: 4096)
    }
    destination = [UInt8](repeating: 0, count: pages * 4096)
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
    guard offset <= UInt64(destination.count), bytes.count <= destination.count - Int(offset)
    else { return false }
    destination.replaceSubrange(Int(offset)..<(Int(offset) + bytes.count), with: bytes)
    return true
  }

  func applyState(_ content: MigrationStateFrameContent) -> Bool {
    lock.lock()
    states.append(content)
    lock.unlock()
    return true
  }

  func memoryMatches() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return destination == source
  }

  func stateCount() -> Int {
    lock.lock()
    defer { lock.unlock() }
    return states.count
  }
}

private func threadedLoopbackPair() throws -> (
  listener: MigrationNetworkListener, client: MigrationNetworkStream, server: MigrationNetworkStream
) {
  let listener = try #require(MigrationNetworkListener.listen(host: "127.0.0.1", service: "0"))
  let service = try #require(listener.localService)
  let client = try #require(MigrationNetworkStream.connect(host: "127.0.0.1", service: service))
  let server = try #require(listener.accept())
  return (listener, client, server)
}

private func migrationNetworkWaitFor(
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

@Test func threadedMigrationConnectionsCarryACompleteMigrationOverTcp() throws {
  let keys = try confidentialEndpointKeys()
  let rig = MigrationNetworkConnectionRig()
  let (sourceEndpoint, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let pair = try threadedLoopbackPair()
  defer { _ = pair.listener.close() }

  let destinationConnection = MigrationNetworkDestinationConnection(
    endpoint: destinationEndpoint,
    stream: pair.server,
    writeMemory: { rig.writeMemory($0, $1) },
    applyState: { rig.applyState($0) })
  let destination = try #require(destinationConnection)
  let source = try #require(
    MigrationNetworkSourceConnection(endpoint: sourceEndpoint, stream: pair.client))
  defer {
    source.close()
    destination.close()
  }

  // The destination's automatic initial positions record crosses the wire
  // without either side running a socket loop.
  #expect(migrationNetworkWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.lastPositions != nil }
  })

  #expect(source.beginPrecopy(read: { rig.readMemory($0) }))
  #expect(migrationNetworkWaitFor { rig.memoryMatches() })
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

  // Prepared is emitted by the destination reader itself once the machine is
  // installed, then carried back through the same confidential connection.
  #expect(migrationNetworkWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.preparedReceived }
  })
  #expect(rig.stateCount() == 4)

  #expect(!source.commit(sourceFenced: false, decisionDurable: true))
  #expect(source.commit(sourceFenced: true, decisionDurable: true))
  #expect(migrationNetworkWaitFor {
    destination.inspectEndpoint { $0.endpoint.session.transfer.phase == .committed }
  })

  #expect(destination.makeCommitAcknowledged(decisionDurable: true))
  #expect(migrationNetworkWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.canRetire }
  })
  #expect(source.retire())
  #expect(source.inspectEndpoint { $0.endpoint.session.transfer.checkpoint.phase == .retired })

  let sourceStatus = source.status
  let destinationStatus = destination.status
  #expect(sourceStatus.inputFailure == nil)
  #expect(destinationStatus.inputFailure == nil)
  #expect(!sourceStatus.output.failed)
  #expect(!destinationStatus.output.failed)
}

@Test func threadedMigrationReplacementConnectionsCarryPositionsAndOwnershipForward() throws {
  let keys = try confidentialEndpointKeys()
  let rig = MigrationNetworkConnectionRig()
  let (sourceEndpoint, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let firstPair = try threadedLoopbackPair()
  defer { _ = firstPair.listener.close() }

  let firstDestinationConnection = MigrationNetworkDestinationConnection(
    endpoint: destinationEndpoint,
    stream: firstPair.server,
    writeMemory: { rig.writeMemory($0, $1) },
    applyState: { rig.applyState($0) })
  let firstDestination = try #require(firstDestinationConnection)
  let firstSource = try #require(
    MigrationNetworkSourceConnection(endpoint: sourceEndpoint, stream: firstPair.client))

  #expect(firstSource.beginPrecopy(read: { rig.readMemory($0) }))
  #expect(
    firstSource.stopAndCapture(
      cpusExited: true,
      dmaDrained: true,
      inputsFrozen: true,
      dirtyWords: [0],
      irqTimerSaved: true,
      destinationMemoryDurable: true,
      readMemory: { rig.readMemory($0) },
      cpuState: { index in [0xc0, UInt8(index)] },
      deviceState: { index in [0xd0, UInt8(index)] }))
  #expect(migrationNetworkWaitFor {
    firstSource.inspectEndpoint { $0.endpoint.session.control.preparedReceived }
  })

  let secondPair = try threadedLoopbackPair()
  defer { _ = secondPair.listener.close() }
  let replacementDestination = try #require(
    firstDestination.replacementConnection(transport: keys.transport, stream: secondPair.server))
  let replacementSource = try #require(
    firstSource.replacementConnection(transport: keys.transport, stream: secondPair.client))
  defer {
    replacementSource.close()
    replacementDestination.close()
  }
  firstSource.close()
  firstDestination.close()

  // Replacement starts new TVMS connection sequences, while the migration
  // control and data positions carried in the endpoints remain continuous.
  #expect(migrationNetworkWaitFor {
    replacementSource.inspectEndpoint { $0.endpoint.session.control.lastPositions != nil }
  })
  #expect(replacementSource.commit(sourceFenced: true, decisionDurable: true))
  #expect(migrationNetworkWaitFor {
    replacementDestination.inspectEndpoint { $0.endpoint.session.transfer.phase == .committed }
  })
  #expect(replacementDestination.makeCommitAcknowledged(decisionDurable: true))
  #expect(migrationNetworkWaitFor {
    replacementSource.inspectEndpoint { $0.endpoint.session.control.canRetire }
  })
  #expect(replacementSource.retire())
  #expect(rig.memoryMatches())
}

@Test func threadedMigrationReplacementConnectionReadvertisesPreparedBeforeFurtherInput() throws {
  let keys = try confidentialEndpointKeys()
  let rig = ConfidentialEndpointRig()
  var (sourceEndpoint, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let data = try #require(emitConfidentialDataPlane(rig: rig, source: &sourceEndpoint))
  #expect(confidentialSuccess(feedConfidentialDestination(
    data, chunk: 11, destination: &destinationEndpoint, rig: rig)))
  #expect(destinationEndpoint.endpoint.session.transfer.phase == .prepared)

  let replacementSourceEndpoint = try #require(
    sourceEndpoint.replacementConnection(transport: keys.transport))
  let replacementDestinationEndpoint = try #require(
    destinationEndpoint.replacementConnection(transport: keys.transport))
  let pair = try threadedLoopbackPair()
  defer { _ = pair.listener.close() }
  let destinationConnection = MigrationNetworkDestinationConnection(
    endpoint: replacementDestinationEndpoint,
    stream: pair.server,
    writeMemory: { rig.writeMemory($0, $1) },
    applyState: { rig.applyState($0) })
  let destination = try #require(destinationConnection)
  let source = try #require(
    MigrationNetworkSourceConnection(endpoint: replacementSourceEndpoint, stream: pair.client))
  defer {
    source.close()
    destination.close()
  }

  // Data emission is gated until the replacement's initial positions record
  // arrives. Prepared was already true before any input on this connection;
  // the destination must advertise it immediately rather than waiting for
  // input that the source cannot be required to produce.
  #expect(!source.dataEmissionHasCurrentFrontier)
  #expect(migrationNetworkWaitFor { source.dataEmissionHasCurrentFrontier })
  #expect(migrationNetworkWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.preparedReceived }
  })
  #expect(source.status.inputFailure == nil)
  #expect(destination.status.inputFailure == nil)
}

@Test func threadedMigrationReplacementConnectionReacknowledgesAnUncertainCommit() throws {
  let keys = try confidentialEndpointKeys()
  let rig = ConfidentialEndpointRig()
  var (sourceEndpoint, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let data = try #require(emitConfidentialDataPlane(rig: rig, source: &sourceEndpoint))
  #expect(confidentialSuccess(feedConfidentialDestination(
    data, chunk: 11, destination: &destinationEndpoint, rig: rig)))

  var reverse: [UInt8] = []
  let positionsValue = destinationEndpoint.makePositions()
  reverse.append(contentsOf: try #require(positionsValue).ciphertext)
  let preparedValue = destinationEndpoint.makePrepared()
  reverse.append(contentsOf: try #require(preparedValue).ciphertext)
  #expect(confidentialSuccess(feedConfidentialSource(reverse, chunk: 7, source: &sourceEndpoint)))
  let commitValue = sourceEndpoint.commit(sourceFenced: true, decisionDurable: true)
  let commit = try #require(commitValue)
  #expect(confidentialSuccess(feedConfidentialDestination(
    commit.ciphertext, chunk: 5, destination: &destinationEndpoint, rig: rig)))
  #expect(destinationEndpoint.endpoint.session.transfer.phase == .committed)

  // This acknowledgement ciphertext is never delivered. Its emission bit is
  // endpoint history, not delivery evidence, so a replacement connection must
  // be able to carry the same idempotent acknowledgement fact again.
  let uncertainAcknowledgement = destinationEndpoint.makeCommitAcknowledged(decisionDurable: true)
  #expect(uncertainAcknowledgement != nil)

  let replacementSourceEndpoint = try #require(
    sourceEndpoint.replacementConnection(transport: keys.transport))
  let replacementDestinationEndpoint = try #require(
    destinationEndpoint.replacementConnection(transport: keys.transport))
  let recoveryPrefix = try #require(replacementDestinationEndpoint.reconnectionTransmissions())
  #expect(recoveryPrefix.map { $0.record.kind } == [.positions, .prepared, .commitAcknowledged])
  #expect(recoveryPrefix.map { $0.record.sequence } == [0, 1, 2])
  let pair = try threadedLoopbackPair()
  defer { _ = pair.listener.close() }
  let destinationConnection = MigrationNetworkDestinationConnection(
    endpoint: replacementDestinationEndpoint,
    stream: pair.server,
    writeMemory: { rig.writeMemory($0, $1) },
    applyState: { rig.applyState($0) })
  let destination = try #require(destinationConnection)
  let source = try #require(
    MigrationNetworkSourceConnection(endpoint: replacementSourceEndpoint, stream: pair.client))
  defer {
    source.close()
    destination.close()
  }

  let acknowledgementFinished = destination.finishCommitAcknowledgement(decisionDurable: { true })
  #expect(acknowledgementFinished)
  #expect(migrationNetworkWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.canRetire }
  })
  #expect(source.retire())
  #expect(source.inspectEndpoint {
    $0.endpoint.session.transfer.checkpoint.phase == .retired
  })
}

@Test func threadedMigrationConnectionsResumeAcrossOutputBackpressureAtScaleBenchmark() throws {
  let keys = try confidentialEndpointKeys()
  let pages = 1024
  let rig = MigrationNetworkConnectionRig(pages: pages)
  let memoryBytes = UInt64(pages * 4096)
  let (sourceEndpoint, destinationEndpoint) = try makeConfidentialEndpoints(
    keys: keys, memoryBytes: memoryBytes)
  let pair = try threadedLoopbackPair()
  defer { _ = pair.listener.close() }

  let destinationConnection = MigrationNetworkDestinationConnection(
    endpoint: destinationEndpoint,
    stream: pair.server,
    writeMemory: { rig.writeMemory($0, $1) },
    applyState: { rig.applyState($0) })
  let destination = try #require(destinationConnection)
  let source = try #require(
    MigrationNetworkSourceConnection(endpoint: sourceEndpoint, stream: pair.client))
  defer {
    source.close()
    destination.close()
  }
  #expect(migrationNetworkWaitFor {
    source.inspectEndpoint { $0.endpoint.session.control.lastPositions != nil }
  })

  let started = Date()
  var controller = try #require(
    MigrationPrecopyController(
      pageCount: UInt64(pages),
      policy: MigrationPrecopyPolicy(passLimit: 2, dirtyPageGoal: 0)))
  var sampleIsDirty = true
  let driven = source.drivePrecopy(
    controller: &controller,
    sampleDirty: { merge in
      if sampleIsDirty {
        sampleIsDirty = false
        return merge(0, [1])
      }
      sampleIsDirty = true
      return merge(0, [0])
    },
    read: { rig.readMemory($0) })
  #expect(driven == .success(.init(completedPasses: 1, dirtyPages: 0, converged: true)))
  #expect(migrationNetworkWaitFor { rig.memoryMatches() })

  let dirtyWords = [UInt64](repeating: 0, count: (pages + 63) / 64)
  #expect(
    source.stopAndCaptureBlocking(
      cpusExited: true,
      dmaDrained: true,
      inputsFrozen: true,
      dirtyWords: dirtyWords,
      irqTimerSaved: true,
      destinationMemoryDurable: true,
      readMemory: { rig.readMemory($0) },
      cpuState: { index in [0xc0, UInt8(index)] },
      deviceState: { index in [0xd0, UInt8(index)] }))
  #expect(migrationNetworkWaitFor {
    destination.inspectEndpoint { $0.endpoint.session.transfer.phase == .prepared }
  })
  print(
    "threaded migration network: \(memoryBytes) bytes over loopback TCP in",
    Date().timeIntervalSince(started), "seconds")
}

@Test func threadedMigrationDestinationRefusesUnauthenticatedNetworkInputWithoutMachineEffects() throws {
  let keys = try confidentialEndpointKeys()
  let rig = MigrationNetworkConnectionRig()
  let (_, destinationEndpoint) = try makeConfidentialEndpoints(keys: keys)
  let pair = try threadedLoopbackPair()
  defer {
    _ = pair.client.close()
    _ = pair.listener.close()
  }

  let destinationConnection = MigrationNetworkDestinationConnection(
    endpoint: destinationEndpoint,
    stream: pair.server,
    writeMemory: { rig.writeMemory($0, $1) },
    applyState: { rig.applyState($0) })
  let destination = try #require(destinationConnection)
  defer { destination.close() }

  // Bytes that are not a valid TVMS record are input failure, never plaintext
  // migration evidence. The first automatic positions frame legitimately goes
  // in the opposite direction and does not authenticate this input.
  #expect(pair.client.writeAll(Array("not a confidential migration record".utf8)))
  #expect(migrationNetworkWaitFor { destination.status.inputFailure != nil })
  #expect(!rig.memoryMatches())
  #expect(rig.stateCount() == 0)
  #expect(destination.inspectEndpoint { $0.endpoint.session.transfer.memoryNextSequence == 0 })
}

@Test func threadedMigrationOutputCapacityRejectsAPermanentlyUnsendableFrame() throws {
  let keys = try confidentialEndpointKeys()
  let (sourceEndpoint, _) = try makeConfidentialEndpoints(keys: keys)
  let pair = try threadedLoopbackPair()
  defer {
    _ = pair.client.close()
    _ = pair.server.close()
    _ = pair.listener.close()
  }
  #expect(
    MigrationNetworkSourceConnection(
      endpoint: sourceEndpoint,
      stream: pair.client,
      outputCapacity: migrationNetworkMinimumOutputCapacity - 1) == nil)
}
#endif
