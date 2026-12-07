import TarbootSet
import Testing

@testable import TVMM
@testable import TVMMTarwin

private final class Entropy: VirtualTPMEntropySource {
  var next: UInt8 = 0
  func randomBytes(_ count: Int) -> [UInt8]? {
    (0..<count).map { _ in
      next &+= 1
      return next
    }
  }
}

private final class Clock: VirtualTPMClockSource {
  func monotonicNanoseconds() -> UInt64 { 1_000_000_000 }
}

private func be(_ value: UInt64, _ width: Int) -> [UInt8] {
  (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * (width - 1 - $0))) }
}

private func window(indexes: [VirtualTPMNVIndex] = []) throws -> TvmmTpmWindow {
  TvmmTpmWindow(
    tpm: try #require(VirtualTPM(
      entropy: Entropy(), clock: Clock(), platformAuthorization: [], indexes: indexes)))
}

/// A whole command through the window as a guest's driver sends it.
private func transact(_ window: TvmmTpmWindow, _ packet: [UInt8]) -> [UInt8] {
  window.write(offset: 0, width: 1, value: 0x02)
  window.write(offset: 0x18, width: 1, value: 0x40)
  for byte in packet { window.write(offset: 0x24, width: 1, value: UInt64(byte)) }
  window.write(offset: 0x18, width: 1, value: 0x20)
  var response: [UInt8] = []
  while window.read(offset: 0x18, width: 1) & 0x10 != 0 {
    response.append(UInt8(window.read(offset: 0x24, width: 1)))
  }
  window.write(offset: 0x18, width: 1, value: 0x40)
  window.write(offset: 0, width: 1, value: 0x20)
  return response
}

private func pcr(_ window: TvmmTpmWindow, _ index: Int) -> [UInt8] {
  var select: [UInt8] = [0, 0, 0]
  select[index / 8] = 1 << UInt8(index % 8)
  let response = transact(
    window, [0x80, 0x01, 0, 0, 0, 20, 0, 0, 0x01, 0x7e, 0, 0, 0, 1, 0, 0x0b, 3] + select)
  return response.count == 62 ? Array(response[30...]) : []
}

private func extend(_ window: TvmmTpmWindow, _ index: UInt8, _ digest: [UInt8]) -> Bool {
  var command: [UInt8] = [0x80, 0x02, 0, 0, 0, 65, 0, 0, 0x01, 0x82, 0, 0, 0, index]
  command += [0, 0, 0, 9, 0x40, 0, 0, 0x09, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0x00, 0x0b]
  command += digest
  let response = transact(window, command)
  return response.count >= 10 && response[6...9].allSatisfy { $0 == 0 }
}

/// VM-061: the measurements of a direct boot are in the PCRs the guest
/// reads, in the order they were made, and a PCR nothing was measured into
/// is at its reset value; a measurement that cannot be made is refused.
@Test func bootMeasurementsAreWhatTheGuestReadsFromItsPcrs() throws {
  let tpm = try window()
  let kernel: [UInt8] = Array("kernel".utf8)
  let disk: [UInt8] = Array("disk".utf8)
  let line: [UInt8] = Array("quiet".utf8)
  #expect(
    tpm.startAndMeasure([
      TvmmBootMeasurement(pcr: 8, measuring: kernel),
      TvmmBootMeasurement(pcr: 8, measuring: disk),
      TvmmBootMeasurement(pcr: 9, measuring: line),
    ]))
  let zero = [UInt8](repeating: 0, count: 32)
  let first = TPM2SHA256.hash(zero + TPM2SHA256.hash(kernel))
  #expect(pcr(tpm, 8) == TPM2SHA256.hash(first + TPM2SHA256.hash(disk)))
  #expect(pcr(tpm, 9) == TPM2SHA256.hash(zero + TPM2SHA256.hash(line)))
  #expect(pcr(tpm, 10) == zero)
  // The guest's own Startup finds the TPM started, as after a boot loader.
  let startup = transact(tpm, [0x80, 0x01, 0, 0, 0, 12, 0, 0, 0x01, 0x44, 0, 0])
  #expect(startup.count == 10 && startup[6...9] != [0, 0, 0, 0])
  #expect(pcr(tpm, 9) == TPM2SHA256.hash(zero + TPM2SHA256.hash(line)))

  let other = try window()
  #expect(!other.startAndMeasure([TvmmBootMeasurement(pcr: 24, measuring: kernel)]))
  // A second boot loader's start of a started TPM is refused.
  #expect(!tpm.startAndMeasure([]))
}

/// Accesses wider than a byte are the bytes at successive offsets, and the
/// localities the TPM does not have read as an absent device.
@Test func windowAccessesAreByteAccessesAtSuccessiveOffsets() throws {
  let tpm = try window()
  let whole = tpm.read(offset: 0xf00, width: 4)
  let bytes = (0..<4).map { tpm.read(offset: 0xf00 + UInt64($0), width: 1) }
  #expect(whole == bytes.enumerated().reduce(0) { $0 | $1.element << UInt64(8 * $1.offset) })
  #expect(whole != 0xffff_ffff)
  #expect(tpm.read(offset: 0x1f00, width: 4) == 0xffff_ffff)
  #expect(tpm.read(offset: 0x4000, width: 1) == 0xff)
  tpm.write(offset: 0x1000, width: 1, value: 0x02)
  #expect(tpm.read(offset: 0, width: 1) & 0x20 == 0)
}

/// A driver that takes the locality once and keeps it (Linux's) runs one
/// command after another, each armed by the ready request alone, and a
/// response it stopped reading does not stand in the next command's way.
@Test func commandsFollowEachOtherUnderOneHoldOfTheLocality() throws {
  let tpm = try window()
  #expect(tpm.startAndMeasure([]))
  tpm.write(offset: 0, width: 1, value: 0x02)
  func run(_ packet: [UInt8], reading limit: Int? = nil) -> [UInt8] {
    tpm.write(offset: 0x18, width: 1, value: 0x40)
    #expect(tpm.read(offset: 0x18, width: 1) & 0x40 != 0)
    for byte in packet { tpm.write(offset: 0x24, width: 1, value: UInt64(byte)) }
    #expect(tpm.read(offset: 0x18, width: 1) & 0x08 == 0)
    tpm.write(offset: 0x18, width: 1, value: 0x20)
    var response: [UInt8] = []
    while tpm.read(offset: 0x18, width: 1) & 0x10 != 0, response.count < limit ?? .max {
      response.append(UInt8(tpm.read(offset: 0x24, width: 1)))
    }
    return response
  }
  let random: [UInt8] = [0x80, 0x01, 0, 0, 0, 12, 0, 0, 0x01, 0x7b, 0, 8]
  let first = run(random)
  let cut = run(random, reading: 11)
  let third = run(random)
  #expect(first.count == 20 && cut.count == 11 && third.count == 20)
  #expect(first[6...9].allSatisfy { $0 == 0 } && third[6...9].allSatisfy { $0 == 0 })
  #expect(first[12...] != third[12...])
  // The interface says it has no interrupt to offer.
  #expect(tpm.read(offset: 0x14, width: 4) & 0xff == 0)
  #expect(tpm.read(offset: 0x08, width: 4) == 0)
}

/// §24.4: the stopped state carries the PCRs, the NV indexes and a
/// response the guest has half read into another machine's TPM, which
/// carries on from there; a record that is not this TPM's leaves it alone.
@Test func stoppedStateCarriesTheTpmAndItsTransportAcross() throws {
  func counter() throws -> VirtualTPMNVIndex {
    try #require(
      VirtualTPMNVIndex(
        index: 0x0100_0010, attributes: 0x6204_0011, data: [0, 0, 0, 0, 0, 0, 0, 7],
        authorization: []))
  }
  let source = try window(indexes: [try counter()])
  #expect(source.startAndMeasure([TvmmBootMeasurement(pcr: 8, measuring: [1, 2, 3])]))
  #expect(extend(source, 16, [UInt8](repeating: 0x5a, count: 32)))
  let held = (pcr(source, 8), pcr(source, 16))
  // NV_Increment under the platform's (empty) authorization.
  let handle: [UInt8] = [0x01, 0, 0, 0x10]
  let increment = transact(
    source,
    [0x80, 0x02, 0, 0, 0, 31, 0, 0, 0x01, 0x34] + be(UInt64(VirtualTPM.platformHandle), 4) + handle
      + [0, 0, 0, 9, 0x40, 0, 0, 0x09, 0, 0, 0, 0, 0])
  #expect(increment.count >= 10 && increment[6...9].allSatisfy { $0 == 0 })

  // A GetRandom the guest has read half the response of.
  source.write(offset: 0, width: 1, value: 0x02)
  source.write(offset: 0x18, width: 1, value: 0x40)
  for byte in [0x80, 0x01, 0, 0, 0, 12, 0, 0, 0x01, 0x7b, 0, 16] as [UInt8] {
    source.write(offset: 0x24, width: 1, value: UInt64(byte))
  }
  source.write(offset: 0x18, width: 1, value: 0x20)
  let head = (0..<14).map { _ in UInt8(source.read(offset: 0x24, width: 1)) }
  let state = source.stoppedState()

  func rest(_ window: TvmmTpmWindow) -> [UInt8] {
    var bytes: [UInt8] = []
    while window.read(offset: 0x18, width: 1) & 0x10 != 0 {
      bytes.append(UInt8(window.read(offset: 0x24, width: 1)))
    }
    window.write(offset: 0x18, width: 1, value: 0x40)
    window.write(offset: 0, width: 1, value: 0x20)
    return bytes
  }
  let target = try window(indexes: [try counter()])
  #expect(target.restoreStoppedState(state))
  let expected = rest(source)
  #expect(head.count + expected.count == 28)
  #expect(rest(target) == expected)
  #expect(pcr(target, 8) == held.0 && pcr(target, 16) == held.1)
  #expect(target.stoppedState() == source.stoppedState())
  // The counter went on from where it was.
  func count(_ window: TvmmTpmWindow) -> [UInt8] {
    let response = transact(
      window,
      [0x80, 0x02, 0, 0, 0, 35, 0, 0, 0x01, 0x4e] + handle + handle
        + [0, 0, 0, 9, 0x40, 0, 0, 0x09, 0, 0, 0, 0, 0, 0, 8, 0, 0])
    return Array(response.suffix(13).prefix(8))
  }
  #expect(count(target) == count(source) && count(target) != [0, 0, 0, 0, 0, 0, 0, 7])

  // A TPM with other indexes, and a cut record: refused, nothing changed.
  let plain = try window()
  #expect(plain.startAndMeasure([]))
  let before = plain.stoppedState()
  #expect(!plain.restoreStoppedState(state))
  #expect(!plain.restoreStoppedState(Array(before.dropLast())))
  #expect(!plain.restoreStoppedState(before + [0]))
  #expect(plain.stoppedState() == before)
  #expect(plain.restoreStoppedState(before))
}

/// Benchmark: a guest's command costs the same however many commands the
/// TPM has run and however many PCRs were extended before it, and taking
/// the stopped state costs the same after them.
@Test func tpmCommandAndStoppedStateCostDoNotGrowWithItsHistory() throws {
  let tpm = try window()
  #expect(tpm.startAndMeasure([]))
  let digest = [UInt8](repeating: 7, count: 32)
  func batch() -> Duration {
    let start = ContinuousClock.now
    for index in 0..<200 {
      #expect(extend(tpm, UInt8(index % 16), digest))
      #expect(tpm.stoppedState().count < 4096)
    }
    return ContinuousClock.now - start
  }
  var times: [Duration] = []
  for _ in 0..<20 { times.append(batch()) }
  let early = times[..<10].sorted()[5]
  let late = times[10...].sorted()[5]
  print("tpm extend and stopped state, 200 per batch: \(times)")
  #expect(late <= early * 2 + .milliseconds(5))
}

/// §6.4 rule 1 for a directly booted Tessera guest (VM-061): the boot set
/// is measured whole into PCR 8 and its boot configuration, as stored,
/// into PCR 9; a set that has none measures nothing there; and the same
/// configuration in a different set gives a different PCR 8 and the same
/// PCR 9.
@Test func tarwinDirectBootMeasuresTheBootSetAndItsConfiguration() throws {
  let configuration = Array(
    "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":3,\"slot\":\"A\"}".utf8)
  func set(kernel: [UInt8], configured: Bool = true) throws -> [UInt8] {
    var members = [BootSetMember(path: "kernel", bytes: kernel)]
    if configured { members.append(BootSetMember(path: "boot.json", bytes: configuration)) }
    members.append(BootSetMember(path: "tessera.init", bytes: [5, 6, 7]))
    return try packBootSetArchive(members)
  }
  let first = try set(kernel: [1, 2, 3, 4])
  let measured = TvmmTarwinBootMeasurements.of(bootSet: first)
  #expect(
    measured == [
      TvmmBootMeasurement(pcr: 8, measuring: first),
      TvmmBootMeasurement(pcr: 9, measuring: configuration),
    ])
  let second = TvmmTarwinBootMeasurements.of(bootSet: try set(kernel: [9, 9, 9, 9]))
  #expect(second.count == 2 && second[0] != measured[0] && second[1] == measured[1])

  let bare = try set(kernel: [1, 2, 3, 4], configured: false)
  #expect(TvmmTarwinBootMeasurements.of(bootSet: bare) == [TvmmBootMeasurement(pcr: 8, measuring: bare)])
  // Bytes that are no archive are still what the guest was given.
  let noise = [UInt8](repeating: 0x5a, count: 5000)
  #expect(TvmmTarwinBootMeasurements.of(bootSet: noise) == [TvmmBootMeasurement(pcr: 8, measuring: noise)])

  // The log entries use tarboot's event labels and the same digests, so a
  // verifier replays exactly what the machine's TPM holds.
  let tcg = TvmmTarwinBootMeasurements.tcgMeasurements(bootSet: first)
  #expect(tcg.count == 2)
  #expect(tcg[0].pcr == 8 && tcg[0].digest == measured[0].digest)
  #expect(tcg[0].event == Array("Tarwin boot set".utf8))
  #expect(tcg[1].pcr == 9 && tcg[1].digest == measured[1].digest)
  #expect(tcg[1].event == Array("Tarwin boot configuration".utf8))
  let composedLog = try #require(TvmmTcgEventLog.compose(tcg))
  #expect(TvmmTarwinBootMeasurements.tcgEventLogByteCount(bootSet: first) == composedLog.count)

  // In a machine's TPM they are what tarboot's own measurements give.
  let tpm = try window()
  #expect(tpm.startAndMeasure(measured))
  let zero = [UInt8](repeating: 0, count: 32)
  #expect(pcr(tpm, 8) == TPM2SHA256.hash(zero + TPM2SHA256.hash(first)))
  #expect(pcr(tpm, 9) == TPM2SHA256.hash(zero + TPM2SHA256.hash(configuration)))
}
