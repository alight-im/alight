import XCTest

@testable import TarwinDevice

/// A function's 4 KiB configuration space as plain bytes, with the
/// structures the PCI specifications lay out in it.
private final class ConfigModel: SlotConfigSpace {
  var bytes = [UInt8](repeating: 0, count: 4096)
  var reads = 0
  var absent = false
  private var lastCapability: Int?
  private var lastExtended: Int?

  init(header: UInt8 = 0) {
    set32(0x00, 0x1041_1af4)
    bytes[0x0e] = header
  }
  func set32(_ offset: Int, _ value: UInt32) {
    for index in 0..<4 { bytes[offset + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
  }
  func get(_ offset: UInt32, _ width: UInt32) -> UInt32 {
    var value: UInt32 = 0
    for index in 0..<Int(width) { value |= UInt32(bytes[Int(offset) + index]) << (8 * index) }
    return value
  }
  /// Link a conventional capability at `offset` after the previous one.
  @discardableResult
  func capability(_ id: UInt8, at offset: Int, _ body: [UInt8] = []) -> ConfigModel {
    if let last = lastCapability { bytes[last + 1] = UInt8(offset) } else {
      bytes[0x06] |= 0x10
      bytes[0x34] = UInt8(offset)
    }
    bytes[offset] = id
    for (index, byte) in body.enumerated() { bytes[offset + 2 + index] = byte }
    lastCapability = offset
    return self
  }
  /// Link an extended capability at `offset` after the previous one.
  @discardableResult
  func extended(_ id: UInt16, at offset: Int, second: UInt32 = 0) -> ConfigModel {
    if let last = lastExtended {
      set32(last, get(UInt32(last), 4) | UInt32(offset) << 20)
    }
    set32(offset, 0x0001_0000 | UInt32(id))
    set32(offset + 4, second)
    lastExtended = offset
    return self
  }

  func policy(offset: UInt32, width: UInt32) -> ConfigPolicy {
    ConfigPolicy(writable: 0xffff_ffff, plainReadWrite: true)
  }
  func read(offset: UInt32, width: UInt32) -> ConfigReply {
    reads += 1
    return absent ? .fault : .value(get(offset, width))
  }
  func write(offset: UInt32, width: UInt32, value: UInt32) -> Bool {
    for index in 0..<Int(width) {
      bytes[Int(offset) + index] = UInt8(truncatingIfNeeded: value >> (8 * index))
    }
    return true
  }
}

final class PciConfigClassificationTests: XCTestCase {
  private func storage(_ count: Int = PciConfigClassifier.registerCapacity)
    -> UnsafeMutableBufferPointer<PciWritableConfigRegister>
  {
    immortal(
      [PciWritableConfigRegister](
        repeating: PciWritableConfigRegister(offset: 0x40, width: 1, writableMask: 1)!,
        count: count))
  }

  private func classify(_ model: ConfigModel, extendedSpace: Bool = true, storage count: Int? = nil)
    -> Result<PciConfigClassification, PciConfigClassificationRejection>
  {
    PciConfigClassifier.classify(
      read: { offset in
        if case .value(let value) = model.read(offset: offset, width: 4) { return value }
        return nil
      }, extendedSpace: extendedSpace,
      storage: count.map { storage($0) } ?? storage())
  }

  /// A driver's write through the slot call, against the classified filter.
  private func write(_ model: ConfigModel, _ offset: UInt32, _ width: UInt32, _ value: UInt32)
    -> ConfigReply
  {
    guard
      var space = FilteredSlotConfigSpace(
        classifying: model, extendedSpace: true, storage: storage())
    else { return .unsupported }
    let handle = PinnedIoHandle(koid: 9, kind: .deviceSlot, rights: 516)
    var slot = DeviceSlotState(group: 13)
    XCTAssertTrue(slot.assign(true, 77, { _, _ in true }))
    return slotConfigCall(
      .configWrite, 77, 1, 9, handle, slot, UInt64(offset), UInt64(width), UInt64(value),
      { space.policy(offset: $0, width: $1) }, { space.read(offset: $0, width: $1) },
      { space.write(offset: $0, width: $1, value: $2) })
  }

  /// An NVMe-like endpoint: power management, MSI-X, PCI Express, and ACS,
  /// ATS and PASID in the extended space.
  private func endpoint() -> ConfigModel {
    let model = ConfigModel()
    model.set32(0x10, 0xfe00_0004)
    model.capability(0x01, at: 0x40)
    model.capability(0x11, at: 0x50)
    model.capability(0x10, at: 0x60, [0x02, 0x00])
    model.extended(0x000d, at: 0x100).extended(0x000f, at: 0x110).extended(0x001b, at: 0x120)
    return model
  }

  func testADriverTurnsOnDecodeAndBusMasteringButCannotMoveItsDevice() {
    let model = endpoint()
    XCTAssertEqual(write(model, 0x04, 2, 0x0006), .value(0))
    XCTAssertEqual(model.get(0x04, 2), 0x0006)
    XCTAssertEqual(write(model, 0x0c, 1, 0x10), .value(0))
    // A BAR, the expansion ROM and the interrupt line.
    XCTAssertEqual(write(model, 0x10, 4, 0xd000_0004), .denied)
    XCTAssertEqual(write(model, 0x30, 4, 0xd000_0001), .denied)
    XCTAssertEqual(write(model, 0x3c, 1, 0x0b), .denied)
    // A command write that reaches beyond the command register, or changes
    // a bit of it that is not the driver's.
    XCTAssertEqual(write(model, 0x04, 4, 0x0006), .denied)
    XCTAssertEqual(write(model, 0x04, 2, 0x0806), .denied)
    XCTAssertEqual(model.get(0x10, 4), 0xfe00_0004)
  }

  func testOperationsTheKernelMediatesAreNotRawWritable() {
    let model = endpoint()
    // Power state, MSI-X enable, function-level reset, phantom functions and
    // the maximum payload size.
    XCTAssertEqual(write(model, 0x44, 2, 0x0003), .denied)
    XCTAssertEqual(write(model, 0x52, 2, 0x8000), .denied)
    XCTAssertEqual(write(model, 0x68, 2, 0x8000), .denied)
    XCTAssertEqual(write(model, 0x68, 2, 0x0200), .denied)
    XCTAssertEqual(write(model, 0x68, 2, 0x0020), .denied)
    // What is the driver's in the same register: maximum read request size.
    XCTAssertEqual(write(model, 0x68, 2, 0x5000), .value(0))
    XCTAssertEqual(write(model, 0x88, 2, 0x0400), .value(0))
    // ARI forwarding.
    XCTAssertEqual(write(model, 0x88, 2, 0x0420), .denied)
  }

  func testNoWriteReachesAcsOrTheIommuFacingCapabilities() {
    let model = endpoint()
    guard case .success(let found) = classify(model) else { return XCTFail("not classified") }
    XCTAssertEqual(found.securityCapabilities.map(\.kind), [.acs, .ats, .pasid])
    for base in [UInt32(0x100), 0x110, 0x120] {
      for (offset, width) in [(base + 4, UInt32(4)), (base + 6, 2), (base + 7, 1), (base, 4)] {
        XCTAssertEqual(write(model, offset, width, 0), .denied)
      }
    }
  }

  func testResizableBarControlPairsAreExactlyProtectedFromRawDriverWrites() {
    let model = ConfigModel()
    model.capability(0x10, at: 0x40, [0x02, 0x00])
    model.extended(0x0015, at: 0x100, second: 0x29 << 4)
      .extended(0x0024, at: 0x120, second: 0x11 << 4)
    // Two function-BAR entries at 0x104/0x108 and 0x10c/0x110, and one VF-BAR
    // entry at 0x124/0x128. The exact entry counts are architecture, not a
    // fixed guess at how many BARs a device happens to use.
    model.set32(0x108, 2 | 2 << 5 | 3 << 8)
    model.set32(0x110, 5 | 4 << 8)
    model.set32(0x128, 4 | 1 << 5 | 4 << 8)
    guard case .success(let found) = classify(model) else { return XCTFail("not classified") }
    XCTAssertEqual(found.securityCapabilities.map(\.kind), [.resizableBar, .vfResizableBar])
    XCTAssertEqual(found.securityCapabilities[0].protectedBytes.length, 20)
    XCTAssertEqual(found.securityCapabilities[1].protectedBytes.length, 12)

    for offset in [UInt32(0x100), 0x104, 0x108, 0x10c, 0x110] {
      XCTAssertEqual(write(model, offset, 4, 0), .denied)
    }
    XCTAssertEqual(write(model, 0x112, 1, 0), .denied)
    XCTAssertTrue(found.filter.bytesAreOutsideProtectedExtents(offset: 0x114, width: 4))
    // Outside the exact extent is not driver-owned merely by being outside:
    // unknown extended-capability bytes remain read-only.
    XCTAssertEqual(write(model, 0x114, 4, 0xdead_beef), .denied)
    for offset in [UInt32(0x120), 0x124, 0x128] {
      XCTAssertEqual(write(model, offset, 4, 0), .denied)
    }
    XCTAssertTrue(found.filter.bytesAreOutsideProtectedExtents(offset: 0x12c, width: 4))
    XCTAssertEqual(write(model, 0x12c, 4, 0xdead_beef), .denied)

    // With one entry the next dword is outside the capability rather than
    // conservatively confiscated as a possible second entry.
    let oneEntry = ConfigModel()
    oneEntry.capability(0x10, at: 0x40, [0x02, 0x00])
    oneEntry.extended(0x0015, at: 0x100, second: 0x29 << 4)
    oneEntry.set32(0x108, 2 | 1 << 5 | 3 << 8)
    guard case .success(let oneEntryFound) = classify(oneEntry) else {
      return XCTFail("one-entry function not classified")
    }
    XCTAssertTrue(oneEntryFound.filter.bytesAreOutsideProtectedExtents(offset: 0x10c, width: 4))
    XCTAssertEqual(write(oneEntry, 0x108, 4, 0), .denied)
    XCTAssertEqual(write(oneEntry, 0x10c, 4, 0xdead_beef), .denied)
  }

  func testAVendorCapabilityBodyIsTheDriversAndItsHeaderIsNot() {
    // The shape of virtio's configuration-access capability: 20 bytes.
    let model = ConfigModel()
    model.capability(0x09, at: 0x40, [20, 5, 0, 0])
    model.capability(0x11, at: 0x60)
    XCTAssertEqual(write(model, 0x43, 1, 0x05), .value(0))
    XCTAssertEqual(write(model, 0x48, 4, 0x1000), .value(0))
    XCTAssertEqual(write(model, 0x50, 4, 0xdead_beef), .value(0))
    XCTAssertEqual(model.get(0x50, 4), 0xdead_beef)
    // ID, next pointer and length; and the byte after the body.
    XCTAssertEqual(write(model, 0x40, 1, 0x05), .denied)
    XCTAssertEqual(write(model, 0x41, 1, 0x00), .denied)
    XCTAssertEqual(write(model, 0x42, 1, 0xff), .denied)
    XCTAssertEqual(write(model, 0x54, 4, 1), .denied)
  }

  func testAVendorCapabilityThatClaimsAnotherCapabilitysBytesOpensNothing() {
    let model = ConfigModel()
    model.capability(0x09, at: 0x40, [0x30])
    model.capability(0x11, at: 0x50)
    XCTAssertEqual(write(model, 0x44, 4, 1), .denied)
    // MSI-X message control, inside the extent the vendor capability states.
    XCTAssertEqual(write(model, 0x52, 2, 0x8000), .denied)
    // Off the end of the device-specific area.
    let long = ConfigModel()
    long.capability(0x09, at: 0xf0, [0x20])
    XCTAssertEqual(write(long, 0xf4, 4, 1), .denied)
  }

  func testABridgesHeaderGivesItsDriverNothing() {
    let model = ConfigModel(header: 1)
    model.capability(0x10, at: 0x40, [0x42, 0x00])
    XCTAssertEqual(write(model, 0x04, 2, 0x0006), .denied)
    XCTAssertEqual(write(model, 0x18, 4, 0x0001_0100), .denied)
    XCTAssertEqual(write(model, 0x3e, 2, 0x0040), .denied)
    XCTAssertEqual(write(model, 0x48, 2, 0x5000), .denied)
  }

  func testRootPortsAndEventCollectorsProtectTheRootErrorRegisterBlock() {
    func aerCapability(portType: UInt8) -> PciConfigSecurityCapability? {
      let model = ConfigModel(header: portType == 4 || portType == 10 ? 1 : 0)
      model.capability(0x10, at: 0x40, [(portType << 4) | 0x02, 0x00])
      model.extended(0x0001, at: 0x100)
      guard case .success(let found) = classify(model), found.securityCapabilities.count == 1
      else { return nil }
      return found.securityCapabilities[0]
    }

    guard let rootPort = aerCapability(portType: 4),
      let eventCollector = aerCapability(portType: 0x0a),
      let downstreamPort = aerCapability(portType: 6),
      let endpoint = aerCapability(portType: 0)
    else { return XCTFail("PCIe port types were not classified") }
    XCTAssertTrue(rootPort.protectsRootErrorRegisters)
    XCTAssertTrue(eventCollector.protectsRootErrorRegisters)
    XCTAssertFalse(downstreamPort.protectsRootErrorRegisters)
    XCTAssertFalse(endpoint.protectsRootErrorRegisters)
    XCTAssertEqual(rootPort.protectedBytes.length, 0x38)
    XCTAssertEqual(endpoint.protectedBytes.length, 0x2c)
  }

  func testVendorExtendedBodiesAreWritableAndDesignatedOnesAreNot() {
    let model = ConfigModel()
    model.capability(0x10, at: 0x40, [0x02, 0x00])
    model.extended(0x000b, at: 0x100, second: 0x0180_0000 | 0x1234)  // 24 bytes
    model.extended(0x0023, at: 0x120, second: 0x0180_0000 | 0x1e98)
    XCTAssertEqual(write(model, 0x108, 4, 7), .value(0))
    XCTAssertEqual(write(model, 0x114, 4, 7), .value(0))
    XCTAssertEqual(write(model, 0x104, 4, 7), .denied)
    XCTAssertEqual(write(model, 0x118, 4, 7), .denied)
    XCTAssertEqual(write(model, 0x128, 4, 7), .denied)
    // One whose stated length covers an ATS capability.
    let hiding = ConfigModel()
    hiding.capability(0x10, at: 0x40, [0x02, 0x00])
    hiding.extended(0x000b, at: 0x100, second: 0x0400_0000).extended(0x000f, at: 0x110)
    XCTAssertEqual(write(hiding, 0x108, 4, 7), .denied)
    XCTAssertEqual(write(hiding, 0x114, 4, 0x8000_0000), .denied)
    // Without a mechanism that reaches it, extended space is not classified.
    guard case .success(let found) = classify(model, extendedSpace: false) else {
      return XCTFail("not classified")
    }
    XCTAssertEqual(found.filter.policy(offset: 0x108, width: 4).writable, 0)
  }

  func testAFunctionTheKernelCannotParseGetsNoConfigurationAccess() {
    func rejection(_ model: ConfigModel) -> PciConfigClassificationRejection? {
      if case .failure(let rejection) = classify(model) { return rejection }
      return nil
    }
    let loop = ConfigModel()
    loop.capability(0x09, at: 0x40, [8]).capability(0x09, at: 0x50, [8])
    loop.bytes[0x51] = 0x40
    XCTAssertEqual(rejection(loop), .malformedCapabilityList)
    let low = ConfigModel()
    low.capability(0x09, at: 0x40, [8])
    low.bytes[0x41] = 0x20
    XCTAssertEqual(rejection(low), .malformedCapabilityList)
    let cycle = ConfigModel()
    cycle.capability(0x10, at: 0x40, [0x02, 0x00])
    cycle.extended(0x000b, at: 0x100).extended(0x000d, at: 0x140)
    cycle.set32(0x140, cycle.get(0x140, 4) | 0x100 << 20)
    XCTAssertEqual(rejection(cycle), .malformedExtendedCapabilityList)
    let gone = ConfigModel()
    gone.absent = true
    XCTAssertEqual(rejection(gone), .malformedConfigurationRead)
    XCTAssertEqual(write(gone, 0x04, 2, 6), .unsupported)
    let unplugged = ConfigModel()
    unplugged.set32(0, 0xffff_ffff)
    XCTAssertEqual(rejection(unplugged), .malformedConfigurationRead)
  }

  func testShortStorageIsReportedAndFullStorageHoldsTheDensestFunction() {
    // Every byte of the device-specific area and every dword of the extended
    // space in vendor bodies.
    let dense = ConfigModel()
    dense.capability(0x10, at: 0x40, [0x02, 0x00])
    dense.capability(0x09, at: 0x7c, [0x84])
    dense.extended(0x000b, at: 0x100, second: 0xf00 << 20)
    guard case .success(let found) = classify(dense) else { return XCTFail("not classified") }
    XCTAssertLessThanOrEqual(found.registerCount, PciConfigClassifier.registerCapacity)
    XCTAssertEqual(found.filter.policy(offset: 0xffc, width: 4).writable, 0xffff_ffff)
    XCTAssertEqual(found.filter.policy(offset: 0xfc, width: 4).writable, 0xffff_ffff)
    guard case .failure(let rejection) = classify(dense, storage: found.registerCount - 1) else {
      return XCTFail("short storage accepted")
    }
    XCTAssertEqual(rejection, .storageExhausted)
    guard case .success = classify(dense, storage: found.registerCount) else {
      return XCTFail("exact storage refused")
    }
  }

  /// Classification runs once per function at enumeration. Its work is the
  /// function's own capability lists, each capability visited a fixed number
  /// of times: a function with sixty capabilities costs no more per
  /// capability than one with two.
  func testClassificationWorkGrowsOnlyWithTheFunctionsOwnCapabilities() {
    func reads(extended count: Int) -> Int {
      let model = ConfigModel()
      model.capability(0x10, at: 0x40, [0x02, 0x00])
      for index in 0..<count {
        model.extended(0x000b, at: 0x100 + index * 0x20, second: 0x0200_0000)
      }
      model.reads = 0
      guard case .success = classify(model) else {
        XCTFail("not classified")
        return 0
      }
      return model.reads
    }
    let few = reads(extended: 2)
    let many = reads(extended: 60)
    print("pci config classification benchmark: \(few) reads for 2, \(many) reads for 60")
    XCTAssertLessThanOrEqual(many - few, 58 * 4)
  }
}
