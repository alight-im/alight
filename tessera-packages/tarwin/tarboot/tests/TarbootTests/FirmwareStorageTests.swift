import KCore
import Testing

@testable import Tarboot

private struct Page: ByteSource {
  var bytes = [UInt8](repeating: 0, count: 4096)
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func put(_ value: UInt64, at offset: Int, size: Int) {
    for i in 0..<size { bytes[offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(8 * i)) }
  }
}

@Test func nvmeControllerVersionComesFromIdentifyAndZeroIsNoVersion() {
  var controller = Page()
  #expect(nvmeVersion(identifyController: controller) == nil)
  controller.put(1 << 16 | 4 << 8, at: 80, size: 4)
  let version = nvmeVersion(identifyController: controller)
  #expect(version?.major == 1 && version?.minor == 4)
  controller.put(2 << 16 | 1 << 8 | 7, at: 80, size: 4)
  let later = nvmeVersion(identifyController: controller)
  #expect(later?.major == 2 && later?.minor == 1)
  controller.bytes.removeLast()
  #expect(nvmeVersion(identifyController: controller) == nil)
}

@Test func nvmeNamespaceCapacityFollowsTheFormatInUse() {
  var namespace = Page()
  // Two formats: 512-byte blocks (index 0) and 4096-byte blocks (index 1).
  namespace.put(1_000_000, at: 0, size: 8)
  namespace.bytes[25] = 1
  namespace.bytes[128 + 2] = 9
  namespace.bytes[132 + 2] = 12
  #expect(nvmeNamespaceBytes(identifyNamespace: namespace) == 512_000_000)
  namespace.bytes[26] = 1
  #expect(nvmeNamespaceBytes(identifyNamespace: namespace) == 4_096_000_000)
  // Metadata-in-LBA (bit 4) does not change the format selected.
  namespace.bytes[26] = 0x11
  #expect(nvmeNamespaceBytes(identifyNamespace: namespace) == 4_096_000_000)
  // A format index past the last format, an inactive namespace, a block
  // size under 512 bytes and an unrepresentable size are all no capacity.
  namespace.bytes[26] = 2
  #expect(nvmeNamespaceBytes(identifyNamespace: namespace) == nil)
  namespace.bytes[26] = 0
  namespace.bytes[128 + 2] = 8
  #expect(nvmeNamespaceBytes(identifyNamespace: namespace) == nil)
  namespace.bytes[128 + 2] = 9
  namespace.put(UInt64.max >> 8, at: 0, size: 8)
  #expect(nvmeNamespaceBytes(identifyNamespace: namespace) == nil)
  namespace.put(0, at: 0, size: 8)
  #expect(nvmeNamespaceBytes(identifyNamespace: namespace) == nil)
}

@Test func nvmeNamespaceCapacityUsesTheExtendedFormatIndexPastSixteenFormats() {
  var namespace = Page()
  namespace.put(1000, at: 0, size: 8)
  namespace.bytes[25] = 17
  for index in 0..<18 { namespace.bytes[128 + index * 4 + 2] = 9 }
  namespace.bytes[128 + 17 * 4 + 2] = 12
  namespace.bytes[26] = 1 | 1 << 5  // index 17
  #expect(nvmeNamespaceBytes(identifyNamespace: namespace) == 4_096_000)
}

@Test func onlyAnNVMeNamespaceNodeNamesANamespace() {
  struct Path: ByteSource {
    var bytes: [UInt8]
    func byteCount() -> UInt64 { UInt64(bytes.count) }
    func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  }
  var node = Path(bytes: [3, 23, 16, 0, 5, 0, 0, 0] + [UInt8](repeating: 0, count: 8))
  #expect(nvmeNamespaceNode(node) == 5)
  node.bytes[1] = 18  // SATA
  #expect(nvmeNamespaceNode(node) == nil)
  node.bytes[1] = 23
  node.bytes[2] = 12
  #expect(nvmeNamespaceNode(node) == nil)
  node.bytes[2] = 16
  node.bytes[4] = 0
  #expect(nvmeNamespaceNode(node) == nil)
  for index in 4..<8 { node.bytes[index] = 0xff }  // broadcast
  #expect(nvmeNamespaceNode(node) == nil)
  #expect(nvmeNamespaceNode(Path(bytes: [3, 23, 16, 0, 5])) == nil)
}

@Test func trustedBootTimeNeverPrecedesTheTrain() {
  guard let floor = trustedBootUTC(firmwareClock: nil, trainYear: 26, trainMonth: 11) else {
    Issue.record("a calendar train has a start instant")
    return
  }
  // A clock that is absent or set back yields the train's first second; a
  // later clock is believed.
  #expect(trustedBootUTC(firmwareClock: 0, trainYear: 26, trainMonth: 11) == floor)
  #expect(
    trustedBootUTC(firmwareClock: UInt64(floor) - 1, trainYear: 26, trainMonth: 11) == floor)
  #expect(
    trustedBootUTC(firmwareClock: UInt64(floor) + 86_400, trainYear: 26, trainMonth: 11)
      == floor + 86_400)
  // Later trains start later, month by month and across a year.
  let december = trustedBootUTC(firmwareClock: nil, trainYear: 26, trainMonth: 12)
  let january = trustedBootUTC(firmwareClock: nil, trainYear: 27, trainMonth: 1)
  #expect(december == floor + 30 * 86_400)
  #expect(january == floor + 61 * 86_400)
  #expect(trustedBootUTC(firmwareClock: nil, trainYear: 26, trainMonth: 0) == nil)
  #expect(trustedBootUTC(firmwareClock: nil, trainYear: 26, trainMonth: 13) == nil)
}

@Test func bootStorageIdentifyBenchmark() {
  var namespace = Page()
  namespace.put(500_000_000, at: 0, size: 8)
  namespace.bytes[128 + 2] = 12
  var controller = Page()
  controller.put(1 << 16 | 4 << 8, at: 80, size: 4)
  let clock = ContinuousClock()
  var total: UInt64 = 0
  let elapsed = clock.measure {
    for _ in 0..<100_000 {
      total &+= nvmeNamespaceBytes(identifyNamespace: namespace) ?? 0
      total &+= UInt64(nvmeVersion(identifyController: controller)?.minor ?? 0)
    }
  }
  #expect(total != 0)
  print("NVMe Identify facts, 100000 passes: \(elapsed)")
}
