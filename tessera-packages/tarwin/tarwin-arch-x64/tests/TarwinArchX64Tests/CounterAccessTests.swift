import TarwinArchX64
import Testing

private func counterSnapshot(tsc: Bool, invariant: Bool) -> X64TargetFeatures {
  var words = [UInt64](repeating: 0, count: 32)
  words[0] = 13
  words[4] = 0x80000007
  if tsc { words[11] = 1 << 4 }
  if invariant { words[23] = 1 << 8 }
  return words.withUnsafeBufferPointer { X64TargetFeatures($0)! }
}

@Test func counterControlReplacesOnlyTimestampDisable() {
  let current = UInt64(1) | (UInt64(1) << 7) | X64CounterControl.timestampDisableBit
    | (UInt64(1) << 63)
  let enabled = current & ~X64CounterControl.timestampDisableBit
  #expect(
    x64CounterControlWriteValue(current: current, access: .timestampCounter) == enabled
      && x64CounterControlWriteValue(current: enabled, access: .disabled) == current)
}

@Test func counterControlPublicationCanDisableWithoutFeatureIntersection() {
  let features = counterSnapshot(tsc: true, invariant: false)
  #expect(x64UserCounterAccessPermitted(.disabled, features: features))
}

@Test func processCounterGrantRequiresTimestampAndInvariantEvidence() {
  let complete = counterSnapshot(tsc: true, invariant: true)
  let noCounter = counterSnapshot(tsc: false, invariant: true)
  let variable = counterSnapshot(tsc: true, invariant: false)
  #expect(
    x64UserCounterAccessPermitted(.processMonotonicCounter, features: complete)
      && !x64UserCounterAccessPermitted(.processMonotonicCounter, features: noCounter)
      && !x64UserCounterAccessPermitted(.processMonotonicCounter, features: variable))
}

@Test func timestampCounterFeatureDecodesOnlyArchitecturalCpuidBit() {
  #expect(
    counterSnapshot(tsc: true, invariant: false).timestampCounter
      && !counterSnapshot(tsc: false, invariant: false).timestampCounter)
}
