import XCTest
@testable import TVMMDevices

private final class IOMMUBackendFixture: VirtioIOMMUBackend, @unchecked Sendable {
  var endpoints: Set<UInt32>
  var reservations: [UInt32: [VirtioIOMMUResvMem]] = [:]
  var installResult = true
  var installCalls = 0
  var installedDomains: [UInt32: VirtioIOMMUDomain]?
  var installedAttachment: [UInt32: UInt32]?

  init(endpoints: Set<UInt32> = [8, 9]) { self.endpoints = endpoints }

  func iommuEndpointExists(_ endpoint: UInt32) -> Bool { endpoints.contains(endpoint) }
  func iommuReservedMemory(for endpoint: UInt32) -> [VirtioIOMMUResvMem] {
    reservations[endpoint] ?? []
  }
  func iommuInstallState(
    domains: [UInt32: VirtioIOMMUDomain], attachment: [UInt32: UInt32]
  ) -> Bool {
    installCalls += 1
    installedDomains = domains
    installedAttachment = attachment
    return installResult
  }
}

/// A small split-ring driver for one request queue. Chains reuse descriptors
/// zero and one; the available ring position is the driver's moving index.
private final class IOMMURequester {
  let memory = ByteMemory(size: 0x8000)
  let layout: SplitVirtqueueLayout
  let descriptorTable: UInt64 = 0x1000
  let readableAddress: UInt64 = 0x5000
  let writableAddress: UInt64 = 0x6000
  private var nextAvailable: UInt16 = 0

  init() {
    guard let layout = SplitVirtqueueLayout(
      queueSize: 8, descriptorTable: descriptorTable,
      driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    self.layout = layout
  }

  private func descriptor(
    index: Int, address: UInt64, length: UInt32, flags: UInt16, next: UInt16 = 0
  ) throws {
    try memory.writeBytes(
      at: descriptorTable + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(flags) + bytesLE16(next))
  }

  func publish(bytes: [UInt8], writableBytes: Int) throws {
    try memory.writeBytes(at: readableAddress, bytes: bytes)
    try descriptor(
      index: 0, address: readableAddress, length: UInt32(bytes.count), flags: 1, next: 1)
    try descriptor(index: 1, address: writableAddress, length: UInt32(writableBytes), flags: 2)
    try memory.writeUInt16(
      at: layout.availableRingAddress(Int(nextAvailable) % 8), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: nextAvailable &+ 1)
    nextAvailable &+= 1
  }

  func run(
    _ device: inout VirtioIOMMUDevice, bytes: [UInt8], writableBytes: Int = 4,
    statusOffset: UInt64 = 0, backend: IOMMUBackendFixture
  ) throws -> UInt8 {
    try publish(bytes: bytes, writableBytes: writableBytes)
    XCTAssertNotNil(try device.processRequestOne(layout: layout, memory: memory, backend: backend))
    return try memory.readUInt8(at: writableAddress + statusOffset)
  }
}

/// A small packed-ring driver for one request queue. The first pass uses
/// AVAIL set and USED clear; the helper toggles both polarities exactly at
/// ring wrap rather than treating them as ordinary flag bits.
private final class PackedIOMMURequester {
  let memory = ByteMemory(size: 0x8000)
  let layout: PackedVirtqueueLayout
  let descriptorRing: UInt64 = 0x1000
  let readableAddress: UInt64 = 0x5000
  let writableAddress: UInt64 = 0x6000
  private var nextIndex = 0
  private var wrap = true

  init(queueSize: Int = 8) {
    guard let layout = PackedVirtqueueLayout(
      queueSize: queueSize, descriptorRing: descriptorRing,
      driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    self.layout = layout
  }

  private func descriptor(
    index: Int, address: UInt64, length: UInt32, id: UInt16, flags: UInt16
  ) throws {
    try memory.writeBytes(
      at: descriptorRing + UInt64(index) * 16,
      bytes: bytesLE64(address) + bytesLE32(length) + bytesLE16(id) + bytesLE16(flags))
  }

  @discardableResult
  func publish(bytes: [UInt8], writableBytes: Int) throws -> (index: Int, wrap: Bool, id: UInt16) {
    try memory.writeBytes(at: readableAddress, bytes: bytes)
    let startWrap = wrap
    let polarity = startWrap ? VirtioPackedDescriptorFlag.available : VirtioPackedDescriptorFlag.used
    let start = nextIndex
    let id = UInt16(0x40 + start)
    try descriptor(
      index: start, address: readableAddress, length: UInt32(bytes.count), id: 0,
      flags: polarity | VirtioPackedDescriptorFlag.next)
    var second = start + 1
    if second == layout.queueSize { second = 0 }
    try descriptor(
      index: second, address: writableAddress, length: UInt32(writableBytes), id: id,
      flags: polarity | VirtioPackedDescriptorFlag.write)
    nextIndex += 2
    while nextIndex >= layout.queueSize {
      nextIndex -= layout.queueSize
      wrap.toggle()
    }
    return (index: start, wrap: startWrap, id: id)
  }

  func run(
    _ device: inout VirtioIOMMUDevice, bytes: [UInt8], writableBytes: Int = 4,
    statusOffset: UInt64 = 0, backend: IOMMUBackendFixture
  ) throws -> UInt8 {
    _ = try publish(bytes: bytes, writableBytes: writableBytes)
    XCTAssertNotNil(try device.processRequestOnePacked(layout: layout, memory: memory, backend: backend))
    return try memory.readUInt8(at: writableAddress + statusOffset)
  }
}

final class IOMMUTests: XCTestCase {
  private func device(
    probeSize: UInt32 = 512,
    domainRange: (start: UInt32, end: UInt32)? = (1, 4),
    maximumPendingFaults: Int = 256,
    packed: Bool = false
  ) throws -> VirtioIOMMUDevice {
    var commonFeatures = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
    if packed { commonFeatures |= VirtioFeature.ringPacked }
    var device = VirtioIOMMUDevice(
      inputRange: (0, 0xffff_ffff), domainRange: domainRange, probeSize: probeSize,
      maximumPendingFaults: maximumPendingFaults, commonFeatures: commonFeatures)
    try device.writeStatus(VirtioDeviceStatus.acknowledge.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue)
    var features = VirtioFeature.version1 | VirtioFeature.ringIndirectDescriptor
      | VirtioIOMMUFeature.mapUnmap | VirtioIOMMUFeature.probe
      | VirtioIOMMUFeature.mmio | VirtioIOMMUFeature.bypassConfig
    if packed { features |= VirtioFeature.ringPacked }
    try device.selectFeatures(features)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue)
    try device.writeStatus(
      VirtioDeviceStatus.acknowledge.rawValue | VirtioDeviceStatus.driver.rawValue
        | VirtioDeviceStatus.featuresOK.rawValue | VirtioDeviceStatus.driverOK.rawValue)
    return device
  }

  private func request(_ type: UInt8, _ body: [UInt8]) -> [UInt8] {
    [type, 0, 0, 0] + body
  }

  private func attachBody(domain: UInt32, endpoint: UInt32, flags: UInt32 = 0) -> [UInt8] {
    bytesLE32(domain) + bytesLE32(endpoint) + bytesLE32(flags) + bytesLE32(0)
  }

  private func mapBody(
    domain: UInt32, start: UInt64, end: UInt64, physical: UInt64, flags: UInt32
  ) -> [UInt8] {
    bytesLE32(domain) + bytesLE64(start) + bytesLE64(end) + bytesLE64(physical)
      + bytesLE32(flags)
  }

  private func unmapBody(domain: UInt32, start: UInt64, end: UInt64) -> [UInt8] {
    bytesLE32(domain) + bytesLE64(start) + bytesLE64(end) + bytesLE32(0)
  }

  private func probeBody(endpoint: UInt32) -> [UInt8] {
    bytesLE32(endpoint) + [UInt8](repeating: 0, count: 64)
  }

  func testProbePublishesCanonicalReservedMemoryWithExactWireLength() throws {
    let requests = IOMMURequester()
    let backend = IOMMUBackendFixture()
    let low = VirtioIOMMUResvMem(subtype: 0, start: 0x1000, end: 0x1fff)
    let msi = VirtioIOMMUResvMem(subtype: 1, start: 0x8000, end: 0x8fff)
    backend.reservations[8] = [msi, low]
    var device = try device()

    let status = try requests.run(
      &device,
      bytes: request(VirtioIOMMURequestType.probe, probeBody(endpoint: 8)),
      writableBytes: 516, statusOffset: 512, backend: backend)
    XCTAssertEqual(status, VirtioIOMMUStatus.ok)
    XCTAssertEqual(try requests.memory.readBytes(at: requests.writableAddress, count: 24), low.propertyBytes)
    XCTAssertEqual(try requests.memory.readBytes(at: requests.writableAddress + 24, count: 24), msi.propertyBytes)
    XCTAssertEqual(Array(low.propertyBytes[0..<4]), [1, 0, 20, 0])
    XCTAssertEqual(
      try requests.memory.readBytes(at: requests.writableAddress + 48, count: 464),
      [UInt8](repeating: 0, count: 464))
    XCTAssertEqual(try requests.memory.readUInt32(at: requests.layout.usedRingAddress(0) + 4), 516)
  }

  func testProbeRejectsIncoherentAndUnrepresentableHostPropertiesWithoutPublishingThem() throws {
    let requests = IOMMURequester()
    let backend = IOMMUBackendFixture()
    let region = VirtioIOMMUResvMem(subtype: 0, start: 0x1000, end: 0x1fff)
    let overlapping = VirtioIOMMUResvMem(subtype: 0, start: 0x1800, end: 0x27ff)
    var device = try device()
    backend.reservations[8] = [region, overlapping]
    var status = try requests.run(
      &device,
      bytes: request(VirtioIOMMURequestType.probe, probeBody(endpoint: 8)),
      writableBytes: 516, statusOffset: 512, backend: backend)
    XCTAssertEqual(status, VirtioIOMMUStatus.deverr)
    XCTAssertEqual(
      try requests.memory.readBytes(at: requests.writableAddress, count: 512),
      [UInt8](repeating: 0, count: 512))

    var many: [VirtioIOMMUResvMem] = []
    for index in 0..<22 {
      let start = UInt64(index) * 0x2000
      many.append(VirtioIOMMUResvMem(subtype: 0, start: start, end: start + 0xfff))
    }
    backend.reservations[8] = many
    status = try requests.run(
      &device,
      bytes: request(VirtioIOMMURequestType.probe, probeBody(endpoint: 8)),
      writableBytes: 516, statusOffset: 512, backend: backend)
    XCTAssertEqual(status, VirtioIOMMUStatus.inval)
  }

  func testAttachValidatesDomainRangeAndCommitsOnlyAfterPlatformInstallation() throws {
    let requests = IOMMURequester()
    let backend = IOMMUBackendFixture()
    var device = try device()
    backend.installResult = false

    var status = try requests.run(
      &device,
      bytes: request(VirtioIOMMURequestType.attach, attachBody(domain: 9, endpoint: 8)),
      backend: backend)
    XCTAssertEqual(status, VirtioIOMMUStatus.range)
    XCTAssertEqual(backend.installCalls, 0)

    status = try requests.run(
      &device,
      bytes: request(VirtioIOMMURequestType.attach, attachBody(domain: 1, endpoint: 8)),
      backend: backend)
    XCTAssertEqual(status, VirtioIOMMUStatus.ioerr)
    XCTAssertTrue(device.domains.isEmpty)
    XCTAssertTrue(device.attachment.isEmpty)
    XCTAssertEqual(backend.installCalls, 1)

    backend.installResult = true
    status = try requests.run(
      &device,
      bytes: request(VirtioIOMMURequestType.attach, attachBody(domain: 1, endpoint: 8)),
      backend: backend)
    XCTAssertEqual(status, VirtioIOMMUStatus.ok)
    XCTAssertEqual(device.attachment[8], 1)
    XCTAssertEqual(backend.installedAttachment, device.attachment)
    XCTAssertEqual(backend.installedDomains, device.domains)
  }

  func testCompatibleEndpointPropertiesAreAdmittedOnceAndGuideMapValidation() throws {
    let requests = IOMMURequester()
    let backend = IOMMUBackendFixture()
    let reserved = VirtioIOMMUResvMem(subtype: 0, start: 0x1000, end: 0x1fff)
    let other = VirtioIOMMUResvMem(subtype: 0, start: 0x2000, end: 0x2fff)
    backend.reservations[8] = [reserved]
    backend.reservations[9] = [other]
    var device = try device()

    XCTAssertEqual(
      try requests.run(
        &device,
        bytes: request(VirtioIOMMURequestType.attach, attachBody(domain: 1, endpoint: 8)),
        backend: backend), VirtioIOMMUStatus.ok)
    XCTAssertEqual(
      try requests.run(
        &device,
        bytes: request(VirtioIOMMURequestType.attach, attachBody(domain: 1, endpoint: 9)),
        backend: backend), VirtioIOMMUStatus.unsupp)
    XCTAssertEqual(device.domains[1]?.endpoints, [8])

    // The admitted canonical facts remain authority even if the backend is
    // asked again later; a live domain cannot have its properties rewritten.
    backend.reservations[8] = []
    backend.reservations[9] = [reserved]
    XCTAssertEqual(
      try requests.run(
        &device,
        bytes: request(
          VirtioIOMMURequestType.map,
          mapBody(domain: 1, start: 0x1000, end: 0x1fff, physical: 0x4000,
            flags: VirtioIOMMUMapFlag.read)),
        backend: backend), VirtioIOMMUStatus.inval)
    XCTAssertEqual(device.domains[1]?.mappings.count, 0)
    XCTAssertEqual(
      try requests.run(
        &device,
        bytes: request(
          VirtioIOMMURequestType.map,
          mapBody(domain: 1, start: 0x4000, end: 0x4fff, physical: 0x4000,
            flags: VirtioIOMMUMapFlag.read)),
        backend: backend), VirtioIOMMUStatus.ok)
    XCTAssertEqual(device.domains[1]?.mappings.count, 1)
  }

  func testMapUnmapValidationAndAtomicityPreserveWholeMappings() throws {
    let requests = IOMMURequester()
    let backend = IOMMUBackendFixture()
    var device = try device()
    XCTAssertEqual(
      try requests.run(
        &device,
        bytes: request(VirtioIOMMURequestType.attach, attachBody(domain: 1, endpoint: 8)),
        backend: backend), VirtioIOMMUStatus.ok)

    XCTAssertEqual(
      try requests.run(
        &device,
        bytes: request(
          VirtioIOMMURequestType.map,
          mapBody(domain: 1, start: 0x4000, end: 0x4fff, physical: 0x8000, flags: 0)),
        backend: backend), VirtioIOMMUStatus.inval)
    XCTAssertEqual(
      try requests.run(
        &device,
        bytes: request(
          VirtioIOMMURequestType.map,
          mapBody(domain: 1, start: 0x4000, end: 0x4fff, physical: 0x8000,
            flags: VirtioIOMMUMapFlag.read)),
        backend: backend), VirtioIOMMUStatus.ok)
    XCTAssertEqual(
      device.translate(endpoint: 8, virtualAddress: 0x4000, byteCount: 4096, write: false),
      .physical(0x8000))
    XCTAssertEqual(
      device.translate(endpoint: 8, virtualAddress: 0x4000, byteCount: 1, write: true), .faulted)

    XCTAssertEqual(
      try requests.run(
        &device,
        bytes: request(
          VirtioIOMMURequestType.unmap, unmapBody(domain: 1, start: 0x4001, end: 0x4fff)),
        backend: backend), VirtioIOMMUStatus.range)
    XCTAssertEqual(device.domains[1]?.mappings.count, 1)

    backend.installResult = false
    XCTAssertEqual(
      try requests.run(
        &device,
        bytes: request(
          VirtioIOMMURequestType.unmap, unmapBody(domain: 1, start: 0x4000, end: 0x4fff)),
        backend: backend), VirtioIOMMUStatus.ioerr)
    XCTAssertEqual(device.domains[1]?.mappings.count, 1)
    backend.installResult = true
    XCTAssertEqual(
      try requests.run(
        &device,
        bytes: request(
          VirtioIOMMURequestType.unmap, unmapBody(domain: 1, start: 0x4000, end: 0x4fff)),
        backend: backend), VirtioIOMMUStatus.ok)
    XCTAssertEqual(device.domains[1]?.mappings.count, 0)
  }

  func testUnmapDomainOutsideAdvertisedRangeIsRangeNotMissingDomain() throws {
    let requests = IOMMURequester()
    let backend = IOMMUBackendFixture()
    var device = try device()
    XCTAssertEqual(
      try requests.run(
        &device,
        bytes: request(
          VirtioIOMMURequestType.unmap, unmapBody(domain: 9, start: 0x4000, end: 0x4fff)),
        backend: backend), VirtioIOMMUStatus.range)
  }

  func testFaultReportsAreBoundedAndPublishedAsExactWireRecords() throws {
    let memory = ByteMemory(size: 0x8000)
    guard let layout = SplitVirtqueueLayout(
      queueSize: 8, descriptorTable: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    var device = try device(maximumPendingFaults: 1)
    XCTAssertTrue(device.reportFault(
      endpoint: 8, address: 0x1234, write: true, reason: VirtioIOMMUFaultReason.mapping))
    XCTAssertFalse(device.reportFault(
      endpoint: 8, address: 0x2000, write: false, reason: VirtioIOMMUFaultReason.domain))
    XCTAssertEqual(device.pendingFaultCount, 1)

    try memory.writeBytes(
      at: 0x1000,
      bytes: bytesLE64(0x6000) + bytesLE32(24) + bytesLE16(2) + bytesLE16(0))
    try memory.writeUInt16(at: layout.availableRingAddress(0), value: 0)
    try memory.writeUInt16(at: layout.availableIndexAddress, value: 1)
    XCTAssertNotNil(try device.processEventOne(layout: layout, memory: memory))
    let fault = try memory.readBytes(at: 0x6000, count: 24)
    XCTAssertEqual(fault[0], VirtioIOMMUFaultReason.mapping)
    XCTAssertEqual(le32(fault[4..<8]), VirtioIOMMUFaultFlag.address | VirtioIOMMUFaultFlag.write)
    XCTAssertEqual(le32(fault[8..<12]), 8)
    XCTAssertEqual(le64(fault[16..<24]), 0x1234)
    XCTAssertEqual(device.pendingFaultCount, 0)
  }

  func testPackedRequestsKeepWireSemanticsAndPublishSingleUsedDescriptors() throws {
    let requests = PackedIOMMURequester()
    let backend = IOMMUBackendFixture()
    var device = try device(packed: true)

    let attach = try requests.publish(
      bytes: request(VirtioIOMMURequestType.attach, attachBody(domain: 1, endpoint: 8)),
      writableBytes: 4)
    XCTAssertEqual(
      try device.processRequestOnePacked(layout: requests.layout, memory: requests.memory, backend: backend),
      true)
    XCTAssertEqual(try requests.memory.readUInt8(at: requests.writableAddress), VirtioIOMMUStatus.ok)
    XCTAssertEqual(device.attachment[8], 1)
    let attachUsed = requests.layout.descriptorAddress(attach.index)
    XCTAssertEqual(try requests.memory.readUInt64(at: attachUsed), 0)
    XCTAssertEqual(try requests.memory.readUInt32(at: attachUsed + 8), 4)
    XCTAssertEqual(try requests.memory.readUInt16(at: attachUsed + 12), attach.id)
    XCTAssertEqual(
      try requests.memory.readUInt16(at: attachUsed + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used
        | VirtioPackedDescriptorFlag.write)

    let map = try requests.publish(
      bytes: request(
        VirtioIOMMURequestType.map,
        mapBody(domain: 1, start: 0x4000, end: 0x4fff, physical: 0x8000,
          flags: VirtioIOMMUMapFlag.read)),
      writableBytes: 4)
    XCTAssertEqual(
      try device.processRequestOnePacked(layout: requests.layout, memory: requests.memory, backend: backend),
      true)
    XCTAssertEqual(try requests.memory.readUInt8(at: requests.writableAddress), VirtioIOMMUStatus.ok)
    XCTAssertEqual(device.domains[1]?.mappings.count, 1)
    XCTAssertEqual(
      try requests.memory.readUInt32(at: requests.layout.descriptorAddress(map.index) + 8), 4)
  }

  func testPackedProbeAndUnparseableRequestUseExactPackedUsedLengths() throws {
    let requests = PackedIOMMURequester()
    let backend = IOMMUBackendFixture()
    let region = VirtioIOMMUResvMem(subtype: 0, start: 0x1000, end: 0x1fff)
    backend.reservations[8] = [region]
    var device = try device(packed: true)

    let probe = try requests.publish(
      bytes: request(VirtioIOMMURequestType.probe, probeBody(endpoint: 8)),
      writableBytes: 516)
    XCTAssertEqual(
      try device.processRequestOnePacked(layout: requests.layout, memory: requests.memory, backend: backend),
      true)
    XCTAssertEqual(try requests.memory.readUInt8(at: requests.writableAddress + 512), VirtioIOMMUStatus.ok)
    XCTAssertEqual(
      try requests.memory.readBytes(at: requests.writableAddress, count: 24), region.propertyBytes)
    XCTAssertEqual(
      try requests.memory.readUInt32(at: requests.layout.descriptorAddress(probe.index) + 8), 516)

    let unparsable = try requests.publish(bytes: [0x99, 0, 0], writableBytes: 4)
    XCTAssertEqual(
      try device.processRequestOnePacked(layout: requests.layout, memory: requests.memory, backend: backend),
      true)
    let used = requests.layout.descriptorAddress(unparsable.index)
    XCTAssertEqual(try requests.memory.readUInt32(at: used + 8), 0)
    XCTAssertEqual(
      try requests.memory.readUInt16(at: used + 14),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used)
  }

  func testPackedEventPublishesOneFaultRecordInOneUsedDescriptor() throws {
    let memory = ByteMemory(size: 0x8000)
    guard let layout = PackedVirtqueueLayout(
      queueSize: 4, descriptorRing: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    var device = try device(maximumPendingFaults: 1, packed: true)
    XCTAssertTrue(device.reportFault(
      endpoint: 8, address: 0x1234, write: true, reason: VirtioIOMMUFaultReason.mapping))

    try memory.writeBytes(
      at: 0x1000,
      bytes: bytesLE64(0x6000) + bytesLE32(24) + bytesLE16(0x55)
        + bytesLE16(VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.write))
    XCTAssertEqual(try device.processEventOnePacked(layout: layout, memory: memory), true)
    let fault = try memory.readBytes(at: 0x6000, count: 24)
    XCTAssertEqual(fault[0], VirtioIOMMUFaultReason.mapping)
    XCTAssertEqual(le32(fault[4..<8]), VirtioIOMMUFaultFlag.address | VirtioIOMMUFaultFlag.write)
    XCTAssertEqual(le32(fault[8..<12]), 8)
    XCTAssertEqual(le64(fault[16..<24]), 0x1234)
    XCTAssertEqual(device.pendingFaultCount, 0)
    XCTAssertEqual(try memory.readUInt32(at: 0x1008), 24)
    XCTAssertEqual(try memory.readUInt16(at: 0x100c), 0x55)
    XCTAssertEqual(
      try memory.readUInt16(at: 0x100e),
      VirtioPackedDescriptorFlag.available | VirtioPackedDescriptorFlag.used
        | VirtioPackedDescriptorFlag.write)
  }

  func testRingFormatServiceMustMatchNegotiation() throws {
    var splitDevice = try device()
    var packedDevice = try device(packed: true)
    let backend = IOMMUBackendFixture()
    guard let splitLayout = SplitVirtqueueLayout(
      queueSize: 4, descriptorTable: 0x1000, driverArea: 0x2000, deviceArea: 0x3000),
      let packedLayout = PackedVirtqueueLayout(
        queueSize: 4, descriptorRing: 0x1000, driverArea: 0x2000, deviceArea: 0x3000)
    else { fatalError("test layout is architectural") }
    let memory = ByteMemory(size: 0x8000)

    XCTAssertThrowsError(
      try splitDevice.processRequestOnePacked(layout: packedLayout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioIOMMUError, .ringModeNotNegotiated)
    }
    XCTAssertThrowsError(
      try splitDevice.processEventOnePacked(layout: packedLayout, memory: memory)
    ) { error in
      XCTAssertEqual(error as? VirtioIOMMUError, .ringModeNotNegotiated)
    }
    XCTAssertThrowsError(
      try packedDevice.processRequestOne(layout: splitLayout, memory: memory, backend: backend)
    ) { error in
      XCTAssertEqual(error as? VirtioIOMMUError, .ringModeNotNegotiated)
    }
    XCTAssertThrowsError(
      try packedDevice.processEventOne(layout: splitLayout, memory: memory)
    ) { error in
      XCTAssertEqual(error as? VirtioIOMMUError, .ringModeNotNegotiated)
    }
  }

  func testBypassConfigurationRequiresNegotiationAndDoesNotCountAsDeviceChange() throws {
    var device = VirtioIOMMUDevice()
    XCTAssertThrowsError(try device.writeBypassConfiguration(1)) { error in
      XCTAssertEqual(error as? VirtioIOMMUError, .bypassConfigurationNotNegotiated)
    }
    try device.selectFeatures(
      VirtioFeature.version1 | VirtioIOMMUFeature.bypassConfig)
    let generation = device.state.configurationGeneration
    try device.writeBypassConfiguration(1)
    XCTAssertEqual(device.bypassConfiguration, 1)
    XCTAssertEqual(device.state.configurationGeneration, generation)
    XCTAssertThrowsError(try device.writeBypassConfiguration(2)) { error in
      XCTAssertEqual(error as? VirtioIOMMUError, .invalidBypassConfiguration)
    }
  }
}
