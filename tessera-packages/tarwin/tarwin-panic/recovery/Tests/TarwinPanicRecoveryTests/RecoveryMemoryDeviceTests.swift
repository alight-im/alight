import TarwinPanicRecovery
import Testing

// The x64 recovery boot set discovers its NVDIMM through tarboot's memory
// map. These cases pin the exact acceptance rule without needing a q35 boot.

struct RecoveryMemoryDeviceTests {
  private let required: UInt64 = 0x2040_0000
  private let mapped: UInt64 = 0x8_0000_0000

  private func accepted(
    kind: UInt32, attributes: UInt32 = 0x8, base: UInt64 = 0x4_0000_0000,
    length: UInt64 = 0x4000_0000
  ) -> Bool {
    recoveryMemoryExtentIsDevice(
      kind: kind, attributes: attributes, base: base, length: length,
      requiredBytes: required, mappedBytes: mapped)
  }

  @Test func persistentMemoryIsTheRecoveryDevice() {
    #expect(accepted(kind: 6))
  }

  @Test func reservedWriteBackMemoryIsAcceptedForFirmwareWithoutAPersistentKind() {
    #expect(accepted(kind: 1))
  }

  @Test func ordinaryMemoryAndMMIOAreNotTheDevice() {
    #expect(!accepted(kind: 0))
    #expect(!accepted(kind: 7))
    #expect(!accepted(kind: 5))
  }

  @Test func memoryWithoutWriteBackCachingIsNotTheDevice() {
    #expect(!accepted(kind: 6, attributes: 0x4))
    #expect(!accepted(kind: 6, attributes: 0))
  }

  @Test func theDeviceMustHoldTheRecoveryLayout() {
    #expect(!accepted(kind: 6, length: required - 1))
    #expect(accepted(kind: 6, length: required))
  }

  @Test func theDeviceMustFitTheEnteredKernelsPhysicalMap() {
    let length: UInt64 = 0x4000_0000
    #expect(accepted(kind: 6, base: mapped - length, length: length))
    #expect(!accepted(kind: 6, base: mapped - length + 4096, length: length))
  }

  @Test func overflowingExtentsAreRejectedRatherThanWrapped() {
    #expect(!accepted(kind: 6, base: UInt64.max - 4095, length: 8192))
    #expect(!accepted(kind: 6, base: UInt64.max, length: UInt64.max))
  }
}
