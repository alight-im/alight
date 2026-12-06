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

private struct Bytes: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// A UFS descriptor of `length` bytes and the given type, as a device sends
/// it: its own length first.
private func ufsDescriptor(type: UInt8, length: Int) -> Bytes {
  var bytes = [UInt8](repeating: 0, count: length)
  bytes[0] = UInt8(length)
  bytes[1] = type
  return Bytes(bytes: bytes)
}

@Test func ufsVersionComesFromTheDeviceDescriptor() {
  var device = ufsDescriptor(type: 0, length: 0x59)
  #expect(ufsVersion(deviceDescriptor: device) == nil)  // zero is no version
  device.bytes[16] = 0x04
  let four = ufsVersion(deviceDescriptor: device)
  #expect(four?.major == 4 && four?.minor == 0)
  device.bytes[16] = 0x03
  device.bytes[17] = 0x10
  let earlier = ufsVersion(deviceDescriptor: device)
  #expect(earlier?.major == 3 && earlier?.minor == 1)
  // The version is decimal digits: 0x10 is ten, and a digit past nine is
  // not a version.
  device.bytes[16] = 0x10
  device.bytes[17] = 0x00
  #expect(ufsVersion(deviceDescriptor: device)?.major == 10)
  device.bytes[16] = 0x0a
  #expect(ufsVersion(deviceDescriptor: device) == nil)
  device.bytes[16] = 0x04
  device.bytes[17] = 0xa0
  #expect(ufsVersion(deviceDescriptor: device) == nil)
  // The low minor nibble is reserved in the published BCD encoding. It is
  // not silently folded into the minor version the platform row compares.
  device.bytes[17] = 0x11
  #expect(ufsVersion(deviceDescriptor: device) == nil)
  device.bytes[17] = 0x10
  #expect(ufsVersion(deviceDescriptor: device)?.minor == 1)
}

@Test func aUFSDescriptorOfAnotherKindOrCutShortIsNotRead() {
  var device = ufsDescriptor(type: 0, length: 0x59)
  device.bytes[16] = 0x04
  #expect(ufsVersion(deviceDescriptor: device) != nil)
  // Another descriptor's bytes at the same offsets are not a version.
  var other = device
  other.bytes[1] = 7
  #expect(ufsVersion(deviceDescriptor: other) == nil)
  // The device claims more bytes than it sent.
  var cut = device
  cut.bytes.removeLast()
  #expect(ufsVersion(deviceDescriptor: cut) == nil)
  // A descriptor that ends before the field.
  var short = ufsDescriptor(type: 0, length: 17)
  short.bytes[16] = 0x04
  #expect(ufsVersion(deviceDescriptor: short) == nil)
  #expect(ufsVersion(deviceDescriptor: Bytes(bytes: [])) == nil)

  var geometry = ufsDescriptor(type: 7, length: 0x57)
  geometry.bytes[11] = 1
  #expect(ufsDeviceBytes(geometryDescriptor: geometry) == 512)
  var wrong = geometry
  wrong.bytes[1] = 0
  #expect(ufsDeviceBytes(geometryDescriptor: wrong) == nil)
  var cutGeometry = geometry
  cutGeometry.bytes.removeLast()
  #expect(ufsDeviceBytes(geometryDescriptor: cutGeometry) == nil)
  #expect(ufsDeviceBytes(geometryDescriptor: ufsDescriptor(type: 7, length: 11)) == nil)
}

@Test func ufsCapacityIsTheWholeDeviceInHalfKilobyteUnits() {
  var geometry = ufsDescriptor(type: 7, length: 0x57)
  #expect(ufsDeviceBytes(geometryDescriptor: geometry) == nil)  // no capacity reported
  // 500,107,862,016 bytes, big-endian in units of 512.
  let units: UInt64 = 976_773_168
  for i in 0..<8 { geometry.bytes[4 + i] = UInt8(truncatingIfNeeded: units >> UInt64(8 * (7 - i))) }
  #expect(ufsDeviceBytes(geometryDescriptor: geometry) == units * 512)
  // A count whose byte size does not fit 64 bits is no capacity.
  geometry.bytes[4] = 0x80
  #expect(ufsDeviceBytes(geometryDescriptor: geometry) == nil)
}

@Test func onlyAnOrdinaryUFSLogicalUnitNodeNamesAUnit() {
  var node = Bytes(bytes: [3, 25, 6, 0, 0xff, 2])
  #expect(ufsUnitNode(node) == 2)
  node.bytes[4] = 0  // the target byte does not matter: UFS has one device
  #expect(ufsUnitNode(node) == 2)
  node.bytes[5] = 0x81  // a well-known logical unit
  #expect(ufsUnitNode(node) == nil)
  node.bytes[5] = 0
  #expect(ufsUnitNode(node) == 0)
  node.bytes[1] = 23  // NVM Express
  #expect(ufsUnitNode(node) == nil)
  node.bytes[1] = 25
  node.bytes[2] = 8
  #expect(ufsUnitNode(node) == nil)
  #expect(ufsUnitNode(Bytes(bytes: [3, 25, 6, 0, 0])) == nil)
  // An NVMe namespace node is not a UFS unit and the reverse.
  #expect(nvmeNamespaceNode(Bytes(bytes: [3, 25, 6, 0, 0, 2])) == nil)
}

/// Whether an otherwise compliant UEFI machine is admitted with this boot
/// storage.
private func admissionForTests(storage: BootStorageFacts) -> Bool {
  admitsPlatform(
    PlatformFacts(
      mobile: false, uefi: true, verified: true, firmwareMajor: 2, firmwareMinor: 9,
      tableMajor: 6, tableMinor: 4, iommuCoversAll: true, protectedRoot: true,
      monotonicCounter: true, sealedStorage: true, entropySource: true,
      memoryBytes: 17_179_869_184, storageBytes: storage.bytes, nvme: storage.nvme,
      storageMajor: storage.major, storageMinor: storage.minor))
}

@Test func ufsStorageMeetsTheHardwareRowOnlyFromVersionFourAndFullSize() {
  // Section 5.2 through the admission that reads the facts: a UFS 4.0
  // device of the required size is admitted where the same device at 3.1,
  // or a smaller one, is refused.
  func admitted(version: (UInt8, UInt8), units: UInt64) -> Bool {
    var device = ufsDescriptor(type: 0, length: 0x59)
    device.bytes[16] = version.0
    device.bytes[17] = version.1
    var geometry = ufsDescriptor(type: 7, length: 0x57)
    for i in 0..<8 { geometry.bytes[4 + i] = UInt8(truncatingIfNeeded: units >> UInt64(8 * (7 - i))) }
    guard let read = ufsVersion(deviceDescriptor: device),
      let bytes = ufsDeviceBytes(geometryDescriptor: geometry)
    else { return false }
    return admissionForTests(
      storage: BootStorageFacts(nvme: false, major: read.major, minor: read.minor, bytes: bytes))
  }
  #expect(admitted(version: (0x04, 0x00), units: 500_118_192))
  #expect(admitted(version: (0x04, 0x10), units: 500_118_192))
  #expect(!admitted(version: (0x03, 0x10), units: 500_118_192))
  #expect(!admitted(version: (0x04, 0x00), units: 250_000_000))
  // The same version numbers read as NVMe would pass at 1.4: the kind is
  // part of the facts.
  #expect(
    !admissionForTests(
      storage: BootStorageFacts(nvme: false, major: 1, minor: 4, bytes: 512_000_000_000)))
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

@Test func bootStorageDescriptorBenchmark() {
  var device = ufsDescriptor(type: 0, length: 0x59)
  device.bytes[16] = 0x04
  var geometry = ufsDescriptor(type: 7, length: 0x57)
  geometry.bytes[7] = 0x40
  let clock = ContinuousClock()
  var total: UInt64 = 0
  let elapsed = clock.measure {
    for _ in 0..<100_000 {
      total &+= ufsDeviceBytes(geometryDescriptor: geometry) ?? 0
      total &+= UInt64(ufsVersion(deviceDescriptor: device)?.major ?? 0)
    }
  }
  #expect(total != 0)
  print("UFS descriptor facts, 100000 passes: \(elapsed)")
}
