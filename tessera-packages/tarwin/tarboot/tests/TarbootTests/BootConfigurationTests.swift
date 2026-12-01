import Tarboot
import Testing

private func testFlagBit(_ bytes: UnsafeRawBufferPointer) -> UInt8? {
  if bytes.count == 5 {
    let debug: [UInt8] = [100, 101, 98, 117, 103]
    for i in 0..<5 where bytes[i] != debug[i] { return nil }
    return 3
  }
  if bytes.count == 6 {
    let serial: [UInt8] = [115, 101, 114, 105, 97, 108]
    for i in 0..<6 where bytes[i] != serial[i] { return nil }
    return 9
  }
  return nil
}

private func bootConfig(
  _ text: String, allowed: UInt64 = UInt64.max, flags: (UnsafeRawBufferPointer) -> UInt8? = testFlagBit
) -> BootConfiguration? {
  Array(text.utf8).withUnsafeBytes { parseBootConfiguration($0, allowedKernelOptions: allowed, flagBit: flags) }
}

@Test func releaseBootConfigurationParsesCanonicalBytes() {
  let parsed = bootConfig("{\"flags\":[\"debug\",\"serial\"],\"kernelOptions\":[0,7,63],\"securityVersion\":1,\"slot\":\"B\"}")
  #expect(parsed?.slot == 1)
  #expect(parsed?.flags == (UInt64(1) << 3) | (UInt64(1) << 9))
  #expect(parsed?.kernelOptions == (UInt64(1) << 0) | (UInt64(1) << 7) | (UInt64(1) << 63))
  #expect(parsed?.securityVersion == 1)

  let empty = bootConfig("{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"A\"}", allowed: 0)
  #expect(empty == BootConfiguration(slot: 0, flags: 0, kernelOptions: 0, securityVersion: 1))
  #expect(bootConfig("{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"recovery\"}")?.slot == 2)
}

@Test func releaseBootConfigurationEnforcesSignaturePolicy() {
  #expect(bootConfig("{\"flags\":[\"debug\"],\"kernelOptions\":[2],\"securityVersion\":1,\"slot\":\"A\"}", allowed: 0) == nil)
  #expect(bootConfig("{\"flags\":[\"debug\"],\"kernelOptions\":[2],\"securityVersion\":1,\"slot\":\"A\"}", allowed: 4) != nil)
  #expect(bootConfig("{\"flags\":[\"unknown\"],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"A\"}") == nil)
  #expect(bootConfig("{\"flags\":[\"debug\"],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"A\"}", flags: { _ in 64 }) == nil)
  #expect(bootConfig("{\"flags\":[\"debug\",\"serial\"],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"A\"}", flags: { _ in 3 }) == nil)
}

@Test func releaseBootConfigurationAcceptsOnlyTheClosedCanonicalSchema() {
  let valid = "{\"flags\":[\"debug\",\"serial\"],\"kernelOptions\":[0,7],\"securityVersion\":1,\"slot\":\"A\"}"
  #expect(bootConfig(valid) != nil)
  for text in [
    "{ \"flags\":[\"debug\"],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"A\"}",
    "{\"kernelOptions\":[],\"flags\":[\"debug\"],\"securityVersion\":1,\"slot\":\"A\"}",
    "{\"flags\":[\"debug\"],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"A\",\"extra\":0}",
    "{\"flags\":[\"debug\"],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"C\"}",
    "{\"flags\":[\"debug\"],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"a\"}",
    "{\"flags\":[\"debug\"],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"recovery\"} ",
    "{\"flags\":[\"debug\"],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"recovery\"",
  ] {
    #expect(bootConfig(text) == nil)
  }
}

@Test func releaseBootConfigurationRejectsNoncanonicalFlags() {
  for flags in [
    "[\"serial\",\"debug\"]", "[\"debug\",\"debug\"]", "[\"Debug\"]", "[\"de_bug\"]",
    "[\"debug\\u0067\"]", "[\"\"]", "[\"-\"]", "[\"debug\",]",
  ] {
    #expect(bootConfig("{\"flags\":\(flags),\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"A\"}") == nil)
  }
  let longFlag = String(repeating: "a", count: 33)
  #expect(bootConfig("{\"flags\":[\"\(longFlag)\"],\"kernelOptions\":[],\"securityVersion\":1,\"slot\":\"A\"}") == nil)
}

@Test func releaseBootConfigurationRejectsNoncanonicalKernelOptions() {
  for options in [
    "[1,0]", "[0,0]", "[01]", "[-0]", "[64]", "[0.0]", "[\"0\"]", "[0,]",
    "[0 1]", "[0,,1]",
  ] {
    #expect(bootConfig("{\"flags\":[],\"kernelOptions\":\(options),\"securityVersion\":1,\"slot\":\"A\"}") == nil)
  }
  #expect(bootConfig("{\"flags\":[],\"kernelOptions\":[0,1,2,3,4,5,6,7,8,9,10,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,52,53,54,55,56,57,58,59,60,61,62,63],\"securityVersion\":1,\"slot\":\"A\"}") != nil)
}

@Test func releaseBootConfigurationRejectsNoncanonicalSecurityVersions() {
  let maximum = bootConfig("{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":9007199254740991,\"slot\":\"A\"}")
  #expect(maximum?.securityVersion == 9_007_199_254_740_991)
  #expect(bootConfig("{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":0,\"slot\":\"A\"}")?.securityVersion == 0)
  for version in [
    "", "00", "01", "-1", "1.0", "1e2", "\"1\"", "9007199254740992", "18446744073709551615", "1 ",
  ] {
    #expect(bootConfig("{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":\(version),\"slot\":\"A\"}") == nil)
  }
  #expect(bootConfig("{\"flags\":[],\"kernelOptions\":[],\"slot\":\"A\"}") == nil)
}

@Test func bootConfigurationAdmissionBindsExactSlotAndRollbackFloor() {
  let a = BootConfiguration(slot: 0, flags: 0, kernelOptions: 0, securityVersion: 7)
  let b = BootConfiguration(slot: 1, flags: 0, kernelOptions: 0, securityVersion: 7)
  let recovery = BootConfiguration(slot: 2, flags: 0, kernelOptions: 0, securityVersion: 7)

  #expect(admitBootConfiguration(a, selection: .slot(.a), securityFloor: 7) == .normal(.a))
  #expect(admitBootConfiguration(b, selection: .slot(.b), securityFloor: 6) == .normal(.b))
  #expect(admitBootConfiguration(recovery, selection: .recovery, securityFloor: 0) == .recovery)

  #expect(admitBootConfiguration(a, selection: .slot(.b), securityFloor: 0) == .slotMismatch)
  #expect(admitBootConfiguration(a, selection: .recovery, securityFloor: 0) == .slotMismatch)
  #expect(admitBootConfiguration(recovery, selection: .slot(.a), securityFloor: 0) == .slotMismatch)

  let old = BootConfiguration(slot: 0, flags: 0, kernelOptions: 0, securityVersion: 6)
  #expect(admitBootConfiguration(old, selection: .slot(.a), securityFloor: 7) == .rollback)
  #expect(admitBootConfiguration(a, selection: .slot(.a), securityFloor: nil) == .securityFloorUnavailable)
  #expect(
    admitBootConfiguration(a, selection: .persistenceUncertain, securityFloor: 7)
      == .selectionUnavailable)
}
