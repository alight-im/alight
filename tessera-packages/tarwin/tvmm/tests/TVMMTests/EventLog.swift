import Testing

@testable import TVMM

private func le32(_ bytes: [UInt8], _ at: Int) -> Int {
  Int(bytes[at]) | Int(bytes[at + 1]) << 8 | Int(bytes[at + 2]) << 16 | Int(bytes[at + 3]) << 24
}

/// The crypto-agile log a direct boot publishes replays to the PCR values
/// of the measurements in it: the header is the one SHA-256 bank, and each
/// EV_IPL event carries its PCR, digest and immutable event bytes in order.
@Test func tcgEventLogReplaysItsMeasurements() throws {
  let firstDigest = TPM2SHA256.hash([1, 2, 3])
  let secondDigest = TPM2SHA256.hash([4, 5, 6])
  let first = try #require(
    TvmmTcgMeasurement(pcr: 8, digest: firstDigest, event: Array("first object".utf8)))
  let second = try #require(
    TvmmTcgMeasurement(pcr: 9, digest: secondDigest, event: Array("configuration".utf8)))
  let log = try #require(TvmmTcgEventLog.compose([first, second]))
  #expect(log.count == TvmmTcgEventLog.byteCount([first, second]))

  // Walk only what the format itself names: one SHA-256 bank in the Spec
  // ID event, then event2 records to the end.
  #expect(Array(log[32..<47]) == Array("Spec ID Event03".utf8))
  #expect(log[47] == 0 && le32(log, 56) == 1)
  #expect(Int(log[60]) | Int(log[61]) << 8 == 0x000b)
  #expect(Int(log[62]) | Int(log[63]) << 8 == 32)

  var pcrs = [8: [UInt8](repeating: 0, count: 32), 9: [UInt8](repeating: 0, count: 32)]
  var events: [(pcr: Int, digest: [UInt8], event: [UInt8])] = []
  var at = TvmmTcgEventLog.headerBytes
  while at < log.count {
    let pcr = le32(log, at)
    #expect(le32(log, at + 4) == 13)
    #expect(le32(log, at + 8) == 1)
    #expect(Int(log[at + 12]) | Int(log[at + 13]) << 8 == 0x000b)
    let digest = Array(log[at + 14..<at + 46])
    let size = le32(log, at + 46)
    let end = at + 50 + size
    #expect(end <= log.count)
    events.append((pcr, digest, Array(log[at + 50..<end])))
    pcrs[pcr] = TPM2SHA256.hash(pcrs[pcr]! + digest)
    at = end
  }
  #expect(at == log.count)
  #expect(events.count == 2)
  #expect(events[0].pcr == 8 && events[0].digest == firstDigest && events[0].event == first.event)
  #expect(events[1].pcr == 9 && events[1].digest == secondDigest && events[1].event == second.event)
  #expect(pcrs[8] == TPM2SHA256.hash([UInt8](repeating: 0, count: 32) + firstDigest))
  #expect(pcrs[9] == TPM2SHA256.hash([UInt8](repeating: 0, count: 32) + secondDigest))
}

/// A measurement outside the boot-loader profile is refused rather than
/// recorded misleadingly, and composition stays bounded at the profile's
/// largest shape instead of admitting uncontrolled input.
@Test func tcgEventLogRefusesMeasurementsItCannotDescribe() throws {
  let digest = [UInt8](repeating: 7, count: 32)
  #expect(TvmmTcgMeasurement(pcr: 24, digest: digest, event: [1]) == nil)
  #expect(TvmmTcgMeasurement(pcr: 8, digest: [1, 2], event: [1]) == nil)
  #expect(TvmmTcgMeasurement(pcr: 8, digest: digest, event: []) == nil)
  #expect(TvmmTcgEventLog.compose([]) == nil)

  let one = try #require(TvmmTcgMeasurement(pcr: 8, digest: digest, event: [1]))
  let many = [TvmmTcgMeasurement](repeating: one, count: TvmmTcgEventLog.measurementLimit)
  let log = try #require(TvmmTcgEventLog.compose(many))
  #expect(log.count == TvmmTcgEventLog.headerBytes + many.count * 51)
  #expect(TvmmTcgEventLog.compose(many + [one]) == nil)
}

/// Composition is a pure pass over its input: after thousands of prior
/// compositions the same bounded log costs no more than it did at first.
@Test func tcgEventLogCompositionCostDoesNotGrowWithPriorCompositions() throws {
  let digest = [UInt8](repeating: 3, count: 32)
  let measurement = try #require(
    TvmmTcgMeasurement(pcr: 8, digest: digest, event: Array("object".utf8)))
  let measurements = [TvmmTcgMeasurement](repeating: measurement, count: 128)
  func batch() -> Duration {
    let start = ContinuousClock.now
    for _ in 0..<100 {
      #expect(TvmmTcgEventLog.compose(measurements) != nil)
    }
    return ContinuousClock.now - start
  }
  var times: [Duration] = []
  for _ in 0..<20 { times.append(batch()) }
  let early = times[..<10].sorted()[5]
  let late = times[10...].sorted()[5]
  print("tcg event-log composition, 128 entries x 100: \(times)")
  #expect(late <= early * 2 + .milliseconds(2))
}
