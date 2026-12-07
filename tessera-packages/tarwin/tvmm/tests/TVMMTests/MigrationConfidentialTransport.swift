import Testing

@testable import TVMM

private func confidentialHexBytes(_ text: String) -> [UInt8] {
  var digits: [UInt8] = []
  for character in text.utf8 {
    let value: UInt8
    switch character {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): value = character - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): value = character - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): value = character - UInt8(ascii: "A") + 10
    default: continue
    }
    digits.append(value)
  }
  var bytes: [UInt8] = []
  var index = 0
  while index + 1 < digits.count {
    bytes.append(digits[index] << 4 | digits[index + 1])
    index += 2
  }
  return bytes
}

private func confidentialBytes32(seed: UInt8) -> [UInt8] {
  (0..<32).map { seed &+ UInt8(truncatingIfNeeded: $0 * 11) }
}

private func confidentialKeys(epoch: UInt64 = 77) throws -> MigrationProvisionedKeys {
  let exporter = try #require(MigrationChannelExporter(confidentialBytes32(seed: 3)))
  let context = try #require(
    MigrationAttemptContext(
      epoch: epoch,
      machineIdentity: confidentialBytes32(seed: 10),
      sourceHostIdentity: confidentialBytes32(seed: 30),
      destinationHostIdentity: confidentialBytes32(seed: 60),
      attemptNonce: confidentialBytes32(seed: 90)))
  return try #require(provisionMigrationKeys(exporter: exporter, context: context))
}

private func confidentialPeers(
  epoch: UInt64 = 77, connection: UInt64 = 1
) throws -> (keys: MigrationProvisionedKeys, source: MigrationConfidentialPeer, destination: MigrationConfidentialPeer) {
  let keys = try confidentialKeys(epoch: epoch)
  let source = try #require(
    MigrationConfidentialPeer(
      role: .source, transport: keys.transport, epoch: epoch, connection: connection))
  let destination = try #require(
    MigrationConfidentialPeer(
      role: .destination, transport: keys.transport, epoch: epoch, connection: connection))
  return (keys, source, destination)
}

private func expectTransportFailure(
  _ result: Result<[MigrationConfidentialMessage], MigrationConfidentialTransportError>,
  _ expected: MigrationConfidentialTransportError
) {
  switch result {
  case .success(let messages):
    Issue.record("transport accepted \(messages.count) messages where \(expected) was required")
  case .failure(let error):
    #expect(error == expected)
  }
}

@Test func chacha20EncryptionMatchesRFC8439Vector() throws {
  let key = confidentialHexBytes("000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f")
  let nonce = confidentialHexBytes("000000000000004a00000000")
  let plaintext = confidentialHexBytes(
    "4c616469657320616e642047656e746c"
      + "656d656e206f662074686520636c6173"
      + "73206f66202739393a20496620492063"
      + "6f756c64206f6666657220796f75206f"
      + "6e6c79206f6e652074697020666f7220"
      + "746865206675747572652c2073756e73"
      + "637265656e20776f756c642062652069"
      + "742e")
  let ciphertext = try #require(
    MigrationChaCha20.xor(plaintext, key: key, nonce: nonce, initialCounter: 1))
  #expect(
    ciphertext
      == confidentialHexBytes(
        "6e2e359a2568f98041ba0728dd0d6981"
          + "e97e7aec1d4360c20a27afccfd9fae0b"
          + "f91b65c5524733ab8f593dabcd62b357"
          + "1639d624e65152ab8f530c359f0861d8"
          + "07ca0dbf500d6a6156a38e088a22b65e"
          + "52bc514d16ccf806818ce91ab7793736"
          + "5af90bbf74a35be6b40b8eedf2785e42874d"))
  #expect(
    MigrationChaCha20.xor(ciphertext, key: key, nonce: nonce, initialCounter: 1) == plaintext)
}

@Test func confidentialPeersRoundTripInBothDirectionsAcrossByteBoundaries() throws {
  var (_, source, destination) = try confidentialPeers()
  let first = Array("memory envelope bytes".utf8)
  let second = Array("control acknowledgement".utf8)
  let firstFrame = try source.protect(first).get()
  let secondFrame = try source.protect(Array("second memory envelope".utf8)).get()
  let controlFrame = try destination.protect(second).get()

  var stream = firstFrame + secondFrame + controlFrame
  // Bytes from the two directions travel in independent network directions even
  // when they share one host connection. Feed each peer only its inbound half;
  // concatenation here merely stresses arbitrary stream chunking.
  stream = firstFrame + secondFrame
  var messages: [MigrationConfidentialMessage] = []
  for index in stream.indices {
    messages.append(contentsOf: try destination.acceptInput([stream[index]]).get())
  }
  #expect(messages.count == 2)
  #expect(messages[0].direction == .sourceToDestination)
  #expect(messages[0].sequence == 1)
  #expect(messages[0].plaintext == first)
  #expect(messages[1].sequence == 2)
  #expect(messages[1].plaintext == Array("second memory envelope".utf8))
  #expect(destination.bufferedInputBytes == 0)

  var control: [MigrationConfidentialMessage] = []
  for index in controlFrame.indices {
    control.append(contentsOf: try source.acceptInput([controlFrame[index]]).get())
  }
  #expect(control.count == 1)
  #expect(control[0].direction == .destinationToSource)
  #expect(control[0].sequence == 1)
  #expect(control[0].plaintext == second)
  #expect((try? destination.finishInput().get()) != nil)
  #expect((try? source.finishInput().get()) != nil)
}

@Test func transportRefusesCiphertextAndTagTamperingBeforePlaintext() throws {
  var (_, source, destination) = try confidentialPeers()
  let plaintext = Array("guest memory must not be trusted".utf8)
  let frame = try source.protect(plaintext).get()

  var ciphertextTampered = frame
  ciphertextTampered[MigrationConfidentialTransportLimit.headerBytes + 3] ^= 1
  expectTransportFailure(destination.acceptInput(ciphertextTampered), .authenticationFailed)
  #expect(destination.inputIsFailed)

  var (_, secondSource, secondDestination) = try confidentialPeers()
  _ = secondSource
  var tagTampered = frame
  tagTampered[tagTampered.count - 1] ^= 1
  expectTransportFailure(secondDestination.acceptInput(tagTampered), .authenticationFailed)
  #expect(secondDestination.inputIsFailed)
}

@Test func exactSequencesRejectReplayReorderingAndReflection() throws {
  var (_, source, destination) = try confidentialPeers()
  let first = try source.protect(Array("one".utf8)).get()
  let second = try source.protect(Array("two".utf8)).get()
  #expect(try destination.acceptInput(first).get().count == 1)
  expectTransportFailure(destination.acceptInput(first), .sequenceMismatch)

  var (_, replaySource, replayDestination) = try confidentialPeers()
  _ = replaySource
  expectTransportFailure(replayDestination.acceptInput(second), .sequenceMismatch)

  var (_, reflectedSource, _) = try confidentialPeers()
  expectTransportFailure(reflectedSource.acceptInput(first), .wrongDirection)
}

@Test func replacementConnectionsUseFreshKeysAndResumeSequenceEvidence() throws {
  let (keys, initialSource, initialDestination) = try confidentialPeers()
  var source = initialSource
  let destination = initialDestination
  let oldFrame = try source.protect(Array("old connection".utf8)).get()
  var nextSource = try #require(source.replacementConnection(transport: keys.transport))
  var nextDestination = try #require(destination.replacementConnection(transport: keys.transport))

  var transplantedFrame = oldFrame
  transplantedFrame[16] = 2
  expectTransportFailure(nextDestination.acceptInput(transplantedFrame), .authenticationFailed)
  nextDestination = try #require(destination.replacementConnection(transport: keys.transport))
  let newPlaintext = Array("new connection".utf8)
  let newFrame = try nextSource.protect(newPlaintext).get()
  let messages = try nextDestination.acceptInput(newFrame).get()
  #expect(messages.count == 1)
  #expect(messages[0].sequence == 1)
  #expect(messages[0].plaintext == newPlaintext)
}

@Test func malformedTransportPrefixFailsBeforeAWholeHeaderArrives() throws {
  var (_, _, destination) = try confidentialPeers()
  expectTransportFailure(destination.acceptInput(Array("not ".utf8)), .malformed)
  #expect(destination.inputIsFailed)

  var (_, _, unsupported) = try confidentialPeers()
  // "TVMS" followed by revision zero is already impossible evidence after
  // six bytes; waiting for the rest of the header would only buffer hostile
  // input whose refusal is already certain.
  expectTransportFailure(unsupported.acceptInput([0x54, 0x56, 0x4d, 0x53, 0, 0]), .unsupportedVersion)
  #expect(unsupported.inputIsFailed)
}

@Test func malformedHeadersOversizedLengthsAndTruncationFailClosed() throws {
  var (_, source, destination) = try confidentialPeers()
  let frame = try source.protect(Array("bounded plaintext".utf8)).get()

  var badLength = frame
  badLength[32] = 0xff
  badLength[33] = 0xff
  badLength[34] = 0xff
  badLength[35] = 0xff
  expectTransportFailure(destination.acceptInput(badLength), .malformed)
  #expect(destination.inputIsFailed)

  var (_, _, truncatedDestination) = try confidentialPeers()
  #expect(truncatedDestination.acceptInput(Array(frame.dropLast())).map { $0.isEmpty } == .success(true))
  switch truncatedDestination.finishInput() {
  case .success: Issue.record("a partial confidential frame was a clean stream end")
  case .failure(let error): #expect(error == .truncated)
  }
  #expect(truncatedDestination.inputIsFailed)

  var (_, _, emptyDestination) = try confidentialPeers()
  #expect((try? emptyDestination.finishInput().get()) != nil)
}

@Test func protectedMigrationEnvelopeSurvivesConfidentialTransportEndToEnd() throws {
  let (keys, initialSource, initialDestination) = try confidentialPeers()
  var source = initialSource
  var destination = initialDestination
  let frame = MigrationFrame(epoch: 77, sequence: 1, pageShift: 12, content: .finish)
  let envelope = try #require(sealAuthenticatedMigrationMemoryFrame(key: keys.authentication, frame: frame))
  let protected = try source.protect(envelope).get()
  #expect(protected.count == envelope.count + MigrationConfidentialTransportLimit.frameOverhead)

  let messages = try destination.acceptInput(protected).get()
  #expect(messages.count == 1)
  #expect(messages[0].plaintext == envelope)
  switch openExactAuthenticatedMigrationMemoryFrame(key: keys.authentication, bytes: messages[0].plaintext) {
  case .failure(let error):
    Issue.record("authenticated migration frame did not survive transport: \(error)")
  case .success(let opened):
    #expect(opened == frame)
  }
}

@Test func manyFragmentedFramesRemainOrderedAndBufferBounded() throws {
  var (_, source, destination) = try confidentialPeers()
  var wire: [UInt8] = []
  var plaintexts: [[UInt8]] = []
  for index in 0..<96 {
    var plaintext = Array("frame \(index)".utf8)
    plaintext.append(contentsOf: [UInt8](repeating: UInt8(index), count: index % 37))
    plaintexts.append(plaintext)
    wire.append(contentsOf: try source.protect(plaintext).get())
  }

  var received: [[UInt8]] = []
  var position = 0
  let sizes = [1, 3, 17, 64, 2, 257]
  var sizeIndex = 0
  while position < wire.count {
    let count = min(sizes[sizeIndex % sizes.count], wire.count - position)
    let messages = try destination.acceptInput(Array(wire[position..<(position + count)])).get()
    received.append(contentsOf: messages.map(\.plaintext))
    #expect(destination.bufferedInputBytes <= MigrationConfidentialTransportLimit.frameBytes)
    position += count
    sizeIndex += 1
  }
  #expect(received == plaintexts)
  #expect(destination.bufferedInputBytes == 0)
}

@Test func plaintextBoundAndEmptyRecordsAreExplicitRefusals() throws {
  var (_, source, _) = try confidentialPeers()
  switch source.protect([]) {
  case .success: Issue.record("an empty confidential record was emitted")
  case .failure(let error): #expect(error == .plaintextTooLarge)
  }
  let largest = [UInt8](repeating: 0xa5, count: MigrationConfidentialTransportLimit.plaintextBytes)
  #expect((try? source.protect(largest).get()) != nil)
  switch source.protect(largest + [0]) {
  case .success: Issue.record("an overlarge confidential record was emitted")
  case .failure(let error): #expect(error == .plaintextTooLarge)
  }
}

@Test func refusedProtectionOfferPublishesNoSequence() throws {
  var (_, source, destination) = try confidentialPeers()
  let plaintext = Array("retry after output backpressure".utf8)
  var refusedCiphertext: [UInt8] = []
  let refused = source.protectWhenAccepted(plaintext) { ciphertext in
    refusedCiphertext = ciphertext
    return false
  }
  #expect((try? refused.get()) == false)
  #expect(!refusedCiphertext.isEmpty)

  var publishedCiphertext: [UInt8] = []
  let accepted = source.protectWhenAccepted(plaintext) { ciphertext in
    publishedCiphertext = ciphertext
    return true
  }
  #expect((try? accepted.get()) == true)
  let messages = try destination.acceptInput(publishedCiphertext).get()
  #expect(messages.count == 1)
  #expect(messages[0].sequence == 1)
  #expect(messages[0].plaintext == plaintext)
}
