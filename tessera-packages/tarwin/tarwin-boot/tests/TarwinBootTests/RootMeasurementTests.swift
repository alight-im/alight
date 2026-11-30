@testable import TarwinBoot
import Testing

@available(macOS 26, *)
private struct RootTestPort: TpmPort {
  var bytes = [UInt8](repeating: 0, count: 128)
  var codes: [UInt32] = []
  let pcr: UInt8
  let digest, before, after: [UInt8]
  let fault: Int

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
  mutating func submit(_ size: UInt64) -> UInt64 {
    let code = UInt32(bytes[6]) << 24 | UInt32(bytes[7]) << 16
      | UInt32(bytes[8]) << 8 | UInt32(bytes[9])
    codes.append(code)
    let mask = UInt8(1) << (pcr - 8)
    var reply: [UInt8]
    switch code {
    case 0x17e:
      guard size == 20, bytes[18] == mask else { return 0 }
      let first = codes.count == 1
      var value = first ? before : after
      if (first && fault == 1) || (!first && fault == 3) { value[0] ^= 1 }
      reply = [128,1,0,0,0,62,0,0,0,0,0,0,0,1,0,0,0,1,0,11,3,0,mask,0,0,0,0,1,0,32] + value
    case 0x182:
      guard size == 65, bytes[13] == pcr, Array(bytes[33..<65]) == digest else { return 0 }
      if fault == 2 { return 0 }
      reply = [128,2,0,0,0,19,0,0,0,0,0,0,0,0,0,0,1,0,0]
    default: return 0
    }
    bytes.replaceSubrange(0..<reply.count, with: reply)
    return UInt64(reply.count)
  }
}

@available(macOS 26, *)
@Test func rootMeasurementChecksReplayAndLiveReadbackBeforePublication() {
  let spec = Array("Spec ID Event03".utf8) + [0] + [0,0,0,0,0,2,0,2,1,0,0,0,11,0,32,0,0]
  var prefix = [UInt8](repeating: 0, count: 32)
  prefix[4] = 3
  prefix[28] = UInt8(spec.count)
  prefix += spec
  let initial = InlineArray<32, UInt8>(repeating: 0x31)
  let digest = InlineArray<32, UInt8>(repeating: 0x42)
  let next = extendSHA256PCR(previous: initial, event: digest)
  let after = (0..<32).map { next[$0] }
  for (measurement, pcr): (RootMeasurement, UInt8) in [(.systemSnapshot, 11), (.softReboot, 12)] {
    for fault in 0...5 {
      var log = prefix + [UInt8](repeating: 0xa5, count: fault == 4 ? 4 : 100)
      if fault == 5 { log[4] = 0 }
      let original = Array(log.prefix(prefix.count))
      var state = MeasurementLog(used: UInt64(prefix.count), stopped: false)
      var port = RootTestPort(
        pcr: pcr, digest: [UInt8](repeating: 0x42, count: 32),
        before: [UInt8](repeating: 0x31, count: 32), after: after, fault: fault)
      func run() -> Bool {
        log.withUnsafeMutableBytes {
          measureRoot(measurement, digest: digest, initialPCR: initial, port: &port,
            state: &state, log: $0, label: "root")
        }
      }
      #expect(run() == (fault == 0))
      #expect(Array(log.prefix(prefix.count)) == original)
      if fault == 0 {
        #expect(port.codes == [0x17e, 0x182, 0x17e])
        #expect(!state.stopped)
        log.withUnsafeBytes { data in
          let event = EventLogFormat(data)?.event(data, at: prefix.count)
          #expect(event?.pcr == UInt32(pcr))
          #expect(event?.payload.upperBound == Int(state.used))
          if let event { #expect(Array(data[event.sha256..<event.sha256 + 32]) == port.digest) }
        }
      } else {
        #expect(state.stopped && state.used == UInt64(prefix.count))
        let commands = port.codes
        #expect(!run())
        #expect(port.codes == commands)
        if fault == 4 { #expect(commands == [0x17e]) }
        if fault == 5 { #expect(commands.isEmpty) }
      }
    }
  }
}

@available(macOS 26, *)
@Test func rootMeasurementRejectsWrappingLogBeforeTPMWrite() {
  let log = UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: UInt.max - 127), count: 256)
  var state = MeasurementLog(used: 64, stopped: false)
  var port = RootTestPort(
    pcr: 11, digest: [UInt8](repeating: 0, count: 32), before: [UInt8](repeating: 0, count: 32),
    after: [UInt8](repeating: 0, count: 32), fault: 0)
  #expect(!measureRoot(
    .systemSnapshot, digest: .init(repeating: 0), initialPCR: .init(repeating: 0),
    port: &port, state: &state, log: log, label: "root"))
  #expect(state.stopped && state.used == 64)
  #expect(port.codes.isEmpty)
}

@available(macOS 26, *)
@Test func rootMeasurementRefusesMultipleBanksBeforeTPMWrite() {
  let spec = Array("Spec ID Event03".utf8) + [0] + [0,0,0,0,0,2,0,2,2,0,0,0]
    + [11,0,32,0,4,0,20,0,0]
  var log = [UInt8](repeating: 0, count: 32)
  log[4] = 3
  log[28] = UInt8(spec.count)
  log += spec
  let used = log.count
  log += [UInt8](repeating: 0xa5, count: 100)
  let original = log
  var state = MeasurementLog(used: UInt64(used), stopped: false)
  var port = RootTestPort(
    pcr: 11, digest: [UInt8](repeating: 0, count: 32), before: [UInt8](repeating: 0, count: 32),
    after: [UInt8](repeating: 0, count: 32), fault: 0)
  log.withUnsafeMutableBytes {
    #expect(!measureRoot(
      .systemSnapshot, digest: .init(repeating: 0), initialPCR: .init(repeating: 0),
      port: &port, state: &state, log: $0, label: "root"))
  }
  #expect(port.codes.isEmpty)
  #expect(state.stopped && state.used == UInt64(used))
  #expect(log == original)
}

@available(macOS 26, *)
@Test func snapshotRootMustMatchAuthenticatedExpectation() {
  let spec = Array("Spec ID Event03".utf8) + [0] + [0,0,0,0,0,2,0,2,1,0,0,0,11,0,32,0,0]
  var header = [UInt8](repeating: 0, count: 32)
  header[4] = 3
  header[28] = UInt8(spec.count)
  header += spec
  var log = header + [UInt8](repeating: 0xa5, count: 100)
  let original = log
  let initial = InlineArray<32, UInt8>(repeating: 0)
  let expected = InlineArray<32, UInt8>(repeating: 0x11)
  let next = extendSHA256PCR(previous: initial, event: expected)
  var port = RootTestPort(
    pcr: 11, digest: [UInt8](repeating: 0x11, count: 32),
    before: [UInt8](repeating: 0, count: 32), after: (0..<32).map { next[$0] }, fault: 0)
  var state = MeasurementLog(used: UInt64(header.count), stopped: false)
  log.withUnsafeMutableBytes {
    #expect(!measureSystemSnapshotRoot(
      expected: expected, observed: .init(repeating: 0x12), initialPCR: initial,
      port: &port, state: &state, log: $0, label: "snapshot"))
  }
  #expect(state.stopped && state.used == UInt64(header.count))
  #expect(port.codes.isEmpty && log == original)
  state = MeasurementLog(used: UInt64(header.count), stopped: false)
  log.withUnsafeMutableBytes {
    #expect(measureSystemSnapshotRoot(
      expected: expected, observed: expected, initialPCR: initial,
      port: &port, state: &state, log: $0, label: "snapshot"))
  }
  #expect(port.codes == [0x17e, 0x182, 0x17e] && !state.stopped)
}

@available(macOS 26, *)
@Test func softRebootMeasuresTheExactBootSetBytes() {
  let spec = Array("Spec ID Event03".utf8) + [0] + [0,0,0,0,0,2,0,2,1,0,0,0,11,0,32,0,0]
  var header = [UInt8](repeating: 0, count: 32)
  header[4] = 3
  header[28] = UInt8(spec.count)
  header += spec
  var log = header + [UInt8](repeating: 0, count: 128)
  let archive = Array("abc".utf8)
  let hash: [UInt8] = [
    0xba,0x78,0x16,0xbf,0x8f,0x01,0xcf,0xea,0x41,0x41,0x40,0xde,0x5d,0xae,0x22,0x23,
    0xb0,0x03,0x61,0xa3,0x96,0x17,0x7a,0x9c,0xb4,0x10,0xff,0x61,0xf2,0x00,0x15,0xad,
  ]
  let initial = InlineArray<32, UInt8>(repeating: 0)
  var digest = InlineArray<32, UInt8>(repeating: 0)
  for i in 0..<32 { digest[i] = hash[i] }
  let expected = extendSHA256PCR(previous: initial, event: digest)
  var port = RootTestPort(
    pcr: 12, digest: hash, before: [UInt8](repeating: 0, count: 32),
    after: (0..<32).map { expected[$0] }, fault: 0)
  var state = MeasurementLog(used: UInt64(header.count), stopped: false)
  #expect(archive.withUnsafeBytes { input in
    log.withUnsafeMutableBytes {
      measureSoftRebootBootSet(
        archive: input, initialPCR: initial, port: &port, state: &state, log: $0, label: "boot")
    }
  })
  #expect(port.codes == [0x17e, 0x182, 0x17e])
  log.withUnsafeBytes { bytes in
    let event = EventLogFormat(bytes)?.event(bytes, at: header.count)
    #expect(event?.pcr == 12)
    if let event { #expect(Array(bytes[event.sha256..<event.sha256 + 32]) == hash) }
  }
  var emptyState = MeasurementLog(used: UInt64(header.count), stopped: false)
  var untouched = RootTestPort(
    pcr: 12, digest: hash, before: [UInt8](repeating: 0, count: 32),
    after: (0..<32).map { expected[$0] }, fault: 0)
  log.withUnsafeMutableBytes {
    #expect(!measureSoftRebootBootSet(
      archive: .init(start: nil, count: 0), initialPCR: initial, port: &untouched,
      state: &emptyState, log: $0, label: "boot"))
  }
  #expect(emptyState.stopped && emptyState.used == UInt64(header.count))
  #expect(untouched.codes.isEmpty)
  var shared = header + archive + [UInt8](repeating: 0, count: 128)
  let sharedBefore = shared
  var aliasState = MeasurementLog(used: UInt64(header.count), stopped: false)
  #expect(!shared.withUnsafeMutableBytes { buffer in
    measureSoftRebootBootSet(
      archive: .init(rebasing: buffer[header.count..<header.count + archive.count]),
      initialPCR: initial, port: &untouched, state: &aliasState, log: buffer, label: "boot")
  })
  #expect(aliasState.stopped && aliasState.used == header.count)
  #expect(untouched.codes.isEmpty)
  #expect(shared == sharedBefore)
}
