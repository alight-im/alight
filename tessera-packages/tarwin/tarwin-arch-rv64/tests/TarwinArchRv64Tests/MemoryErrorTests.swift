import TarwinArchRv64
import Testing

private func rvAction(
  severity: RvMemoryErrorSeverity = .corrected,
  address: UInt64? = 0x1_2345_0004,
  granularity: UInt8 = 6,
  physicalBits: UInt8 = 40,
  ownership: RvMemoryErrorOwnership = .userOnly,
  count: UInt64 = 0,
  threshold: UInt64 = 3
) -> RvMemoryErrorAction? {
  rvMemoryErrorAction(
    severity: severity, physicalAddress: address, granularityLog2: granularity,
    physicalBits: physicalBits, ownership: ownership, correctedErrorCount: count,
    retirementThreshold: threshold)
}

@Test func correctedRvMemoryErrorsAreCountedPerPageAndRetiredAtThreshold() {
  #expect(
    rvAction(count: 1)
      == RvMemoryErrorAction(physicalPage: 0x1_2345_0000, countCorrected: true))
  #expect(
    rvAction(count: 2)
      == RvMemoryErrorAction(
        physicalPage: 0x1_2345_0000, countCorrected: true, retirePage: true))
  #expect(rvAction(count: UInt64.max)?.retirePage == true)

  // A cache-line report rounds to its Tarwin 4 KiB page, while a coarse or
  // absent location is diagnostic rather than guessed.
  #expect(rvAction(address: 0x1_2345_0fc0, granularity: 6)?.physicalPage == 0x1_2345_0000)
  #expect(
    rvAction(granularity: 13)
      == RvMemoryErrorAction(physicalPage: nil, diagnosticOnly: true))
  #expect(
    rvAction(address: nil)
      == RvMemoryErrorAction(physicalPage: nil, diagnosticOnly: true))
  #expect(rvAction(address: UInt64(1) << 40)?.diagnosticOnly == true)
  #expect(rvAction(threshold: 0) == nil)
}

@Test func uncorrectedRvMemoryErrorsFollowSection185Ownership() {
  #expect(
    rvAction(severity: .uncorrected)
      == RvMemoryErrorAction(
        physicalPage: 0x1_2345_0000, retirePage: true, terminateUserMappings: true))

  for ownership in [RvMemoryErrorOwnership.kernel, .unknown] {
    #expect(
      rvAction(severity: .uncorrected, ownership: ownership)
        == RvMemoryErrorAction(physicalPage: 0x1_2345_0000, panic: true))
  }
  #expect(
    rvAction(severity: .uncorrected, address: nil)
      == RvMemoryErrorAction(physicalPage: nil, panic: true))
  #expect(
    rvAction(severity: .uncorrected, granularity: 13)
      == RvMemoryErrorAction(physicalPage: nil, panic: true))
}
