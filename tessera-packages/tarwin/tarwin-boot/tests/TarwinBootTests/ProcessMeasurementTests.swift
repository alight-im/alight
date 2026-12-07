import TarwinBoot
import Testing

// hashlib.sha256(bytes(i % 256 for i in range(577))).digest()
private let expectedDigest: [UInt8] = [
  125, 24, 95, 227, 27, 66, 195, 87, 215, 172, 223, 224, 158, 76, 42, 135,
  136, 197, 155, 124, 179, 72, 182, 158, 235, 145, 108, 146, 118, 69, 126, 118,
]

@available(macOS 26, *)
private struct SequencePort: TpmPort {
  var bytes = Array(repeating: UInt8(0), count: 300)
  var consumed: [UInt8] = []
  var codes: [Int] = []
  let fault: Int
  var pcrMask: Int = 4
  var pcrValue = InlineArray<32, UInt8>(repeating: 0x3c)
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
  mutating func submit(_ n: UInt64) -> UInt64 {
    func be(_ at: Int, _ count: Int) -> Int {
      bytes[at..<at + count].reduce(0) { $0 << 8 | Int($1) }
    }
    let code = be(6, 4)
    codes.append(code)
    var result: [UInt8]
    guard be(2, 4) == n else { return 0 }
    switch code {
    case 0x17e:
      guard n == 20, be(0, 2) == 0x8001, be(10, 4) == 1, be(14, 2) == 11,
        be(16, 4) == 0x0300_0000 | (pcrMask << 8)
      else { return 0 }
      let before = codes.count == 1
      result = [
        0x80, 1, 0, 0, 0, 62, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 1, 0, 11, 3, 0, 4, 0, 0, 0, 0, 1, 0,
        32,
      ]
      result += (0..<32).map { pcrValue[$0] }
      result[22] = UInt8(pcrMask)
      if pcrMask == 3 {
        result[5] = 96
        result[27] = 2
        result += [0, 32] + Array(repeating: 0x71, count: 32)
        if fault == 13 { result[95] ^= 1 }
        if fault == 14 { result[63] = 31 }
        if fault == 15 { result[27] = 1 }
        if fault == 16 { result.removeLast() }
      }
      if fault == 12 { result[22] ^= 3 }
      if before && fault == 8 || !before && fault == 10 { result[60] ^= 1 }
      if !before && fault == 11 { result[22] = 8 }
    case 0x186:
      guard n == 14, be(0, 2) == 0x8001, be(10, 4) == 0x10 else { return 0 }
      consumed = []
      result = [0x80, 1, 0, 0, 0, 14, 0, 0, 0, 0, 0x80, 0, 0, 2]
      if fault == 1 { result[10] = 0x40 }
    case 0x15c, 0x185:
      let end = code == 0x185
      let s = end ? 14 : 10
      let at = end ? 42 : 29
      let pw: [UInt8] = [0x40, 0, 0, 9, 0, 0, 0, 0, 0]
      guard be(0, 2) == 0x8002, be(s, 4) == 0x8000_0002,
        be(s + 4, 4) == (end ? 18 : 9), Array(bytes[s + 8..<s + 17]) == pw,
        !end || (be(10, 4) == 10 && Array(bytes[s + 17..<s + 26]) == pw),
        be(at - 2, 2) == Int(n) - at
      else { return 0 }
      consumed += bytes[at..<Int(n)]
      let auth: [UInt8] = [0, 0, 1, 0, 0]
      if end {
        var hashedDigest = InlineArray<32, UInt8>(repeating: 0)
        consumed.withUnsafeBytes { input in
          if let hashed = bootMeasurementSHA256(input) { hashedDigest = hashed }
        }
        let sequencedDigest = (0..<32).map { hashedDigest[$0] }
        pcrValue = extendSHA256PCR(previous: pcrValue, event: hashedDigest)
        result =
          [0x80, 2, 0, 0, 0, 62, 0, 0, 0, 0, 0, 0, 0, 38, 0, 0, 0, 1, 0, 11] + sequencedDigest + auth
          + auth
        if fault == 3 { result[13] = 0 }
        if fault == 4 { result[19] = 12 }
        if fault == 5 { result[61] = 1 }
        if fault == 9 { result[22] ^= 1 }
        if (17...23).contains(fault) {
          let sha1 = [UInt8]([0, 4]) + [UInt8](repeating: 0x6a, count: 20)
          let sha256 = [UInt8]([0, 11]) + sequencedDigest
          var digests = sha1 + sha256
          var count: UInt8 = 2
          if fault == 18 { digests = sha256 + sha256 }
          if fault == 19 { digests = sha1; count = 1 }
          if fault == 20 { digests = sha1 + [0, 11] + Array(sequencedDigest.prefix(10)) }
          if fault == 21 { count = 3 }
          if fault == 22 { digests.append(0xff) }
          if fault == 23 { digests[1] = 0xff }
          let parameters = 4 + digests.count
          result = [0x80, 2, 0, 0, 0, UInt8(24 + parameters), 0, 0, 0, 0,
            0, 0, 0, UInt8(parameters), 0, 0, 0, count] + digests + auth + auth
        }
      } else {
        result = [0x80, 2, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0] + auth
        if fault == 2 { return 0 }
      }
    default: return 0
    }
    bytes.replaceSubrange(..<result.count, with: result)
    return UInt64(result.count)
  }
}

@available(macOS 26, *)
@Test func firmwarePCRPairMustMatchOneCompleteLiveRead() {
  for fault in [0, 8, 12, 13, 14, 15, 16] {
    var port = SequencePort(fault: fault, pcrMask: 3)
    let ok = matchesFirmwarePCRs(&port, archive: .init(repeating: 0x3c), configuration: .init(repeating: 0x71))
    #expect(ok == (fault == 0))
    #expect(port.codes == [0x17e])
  }
}

@available(macOS 26, *)
@Test func coldPCRReadRequiresTheRequestedBankIndexAndDigest() {
  for index: UInt8 in [8, 9, 10, 11, 12] {
    for fault in [0, 8, 12] {
      var port = SequencePort(fault: fault, pcrMask: 1 << (index - 8))
      let match = matchesBootPCR(&port, index: index, expected: .init(repeating: 0x3c))
      #expect(match == (fault == 0))
      #expect(port.codes == [0x17e])
    }
  }
  var port = SequencePort(fault: 0)
  for index: UInt8 in [0, 7, 13, 255] {
    #expect(!matchesBootPCR(&port, index: index, expected: .init(repeating: 0)))
  }
  port.bytes = Array(repeating: 0, count: 61)
  #expect(!matchesBootPCR(&port, index: 8, expected: .init(repeating: 0)))
  #expect(port.codes.isEmpty)
}

@available(macOS 26, *)
@Test func measuresExactlyOneImageAndNeverPublishesAnAmbiguousEvent() throws {
  let image = (0..<577).map { UInt8(truncatingIfNeeded: $0) }
  let spec =
    Array("Spec ID Event03".utf8) + [0] + [0, 0, 0, 0, 0, 2, 0, 2, 1, 0, 0, 0, 11, 0, 32, 0, 0]
  var header = [UInt8](repeating: 0, count: 32)
  header[4] = 3
  header[28] = UInt8(spec.count)
  header += spec
  let trusted = try #require(image.withUnsafeBytes { input in
    header.withUnsafeBytes {
      processMeasurementExpectation(image: input, log: $0, initialPCR: .init(repeating: 0x3c))
    }
  })
  var shared = header + image + [UInt8](repeating: 0xa5, count: 100)
  let sharedBefore = shared
  var aliasState = MeasurementLog(used: UInt64(header.count), stopped: false)
  var aliasPort = SequencePort(fault: 0)
  #expect(!shared.withUnsafeMutableBytes { buffer in
    measureEarlyProcess(
      .init(rebasing: buffer[header.count..<header.count + image.count]),
      expected: trusted, port: &aliasPort, state: &aliasState, log: buffer, label: "init probe")
  })
  #expect(aliasState.stopped && aliasState.used == header.count)
  #expect(aliasPort.codes.isEmpty)
  #expect(shared == sharedBefore)
  for fault in Array(0...11) + Array(17...23) {
    var log = header + Array(repeating: UInt8(0xa5), count: fault == 6 ? 4 : 100)
    if fault == 7 { log[4] = 0 }
    let prefix = Array(log.prefix(header.count))
    var port = SequencePort(fault: fault)
    var state = MeasurementLog(used: UInt64(header.count), stopped: false)
    func run() -> Bool {
      image.withUnsafeBytes { im in
        log.withUnsafeMutableBytes {
          measureEarlyProcess(
            im, expected: trusted, port: &port, state: &state, log: $0, label: "init probe")
        }
      }
    }
    let ok = run()
    #expect(ok == (fault == 0 || fault == 17))
    #expect(Array(log.prefix(header.count)) == prefix)
    if ok {
      #expect(port.codes == [0x17e, 0x186, 0x15c, 0x15c, 0x185, 0x17e])
      #expect(port.consumed == image)
      let event = log.withUnsafeBytes { EventLogFormat($0)?.event($0, at: header.count) }
      #expect(event?.pcr == 10 && event?.payload.upperBound == Int(state.used))
      if let e = event { #expect(Array(log[e.sha256..<e.sha256 + 32]) == expectedDigest) }

      var unaligned = [UInt8](repeating: 0xa5, count: header.count + 104)
      var secondPort = SequencePort(fault: 0)
      var secondState = MeasurementLog(used: UInt64(header.count), stopped: false)
      let unalignedOK = image.withUnsafeBytes { im in
        unaligned.withUnsafeMutableBytes { buffer in
          guard let base = buffer.baseAddress else { return false }
          let offset = Int((4 - (UInt(bitPattern: base) + UInt(header.count)) % 4) % 4) + 1
          let target = UnsafeMutableRawBufferPointer(rebasing: buffer[offset..<buffer.count])
          for i in header.indices { target[i] = header[i] }
          guard measureEarlyProcess(
            im, expected: trusted, port: &secondPort, state: &secondState,
            log: target, label: "init probe") else { return false }
          let bytes = UnsafeRawBufferPointer(target)
          guard let event = EventLogFormat(bytes)?.event(bytes, at: header.count) else { return false }
          return event.pcr == 10 && event.payload.upperBound == Int(secondState.used)
            && Array(bytes[event.sha256..<event.sha256 + 32]) == expectedDigest
        }
      }
      #expect(unalignedOK)
    } else {
      #expect(state.stopped && state.used == header.count)
      let operations = port.codes
      #expect(!run())
      #expect(port.codes == operations)
      if fault == 6 || fault == 7 { #expect(operations.isEmpty) }
      if fault == 8 { #expect(operations == [0x17e]) }
    }
  }
}

@available(macOS 26, *)
@Test func processMeasurementStreamsALargePinnedImageExactlyOnce() throws {
  let image = (0..<(1 << 20)).map { UInt8(truncatingIfNeeded: $0 * 31 + ($0 >> 8)) }
  let spec =
    Array("Spec ID Event03".utf8) + [0] + [0, 0, 0, 0, 0, 2, 0, 2, 1, 0, 0, 0, 11, 0, 32, 0, 0]
  var log = [UInt8](repeating: 0, count: 32)
  log[4] = 3
  log[28] = UInt8(spec.count)
  log += spec
  let start = log.count
  let trusted = try #require(image.withUnsafeBytes { input in
    log.withUnsafeBytes {
      processMeasurementExpectation(image: input, log: $0, initialPCR: .init(repeating: 0x3c))
    }
  })
  log += [UInt8](repeating: 0xa5, count: 128)
  var state = MeasurementLog(used: UInt64(start), stopped: false)
  var port = SequencePort(fault: 0)
  try #require(image.withUnsafeBytes { input in
    log.withUnsafeMutableBytes {
      measureEarlyProcess(input, expected: trusted, port: &port, state: &state, log: $0, label: "large init")
    }
  })
  #expect(port.consumed == image)
  #expect(state.used > UInt64(start) && !state.stopped)
  let expectedImageDigest = image.withUnsafeBytes { input -> [UInt8] in
    guard let digest = bootMeasurementSHA256(input) else { return [] }
    return (0..<32).map { digest[$0] }
  }
  try log.withUnsafeBytes { bytes in
    let format = try #require(EventLogFormat(bytes))
    let event = try #require(format.event(bytes, at: start))
    #expect(Array(bytes[event.sha256..<event.sha256 + 32]) == expectedImageDigest)
  }
}

@available(macOS 26, *)
@Test func processMeasurementPreservesEveryActiveDigestBank() throws {
  let image = (0..<577).map { UInt8(truncatingIfNeeded: $0) }
  let spec = Array("Spec ID Event03".utf8) + [0]
    + [0,0,0,0,0,2,0,2,2,0,0,0,4,0,20,0,11,0,32,0,0]
  var log = [UInt8](repeating: 0, count: 32)
  log[4] = 3
  log[28] = UInt8(spec.count)
  log += spec
  let start = log.count
  let expected = try #require(image.withUnsafeBytes { input in
    log.withUnsafeBytes {
      processMeasurementExpectation(image: input, log: $0, initialPCR: .init(repeating: 0x3c))
    }
  })
  log += [UInt8](repeating: 0xa5, count: 128)
  var state = MeasurementLog(used: UInt64(start), stopped: false)
  var port = SequencePort(fault: 17)
  try #require(image.withUnsafeBytes { input in
    log.withUnsafeMutableBytes {
      measureEarlyProcess(input, expected: expected, port: &port, state: &state, log: $0, label: "init")
    }
  })
  try log.withUnsafeBytes { bytes in
    let prefix = UnsafeRawBufferPointer(rebasing: bytes[..<Int(state.used)])
    let format = try #require(EventLogFormat(prefix))
    let event = try #require(format.event(prefix, at: start))
    #expect(Array(prefix[start + 8..<start + 12]) == [2, 0, 0, 0])
    #expect(Array(prefix[start + 12..<start + 14]) == [4, 0])
    #expect(Array(prefix[start + 14..<start + 34]) == [UInt8](repeating: 0x6a, count: 20))
    #expect(Array(prefix[event.sha256..<event.sha256 + 32]) == expectedDigest)
  }
}
