import LibTesseraNative
import TarwinSecurity
import TarwinSecurityService
import Testing

// Parity between the security service's canonical attestation transcript and
// statement-envelope writers and the borrowing allocation-free user reader.
// The cryptographic quote backend is deliberately outside these tests: this
// surface supplies exactly the bytes such a backend signs or verifies.

private func measurement(_ seed: UInt64) -> TarwinSecurity.Measurement256 {
  TarwinSecurity.Measurement256(
    w0: seed &+ 0x1000, w1: seed &+ 0x2000, w2: seed &+ 0x3000,
    w3: seed &+ 0x4000)
}

private func bootMeasurements() -> TarwinSecurity.BootMeasurements {
  TarwinSecurity.BootMeasurements(
    bootSet: measurement(1), bootConfiguration: measurement(2),
    earlyProcesses: measurement(3), systemSnapshot: measurement(4),
    softRebootBootSet: measurement(5))
}

private func installation() -> TarwinSecurityService.InstallationMode {
  TarwinSecurityService.InstallationMode(
    kind: .standard, developerMode: true, debugImage: false)
}

private func userMeasurement(_ seed: UInt64) -> LibTesseraNative.AttestationMeasurement {
  LibTesseraNative.AttestationMeasurement(
    w0: seed, w1: seed &+ 1, w2: seed &+ 2, w3: seed &+ 3)
}

private func userMeasurements(_ seed: UInt64) -> LibTesseraNative.AttestationMeasurements {
  LibTesseraNative.AttestationMeasurements(
    bootSet: userMeasurement(seed), bootConfiguration: userMeasurement(seed &+ 10),
    earlyProcesses: userMeasurement(seed &+ 20), systemSnapshot: userMeasurement(seed &+ 30),
    softRebootBootSet: userMeasurement(seed &+ 40))
}

private func canonicalMeasurements(
  _ value: LibTesseraNative.AttestationMeasurements
) -> TarwinSecurity.BootMeasurements {
  func measurement(_ value: LibTesseraNative.AttestationMeasurement) -> TarwinSecurity.Measurement256 {
    TarwinSecurity.Measurement256(w0: value.w0, w1: value.w1, w2: value.w2, w3: value.w3)
  }
  return TarwinSecurity.BootMeasurements(
    bootSet: measurement(value.bootSet),
    bootConfiguration: measurement(value.bootConfiguration),
    earlyProcesses: measurement(value.earlyProcesses),
    systemSnapshot: measurement(value.systemSnapshot),
    softRebootBootSet: measurement(value.softRebootBootSet))
}

private func canonicalEnvelope(
  nonce: [UInt8] = Array(16..<48), certificate: [UInt8] = Array(60..<97),
  quote: [UInt8] = Array(110..<210)
) throws -> [UInt8] {
  let count = try #require(
    attestationStatementWireByteCount(
      nonceBytes: nonce.count, identityCertificateBytes: certificate.count,
      quoteBytes: quote.count))
  var bytes = [UInt8](repeating: 0, count: count)
  let written = bytes.withUnsafeMutableBytes { output in
    nonce.withUnsafeBytes { nonceBytes in
      certificate.withUnsafeBytes { certificateBytes in
        quote.withUnsafeBytes { quoteBytes in
          writeAttestationStatementWire(
            measurements: bootMeasurements(), nonce: nonceBytes,
            identityCertificate: certificateBytes, quote: quoteBytes,
            mode: installation(), into: output)
        }
      }
    }
  }
  #expect(written == count)
  return bytes
}

private func expectMeasurement(
  _ actual: LibTesseraNative.AttestationMeasurement,
  _ expected: TarwinSecurity.Measurement256
) {
  #expect(actual.w0 == expected.w0)
  #expect(actual.w1 == expected.w1)
  #expect(actual.w2 == expected.w2)
  #expect(actual.w3 == expected.w3)
}

@Test func attestationEnvelopeParsesAndRebuildsTheCanonicalTranscript() throws {
  let envelope = try canonicalEnvelope()
  let nonce: [UInt8] = Array(16..<48)
  let certificate: [UInt8] = Array(60..<97)

  try envelope.withUnsafeBytes { wire in
    let statement = try #require(LibTesseraNative.AttestationStatement(wire: wire))
    let canonicalStatement = try #require(parseAttestationStatementWire(wire))
    let measurements = bootMeasurements()
    #expect(Array(statement.nonce) == canonicalStatement.nonce)
    #expect(Array(statement.identityCertificate) == canonicalStatement.identityCertificate)
    #expect(Array(statement.quote) == canonicalStatement.quote)
    expectMeasurement(statement.measurements.bootSet, measurements.bootSet)
    expectMeasurement(
      statement.measurements.bootConfiguration, measurements.bootConfiguration)
    expectMeasurement(statement.measurements.earlyProcesses, measurements.earlyProcesses)
    expectMeasurement(statement.measurements.systemSnapshot, measurements.systemSnapshot)
    expectMeasurement(
      statement.measurements.softRebootBootSet, measurements.softRebootBootSet)
    #expect(Array(statement.nonce) == nonce)
    #expect(Array(statement.identityCertificate) == certificate)
    #expect(Array(statement.quote) == Array<UInt8>(110..<210))
    #expect(statement.mode.kind == .standard)
    #expect(statement.mode.developerMode)
    #expect(!statement.mode.debugImage)

    let transcriptCount = try #require(statement.transcriptByteCount)
    var userTranscript = [UInt8](repeating: 0, count: transcriptCount)
    var canonicalTranscript = [UInt8](repeating: 0, count: transcriptCount)
    let userWritten = userTranscript.withUnsafeMutableBytes { output in
      statement.writeTranscript(into: output)
    }
    #expect(userWritten == transcriptCount)

    // Oversized caller storage is legal: exactly the transcript prefix is
    // written and bytes beyond it remain caller data.
    var large = [UInt8](repeating: 0xC3, count: transcriptCount + 17)
    let largeWritten = large.withUnsafeMutableBytes { output in
      statement.writeTranscript(into: output)
    }
    #expect(largeWritten == transcriptCount)
    #expect(Array(large[..<transcriptCount]) == userTranscript)
    #expect(Array(large[transcriptCount...]) == [UInt8](repeating: 0xC3, count: 17))

    let canonicalWritten = canonicalTranscript.withUnsafeMutableBytes { output in
      nonce.withUnsafeBytes { nonceBytes in
        certificate.withUnsafeBytes { certificateBytes in
          writeAttestationTranscript(
            measurements: measurements, nonce: nonceBytes,
            identityCertificate: certificateBytes, mode: installation(), into: output)
        }
      }
    }
    #expect(canonicalWritten == transcriptCount)
    #expect(userTranscript == canonicalTranscript)
  }
}

@Test func attestationEnvelopeRefusesNoncanonicalAndPartialEvidence() throws {
  let valid = try canonicalEnvelope()
  func rejected(_ bytes: [UInt8]) -> Bool {
    bytes.withUnsafeBytes { LibTesseraNative.AttestationStatement(wire: $0) == nil }
  }

  // Every truncation is absent evidence rather than a partial statement.
  for count in 0..<valid.count {
    #expect(rejected(Array(valid[..<count])))
  }
  #expect(rejected(valid + [0]))

  for (offset, byte) in [
    (0, UInt8(0)), (1, UInt8(0)), (2, UInt8(0)), (3, UInt8(0)),
    (4, UInt8(2)), (5, UInt8(4)), (6, UInt8(1)), (7, UInt8(1)),
    (20, UInt8(1)),
  ] {
    var damaged = valid
    damaged[offset] = byte
    #expect(rejected(damaged))
  }

  // The challenge rule is transcript policy: fewer than 128 bits or more
  // than the bounded 64-byte maximum cannot be evidence even when lengths
  // otherwise add up.
  #expect(LibTesseraNative.AttestationStatement.byteCount(
    nonceBytes: 15, identityCertificateBytes: 1, quoteBytes: 1) == nil)
  #expect(LibTesseraNative.AttestationStatement.byteCount(
    nonceBytes: 65, identityCertificateBytes: 1, quoteBytes: 1) == nil)
  #expect(LibTesseraNative.AttestationStatement.byteCount(
    nonceBytes: 16, identityCertificateBytes: 0, quoteBytes: 1) == nil)
  #expect(LibTesseraNative.AttestationStatement.byteCount(
    nonceBytes: 16, identityCertificateBytes: 1, quoteBytes: 0) == nil)
}

@Test func attestationTranscriptRefusesOverlapOrShortOutputBeforeWriting() throws {
  let envelope = try canonicalEnvelope()
  var copy = envelope
  try copy.withUnsafeMutableBytes { mutable in
    let wire = UnsafeRawBufferPointer(mutable)
    let statement = try #require(LibTesseraNative.AttestationStatement(wire: wire))

    // The whole backing is overlapping output, so the transcript writer may
    // not overwrite evidence while reading it. It also may not write a
    // partial prefix.
    #expect(statement.writeTranscript(into: mutable) == nil)
    #expect(Array(mutable) == envelope)
  }

  try envelope.withUnsafeBytes { wire in
    let statement = try #require(LibTesseraNative.AttestationStatement(wire: wire))
    let count = try #require(statement.transcriptByteCount)
    var short = [UInt8](repeating: 0xA5, count: count - 1)
    let before = short
    short.withUnsafeMutableBytes { output in
      #expect(statement.writeTranscript(into: output) == nil)
    }
    #expect(short == before)
  }
}

@Test func attestationValidationComposesPolicyTranscriptAndCryptographicCallbacks() throws {
  let envelope = try canonicalEnvelope()
  let nonce: [UInt8] = Array(16..<48)
  let certificate: [UInt8] = Array(60..<97)
  let quote: [UInt8] = Array(110..<210)

  try envelope.withUnsafeBytes { wire in
    let statement = try #require(LibTesseraNative.AttestationStatement(wire: wire))
    let canonicalStatement = try #require(parseAttestationStatementWire(wire))
    let measurementStorage = UnsafeMutableBufferPointer<LibTesseraNative.AttestationMeasurements>
      .allocate(capacity: 1)
    defer { measurementStorage.deallocate() }
    measurementStorage[0] = statement.measurements
    let catalog = try #require(
      LibTesseraNative.AttestationMeasurementCatalog(
        sortedUnique: UnsafeBufferPointer(measurementStorage)))
    let canonicalCatalog = try #require(
      TarwinSecurityService.AttestationMeasurementCatalog([canonicalStatement.bootMeasurements]))

    func policy(
      expected: UnsafeRawBufferPointer, enrolledUserRoot: Bool, developerMode: Bool
    ) -> Bool {
      statement.policyHolds(
        expectedNonce: expected,
        trustedMeasurements: catalog,
        certifiedReleaseRoot: false,
        enrolledUserRoot: enrolledUserRoot,
        measuredDeveloperMode: developerMode,
        measuredDebugImage: false)
    }
    nonce.withUnsafeBytes { expected in
      #expect(policy(expected: expected, enrolledUserRoot: true, developerMode: true))
      #expect(!policy(expected: expected, enrolledUserRoot: false, developerMode: true))
      #expect(!policy(expected: expected, enrolledUserRoot: true, developerMode: false))
    }

    var wrongNonce = nonce
    wrongNonce[0] ^= 1
    wrongNonce.withUnsafeBytes { wrong in
      #expect(!policy(expected: wrong, enrolledUserRoot: true, developerMode: true))
    }

    let transcriptCount = try #require(statement.transcriptByteCount)
    var canonicalTranscript = [UInt8](repeating: 0, count: transcriptCount)
    let transcriptWritten = canonicalTranscript.withUnsafeMutableBytes { output in
      nonce.withUnsafeBytes { nonceBytes in
        certificate.withUnsafeBytes { certificateBytes in
          writeAttestationTranscript(
            measurements: bootMeasurements(), nonce: nonceBytes,
            identityCertificate: certificateBytes, mode: installation(), into: output)
        }
      }
    }
    #expect(transcriptWritten == transcriptCount)

    var userScratch = [UInt8](repeating: 0, count: transcriptCount)
    var canonicalScratch = [UInt8](repeating: 0, count: transcriptCount)
    var userIdentityCalls = 0
    var userQuoteCalls = 0
    let userValid = nonce.withUnsafeBytes { expected in
      userScratch.withUnsafeMutableBytes { scratch in
        statement.validateBound(
          expectedNonce: expected,
          trustedMeasurements: catalog,
          certifiedReleaseRoot: false,
          enrolledUserRoot: true,
          measuredDeveloperMode: true,
          measuredDebugImage: false,
          transcriptStorage: scratch,
          quoteValid: { transcript, quoteEvidence in
            userQuoteCalls += 1
            return Array(transcript) == canonicalTranscript && Array(quoteEvidence) == quote
          },
          identityChainValid: { identity in
            userIdentityCalls += 1
            return Array(identity) == certificate
          })
      }
    }
    #expect(userValid)
    #expect(userIdentityCalls == 1)
    #expect(userQuoteCalls == 1)

    var canonicalIdentityCalls = 0
    var canonicalQuoteCalls = 0
    let canonicalValid = canonicalScratch.withUnsafeMutableBytes { scratch in
      validBoundAttestation(
        canonicalStatement,
        expectedNonce: nonce,
        trustedMeasurements: canonicalCatalog,
        certifiedReleaseRoot: false,
        enrolledUserRoot: true,
        measuredDeveloperMode: true,
        measuredDebugImage: false,
        transcriptStorage: scratch,
        quoteValid: { transcript, quoteEvidence in
          canonicalQuoteCalls += 1
          return Array(transcript) == canonicalTranscript && Array(quoteEvidence) == quote
        },
        identityChainValid: { identity in
          canonicalIdentityCalls += 1
          return identity == certificate
        })
    }
    #expect(canonicalValid == userValid)
    #expect(canonicalIdentityCalls == 1)
    #expect(canonicalQuoteCalls == 1)
  }
}

@Test func attestationValidationRefusesTranscriptStorageOverlappingQuoteEvidence() throws {
  let envelope = try canonicalEnvelope()
  let transcriptCount = try #require(
    LibTesseraNative.AttestationStatement.transcriptByteCount(
      nonceBytes: 32, identityCertificateBytes: 37))
  var backing = envelope + [UInt8](repeating: 0, count: transcriptCount)
  let nonce: [UInt8] = Array(16..<48)

  try backing.withUnsafeMutableBytes { mutable in
    let wire = UnsafeRawBufferPointer(rebasing: mutable[..<envelope.count])
    let statement = try #require(LibTesseraNative.AttestationStatement(wire: wire))
    let measurementStorage = UnsafeMutableBufferPointer<LibTesseraNative.AttestationMeasurements>
      .allocate(capacity: 1)
    defer { measurementStorage.deallocate() }
    measurementStorage[0] = statement.measurements
    let catalog = try #require(
      LibTesseraNative.AttestationMeasurementCatalog(
        sortedUnique: UnsafeBufferPointer(measurementStorage)))
    let quoteStart = LibTesseraNative.AttestationStatement.fixedByteCount + nonce.count + 37
    let overlapping = UnsafeMutableRawBufferPointer(
      rebasing: mutable[quoteStart..<(quoteStart + transcriptCount)])
    var quoteCalls = 0
    let valid = nonce.withUnsafeBytes { expected in
      statement.validateBound(
        expectedNonce: expected,
        trustedMeasurements: catalog,
        certifiedReleaseRoot: false,
        enrolledUserRoot: true,
        measuredDeveloperMode: true,
        measuredDebugImage: false,
        transcriptStorage: overlapping,
        quoteValid: { _, _ in
          quoteCalls += 1
          return true
        },
        identityChainValid: { _ in true })
    }
    #expect(!valid)
    #expect(quoteCalls == 0)
  }
}

@Test func attestationMeasurementOrderMatchesTheCanonicalVerifierOrder() {
  for seed in [UInt64(1), 1_000, UInt64.max - 100] {
    let left = userMeasurements(seed)
    var right = userMeasurements(seed &+ 1)
    #expect((left < right) == (canonicalMeasurements(left) < canonicalMeasurements(right)))
    #expect((right < left) == (canonicalMeasurements(right) < canonicalMeasurements(left)))

    // The ordering is lexicographic in the five semantic measurements, not
    // a digest-of-the-tuple or an ordering by the last field alone.
    right = left
    right.systemSnapshot.w3 &+= 1
    #expect((left < right) == (canonicalMeasurements(left) < canonicalMeasurements(right)))
    right = left
    right.softRebootBootSet.w0 &+= 1
    #expect((left < right) == (canonicalMeasurements(left) < canonicalMeasurements(right)))
  }
}

@Test func attestationMeasurementCatalogRequiresCanonicalOrderAndMatchesExactly() throws {
  let count = 1_024
  let storage = UnsafeMutableBufferPointer<LibTesseraNative.AttestationMeasurements>.allocate(
    capacity: count)
  defer { storage.deallocate() }
  for index in 0..<count { storage[index] = userMeasurements(UInt64(index) * 100) }

  let catalog = try #require(
    LibTesseraNative.AttestationMeasurementCatalog(sortedUnique: UnsafeBufferPointer(storage)))
  #expect(catalog.count == count)
  #expect(catalog.contains(userMeasurements(0)))
  #expect(catalog.contains(userMeasurements(51100)))
  #expect(catalog.contains(userMeasurements(102300)))

  var canonicalTable: [TarwinSecurity.BootMeasurements] = []
  canonicalTable.reserveCapacity(count)
  for index in 0..<count {
    canonicalTable.append(canonicalMeasurements(userMeasurements(UInt64(index) * 100)))
  }
  let canonicalCatalog = try #require(
    TarwinSecurityService.AttestationMeasurementCatalog(canonicalTable))
  for seed in [UInt64(0), 51, 51100, 102300, 200000] {
    let measurement = userMeasurements(seed)
    #expect(catalog.contains(measurement) == canonicalCatalog.contains(canonicalMeasurements(measurement)))
  }

  var absent = userMeasurements(51100)
  absent.earlyProcesses.w2 &+= 1
  #expect(!catalog.contains(absent))
  #expect(!catalog.contains(userMeasurements(51)))

  storage[1] = storage[0]
  #expect(
    LibTesseraNative.AttestationMeasurementCatalog(sortedUnique: UnsafeBufferPointer(storage))
      == nil)

  storage[0] = userMeasurements(UInt64.max - 300)
  storage[count - 1] = userMeasurements(0)
  #expect(
    LibTesseraNative.AttestationMeasurementCatalog(sortedUnique: UnsafeBufferPointer(storage))
      == nil)
}

@Test func attestationEnvelopeGeometryScalesLinearlyInEvidenceBytes() throws {
  // A large but admissible identity certificate and quote move only the
  // variable tails. Parsing remains one fixed pass over boundary fields,
  // with no scan of certificate or quote content.
  let certificate = [UInt8](repeating: 0x42, count: 16_384)
  let quote = [UInt8](repeating: 0x24, count: 32_768)
  let envelope = try canonicalEnvelope(certificate: certificate, quote: quote)
  #expect(envelope.count == LibTesseraNative.AttestationStatement.fixedByteCount
    + 32 + certificate.count + quote.count)
  try envelope.withUnsafeBytes { wire in
    let statement = try #require(LibTesseraNative.AttestationStatement(wire: wire))
    #expect(statement.identityCertificate.count == certificate.count)
    #expect(statement.quote.count == quote.count)
    #expect(statement.transcriptByteCount == 192 + 32 + certificate.count)
  }
}

@Test func attestationServiceRequestIsCanonicalAndChallengeBounded() throws {
  let nonce = [UInt8](repeating: 0x5A, count: 32)
  var request = [UInt8](repeating: 0, count: 128)
  let length = try nonce.withUnsafeBytes { nonceBytes in
    try request.withUnsafeMutableBytes { output in
      try LibTesseraNative.AttestationProtocol.encodeRequestAttestation(
        nonce: nonceBytes, into: output)
    }
  }
  try request.withUnsafeBytes { raw in
    var decoder = try MessageDecoder(
      bytes: UnsafeRawBufferPointer(rebasing: raw[..<length]))
    #expect(decoder.header.transactionId == 0)
    #expect(decoder.header.flags.isEmpty)
    #expect(decoder.header.ordinal == LibTesseraNative.AttestationProtocol.requestAttestation)
    #expect(decoder.header.version == LibTesseraNative.AttestationProtocol.version)
    #expect(Array(try decoder.getBytes()) == nonce)
    try decoder.finish()
  }

  for count in [0, 15, 65, 128] {
    let badNonce = [UInt8](repeating: 1, count: count)
    badNonce.withUnsafeBytes { bad in
      request.withUnsafeMutableBytes { output in
        refused {
          _ = try LibTesseraNative.AttestationProtocol.encodeRequestAttestation(
            nonce: bad, into: output)
        }
      }
    }
  }

  // A 16-byte minimum challenge is canonical; a buffer too short for the
  // padded message is a local buffer failure, never a truncated request.
  let minimum = [UInt8](repeating: 2, count: 16)
  let minimumLength = try minimum.withUnsafeBytes { nonceBytes in
    try request.withUnsafeMutableBytes { output in
      try LibTesseraNative.AttestationProtocol.encodeRequestAttestation(
        nonce: nonceBytes, into: output)
    }
  }
  #expect(minimumLength == MessageHeader.byteCount + 8 + 16 + 8)
  var short = [UInt8](repeating: 0, count: MessageHeader.byteCount + 8)
  minimum.withUnsafeBytes { nonceBytes in
    short.withUnsafeMutableBytes { output in
      refused {
        _ = try LibTesseraNative.AttestationProtocol.encodeRequestAttestation(
          nonce: nonceBytes, into: output)
      }
    }
  }
}

@Test func attestationServiceReplyYieldsExactlyOneBorrowingStatement() throws {
  let envelope = try canonicalEnvelope()
  var reply = [UInt8](repeating: 0, count: 512)
  let replyLength = try envelope.withUnsafeBytes { envelopeBytes in
    try reply.withUnsafeMutableBytes { raw in
      var encoder = MessageEncoder(
        bytes: raw,
        header: MessageHeader(
          transactionId: 77,
          ordinal: LibTesseraNative.AttestationProtocol.requestAttestation,
          flags: [.response], version: LibTesseraNative.AttestationProtocol.version))
      encoder.put(bytes: envelopeBytes)
      return try encoder.finish()
    }
  }

  try reply.withUnsafeBytes { raw in
    let message = UnsafeRawBufferPointer(rebasing: raw[..<replyLength])
    let noHandles = UnsafeBufferPointer<Handle>(start: nil, count: 0)
    let statement = try LibTesseraNative.AttestationProtocol.requestAttestationReply(
      bytes: message, handles: noHandles, transactionId: 77)
    #expect(Array(statement.nonce) == (16..<48).map { UInt8($0) })
    #expect(statement.mode.kind == .standard)
    #expect(statement.mode.developerMode)

    refused {
      _ = try LibTesseraNative.AttestationProtocol.requestAttestationReply(
        bytes: message, handles: noHandles, transactionId: 78)
    }
    let oneHandle = [Handle(raw: 9)]
    try oneHandle.withUnsafeBufferPointer { handles in
      refused {
        _ = try LibTesseraNative.AttestationProtocol.requestAttestationReply(
          bytes: message, handles: handles, transactionId: 77)
      }
    }
    refused {
      _ = try LibTesseraNative.AttestationProtocol.requestAttestationReply(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<(replyLength + 8)]),
        handles: noHandles, transactionId: 77)
    }
  }

  // Corrupting one byte inside the embedded envelope makes the service's
  // answer malformed evidence rather than a partially usable statement.
  var damagedReply = reply
  damagedReply[MessageHeader.byteCount + 8] ^= 1
  try damagedReply.withUnsafeBytes { raw in
    let message = UnsafeRawBufferPointer(rebasing: raw[..<replyLength])
    refused {
      _ = try LibTesseraNative.AttestationProtocol.requestAttestationReply(
        bytes: message, handles: UnsafeBufferPointer(start: nil, count: 0),
        transactionId: 77)
    }
  }

  // A service error is the error of the call, not a malformed statement.
  let errorLength = try reply.withUnsafeMutableBytes { raw in
    var encoder = MessageEncoder(
      bytes: raw,
      header: MessageHeader(
        transactionId: 77,
        ordinal: LibTesseraNative.AttestationProtocol.requestAttestation,
        flags: [.response, .error], version: LibTesseraNative.AttestationProtocol.version))
    encoder.put(error: TesseraError(.notEntitled, detail: 91))
    return try encoder.finish()
  }
  do {
    try reply.withUnsafeBytes { raw in
      _ = try LibTesseraNative.AttestationProtocol.requestAttestationReply(
        bytes: UnsafeRawBufferPointer(rebasing: raw[..<errorLength]),
        handles: UnsafeBufferPointer(start: nil, count: 0), transactionId: 77)
    }
    Issue.record("a service error became an attestation statement")
  } catch let error as TesseraError {
    #expect(error.code == .notEntitled && error.detail == 91)
  } catch { Issue.record("unexpected error \(error)") }
}
