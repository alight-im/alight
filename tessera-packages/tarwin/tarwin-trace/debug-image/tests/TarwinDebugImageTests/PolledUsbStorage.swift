import TarwinDebugImage
import Testing

private final class UsbAccessProbe: PolledDeviceAccess {
  var reads: [(address: UInt64, width: UInt8)] = []
  var writes: [(address: UInt64, width: UInt8, value: UInt32)] = []
  var stalls: [UInt64] = []
  var nextValue: UInt32 = 0

  func load(_ address: UInt64, width: UInt8) -> UInt32 {
    reads.append((address, width))
    return nextValue
  }

  func store(_ address: UInt64, width: UInt8, _ value: UInt32) {
    writes.append((address, width, value))
  }

  func stall(microseconds: UInt64) {
    stalls.append(microseconds)
  }
}

@Test func usbRegisterBridgeUsesOnlyWordRegisterAccessesAndTheComposedDelay() {
  let probe = UsbAccessProbe()
  probe.nextValue = 0x9248_3176
  let bridge = PolledUsbRegisterAccess(access: probe)

  let value = bridge.load32(0x1_0000_0020)
  bridge.store32(0x1_0000_0024, 0x8155_aa01)
  bridge.stall(microseconds: 137)

  #expect(value == 0x9248_3176)
  #expect(probe.reads.count == 1)
  #expect(probe.reads.first?.address == 0x1_0000_0020)
  #expect(probe.reads.first?.width == 4)
  #expect(probe.writes.count == 1)
  #expect(probe.writes.first?.address == 0x1_0000_0024)
  #expect(probe.writes.first?.width == 4)
  #expect(probe.writes.first?.value == 0x8155_aa01)
  #expect(probe.stalls == [137])
}

@Test func usbLimitConversionPreservesThePanicPathBoundsExactly() {
  let limits = PolledLimits(
    commandMicroseconds: 8_765_431, resetMicroseconds: 765_432,
    spins: 91, pollMicroseconds: 37)
  let converted = polledUsbStorageLimits(limits)

  #expect(converted.commandMicroseconds == limits.commandMicroseconds)
  #expect(converted.resetMicroseconds == limits.resetMicroseconds)
  #expect(converted.spins == limits.spins)
  #expect(converted.pollMicroseconds == limits.pollMicroseconds)
}
