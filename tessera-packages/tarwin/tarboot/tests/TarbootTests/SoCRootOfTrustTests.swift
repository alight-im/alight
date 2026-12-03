import KCore
import TarwinBoot
import Testing

@testable import Tarboot

/// A TPM that answers from a script and records what it was sent.
private struct ScriptedTPM: TpmPort {
  var data = [UInt8](repeating: 0, count: 256)
  var replies: [[UInt8]]
  var commands: [[UInt8]] = []
  func byteCount() -> UInt64 { UInt64(data.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { data[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { data[Int(offset)] = value }
  mutating func submit(_ size: UInt64) -> UInt64 {
    commands.append(Array(data[..<Int(size)]))
    guard !replies.isEmpty else { return 0 }
    let reply = replies.removeFirst()
    data.replaceSubrange(0..<reply.count, with: reply)
    return UInt64(reply.count)
  }
}

private func reply(code: UInt32) -> [UInt8] {
  [0x80, 0x01, 0, 0, 0, 10, UInt8(code >> 24), UInt8(code >> 16 & 255), UInt8(code >> 8 & 255),
   UInt8(code & 255)]
}

private let extended: [UInt8] = [0x80, 0x02, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0]

private func sha256(_ bytes: [UInt8]) -> [UInt8] {
  bytes.withUnsafeBytes { raw in
    guard let digest = bootMeasurementSHA256(raw) else { return [] }
    return (0..<32).map { digest[$0] }
  }
}

@Test func soCTPMStartsWhetherOrNotTheChainStartedIt() {
  var fresh = ScriptedTPM(replies: [reply(code: 0)])
  #expect(startSoCTPM(&fresh))
  var started = ScriptedTPM(replies: [reply(code: 0x100)])
  #expect(startSoCTPM(&started))
  var failed = ScriptedTPM(replies: [reply(code: 0x101)])
  #expect(!startSoCTPM(&failed))
  var silent = ScriptedTPM(replies: [])
  #expect(!startSoCTPM(&silent))
  // Both started TPMs were sent the same single well-formed command.
  #expect(fresh.commands == started.commands && fresh.commands.count == 1)
}

@Test func soCNVNamesFollowThePublicArea() {
  // Reference: SHA-256 of the marshalled TPMS_NV_PUBLIC, computed with
  // Python's hashlib.
  let reference: [UInt8] = [137, 196, 111, 125, 50, 198, 47, 211, 42, 43, 232, 55, 198, 231, 71, 69, 116, 44, 230, 39, 27, 77, 40, 145, 79, 60, 50, 88, 224, 97, 8, 148]
  guard let slot = socProtectedSlotNVName(), let floor = socSecurityFloorNVName() else {
    Issue.record("names are computable")
    return
  }
  #expect((0..<32).map { slot[$0] } == reference)
  #expect((0..<32).map { slot[$0] } != (0..<32).map { floor[$0] })
  let other = tpmNVIndexName(
    index: socProtectedSlotNVIndex + 1, attributes: 0x6204_1004, dataBytes: 16)
  #expect(other.map { name in (0..<32).map { name[$0] } } != reference)
}

@Test func soCMeasurementExtendsAndLogsBootSetThenConfiguration() {
  let bootSet = [UInt8]((0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 7) })
  let configuration = Array("{\"security-version\":7}".utf8)
  var storage = [UInt8](repeating: 0xff, count: 512)
  var tpm = ScriptedTPM(replies: [extended, extended])
  let (measured, used): (Bool, UInt64) = storage.withUnsafeMutableBytes { log in
    guard var state = beginSoCEventLog(log) else { return (false, 0) }
    let ok = bootSet.withUnsafeBytes { set in
      configuration.withUnsafeBytes { config in
        measureSoCBootSet(&tpm, state: &state, log: log, bootSet: set, configuration: config)
      }
    }
    return (ok, state.used)
  }
  #expect(measured)
  #expect(tpm.commands.count == 2)
  // The size announced to the kernel ahead of measurement is the real one.
  #expect(used == socBootSetEventLogBytes)

  // The log the kernel will replay names PCR 8 then PCR 9 with the digests
  // of exactly those bytes, and the TPM was sent the same digests.
  storage.withUnsafeBytes { log in
    let written = UnsafeRawBufferPointer(rebasing: log[..<Int(used)])
    guard let format = EventLogFormat(written),
      let first = format.event(written, at: format.firstEvent),
      let second = format.event(written, at: first.payload.upperBound)
    else {
      Issue.record("the log must parse as a crypto-agile TCG log")
      return
    }
    #expect(first.pcr == 8 && second.pcr == 9)
    #expect(Array(written[first.sha256..<first.sha256 + 32]) == sha256(bootSet))
    #expect(Array(written[second.sha256..<second.sha256 + 32]) == sha256(configuration))
    #expect(second.payload.upperBound == Int(used))
    func contains(_ command: [UInt8], _ digest: [UInt8]) -> Bool {
      guard command.count >= 32 else { return false }
      return (0...(command.count - 32)).contains { Array(command[$0..<$0 + 32]) == digest }
    }
    #expect(contains(tpm.commands[0], sha256(bootSet)))
    #expect(contains(tpm.commands[1], sha256(configuration)))
  }
}

@Test func soCMeasurementInDeveloperModeExtendsPCR9OnceMore() {
  let bootSet = [UInt8]((0..<700).map { UInt8(truncatingIfNeeded: $0 &* 5) })
  let configuration = Array("{\"flags\":[]}".utf8)
  func measure(developerMode: Bool) -> (log: [UInt8], commands: [[UInt8]])? {
    var storage = [UInt8](repeating: 0xff, count: 512)
    var tpm = ScriptedTPM(replies: [extended, extended, extended])
    let used: UInt64? = storage.withUnsafeMutableBytes { log in
      guard var state = beginSoCEventLog(log) else { return nil }
      let ok = bootSet.withUnsafeBytes { set in
        configuration.withUnsafeBytes { config in
          measureSoCBootSet(
            &tpm, state: &state, log: log, bootSet: set, configuration: config,
            developerMode: developerMode)
        }
      }
      return ok ? state.used : nil
    }
    guard let used else { return nil }
    // The size announced to the kernel ahead of measurement is the real one.
    #expect(used == socBootEventLogBytes(developerMode: developerMode))
    return (Array(storage[..<Int(used)]), tpm.commands)
  }
  guard let plain = measure(developerMode: false), let developer = measure(developerMode: true)
  else {
    Issue.record("both boots measure")
    return
  }
  // Developer mode is one more extension of PCR 9 behind the same two.
  #expect(plain.commands.count == 2 && developer.commands.count == 3)
  #expect(Array(developer.commands[..<2]) == plain.commands)
  #expect(Array(developer.log[..<plain.log.count]) == plain.log)
  // The kernel reads the mode back from the log, and both logs still record
  // the boot set.
  plain.log.withUnsafeBytes { #expect(eventLogDeveloperMode($0) == false) }
  developer.log.withUnsafeBytes { #expect(eventLogDeveloperMode($0) == true) }
  for log in [plain.log, developer.log] {
    log.withUnsafeBytes { raw in
      bootSet.withUnsafeBytes { #expect(eventLogRecordsBootSet(raw, bootSet: $0)) }
    }
  }
  // A TPM that refuses the third extension fails the boot.
  var storage = [UInt8](repeating: 0, count: 512)
  var refusing = ScriptedTPM(replies: [extended, extended, reply(code: 0x101)])
  storage.withUnsafeMutableBytes { log in
    guard var state = beginSoCEventLog(log) else { return }
    let ok = bootSet.withUnsafeBytes { set in
      measureSoCBootSet(
        &refusing, state: &state, log: log, bootSet: set, configuration: set,
        developerMode: true)
    }
    #expect(!ok && state.stopped)
  }
}

@Test func soCMeasurementFailureIsTerminal() {
  let bytes = [UInt8](repeating: 3, count: 64)
  var storage = [UInt8](repeating: 0, count: 512)
  var tpm = ScriptedTPM(replies: [extended, reply(code: 0x101), extended])
  storage.withUnsafeMutableBytes { log in
    guard var state = beginSoCEventLog(log) else { return }
    let ok = bytes.withUnsafeBytes { raw in
      measureSoCBootSet(&tpm, state: &state, log: log, bootSet: raw, configuration: raw)
    }
    #expect(!ok && state.stopped)
    let again = bytes.withUnsafeBytes { raw in
      measureSoCBootSet(&tpm, state: &state, log: log, bootSet: raw, configuration: raw)
    }
    #expect(!again)
  }
  #expect(tpm.commands.count == 2)
  var small = [UInt8](repeating: 0, count: 40)
  small.withUnsafeMutableBytes { #expect(beginSoCEventLog($0) == nil) }
}

@Test func soCMeasurementBenchmark() {
  let bootSet = [UInt8](repeating: 0x5a, count: 16 << 20)
  var storage = [UInt8](repeating: 0, count: 512)
  var tpm = ScriptedTPM(replies: [extended, extended, extended])
  let clock = ContinuousClock()
  var ok = false
  let elapsed = clock.measure {
    storage.withUnsafeMutableBytes { log in
      guard var state = beginSoCEventLog(log) else { return }
      ok = bootSet.withUnsafeBytes { set in
        measureSoCBootSet(
          &tpm, state: &state, log: log, bootSet: set,
          configuration: UnsafeRawBufferPointer(rebasing: set[..<64]), developerMode: true)
      }
    }
  }
  #expect(ok)
  print("SoC boot-set measurement: \(bootSet.count) bytes in \(elapsed)")
}

@Test func soCPlatformHierarchyIsClosedWithAnUnkeptSecret() {
  let random = [UInt8]((1...32).map { UInt8($0 &* 5) })
  let drawn: [UInt8] = [0x80, 0x01, 0, 0, 0, 44, 0, 0, 0, 0, 0, 32] + random
  let changed: [UInt8] = [0x80, 0x02, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0]
  var tpm = ScriptedTPM(replies: [drawn, changed])
  let clock = ContinuousClock()
  var locked = false
  let elapsed = clock.measure { locked = lockSoCPlatformHierarchy(&tpm) }
  #expect(locked)
  print("SoC platform hierarchy lock: \(elapsed)")
  // The new authorization is what the TPM drew, sent once, and no copy of it
  // stays in the command buffer.
  #expect(tpm.commands.count == 2)
  #expect(Array(tpm.commands[1].suffix(32)) == random)
  #expect(!(0...(tpm.data.count - 32)).contains { Array(tpm.data[$0..<$0 + 32]) == random })

  // A TPM that refuses the change, or gives no randomness, leaves the boot
  // unable to continue.
  var refused = ScriptedTPM(replies: [drawn, reply(code: 0x9a2)])
  #expect(!lockSoCPlatformHierarchy(&refused))
  var dry = ScriptedTPM(replies: [reply(code: 0x101)])
  #expect(!lockSoCPlatformHierarchy(&dry))
  #expect(dry.commands.count == 1)
}
