import TarwinTaskCore
import Testing

@Test func schedulingContractValidatesTheClosedSection12Domain() {
  switch ThreadSchedulingContract.assess(relativePriority: -17, requestedSlice: 3_000_000) {
  case .refused(.priorityBelowMinimum(-17)): break
  default: Issue.record("priority below the section 12.2 floor was not classified")
  }
  switch ThreadSchedulingContract.assess(relativePriority: 16, requestedSlice: 3_000_000) {
  case .refused(.priorityAboveMaximum(16)): break
  default: Issue.record("priority above the section 12.2 ceiling was not classified")
  }
  switch ThreadSchedulingContract.assess(relativePriority: 0, requestedSlice: 999_999) {
  case .refused(.sliceBelowMinimum(999_999)): break
  default: Issue.record("slice below one millisecond was not classified")
  }
  switch ThreadSchedulingContract.assess(relativePriority: 0, requestedSlice: 20_000_001) {
  case .refused(.sliceAboveMaximum(20_000_001)): break
  default: Issue.record("slice above twenty milliseconds was not classified")
  }

  guard case .valid(let lowest) = ThreadSchedulingContract.assess(
    relativePriority: -16, requestedSlice: 1_000_000),
    case .valid(let highest) = ThreadSchedulingContract.assess(
      relativePriority: 15, requestedSlice: 20_000_000)
  else {
    Issue.record("boundary priority and slice values were refused")
    return
  }
  #expect(lowest.weight == 1)
  #expect(highest.weight == 32)
}

@Test func schedulingVirtualSlicePreservesTheExactWeightedRequest() {
  guard let neutral = ThreadSchedulingContract(relativePriority: 0, requestedSlice: 3_000_000),
    let heavy = ThreadSchedulingContract(relativePriority: -16, requestedSlice: 3_000_000),
    let light = ThreadSchedulingContract(relativePriority: 15, requestedSlice: 3_000_000),
    let remainder = ThreadSchedulingContract(relativePriority: 15, requestedSlice: 3_000_001)
  else {
    Issue.record("valid scheduling contracts were refused")
    return
  }

  // Section 12.2's base weight is 17. A neutral thread's virtual request is
  // its real request; the lowest priority multiplies it by 17 and the highest
  // priority divides by 32/17. Ceiling division keeps a nonintegral result
  // from granting extra real service by truncation.
  #expect(neutral.weight == 17)
  #expect(neutral.virtualSlice == 3_000_000)
  #expect(heavy.weight == 1)
  #expect(heavy.virtualSlice == 51_000_000)
  #expect(light.weight == 32)
  #expect(light.virtualSlice == 1_593_750)
  #expect(remainder.virtualSlice == 1_593_751)
  #expect(ThreadSchedulingContract.default.relativePriority == 0)
  #expect(ThreadSchedulingContract.default.requestedSlice == 3_000_000)
}
