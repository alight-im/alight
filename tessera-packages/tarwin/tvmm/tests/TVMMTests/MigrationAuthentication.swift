import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func migrationAuthKey(_ seed: UInt8 = 0x42) -> MigrationAuthenticationKey {
  MigrationAuthenticationKey([UInt8](repeating: seed, count: 32))!
}

private func migrationAuthHex(_ bytes: [UInt8]) -> String {
  bytes.map { String(format: "%02x", $0) }.joined()
}

private func migrationAuthFrame(epoch: UInt64 = 9, sequence: UInt64 = 0) throws -> MigrationFrame {
  let run = try #require(MigrationMemoryRun(firstPage: 2, pageCount: 2))
  var payload = [UInt8](repeating: 0x31, count: 4096)
  payload.append(contentsOf: [UInt8](repeating: 0x32, count: 4096))
  return MigrationFrame(epoch: epoch, sequence: sequence, pageShift: 12, content: .memory(run, payload))
}

@Test func migrationHmacSha256MatchesThePublicReferenceVector() {
  // RFC 4231 test case 1: twenty 0x0b key bytes over "Hi There". The
  // migration key type itself is fixed at 256 bits; this vector pins the
  // generic compression/padding behavior independent of that key contract.
  let digest = tvmmHmacSHA256(
    key: [UInt8](repeating: 0x0b, count: 20), chunks: [Array("Hi There".utf8)])
  #expect(
    migrationAuthHex(digest)
      == "b0344c61d8db38535ca8afceaf0bf12b881dc200c9833da726e9376c2e32cff7")
}

@Test func authenticatedMigrationFramesRoundTripAndDecodeAConcatenatedStream() throws {
  let key = migrationAuthKey()
  let first = try migrationAuthFrame(sequence: 0)
  let finish = MigrationFrame(epoch: 9, sequence: 1, pageShift: 12, content: .finish)
  let firstBytes = try #require(sealAuthenticatedMigrationMemoryFrame(key: key, frame: first))
  let finishBytes = try #require(sealAuthenticatedMigrationMemoryFrame(key: key, frame: finish))

  switch openExactAuthenticatedMigrationMemoryFrame(key: key, bytes: firstBytes) {
  case .success(let decoded): #expect(decoded == first)
  case .failure(let error): Issue.record("valid authenticated memory frame failed: \(error)")
  }
  switch openExactAuthenticatedMigrationMemoryFrame(key: key, bytes: finishBytes) {
  case .success(let decoded): #expect(decoded == finish)
  case .failure(let error): Issue.record("valid authenticated finish frame failed: \(error)")
  }

  let stream = firstBytes + finishBytes
  guard case .success(let openedFirst) = openAuthenticatedMigrationMemoryFrame(
    key: key, bytes: stream)
  else {
    Issue.record("concatenated stream's first authenticated frame was rejected")
    return
  }
  #expect(openedFirst.consumed == firstBytes.count)
  guard case .success(let openedSecond) = openAuthenticatedMigrationMemoryFrame(
    key: key, bytes: Array(stream[openedFirst.consumed...]))
  else {
    Issue.record("concatenated stream's second authenticated frame was rejected")
    return
  }
  #expect(openedSecond.frame == finish)
  #expect(openExactAuthenticatedMigrationMemoryFrame(key: key, bytes: stream + [0]) == .failure(.trailingBytes))
}

@Test func authenticatedStoppedStateFramesUseTheirOwnStreamLabel() throws {
  let key = migrationAuthKey(0x77)
  let state = MigrationStateFrame(
    epoch: 11, sequence: 4, content: .cpu(index: 3, payload: [1, 2, 3, 4]))
  let bytes = try #require(sealAuthenticatedMigrationStateFrame(key: key, frame: state))

  switch openExactAuthenticatedMigrationStateFrame(key: key, bytes: bytes) {
  case .success(let decoded): #expect(decoded == state)
  case .failure(let error): Issue.record("valid authenticated state frame failed: \(error)")
  }

  // The same epoch/sequence bytes are not a memory frame: stream identity is
  // inside the authentication, not just a transport convention.
  switch MigrationAuthentication.open(
    key: key, stream: .memory, direction: .sourceToDestination, bytes: bytes)
  {
  case .failure(let error): #expect(error == .wrongStream)
  case .success: Issue.record("stopped-state envelope opened as memory")
  }
}

@Test func migrationAuthenticationRejectsTamperingWithoutAFrameEffect() throws {
  let key = migrationAuthKey()
  let frame = try migrationAuthFrame()
  let valid = try #require(sealAuthenticatedMigrationMemoryFrame(key: key, frame: frame))

  func expectRejected(_ mutate: (inout [UInt8]) -> Void) {
    var changed = valid
    mutate(&changed)
    switch openExactAuthenticatedMigrationMemoryFrame(key: key, bytes: changed) {
    case .failure(let error):
      #expect(error == .authenticationFailed || error == .malformed || error == .wrongStream || error == .wrongDirection)
    case .success:
      Issue.record("tampered authenticated migration frame was accepted")
    }
  }

  expectRejected { $0[12] ^= 1 }  // outer epoch
  expectRejected { $0[20] ^= 1 }  // outer sequence
  expectRejected { $0[6] ^= 1 }  // stream
  expectRejected { $0[8] ^= 1 }  // direction
  expectRejected { $0[MigrationAuthentication.headerBytes] ^= 1 }  // inner frame
  expectRejected { $0[$0.count - 1] ^= 1 }  // tag

  #expect(
    openExactAuthenticatedMigrationMemoryFrame(
      key: migrationAuthKey(0x43), bytes: valid) == .failure(.authenticationFailed))
  switch MigrationAuthentication.open(
    key: key, stream: .memory, direction: .destinationToSource, bytes: valid)
  {
  case .failure(let error): #expect(error == .wrongDirection)
  case .success: Issue.record("source-to-destination envelope opened in reverse")
  }
}

@Test func migrationAuthenticationBindsOuterPositionToCanonicalFrame() throws {
  let key = migrationAuthKey()
  let frame = try migrationAuthFrame(epoch: 9, sequence: 0)
  var payload = try #require(encodeMigrationFrame(frame))
  // Keep the inner frame canonical but move it to epoch eight, then honestly
  // authenticate that modified payload at outer epoch nine. Authentication
  // succeeds cryptographically; the binding check must still reject the
  // transplanted position.
  payload[8] = 8
  let transplanted = try #require(
    MigrationAuthentication.seal(
      key: key, stream: .memory, direction: .sourceToDestination,
      epoch: 9, sequence: 0, payload: payload))
  #expect(
    openExactAuthenticatedMigrationMemoryFrame(key: key, bytes: transplanted)
      == .failure(.frameMismatch))

  // An authenticated byte string that is not one complete canonical inner
  // frame never reaches the migration receiver.
  let invalidInner = try #require(
    MigrationAuthentication.seal(
      key: key, stream: .memory, direction: .sourceToDestination,
      epoch: 9, sequence: 0, payload: [1, 2, 3]))
  #expect(openExactAuthenticatedMigrationMemoryFrame(key: key, bytes: invalidInner) == .failure(.malformed))
}

@Test func migrationAuthenticationBoundsPayloadsAndReportsTruncation() throws {
  let key = migrationAuthKey()
  let tooLarge = [UInt8](repeating: 0, count: MigrationAuthenticationLimit.frameBytes + 1)
  #expect(
    MigrationAuthentication.seal(
      key: key, stream: .memory, direction: .sourceToDestination,
      epoch: 1, sequence: 0, payload: tooLarge) == nil)

  let frame = try migrationAuthFrame()
  let valid = try #require(sealAuthenticatedMigrationMemoryFrame(key: key, frame: frame))
  #expect(
    openExactAuthenticatedMigrationMemoryFrame(
      key: key, bytes: Array(valid[..<(MigrationAuthentication.envelopeOverhead - 1)]))
      == .failure(.truncated))
  #expect(
    openExactAuthenticatedMigrationMemoryFrame(key: key, bytes: Array(valid.dropLast()))
      == .failure(.truncated))
}

private func migrationAuthNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Sealing/opening one bounded frame is fixed HMAC work over that frame. Its
/// cost must not grow with migration history: only the current frame, key and
/// fixed header enter the operation.
@Test func migrationAuthenticationCostDoesNotGrowWithFrameHistory() throws {
  let key = migrationAuthKey()
  let payload = [UInt8](repeating: 0xa5, count: 4096)
  let iterations = 2_000
  let batch = 250
  var batchTimes: [UInt64] = []
  var accepted = 0
  var start = migrationAuthNanoseconds()
  for iteration in 0..<iterations {
    guard
      let sealed = MigrationAuthentication.seal(
        key: key, stream: .memory, direction: .sourceToDestination,
        epoch: 1, sequence: UInt64(iteration), payload: payload),
      case .success = MigrationAuthentication.open(
        key: key, stream: .memory, direction: .sourceToDestination, bytes: sealed)
    else { continue }
    accepted += 1
    if (iteration + 1) % batch == 0 {
      let end = migrationAuthNanoseconds()
      batchTimes.append(end - start)
      start = end
    }
  }
  #expect(accepted == iterations)
  let halves = batchTimes.count / 2
  let early = batchTimes[..<halves].sorted()[halves / 2]
  let late = batchTimes[halves...].sorted()[halves / 2]
  print("migration authentication batch times (ns per \(batch)): \(batchTimes)")
  // Debug Swift cryptographic scalar code is much slower than the optimized
  // production build, so this benchmark's assertion is the scaling invariant:
  // after warm-up, the same fixed-size operation must not become costlier as
  // sequence history grows. The printed batch times are the absolute-cost
  // measurement for comparison across builds and machines.
  #expect(late <= max(early * 2, 2_000_000))
}
