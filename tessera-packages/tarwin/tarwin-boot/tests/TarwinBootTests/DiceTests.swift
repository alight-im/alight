import TarwinBoot
import Testing

@available(macOS 26, *)
private func inline32(_ bytes: [UInt8]) -> InlineArray<32, UInt8> {
  var result = InlineArray<32, UInt8>(repeating: 0)
  for i in 0..<32 { result[i] = bytes[i] }
  return result
}

@available(macOS 26, *)
private func bytes(_ value: borrowing InlineArray<32, UInt8>) -> [UInt8] {
  var result: [UInt8] = []
  result.reserveCapacity(32)
  for i in 0..<32 { result.append(value[i]) }
  return result
}

@available(macOS 26, *)
@Test func diceDerivationMatchesIndependentHMACSHA256Vector() {
  let current = inline32((0x00..<0x20).map(UInt8.init))
  let bootSet = inline32((0x20..<0x40).map(UInt8.init))
  let configuration = inline32((0x40..<0x60).map(UInt8.init))
  let expected: [UInt8] = [
    0x9f, 0xdc, 0xaa, 0xee, 0x09, 0x03, 0x64, 0x73,
    0x02, 0xfc, 0xf7, 0x66, 0xa3, 0x77, 0xaa, 0x8c,
    0x04, 0x6f, 0x4a, 0x22, 0x84, 0xb9, 0x05, 0x4c,
    0x7e, 0x04, 0x08, 0x9f, 0x32, 0xf8, 0x20, 0x30,
  ]
  #expect(bytes(deriveDiceCompoundID(
    current: current, bootSetDigest: bootSet, bootConfigurationDigest: configuration)) == expected)
}

@available(macOS 26, *)
@Test func diceDerivationDependsOnCurrentAndBothMeasurements() {
  let current = inline32([UInt8](repeating: 0x10, count: 32))
  let bootSet = inline32([UInt8](repeating: 0x20, count: 32))
  let configuration = inline32([UInt8](repeating: 0x30, count: 32))
  let base = bytes(deriveDiceCompoundID(
    current: current, bootSetDigest: bootSet, bootConfigurationDigest: configuration))

  var otherCurrent = current
  otherCurrent[0] ^= 1
  var otherBootSet = bootSet
  otherBootSet[31] ^= 1
  var otherConfiguration = configuration
  otherConfiguration[16] ^= 1

  #expect(bytes(deriveDiceCompoundID(
    current: otherCurrent, bootSetDigest: bootSet, bootConfigurationDigest: configuration)) != base)
  #expect(bytes(deriveDiceCompoundID(
    current: current, bootSetDigest: otherBootSet, bootConfigurationDigest: configuration)) != base)
  #expect(bytes(deriveDiceCompoundID(
    current: current, bootSetDigest: bootSet, bootConfigurationDigest: otherConfiguration)) != base)
  #expect(bytes(deriveDiceCompoundID(
    current: current, bootSetDigest: configuration, bootConfigurationDigest: bootSet)) != base)
}
