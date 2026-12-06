import Testing

@testable import TVMM

private func outputQueuePeer() throws -> MigrationConfidentialPeer {
  let secret = try #require(MigrationTransportSecret((0..<32).map { UInt8($0 &+ 17) }))
  return try #require(MigrationConfidentialPeer(role: .source, transport: secret, epoch: 9))
}

@Test func outputQueueAcceptsWholeFramesAndDrainsAcrossPartialWrites() throws {
  var peer = try outputQueuePeer()
  let first = try peer.protect(Array("first complete migration record".utf8)).get()
  let second = try peer.protect(Array("second complete migration record".utf8)).get()
  var queue = try #require(MigrationConfidentialOutputQueue(capacity: first.count + second.count))

  let firstAccepted = queue.accept(first)
  #expect(firstAccepted)
  #expect(!queue.canAccept(frameBytes: second.count + 1))
  let secondAccepted = queue.accept(second)
  #expect(secondAccepted)
  let refusedWhenFull = queue.accept(first)
  #expect(!refusedWhenFull)

  var network: [UInt8] = []
  while !queue.isEmpty {
    let drain = queue.drain { slice in
      let count = min(5, slice.count)
      network.append(contentsOf: slice.prefix(count))
      return count
    }
    #expect(drain.bytesWritten != 0)
    #expect(!drain.failed)
  }
  #expect(network == first + second)
  #expect(queue.queuedBytes == 0)
  let reacceptedAfterDrain = queue.accept(second)
  #expect(reacceptedAfterDrain)
}

@Test func outputQueueFailureRetainsOnlyTheUnacceptedSuffix() throws {
  var peer = try outputQueuePeer()
  let first = try peer.protect(Array("prefix".utf8)).get()
  let second = try peer.protect(Array("suffix".utf8)).get()
  var queue = try #require(MigrationConfidentialOutputQueue(capacity: first.count + second.count))
  let prefixAccepted = queue.accept(first)
  let suffixAccepted = queue.accept(second)
  #expect(prefixAccepted)
  #expect(suffixAccepted)

  var network: [UInt8] = []
  var calls = 0
  let failed = queue.drain { slice in
    calls += 1
    if calls == 1 {
      let count = min(3, slice.count)
      network.append(contentsOf: slice.prefix(count))
      return count
    }
    return nil
  }
  #expect(failed.failed)
  #expect(failed.bytesWritten == 3)
  #expect(!failed.queueIsEmpty)
  let retained = queue.queuedBytes
  #expect(retained == first.count + second.count - 3)

  let rest = queue.drain { slice in
    network.append(contentsOf: slice)
    return slice.count
  }
  #expect(!rest.failed)
  #expect(rest.queueIsEmpty)
  #expect(network == first + second)
}

@Test func replacementConnectionDropsOnlyUndrainedCiphertext() throws {
  var peer = try outputQueuePeer()
  let frame = try peer.protect(Array("uncertain network output".utf8)).get()
  var queue = try #require(MigrationConfidentialOutputQueue(capacity: frame.count))
  let uncertainAccepted = queue.accept(frame)
  #expect(uncertainAccepted)
  #expect(!queue.isEmpty)
  queue.dropForReplacementConnection()
  #expect(queue.isEmpty)
  #expect(queue.queuedBytes == 0)
  let replacementSecret = try #require(
    MigrationTransportSecret((0..<32).map { UInt8($0 &+ 91) }))
  var replacementPeer = try #require(peer.replacementConnection(transport: replacementSecret))
  let replacementFrame = try replacementPeer.protect(Array("uncertain network output".utf8)).get()
  let replacementAccepted = queue.accept(replacementFrame)
  #expect(replacementAccepted)
}

@Test func outputQueuePreservesMigrationEmissionBackpressureAtomically() throws {
  let keys = try confidentialEndpointKeys()
  let rig = ConfidentialEndpointRig()
  var (source, destination) = try makeConfidentialEndpoints(keys: keys)
  var tinyQueue = try #require(MigrationConfidentialOutputQueue(capacity: 1))

  // No migration frame fits the tiny queue. Emission is refused before
  // ciphertext acceptance, leaving both migration and confidential-transport
  // positions available for an exact retry.
  let interrupted = source.beginPrecopy(read: { rig.readMemory($0) }, emit: { _, bytes in
    tinyQueue.accept(bytes)
  })
  #expect(!interrupted)
  #expect(source.endpoint.session.transfer.initialMemoryCopiedPages == 0)

  var queue = try #require(
    MigrationConfidentialOutputQueue(capacity: MigrationConfidentialTransportLimit.frameBytes * 2))
  let copied = source.beginPrecopy(read: { rig.readMemory($0) }, emit: { _, bytes in
    queue.accept(bytes)
  })
  #expect(copied)
  var network: [UInt8] = []
  while !queue.isEmpty {
    _ = queue.drain { slice in
      let count = min(11, slice.count)
      network.append(contentsOf: slice.prefix(count))
      return count
    }
  }
  #expect(confidentialSuccess(feedConfidentialDestination(
    network, chunk: 23, destination: &destination, rig: rig)))
  #expect(rig.destination == rig.source)
}
