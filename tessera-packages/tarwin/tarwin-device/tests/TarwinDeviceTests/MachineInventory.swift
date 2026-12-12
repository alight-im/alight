import TarwinDevice
import TarwinDeviceKit
import TarwinFirmware
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// One simulated function's configuration space, behaving as hardware does
/// for the registers enumeration touches: BARs keep only their address bits,
/// the command register is writable, and ACS control keeps only the controls
/// the function accepts.
private struct SimFunction {
  var words = [UInt32](repeating: 0, count: 1024)
  var barMask = [UInt32](repeating: 0, count: 6)
  var acsAt: UInt32?
  var acsAccepts: UInt16 = 0
  var capabilityTail: UInt32 = 0
  var extendedTail: UInt32 = 0

  init(vendor: UInt32 = 0x1af4, device: UInt32, classCode: UInt32, header: UInt32 = 0) {
    words[0] = device << 16 | vendor
    words[1] = 0x0000_0006
    words[2] = classCode << 8 | 1
    words[3] = header << 16
  }
  var multifunction: SimFunction {
    var copy = self
    copy.words[3] |= 0x80 << 16
    return copy
  }
  func subsystem(_ value: UInt32) -> SimFunction {
    var copy = self
    copy.words[0x2c / 4] = value
    return copy
  }
  func pin(_ pin: UInt32) -> SimFunction {
    var copy = self
    copy.words[0x3c / 4] = pin << 8
    return copy
  }
  func bar32(_ index: Int, base: UInt32, size: UInt32, prefetchable: Bool = false) -> SimFunction {
    var copy = self
    copy.barMask[index] = ~(size - 1)
    copy.words[4 + index] = base | (prefetchable ? 8 : 0)
    return copy
  }
  func bar64(_ index: Int, base: UInt64, size: UInt64, prefetchable: Bool = false) -> SimFunction {
    var copy = self
    let mask = ~(size - 1)
    copy.barMask[index] = UInt32(truncatingIfNeeded: mask)
    copy.barMask[index + 1] = UInt32(truncatingIfNeeded: mask >> 32)
    copy.words[4 + index] = UInt32(truncatingIfNeeded: base) | 4 | (prefetchable ? 8 : 0)
    copy.words[5 + index] = UInt32(truncatingIfNeeded: base >> 32)
    return copy
  }
  func ioBar(_ index: Int) -> SimFunction {
    var copy = self
    copy.barMask[index] = 0xffff_ff00
    copy.words[4 + index] = 0xc001
    return copy
  }
  func bridge(primary: UInt32, secondary: UInt32, subordinate: UInt32) -> SimFunction {
    var copy = self
    copy.words[0x18 / 4] = subordinate << 16 | secondary << 8 | primary
    return copy
  }
  private func capability(_ word: UInt32, _ next: UInt32 = 0) -> SimFunction {
    var copy = self
    let at: UInt32 = copy.capabilityTail == 0 ? 0x40 : copy.capabilityTail + 0x10
    if copy.capabilityTail == 0 {
      copy.words[1] |= 0x10 << 16
      copy.words[0x34 / 4] = at
    } else {
      copy.words[Int(copy.capabilityTail / 4)] |= at << 8
    }
    copy.words[Int(at / 4)] = word
    copy.words[Int(at / 4) + 1] = next
    copy.capabilityTail = at
    return copy
  }
  /// A power-management capability: `states` are PMC bits 9 (D1) and 10 (D2),
  /// `pme` the PME support mask.
  func power(d1: Bool = false, d2: Bool = false, pme: UInt32 = 0) -> SimFunction {
    capability(0x01 | (3 | (d1 ? 1 << 9 : 0) | (d2 ? 1 << 10 : 0) | pme << 11) << 16)
  }
  /// A PCI Express capability of the given device/port type.
  func express(_ type: UInt32) -> SimFunction { capability(0x10 | (2 | type << 4) << 16) }
  /// An MSI capability advertising `1 << exponent` vectors, optional 64-bit
  /// addressing and optional per-vector masking.
  func msi(exponent: UInt32 = 0, wide: Bool = false, masking: Bool = false) -> SimFunction {
    let control = exponent << 1 | (wide ? 0x80 : 0) | (masking ? 0x100 : 0)
    return capability(0x05 | control << 16)
  }
  /// An MSI-X capability whose table and pending bits are in `bar` at the
  /// supplied BAR-relative offsets.
  func msix(
    entries: UInt32 = 4, bar: UInt32 = 0, tableOffset: UInt32 = 0x100,
    pendingOffset: UInt32 = 0x200
  ) -> SimFunction {
    var copy = capability(0x11 | ((entries - 1) << 16), tableOffset & 0xffff_fff8 | bar)
    let at = copy.capabilityTail
    copy.words[Int(at / 4) + 2] = pendingOffset & 0xffff_fff8 | bar
    return copy
  }
  /// An ACS capability advertising `implements`, of which the function
  /// accepts `accepts`.
  func acs(implements: UInt16, accepts: UInt16? = nil) -> SimFunction {
    var copy = self
    let at: UInt32 = copy.extendedTail == 0 ? 0x100 : copy.extendedTail + 0x10
    if copy.extendedTail != 0 { copy.words[Int(copy.extendedTail / 4)] |= at << 20 }
    copy.words[Int(at / 4)] = 0x0001_000d
    copy.words[Int(at / 4) + 1] = UInt32(implements)
    copy.extendedTail = at
    copy.acsAt = at
    copy.acsAccepts = accepts ?? implements
    return copy
  }
  /// Some other extended capability ahead of whatever follows.
  func extended(_ id: UInt32) -> SimFunction {
    var copy = self
    let at: UInt32 = copy.extendedTail == 0 ? 0x100 : copy.extendedTail + 0x10
    if copy.extendedTail != 0 { copy.words[Int(copy.extendedTail / 4)] |= at << 20 }
    copy.words[Int(at / 4)] = 0x0001_0000 | id
    copy.extendedTail = at
    return copy
  }
}

private struct SimMachine: PciEnumerationAccess {
  var functions: [UInt32: SimFunction] = [:]
  /// BAR writes made while the function still decoded memory or I/O.
  var barWritesWhileDecoding = 0
  var reads = 0

  static func key(_ segment: UInt16, _ bus: UInt32, _ device: UInt32, _ function: UInt32)
    -> UInt32
  {
    UInt32(segment) << 16 | bus << 8 | device << 3 | function
  }
  mutating func add(
    _ function: SimFunction, segment: UInt16 = 0, bus: UInt32, device: UInt32, function fn: UInt32 = 0
  ) {
    functions[Self.key(segment, bus, device, fn)] = function
  }
  mutating func read32(segment: UInt16, requester: UInt16, offset: UInt32) -> UInt32 {
    reads += 1
    guard let function = functions[UInt32(segment) << 16 | UInt32(requester)] else {
      return 0xffff_ffff
    }
    return function.words[Int(offset / 4)]
  }
  mutating func write32(segment: UInt16, requester: UInt16, offset: UInt32, value: UInt32) {
    // In place: a simulated function is not copied for each register write.
    if functions[UInt32(segment) << 16 | UInt32(requester)]?.write(offset, value) == true {
      barWritesWhileDecoding += 1
    }
  }
}

extension SimFunction {
  /// Returns whether this was a BAR write made while the function decoded.
  fileprivate mutating func write(_ offset: UInt32, _ value: UInt32) -> Bool {
    let header = (words[3] >> 16) & 0x7f
    let bars: UInt32 = header == 0 ? 6 : 2
    if offset == 4 {
      words[1] = words[1] & 0xffff_0000 | value & 0xffff
    } else if offset >= 0x10, offset < 0x10 + bars * 4 {
      let index = Int((offset - 0x10) / 4)
      let flags = words[4 + index] & (isUpperHalf(index) ? 0 : 0xf)
      words[4 + index] = value & barMask[index] & ~flags | flags
      return words[1] & 3 != 0
    } else if let acs = acsAt, offset == acs + 4 {
      let control = UInt16(value >> 16) & acsAccepts
      words[Int(offset / 4)] = words[Int(offset / 4)] & 0xffff | UInt32(control) << 16
    }
    return false
  }
  private func isUpperHalf(_ index: Int) -> Bool {
    var at = 0
    while at < index {
      let word = words[4 + at]
      if word & 1 == 0, (word >> 1) & 3 == 2 {
        if at + 1 == index { return true }
        at += 2
      } else {
        at += 1
      }
    }
    return false
  }
}

private struct NoTeardown: GroupTeardown {
  mutating func maskInterrupts(group: UInt64) -> Bool { true }
  mutating func revokeMaps(group: UInt64) -> Bool { true }
  mutating func retireDma(group: UInt64) -> Bool { true }
  mutating func reset(group: UInt64) -> Bool { true }
}

/// The identity owner: DeviceKit's canonical derivation under a device salt.
private func identities(_ seed: UInt8 = 7) -> ([UInt8]) -> StableDeviceID? {
  let salt = DeviceSalt([UInt8](repeating: seed, count: 32))!
  return { path in
    (try? deriveHardwareStableNodeID(busPath: path, salt: salt).get()).map {
      StableDeviceID(high: $0.high, low: $0.low)
    }
  }
}
private let allAcs: UInt16 = 0x1f
private func wire(_ number: UInt32) -> MachineWiredInterrupt {
  MachineWiredInterrupt(
    number: number, levelTriggered: true, activeLow: true, shared: true, wakeCapable: false)
}
private func pci(_ bus: UInt16, _ device: UInt16, _ function: UInt16 = 0, segment: UInt16 = 0)
  -> DeviceLocation
{
  .pci(segment: segment, requester: bus << 8 | device << 3 | function)
}
private func firmwareDevice(
  _ id: UInt64, parent: UInt64? = nil, _ path: String, memory: [DeviceRange] = [],
  interrupts: [MachineWiredInterrupt] = [], address: UInt64? = nil, kernelOwned: Bool = false,
  unusable: Bool = false, dmaGroup: UInt64? = nil, powerStates: UInt8 = 1, wake: Bool = false
) -> MachineFirmwareDevice {
  MachineFirmwareDevice(
    id: id, parent: parent, path: Array(path.utf8), identity: firmwareIdentity(Array(path.utf8)),
    memory: memory, interrupts: interrupts, powerStates: powerStates, wakeCapable: wake,
    address: address, kernelOwned: kernelOwned, unusable: unusable, dmaGroup: dmaGroup)
}

extension MachineInventory {
  fileprivate func device(_ location: DeviceLocation) -> HardwareDevice? {
    devices.first { $0.location == location }
  }
  fileprivate func wired(_ location: DeviceLocation) -> [MachineWiredInterrupt] {
    devices.firstIndex { $0.location == location }.map { interrupts[$0] } ?? []
  }
}

final class MachineInventoryTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  // MARK: Stable keys

  /// A device keeps its identifier when firmware renumbers the buses below
  /// the root, loses it when it moves to another slot, and another device
  /// salt gives a different one.
  func testStableKeyFollowsPositionNotBusNumbers() throws {
    func machine(secondary: UInt32, slot: UInt32) -> SimMachine {
      var sim = SimMachine()
      sim.add(
        SimFunction(device: 0x000c, classCode: 0x060400, header: 1).bridge(
          primary: 0, secondary: secondary, subordinate: secondary).express(4), bus: 0, device: 2)
      sim.add(SimFunction(device: 0x1041, classCode: 0x020000).express(0), bus: secondary, device: slot)
      return sim
    }
    func stable(_ sim: SimMachine, _ location: DeviceLocation, _ secret: UInt8 = 7)
      throws -> StableDeviceID
    {
      var sim = sim
      let inventory = try enumerateMachine(
        firmware: [], hosts: [MachinePciHost(segment: 0, firstBus: 0, lastBus: 255)], access: &sim, stableIdentity: identities(secret))
      return try XCTUnwrap(inventory.device(location)).stable
    }
    let first = try stable(machine(secondary: 1, slot: 0), pci(1, 0))
    XCTAssertEqual(first, try stable(machine(secondary: 9, slot: 0), pci(9, 0)))
    XCTAssertNotEqual(first, try stable(machine(secondary: 1, slot: 3), pci(1, 3)))
    XCTAssertNotEqual(
      first,
      try stable(machine(secondary: 1, slot: 0), pci(1, 0), 8))
  }

  // MARK: Function evidence

  func testProbeSizesBarsWithDecodeOffAndRestoresEveryRegister() {
    var sim = SimMachine()
    sim.add(
      SimFunction(device: 0x1050, classCode: 0x030000)
        .bar32(0, base: 0xfe00_0000, size: 0x1000)
        .ioBar(1)
        .bar64(2, base: 0x8_0000_0000, size: 0x1000_0000, prefetchable: true)
        .bar32(4, base: 0, size: 0x4000)  // firmware left it unassigned
        .subsystem(0x1100_1af4).pin(2).power(d1: true, pme: 0x10).express(0),
      bus: 0, device: 3)
    let before = sim.functions[SimMachine.key(0, 0, 3, 0)]!.words
    let function = PciFunction(
      bus: 0, device: 3, functionNumber: 0, identity: before[0], classRevision: before[2],
      parent: -1)
    let evidence = probePciFunction(function, segment: 0, access: &sim)
    XCTAssertEqual(
      evidence.bars,
      [
        PciMemoryBar(
          index: 0, range: DeviceRange(base: 0xfe00_0000, length: 0x1000), prefetchable: false),
        PciMemoryBar(
          index: 2, range: DeviceRange(base: 0x8_0000_0000, length: 0x1000_0000),
          prefetchable: true),
      ])
    XCTAssertEqual(sim.barWritesWhileDecoding, 0)
    XCTAssertEqual(sim.functions[SimMachine.key(0, 0, 3, 0)]!.words, before)
    XCTAssertEqual(evidence.subsystem, 0x1100_1af4)
    XCTAssertEqual(evidence.interruptPin, 2)
    XCTAssertEqual(evidence.portType, .endpoint)
    XCTAssertFalse(evidence.isBridge)
    XCTAssertTrue(evidence.wakeCapable)
    XCTAssertNotEqual(evidence.powerStates & DevicePowerState.d1.bit, 0)
    XCTAssertEqual(evidence.powerStates & DevicePowerState.d2.bit, 0)
    XCTAssertNotEqual(evidence.powerStates & DevicePowerState.d3hot.bit, 0)
    XCTAssertEqual(evidence.powerFacts?.capability, 0x40)
    XCTAssertEqual(evidence.powerFacts?.version, 3)
    XCTAssertEqual(evidence.powerFacts?.pmeSupport, 0x10)
    XCTAssertNil(evidence.acsCapability)
  }

  func testProbeFailsMalformedPowerCapabilityEvidenceClosed() {
    var sim = SimMachine()
    sim.add(
      SimFunction(device: 0x1040, classCode: 0x020000).power(d1: true, pme: 0x10),
      bus: 0, device: 4)
    let key = SimMachine.key(0, 0, 4, 0)
    sim.functions[key]?.words[0x40 / 4] = 0x0000_4001
    let words = sim.functions[key]!.words
    let evidence = probePciFunction(
      PciFunction(bus: 0, device: 4, functionNumber: 0, identity: words[0], classRevision: words[2], parent: -1),
      segment: 0, access: &sim)
    XCTAssertNil(evidence.powerFacts)
    XCTAssertEqual(evidence.powerStates, DevicePowerState.d0.bit)
    XCTAssertFalse(evidence.wakeCapable)
  }

  /// ACS is switched on and the evidence is what the function kept, not what
  /// was written: a port that refuses a control it advertises does not
  /// isolate.
  func testProbeEnablesAcsAndReportsWhatHardwareAccepted() {
    var sim = SimMachine()
    let port = SimFunction(device: 0x000c, classCode: 0x060400, header: 1)
      .bridge(primary: 0, secondary: 1, subordinate: 1).express(4)
    sim.add(port.extended(0x000b).acs(implements: allAcs), bus: 0, device: 1)
    sim.add(port.acs(implements: allAcs, accepts: 0x03), bus: 0, device: 2)
    func probe(_ device: UInt32) -> PciFunctionEvidence {
      let words = sim.functions[SimMachine.key(0, 0, device, 0)]!.words
      return probePciFunction(
        PciFunction(
          bus: 0, device: device, functionNumber: 0, identity: words[0], classRevision: words[2],
          parent: -1), segment: 0, access: &sim)
    }
    let good = probe(1)
    XCTAssertEqual(good.portType, .rootPort)
    XCTAssertEqual(good.secondaryBus, 1)
    XCTAssertTrue(good.acsEnforces(PciAcs.port))
    let refusing = probe(2)
    XCTAssertNotNil(refusing.acsCapability)
    XCTAssertFalse(refusing.acsEnforces(PciAcs.port))
  }

  /// Enumeration records where the capabilities a driver may never write
  /// are, and a chain it cannot parse yields no evidence and no read beyond
  /// the function's configuration space.
  func testProbeRecordsSecurityCapabilitiesAndRefusesAnUnparsableChain() {
    var sim = SimMachine()
    let endpoint = SimFunction(device: 0x1041, classCode: 0x020000).express(0)
    sim.add(endpoint.extended(0x000f).acs(implements: allAcs).extended(0x001b), bus: 1, device: 0)
    var last = endpoint.extended(0x000b)
    last.words[0x100 / 4] |= 0xffc << 20
    last.words[0xffc / 4] = 0x0001_000d
    sim.add(last, bus: 1, device: 1)
    func probe(_ device: UInt32) -> PciFunctionEvidence {
      let words = sim.functions[SimMachine.key(0, 1, device, 0)]!.words
      return probePciFunction(
        PciFunction(
          bus: 1, device: device, functionNumber: 0, identity: words[0], classRevision: words[2],
          parent: -1), segment: 0, access: &sim)
    }
    let good = probe(0)
    XCTAssertEqual(good.securityCapabilities?.map(\.kind), [.ats, .acs, .pasid])
    XCTAssertEqual(good.securityCapabilities?.map(\.offset), [0x100, 0x110, 0x120])
    XCTAssertNotNil(good.acsCapability)
    XCTAssertEqual(good.svaFacts?.ats?.invalidateQueueDepth, 32)
    XCTAssertNil(good.svaFacts?.pri)
    XCTAssertEqual(good.svaFacts?.pasid?.maximumWidthBits, 0)
    XCTAssertNil(good.svaDiscoveryRejection)
    let bad = probe(1)
    XCTAssertNil(bad.securityCapabilities)
    XCTAssertNil(bad.acsCapability)
    XCTAssertNil(bad.svaFacts)
    XCTAssertEqual(bad.svaDiscoveryRejection, .malformedExtendedCapabilityList)
    XCTAssertFalse(bad.acsEnforces(PciAcs.function))
  }

  /// A parsable chain with malformed SVA register evidence keeps its exact
  /// failure beside the protected-capability locations instead of being
  /// folded into chain absence.
  func testProbeCarriesMalformedSvaRegisterFailureExactly() {
    var sim = SimMachine()
    var function = SimFunction(device: 0x1041, classCode: 0x020000).express(0).extended(0x000f)
    function.words[0x104 / 4] = 0x40
    sim.add(function, bus: 2, device: 0)
    let words = sim.functions[SimMachine.key(0, 2, 0, 0)]!.words
    let evidence = probePciFunction(
      PciFunction(
        bus: 2, device: 0, functionNumber: 0, identity: words[0], classRevision: words[2],
        parent: -1), segment: 0, access: &sim)
    XCTAssertEqual(evidence.securityCapabilities?.map(\.kind), [.ats])
    XCTAssertNil(evidence.svaFacts)
    XCTAssertEqual(evidence.svaDiscoveryRejection, .malformedAtsCapability)
  }

  /// The long-lived inventory carries exact SVA evidence by hardware
  /// location; a transient probe is not enough for composition after boot.
  func testInventoryCarriesSvaFactsAndRejectionsByLocation() throws {
    var sim = SimMachine()
    var malformed = endpoint().extended(0x000f)
    malformed.words[0x104 / 4] = 0x40
    sim.add(malformed, bus: 0, device: 0)
    sim.add(endpoint().extended(0x000f), bus: 0, device: 1)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertNil(inventory.pciSvaFacts[pci(0, 0)])
    XCTAssertEqual(inventory.pciSvaDiscoveryRejections[pci(0, 0)], .malformedAtsCapability)
    XCTAssertEqual(inventory.pciSvaFacts[pci(0, 1)]?.ats?.invalidateQueueDepth, 32)
    XCTAssertNil(inventory.pciSvaDiscoveryRejections[pci(0, 1)])
  }

  /// Enumeration and the long-lived inventory carry exact SR-IOV control,
  /// geometry and malformed-register evidence by hardware location.
  func testInventoryCarriesSriovFactsAndRejectionsByLocation() throws {
    func sriov(_ malformed: Bool = false) -> SimFunction {
      var function = endpoint().extended(0x0010)
      function.words[0x104 / 4] = 0x2
      function.words[0x108 / 4] = malformed ? 0x20 : 0x10
      function.words[0x10c / 4] = 4 | 4 << 16
      function.words[0x110 / 4] = 0
      function.words[0x114 / 4] = 0x10 | 2 << 16
      function.words[0x118 / 4] = 0x1042 << 16
      function.words[0x11c / 4] = 0x11
      function.words[0x120 / 4] = 0
      return function
    }
    var sim = SimMachine()
    sim.add(sriov(true), bus: 0, device: 0)
    sim.add(sriov(), bus: 0, device: 1)

    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertNil(inventory.pciSriovFacts[pci(0, 0)])
    XCTAssertEqual(
      inventory.pciSriovDiscoveryRejections[pci(0, 0)], .malformedSriovCapability)
    let facts = inventory.pciSriovFacts[pci(0, 1)]?.capability
    XCTAssertEqual(facts?.initialVFs, 4)
    XCTAssertEqual(facts?.totalVFs, 4)
    XCTAssertEqual(facts?.firstVFOffset, 0x10)
    XCTAssertEqual(facts?.vfStride, 2)
    XCTAssertEqual(facts?.vfDeviceID, 0x1042)
    XCTAssertEqual(facts?.supportedPageSizes, 0x11)
    XCTAssertNil(inventory.pciSriovDiscoveryRejections[pci(0, 1)])

    let words = sim.functions[SimMachine.key(0, 0, 1, 0)]!.words
    let evidence = probePciFunction(
      PciFunction(
        bus: 0, device: 1, functionNumber: 0, identity: words[0], classRevision: words[2],
        parent: -1), segment: 0, access: &sim)
    XCTAssertEqual(evidence.securityCapabilities?.map(\.kind), [.sriov])
    XCTAssertEqual(evidence.securityCapabilities?[0].protectedBytes.length, 0x40)
    XCTAssertEqual(evidence.sriovFacts?.capability?.vfDeviceID, 0x1042)
  }

  /// Enumeration and the long-lived inventory carry exact L1 PM Substates
  /// support, timing and dynamic control evidence by hardware location.
  func testInventoryCarriesL1SubstateFactsAndRejectionsByLocation() throws {
    func l1Substate(_ malformed: Bool = false) -> SimFunction {
      var function = endpoint().extended(0x001e)
      function.words[0x104 / 4] = malformed ? 1 << 5 : 0x1f | 17 << 8 | 2 << 16 | 3 << 19
      function.words[0x108 / 4] = 0xc | 20 << 8 | 138 << 16 | 2 << 29
      function.words[0x10c / 4] = 2 | 1 << 3
      return function
    }
    var sim = SimMachine()
    sim.add(l1Substate(true), bus: 0, device: 0)
    sim.add(l1Substate(), bus: 0, device: 1)

    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertNil(inventory.pciL1SubstateFacts[pci(0, 0)])
    XCTAssertEqual(
      inventory.pciL1SubstateDiscoveryRejections[pci(0, 0)], .malformedL1SubstateCapability)
    let facts = inventory.pciL1SubstateFacts[pci(0, 1)]?.capability
    XCTAssertEqual(facts?.portCommonModeRestoreMicroseconds, 17)
    XCTAssertEqual(facts?.portPowerOnScale, 2)
    XCTAssertEqual(facts?.portPowerOnValue, 3)
    XCTAssertEqual(facts?.ltrThresholdValue, 138)
    XCTAssertEqual(facts?.ltrThresholdScale, 2)
    XCTAssertEqual(facts?.programmedPowerOnValue, 1)
    XCTAssertEqual(inventory.pciL1SubstateFacts[pci(0, 1)]?.timingCapability?.powerOnMicroseconds, 300)
    XCTAssertNil(inventory.pciL1SubstateDiscoveryRejections[pci(0, 1)])

    let words = sim.functions[SimMachine.key(0, 0, 1, 0)]!.words
    let evidence = probePciFunction(
      PciFunction(
        bus: 0, device: 1, functionNumber: 0, identity: words[0], classRevision: words[2],
        parent: -1), segment: 0, access: &sim)
    XCTAssertEqual(evidence.securityCapabilities?.map(\.kind), [.l1Substate])
    XCTAssertEqual(evidence.securityCapabilities?[0].protectedBytes.length, 0x10)
    XCTAssertEqual(evidence.l1SubstateFacts?.capability?.programmedCommonModeRestoreMicroseconds, 20)
  }

  /// Enumeration and the long-lived inventory carry exact Resizable BAR
  /// supported-size/current-size evidence by hardware location, including
  /// the variable-length write-filter protection implied by the entry count.
  func testInventoryCarriesResizableBarFactsAndRejectionsByLocation() throws {
    func rebar(_ malformed: Bool = false) -> SimFunction {
      var function = endpoint().extended(0x0015)
      function.words[0x104 / 4] = (malformed ? 0x21 : 0x29) << 4
      function.words[0x108 / 4] = 2 | 2 << 5 | 3 << 8
      function.words[0x10c / 4] = 0x11 << 4
      function.words[0x110 / 4] = 5 | 4 << 8
      function.words[0x100 / 4] |= 0x120 << 20
      function.words[0x120 / 4] = 0x0001_0024
      function.words[0x124 / 4] = 0x11 << 4
      function.words[0x128 / 4] = 4 | 1 << 5 | 4 << 8
      return function
    }
    var sim = SimMachine()
    sim.add(rebar(true), bus: 0, device: 0)
    sim.add(rebar(), bus: 0, device: 1)
    var withoutExtendedSpace = SimFunction(device: 0x1042, classCode: 0x020000).express(9)
    withoutExtendedSpace.words[0x100 / 4] = 0xffff_ffff
    sim.add(withoutExtendedSpace, bus: 0, device: 2)
    sim.add(SimFunction(device: 0x1043, classCode: 0x020000), bus: 0, device: 3)

    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertNil(inventory.pciResizableBarFacts[pci(0, 0)])
    XCTAssertEqual(
      inventory.pciResizableBarDiscoveryRejections[pci(0, 0)],
      .malformedResizableBarCapability)
    let facts = inventory.pciResizableBarFacts[pci(0, 1)]?.capability
    XCTAssertEqual(facts?.offset, 0x100)
    XCTAssertEqual(facts?.entries.count, 2)
    XCTAssertEqual(facts?.entries[ordinal: 0]?.barIndex, 2)
    XCTAssertEqual(facts?.entries[ordinal: 0]?.supportedSizes, 0x29)
    XCTAssertEqual(facts?.entries[ordinal: 0]?.currentSizeEncoding, 3)
    XCTAssertEqual(facts?.entries[ordinal: 1]?.barIndex, 5)
    XCTAssertEqual(facts?.entries[ordinal: 1]?.currentSizeEncoding, 4)
    XCTAssertNil(inventory.pciResizableBarDiscoveryRejections[pci(0, 1)])
    XCTAssertEqual(
      inventory.pciResizableBarFacts[pci(0, 1)]?.vfCapability?.entries.entry(forBar: 4)?
        .controlOffset, 0x128)
    XCTAssertEqual(
      inventory.pciResizableBarFacts[pci(0, 1)]?.vfCapability?.virtualFunctions, true)
    XCTAssertNil(inventory.pciResizableBarFacts[pci(0, 2)]?.capability)
    XCTAssertNotNil(inventory.pciResizableBarFacts[pci(0, 2)])
    // Exact absence is not a missing row on either a PCIe function without
    // extended space or a conventional function. Every extended-capability
    // consumer can distinguish that absence from malformed evidence without
    // redoing enumeration.
    for location in [pci(0, 2), pci(0, 3)] {
      XCTAssertNotNil(inventory.pciSvaFacts[location])
      XCTAssertNotNil(inventory.pciSriovFacts[location])
      XCTAssertNotNil(inventory.pciResizableBarFacts[location])
      XCTAssertNotNil(inventory.pciL1SubstateFacts[location])
      XCTAssertNil(inventory.pciSvaDiscoveryRejections[location])
      XCTAssertNil(inventory.pciSriovDiscoveryRejections[location])
      XCTAssertNil(inventory.pciResizableBarDiscoveryRejections[location])
      XCTAssertNil(inventory.pciL1SubstateDiscoveryRejections[location])
    }

    let words = sim.functions[SimMachine.key(0, 0, 1, 0)]!.words
    let evidence = probePciFunction(
      PciFunction(
        bus: 0, device: 1, functionNumber: 0, identity: words[0], classRevision: words[2],
        parent: -1), segment: 0, access: &sim)
    XCTAssertEqual(
      evidence.securityCapabilities?.map(\.kind), [.resizableBar, .vfResizableBar])
    XCTAssertEqual(evidence.securityCapabilities?[0].protectedBytes.length, 20)
    XCTAssertEqual(evidence.securityCapabilities?[1].protectedBytes.length, 12)
    XCTAssertEqual(
      evidence.resizableBarFacts?.capability?.entries.entry(forBar: 5)?.controlOffset, 0x110)
  }

  /// The long-lived inventory carries exact AER capability locations and
  /// malformed-register ownership by hardware location. Error service must
  /// not rediscover a mutable extended-capability chain at interrupt time.
  func testInventoryCarriesAdvancedErrorFactsAndRejectionsByLocation() throws {
    var sim = SimMachine()
    var malformed = endpoint().extended(0x0001)
    malformed.words[0x114 / 4] = 1 << 2
    sim.add(malformed, bus: 0, device: 0)
    sim.add(endpoint().extended(0x0001), bus: 0, device: 1)
    sim.add(endpoint(), bus: 0, device: 2)
    let rootPort = SimFunction(device: 0x000c, classCode: 0x060400, header: 1)
      .bridge(primary: 0, secondary: 1, subordinate: 1).express(4).extended(0x0001)
    sim.add(rootPort, bus: 0, device: 3)
    var collector = SimFunction(device: 0x000e, classCode: 0x080700).express(10)
      .extended(0x0007).extended(0x0001)
    collector.words[0x100 / 4] =
      (collector.words[0x100 / 4] & ~(UInt32(0xf) << 16)) | (UInt32(2) << 16)
    collector.words[0x104 / 4] = 1 << 5
    collector.words[0x108 / 4] = 0xff00
    sim.add(collector, bus: 0, device: 4)
    var withoutExtendedSpace = SimFunction(device: 0x1042, classCode: 0x020000).express(9)
    withoutExtendedSpace.words[0x100 / 4] = 0xffff_ffff
    sim.add(withoutExtendedSpace, bus: 0, device: 5)
    sim.add(SimFunction(device: 0x1043, classCode: 0x020000), bus: 0, device: 6)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertNil(inventory.pciAdvancedErrorFacts[pci(0, 0)])
    XCTAssertEqual(
      inventory.pciAdvancedErrorDiscoveryRejections[pci(0, 0)],
      .malformedAdvancedErrorCapability)
    XCTAssertEqual(
      inventory.pciAdvancedErrorFacts[pci(0, 1)]?.capability?.offset, 0x100)
    XCTAssertNil(inventory.pciAdvancedErrorDiscoveryRejections[pci(0, 1)])
    XCTAssertNil(inventory.pciAdvancedErrorFacts[pci(0, 2)]?.capability)
    XCTAssertNotNil(inventory.pciAdvancedErrorFacts[pci(0, 2)])
    XCTAssertEqual(
      inventory.pciAdvancedErrorFacts[pci(0, 3)]?.capability?.rootErrorRegisters, true)
    XCTAssertEqual(
      inventory.pciAdvancedErrorFacts[pci(0, 4)]?.capability?.rootErrorRegisters, true)
    XCTAssertNil(inventory.pciAdvancedErrorDiscoveryRejections[pci(0, 4)])
    XCTAssertNil(inventory.pciAdvancedErrorFacts[pci(0, 5)]?.capability)
    XCTAssertNotNil(inventory.pciAdvancedErrorFacts[pci(0, 5)])
    XCTAssertNil(inventory.pciAdvancedErrorFacts[pci(0, 6)]?.capability)
    XCTAssertNotNil(inventory.pciAdvancedErrorFacts[pci(0, 6)])
    XCTAssertNil(inventory.pciAdvancedErrorDiscoveryRejections[pci(0, 5)])
    XCTAssertNil(inventory.pciAdvancedErrorDiscoveryRejections[pci(0, 6)])
    let association = inventory.pciRootComplexEventCollectorAssociations[pci(0, 4)]
    XCTAssertEqual(association?.capabilityOffset, 0x100)
    XCTAssertEqual(association?.sameBusDeviceBitmap, 1 << 5)
    XCTAssertEqual(association?.associatedBuses, .sameBusOnly)
    XCTAssertEqual(
      association?.includes(collectorRequester: 0x20, candidateRequester: 0x28), true)
    XCTAssertNil(inventory.pciRootComplexEventCollectorAssociationRejections[pci(0, 4)])
  }

  /// Hot-plug slot facts are evidence of the enumerating probe, indexed at
  /// the port they belong to; endpoints below the slot have no entry of
  /// their own and composition never rescans the capability list.
  func testInventoryCarriesHotPlugSlotFactsByPortLocation() throws {
    var sim = SimMachine()
    var port = SimFunction(device: 0x000c, classCode: 0x060400, header: 1)
      .bridge(primary: 0, secondary: 1, subordinate: 1).express(4)
    port.words[0x40 / 4] |= 0x100 << 16
    port.words[0x4c / 4] = 1 << 20
    port.words[0x54 / 4] = 0x40 | 0x01 | 0x02 | 0x08 | 0x10 | 1 << 18 | 7 << 19
    sim.add(port, bus: 0, device: 5)
    sim.add(endpoint(), bus: 1, device: 0)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertEqual(
      inventory.pciHotPlugSlotFacts,
      [
        pci(0, 5): PciHotPlugSlotFacts(
          express: 0x40, attentionButton: true, powerController: true,
          attentionIndicator: true, powerIndicator: true, noCommandCompleted: true,
          linkActiveReporting: true, physicalSlot: 7)
      ])
  }

  /// Slot-shaped register evidence does not make an endpoint, upstream port
  /// or non-hot-plug port into a hot-plug controller.
  func testProbeAdmitsOnlyRootAndDownstreamHotPlugCapableSlots() {
    func probe(_ type: UInt32, slotBits: UInt32) -> PciHotPlugSlotFacts? {
      var sim = SimMachine()
      var function = SimFunction(device: 0x000c, classCode: 0x060400, header: 1)
        .bridge(primary: 0, secondary: 1, subordinate: 1).express(type)
      function.words[0x40 / 4] |= 0x100 << 16
      function.words[0x54 / 4] = slotBits | 7 << 19
      sim.add(function, bus: 0, device: 6)
      let words = sim.functions[SimMachine.key(0, 0, 6, 0)]!.words
      return probePciFunction(
        PciFunction(
          bus: 0, device: 6, functionNumber: 0, identity: words[0], classRevision: words[2],
          parent: -1), segment: 0, access: &sim).hotplugSlotFacts
    }
    XCTAssertEqual(
      [
        probe(0, slotBits: 0x40) != nil, probe(5, slotBits: 0x40) != nil,
        probe(4, slotBits: 0) != nil, probe(6, slotBits: 0x40) != nil,
      ],
      [false, false, false, true])
  }

  /// Enumeration keeps the exact capability offset, bus-state mask, version
  /// and wake evidence the power endpoint needs, so control composition does
  /// not rescan a capability list the device may later mutate.
  func testInventoryPublishesValidatedPciPowerFacts() throws {
    var sim = SimMachine()
    sim.add(
      SimFunction(device: 0x1043, classCode: 0x020000).power(d1: true, pme: 0x10).express(0),
      bus: 0, device: 3)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertEqual(
      inventory.pciPowerFacts[pci(0, 3)],
      PciPowerFacts(
        capability: 0x40,
        busSupported: DevicePowerState.d0.bit | DevicePowerState.d1.bit
          | DevicePowerState.d3hot.bit,
        version: 3, pmeSupport: 0x10))
  }

  /// A valid capability chain without PCI power management is exact evidence
  /// too: the function supports D0 rather than being confused with malformed
  /// power evidence.
  func testInventoryPublishesAbsentPciPowerCapabilityExactly() throws {
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 2)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertEqual(
      inventory.pciPowerFacts[pci(0, 2)],
      PciPowerFacts(
        capability: 0, busSupported: DevicePowerState.d0.bit, version: 0, pmeSupport: 0))
  }

  /// A looping capability chain leaves the function enumerated but gives its
  /// location no power facts: composition fails power access closed instead
  /// of guessing register rules.
  func testInventoryOmitsMalformedPciPowerFacts() throws {
    var sim = SimMachine()
    var function = SimFunction(device: 0x1040, classCode: 0x020000).power(d1: true, pme: 0x10)
    function.words[0x40 / 4] = 0x0000_4001
    sim.add(function, bus: 0, device: 4)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertNil(inventory.pciPowerFacts[pci(0, 4)])
  }

  /// The probe keeps the exact function-level reset capability offsets it
  /// decoded; topology cannot yet prove the bus bit in a per-function probe.
  func testProbeCarriesFunctionResetCapabilityRoutes() {
    var sim = SimMachine()
    var function = endpoint()
    function.words[0x40 / 4] |= 0x50 << 8
    function.words[0x44 / 4] = 1 << 28
    function.words[0x50 / 4] = 0x13 | 3 << 24
    sim.add(function, bus: 0, device: 7)
    let words = sim.functions[SimMachine.key(0, 0, 7, 0)]!.words
    let evidence = probePciFunction(
      PciFunction(
        bus: 0, device: 7, functionNumber: 0, identity: words[0], classRevision: words[2],
        parent: -1), segment: 0, access: &sim)
    XCTAssertEqual(
      evidence.resetRoutes, PciResetRoutes(express: 0x40, advanced: 0x50, exclusiveBus: false))
  }

  /// A bus reset is admissible when every function below the parent bridge
  /// belongs to the requesting function's isolation group, even when the
  /// function has no function-level reset capability at all.
  func testInventoryPublishesExclusiveBusResetRoute() throws {
    var sim = SimMachine()
    sim.add(rootPort(1, acs: true), bus: 0, device: 5)
    sim.add(endpoint(), bus: 1, device: 0)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertEqual(
      inventory.pciResetRoutes,
      [pci(1, 0): PciResetRoutes(express: 0, advanced: 0, exclusiveBus: true)])
  }

  /// Two isolated functions on one secondary bus cannot use that bus reset:
  /// resetting one would reset a function owned by another group. Their own
  /// function-level routes remain available exactly.
  func testInventoryRefusesBusResetSharedAcrossIsolationGroups() throws {
    var sim = SimMachine()
    var first = endpoint().multifunction.acs(implements: allAcs)
    var second = endpoint(0x1042).acs(implements: allAcs)
    first.words[0x44 / 4] = 1 << 28
    second.words[0x44 / 4] = 1 << 28
    sim.add(rootPort(1, acs: true), bus: 0, device: 5)
    sim.add(first, bus: 1, device: 0)
    sim.add(second, bus: 1, device: 0, function: 1)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertEqual(
      inventory.pciResetRoutes,
      [
        pci(1, 0): PciResetRoutes(express: 0x40, advanced: 0, exclusiveBus: false),
        pci(1, 0, 1): PciResetRoutes(express: 0x40, advanced: 0, exclusiveBus: false),
      ])
  }

  /// MSI-X geometry is long-lived enumeration evidence: exact capability,
  /// table size and BAR placement are published at the function's location.
  func testInventoryPublishesMsiXFactsByLocation() throws {
    var sim = SimMachine()
    sim.add(
      endpoint().bar32(0, base: 0x1000_0000, size: 0x1000).msix(
        entries: 8, tableOffset: 0x100, pendingOffset: 0x200),
      bus: 0, device: 8)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertEqual(
      inventory.pciMessageSignaledInterrupts[pci(0, 8)],
      MessageSignaledInterruptInventory(
        msi: nil,
        msix: MsiXCapability(
          offset: 0x50, tableSize: 8,
          table: MsiXBarStructure(barIndex: 0, offset: 0x100, bytes: 128),
          pendingBits: MsiXBarStructure(barIndex: 0, offset: 0x200, bytes: 8))))
    XCTAssertNil(inventory.pciMessageSignaledInterruptRejections[pci(0, 8)])
  }

  /// MSI geometry keeps its exact multiple-message capability, width and
  /// mask/pending register placement from the same enumeration transaction.
  func testInventoryPublishesMsiFactsByLocation() throws {
    var sim = SimMachine()
    sim.add(endpoint().msi(exponent: 2, wide: true, masking: true), bus: 0, device: 9)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertEqual(
      inventory.pciMessageSignaledInterrupts[pci(0, 9)],
      MessageSignaledInterruptInventory(
        msi: MsiCapability(
          offset: 0x50, capableVectorCount: 4, uses64BitAddress: true,
          perVectorMasking: true, maskOffset: 0x60, pendingOffset: 0x64),
        msix: nil))
    XCTAssertNil(inventory.pciMessageSignaledInterruptRejections[pci(0, 9)])
  }

  /// A valid function with neither message-signaled capability is exact
  /// negative evidence, not an absent dictionary entry.
  func testInventoryPublishesEmptyMessageInterruptInventoryExactly() throws {
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 11)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertEqual(
      inventory.pciMessageSignaledInterrupts[pci(0, 11)],
      MessageSignaledInterruptInventory(msi: nil, msix: nil))
    XCTAssertNil(inventory.pciMessageSignaledInterruptRejections[pci(0, 11)])
  }

  /// Duplicate MSI evidence is not ambiguously usable: the exact rejection is
  /// retained and no interrupt geometry is published for later allocation.
  func testInventoryPublishesMessageInterruptRejectionExactly() throws {
    var sim = SimMachine()
    sim.add(endpoint().msi().msi(), bus: 0, device: 10)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    XCTAssertNil(inventory.pciMessageSignaledInterrupts[pci(0, 10)])
    XCTAssertEqual(
      inventory.pciMessageSignaledInterruptRejections[pci(0, 10)], .duplicateMsiCapability)
  }

  // MARK: Groups

  private func host(_ firmware: UInt64? = nil, windows: [MachinePciWindow] = []) -> MachinePciHost {
    MachinePciHost(segment: 0, firstBus: 0, lastBus: 255, firmware: firmware, windows: windows)
  }
  private func rootPort(_ secondary: UInt32, last: UInt32? = nil, acs: Bool) -> SimFunction {
    let port = SimFunction(device: 0x000c, classCode: 0x060400, header: 1)
      .bridge(primary: 0, secondary: secondary, subordinate: last ?? secondary).express(4)
    return acs ? port.acs(implements: allAcs) : port
  }
  private func endpoint(_ device: UInt32 = 0x1041) -> SimFunction {
    SimFunction(device: device, classCode: 0x020000).express(0)
  }

  /// One validated device-tree PCI host and the immutable tree it came from.
  /// Keeping the blob alive mirrors enumeration, whose evidence points into
  /// the boot tree rather than copying it.
  private func deviceTreeHost(
    iommuRows: [UInt8]? = interruptCellsBE(0, 31, 0x8000, 0x1_0000),
    ranges: [UInt8] = interruptCellsBE(
      0x0200_0000, 0, 0x1000_0000, 0, 0x1000_0000, 0, 0x2eff_0000),
    domain: UInt32? = nil, firstBus: UInt32 = 0, lastBus: UInt32 = 255,
    secondUnit: Bool = false
  ) throws -> (blob: InterruptBlob, host: MachinePciHost) {
    var tree = InterruptTree()
    tree.root()
    tree.begin("iommu@fd800000")
    tree.prop("compatible", Array("arm,smmu-v3\0".utf8))
    tree.prop("phandle", interruptCellsBE(31))
    tree.prop("#iommu-cells", interruptCellsBE(1))
    tree.end()
    if secondUnit {
      tree.begin("iommu@fd810000")
      tree.prop("compatible", Array("arm,smmu-v3\0".utf8))
      tree.prop("phandle", interruptCellsBE(32))
      tree.prop("#iommu-cells", interruptCellsBE(1))
      tree.end()
    }
    tree.begin("pcie@10000000")
    tree.prop("compatible", Array("pci-host-ecam-generic\0".utf8))
    tree.prop("device_type", Array("pci\0".utf8))
    tree.prop("#address-cells", interruptCellsBE(3))
    tree.prop("#size-cells", interruptCellsBE(2))
    tree.prop("bus-range", interruptCellsBE(firstBus, lastBus))
    if let domain { tree.prop("linux,pci-domain", interruptCellsBE(domain)) }
    tree.prop("ranges", ranges)
    if let iommuRows { tree.prop("iommu-map", iommuRows) }
    tree.end()
    tree.end()
    let blob = tree.blob()
    let nodes = try XCTUnwrap(firmwarePlatformNodes(blob))
    let iommus = try XCTUnwrap(FirmwareIommuSet(blob))
    let node = try XCTUnwrap(nodes.first { $0.isPciBus })
    let host = try XCTUnwrap(MachinePciHost(deviceTree: node, source: blob, iommus: iommus))
    return (blob, host)
  }

  func testDeviceTreePciHostCarriesSegmentBusesWindowsAndIommuEvidence() throws {
    let ranges = interruptCellsBE(
      0x0100_0000, 0, 0, 0, 0, 0, 0x1000)
      + interruptCellsBE(0x0200_0000, 0, 0x1000_0000, 0, 0x4000_0000, 0, 0x2000_0000)
    let (blob, host) = try deviceTreeHost(
      ranges: ranges, domain: 3, firstBus: 1, lastBus: 0x3f)
    _ = blob
    XCTAssertEqual(host.segment, 3)
    XCTAssertEqual(host.firstBus, 1)
    XCTAssertEqual(host.lastBus, 0x3f)
    XCTAssertEqual(host.windows.count, 1)
    XCTAssertEqual(host.windows.first?.bus, DeviceRange(base: 0x1000_0000, length: 0x2000_0000))
    XCTAssertEqual(host.windows.first?.translation, 0x3000_0000)
    guard case .map(let nexus) = host.iommu else { return XCTFail("host lost its iommu-map") }
    XCTAssertEqual(
      nexus.translation(for: 0x10),
      .stream(phandle: 31, controllerNode: nexus.rows.first?.controllerNode ?? 0, streamId: 0x8010))
  }

  func testDeviceTreeHostWithoutIommuMapStatesNoCoverage() throws {
    let (_, host) = try deviceTreeHost(iommuRows: nil)
    XCTAssertEqual(host.iommu, .none)
  }

  /// Two requesters firmware deliberately delivers as one stream cannot be
  /// isolated from each other, however their ACS evidence looks. A requester
  /// the map does not cover cannot have a slot at all.
  func testDeviceTreeIommuStreamsJoinGroupsAndUncoveredRequestersFailClosed() throws {
    let rows = interruptCellsBE(0, 31, 0x8000, 0x10)
      + interruptCellsBE(0x10, 31, 0x8000, 0x10)
    let (_, host) = try deviceTreeHost(iommuRows: rows)
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    sim.add(endpoint(), bus: 0, device: 1)
    sim.add(endpoint(), bus: 0, device: 2)
    sim.add(endpoint(), bus: 0, device: 4)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let first = try XCTUnwrap(inventory.device(pci(0, 0)))
    let distinct = try XCTUnwrap(inventory.device(pci(0, 1)))
    let shared = try XCTUnwrap(inventory.device(pci(0, 2)))
    let uncovered = try XCTUnwrap(inventory.device(pci(0, 4)))
    XCTAssertNotNil(first.group)
    XCTAssertEqual(first.group, shared.group)
    XCTAssertNotEqual(first.group, distinct.group)
    XCTAssertNotNil(distinct.group)
    XCTAssertNil(uncovered.group)
    guard case .map(let nexus) = host.iommu else { return XCTFail("host lost its iommu-map") }
    let controller = try XCTUnwrap(nexus.rows.first?.controllerNode)
    XCTAssertEqual(
      inventory.iommuTranslations[pci(0, 0)],
      .deviceTreeStream(controllerNode: controller, streamId: 0x8000))
    XCTAssertNil(inventory.iommuTranslations[pci(0, 4)])
  }

  /// A stream number is scoped to its translation unit: identical numbers
  /// produced by two units are distinct isolation identities, never aliases.
  func testSameStreamNumberAtDifferentUnitsDoesNotJoinGroups() throws {
    let rows = interruptCellsBE(0, 31, 0x8000, 1)
      + interruptCellsBE(8, 32, 0x8000, 1)
    let (_, host) = try deviceTreeHost(iommuRows: rows, secondUnit: true)
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    sim.add(endpoint(), bus: 0, device: 1)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let first = try XCTUnwrap(inventory.device(pci(0, 0)))
    let second = try XCTUnwrap(inventory.device(pci(0, 1)))
    XCTAssertNotNil(first.group)
    XCTAssertNotNil(second.group)
    XCTAssertNotEqual(first.group, second.group)
  }

  /// Hardware grouping and firmware coverage are inseparable too: if one
  /// function of a multi-function device is outside the iommu-map, the whole
  /// hardware group is uncovered rather than the covered half receiving a
  /// slot it could use to reach the uncovered function's traffic.
  func testOneUncoveredMemberUncoversItsWholeInseparableGroup() throws {
    let rows = interruptCellsBE(0, 31, 0x8000, 1)
    let (_, host) = try deviceTreeHost(iommuRows: rows)
    var sim = SimMachine()
    sim.add(endpoint().multifunction, bus: 0, device: 0, function: 0)
    sim.add(endpoint(), bus: 0, device: 0, function: 1)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0, 0))).group)
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0, 1))).group)
  }

  func testMalformedDeviceTreeIommuMapRefusesEveryFunctionBehindTheHost() throws {
    // Twelve bytes are not a whole four-cell iommu-map row.
    let (_, host) = try deviceTreeHost(iommuRows: interruptCellsBE(0, 31, 0x8000))
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0))).group)
  }

  func testHostWithNoTranslationUnitRefusesEveryFunctionBehindIt() throws {
    let (_, host) = try deviceTreeHost(iommuRows: nil)
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0))).group)
  }

  // MARK: ACPI IORT coverage composition

  /// One segment-zero host carrying the machine's validated IORT as its
  /// translation evidence.
  private func iortHost(_ make: ([Int]) -> [[UInt8]]) -> MachinePciHost {
    let (table, _) = iortAssemble(make)
    return MachinePciHost(
      segment: 0, firstBus: 0, lastBus: 255, iommu: .iort(FirmwareIortSet(table: table)))
  }

  /// Enumeration preserves the exact stream programming identity and treats
  /// the translating unit's register window as kernel-owned MMIO, so a BAR
  /// claiming it is withheld rather than granted beside the unit.
  func testIortTranslationAndUnitWindowEnterInventory() throws {
    var unit = UInt64(0)
    let host = iortHost { starts in
      unit = UInt64(starts[1])
      return [
        iortRootComplex(
          segment: 0,
          mappings: [iortMapping(0, 0x1_0000, 0, starts[1])]),
        iortSmmuv3(),
      ]
    }
    var sim = SimMachine()
    sim.add(
      endpoint().bar64(0, base: 0x0000_0002_b400_0000, size: 0x1000), bus: 0, device: 0)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let location = pci(0, 0)
    XCTAssertEqual(
      inventory.iommuTranslations[location], .iortStream(unit: unit, streamId: 0))
    XCTAssertTrue(
      inventory.kernelRanges.contains(DeviceRange(base: 0x0000_0002_b400_0000, length: 0x2_0000)))
    let device = try XCTUnwrap(inventory.device(location))
    XCTAssertTrue(Array(device.mmio).isEmpty)
    XCTAssertEqual(
      inventory.withheld.filter { $0.reason == .overlap }.map(\.location), [location])
    let group = try XCTUnwrap(device.group)
    guard case .attach(let plan) = MachineIommuAttachmentSet(inventory: inventory)
      .decision(forGroup: group)
    else { return XCTFail("covered IORT requester has no attachment plan") }
    XCTAssertEqual(plan.unit, .iort(unit: unit))
    XCTAssertEqual(plan.requesters, [0])
  }

  /// The ACPI form of the device-tree stream rules: two requesters firmware
  /// delivers as one stream are inseparable however their ACS evidence
  /// looks, and a requester no ID mapping covers cannot receive a slot.
  func testIortStreamsJoinGroupsAndUncoveredRequestersFailClosed() throws {
    let host = iortHost { starts in
      [
        iortRootComplex(
          segment: 0,
          mappings: [
            iortMapping(0, 0x10, 0x8000, starts[1]),
            iortMapping(0x10, 0x10, 0x8000, starts[1]),
          ]),
        iortSmmuv3(),
      ]
    }
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    sim.add(endpoint(), bus: 0, device: 1)
    sim.add(endpoint(), bus: 0, device: 2)
    sim.add(endpoint(), bus: 0, device: 4)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let first = try XCTUnwrap(inventory.device(pci(0, 0)))
    let distinct = try XCTUnwrap(inventory.device(pci(0, 1)))
    let shared = try XCTUnwrap(inventory.device(pci(0, 2)))
    let uncovered = try XCTUnwrap(inventory.device(pci(0, 4)))
    XCTAssertNotNil(first.group)
    XCTAssertEqual(first.group, shared.group)
    XCTAssertNotEqual(first.group, distinct.group)
    XCTAssertNotNil(distinct.group)
    XCTAssertNil(uncovered.group)
  }

  /// A stream number is scoped to its SMMU: identical numbers produced by
  /// two units are distinct isolation identities, never aliases.
  func testIortSameStreamNumberAtDifferentUnitsDoesNotJoinGroups() throws {
    let host = iortHost { starts in
      [
        iortSmmuv3(),
        iortSmmuv3(base: 0x0000_0002_b402_0000),
        iortRootComplex(
          segment: 0,
          mappings: [
            iortMapping(0, 8, 0x8000, starts[0]),
            iortMapping(8, 8, 0x8000, starts[1]),
          ]),
      ]
    }
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    sim.add(endpoint(), bus: 0, device: 1)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let first = try XCTUnwrap(inventory.device(pci(0, 0)))
    let second = try XCTUnwrap(inventory.device(pci(0, 1)))
    XCTAssertNotNil(first.group)
    XCTAssertNotNil(second.group)
    XCTAssertNotEqual(first.group, second.group)
  }

  /// If one function of a multi-function device is outside every ID
  /// mapping, the whole hardware group is uncovered rather than the
  /// covered half receiving a slot it could use to reach the uncovered
  /// function's traffic.
  func testIortUncoveredMemberUncoversItsWholeInseparableGroup() throws {
    let host = iortHost { starts in
      [
        iortRootComplex(
          segment: 0,
          mappings: [iortMapping(0, 1, 0x8000, starts[1])]),
        iortSmmuv3(),
      ]
    }
    var sim = SimMachine()
    sim.add(endpoint().multifunction, bus: 0, device: 0, function: 0)
    sim.add(endpoint(), bus: 0, device: 0, function: 1)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0, 0))).group)
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0, 1))).group)
  }

  /// A table that fails validation is not partially trusted: every function
  /// behind the host is uncovered, and enumeration still lists it.
  func testMalformedIortRefusesEveryFunctionBehindTheHost() throws {
    let (table, _) = iortAssemble { starts in
      [
        iortRootComplex(
          segment: 0,
          mappings: [iortMapping(0, 0x1_0000, 0, starts[1])]),
        iortSmmuv3(),
      ]
    }
    var bytes = table.bytes
    bytes[20] ^= 0xff
    let host = MachinePciHost(
      segment: 0, firstBus: 0, lastBus: 255,
      iommu: .iort(FirmwareIortSet(table: IortTableBytes(bytes: bytes))))
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let device = try XCTUnwrap(inventory.device(pci(0, 0)))
    XCTAssertNil(device.group)
  }

  /// A segment the table never describes makes no isolation claim, so its
  /// requesters are uncovered rather than translated by guesswork.
  func testIortSegmentWithoutARootComplexIsUncovered() throws {
    let host = iortHost { starts in
      [
        iortRootComplex(
          segment: 1,
          mappings: [iortMapping(0, 0x1_0000, 0, starts[1])]),
        iortSmmuv3(),
      ]
    }
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0))).group)
  }

  // MARK: ACPI IORT named-component platform coverage

  /// One host whose IORT carries the given nodes beside one SMMUv3 unit,
  /// with the unit's table-relative start reported to the test.
  private func iortPlatformHost(
    _ make: ([Int]) -> [[UInt8]], unit: inout UInt64
  ) -> MachinePciHost {
    var offset = UInt64(0)
    let host = iortHost { starts in
      offset = UInt64(starts[0])
      return make(starts)
    }
    unit = offset
    return host
  }

  /// A platform device whose namespace path matches a named component byte
  /// for byte is covered by the component's complete output streams, and
  /// the attachment composition attaches exactly those requesters at the
  /// translating unit.
  func testIortNamedComponentStreamsCoverThePlatformDevice() throws {
    var unit = UInt64(0)
    let host = iortPlatformHost({ starts in
      [
        iortSmmuv3(),
        iortNamedComponent(
          name: "\\_SB_.ETH0",
          mappings: [
            iortMapping(0, 4, 0x8000, starts[0]),
            iortMapping(4, 2, 0x9000, starts[0]),
          ]),
      ]
    }, unit: &unit)
    var sim = SimMachine()
    let device = firmwareDevice(50, "\\_SB_.ETH0", memory: [DeviceRange(base: 0xa000_0000, length: 0x1000)])
    let inventory = try enumerateMachine(
      firmware: [device], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertEqual(
      inventory.iommuTranslations[.firmware(50)],
      .iortPlatformStreams([
        MachineIortPlatformStream(unit: unit, streamId: 0x8000),
        MachineIortPlatformStream(unit: unit, streamId: 0x8001),
        MachineIortPlatformStream(unit: unit, streamId: 0x8002),
        MachineIortPlatformStream(unit: unit, streamId: 0x8003),
        MachineIortPlatformStream(unit: unit, streamId: 0x9000),
        MachineIortPlatformStream(unit: unit, streamId: 0x9001),
      ]))
    let published = try XCTUnwrap(inventory.device(.firmware(50)))
    let group = try XCTUnwrap(published.group)
    guard case .attach(let plan) = MachineIommuAttachmentSet(inventory: inventory)
      .decision(forGroup: group)
    else { return XCTFail("covered platform device has no attachment plan") }
    XCTAssertEqual(plan.unit, .iort(unit: unit))
    XCTAssertEqual(plan.requesters, [0x8000, 0x8001, 0x8002, 0x8003, 0x9000, 0x9001])
  }

  /// Byte-exact association: a device whose path differs in one byte is not
  /// the component's device, however similar the names look.
  func testIortNamedComponentAssociationIsByteExact() throws {
    var unit = UInt64(0)
    let host = iortPlatformHost({ starts in
      [
        iortSmmuv3(),
        iortNamedComponent(
          name: "\\_SB_.ETH0", mappings: [iortMapping(0, 1, 0x8000, starts[0])]),
      ]
    }, unit: &unit)
    var sim = SimMachine()
    let inventory = try enumerateMachine(
      firmware: [firmwareDevice(50, "\\_SB_.ETH1")], hosts: [host], access: &sim,
      stableIdentity: identities())
    XCTAssertNil(inventory.iommuTranslations[.firmware(50)])
  }

  /// Two platform devices firmware delivers as one stream of one unit are
  /// inseparable: either may generate the transaction, so the translation
  /// unit cannot tell their DMA apart.
  func testIortPlatformDevicesSharingAStreamAreInseparable() throws {
    var unit = UInt64(0)
    let host = iortPlatformHost({ starts in
      [
        iortSmmuv3(),
        iortNamedComponent(
          name: "\\_SB_.DMA0", mappings: [iortMapping(0, 1, 0x8000, starts[0])]),
        iortNamedComponent(
          name: "\\_SB_.DMA1", mappings: [iortMapping(0, 1, 0x8000, starts[0])]),
      ]
    }, unit: &unit)
    var sim = SimMachine()
    let inventory = try enumerateMachine(
      firmware: [
        firmwareDevice(50, "\\_SB_.DMA0"),
        firmwareDevice(51, "\\_SB_.DMA1"),
      ], hosts: [host], access: &sim, stableIdentity: identities())
    let first = try XCTUnwrap(inventory.device(.firmware(50)))
    let second = try XCTUnwrap(inventory.device(.firmware(51)))
    XCTAssertNotNil(first.group)
    XCTAssertEqual(first.group, second.group)
  }

  /// A component with no DMA rows is affirmative evidence the device has no
  /// translated DMA: the exact empty coverage is published, and the
  /// attachment composition refuses the device rather than guessing streams.
  func testIortNamedComponentWithoutRowsCannotAttach() throws {
    var unit = UInt64(0)
    let host = iortPlatformHost({ starts in
      [
        iortSmmuv3(),
        iortNamedComponent(name: "\\_SB_.SPI0"),
      ]
    }, unit: &unit)
    var sim = SimMachine()
    let inventory = try enumerateMachine(
      firmware: [firmwareDevice(50, "\\_SB_.SPI0")], hosts: [host], access: &sim,
      stableIdentity: identities())
    XCTAssertEqual(inventory.iommuTranslations[.firmware(50)], .iortPlatformStreams([]))
    let published = try XCTUnwrap(inventory.device(.firmware(50)))
    let group = try XCTUnwrap(published.group)
    guard case .refuse(let refusal) = MachineIommuAttachmentSet(inventory: inventory)
      .decision(forGroup: group)
    else { return XCTFail("rowless platform device must not attach") }
    XCTAssertEqual(refusal.missingTranslations, [.firmware(50)])
  }

  /// Overlapping rows malformed the component alone: its device is
  /// uncovered, while a well-formed sibling component still covers its own.
  func testIortMalformedNamedComponentUncoversOnlyItsOwnDevice() throws {
    var unit = UInt64(0)
    let host = iortPlatformHost({ starts in
      [
        iortSmmuv3(),
        iortNamedComponent(
          name: "\\_SB_.BAD0",
          mappings: [
            iortMapping(0, 4, 0x8000, starts[0]),
            iortMapping(2, 4, 0x9000, starts[0]),
          ]),
        iortNamedComponent(
          name: "\\_SB_.OK0", mappings: [iortMapping(0, 1, 0x8000, starts[0])]),
      ]
    }, unit: &unit)
    var sim = SimMachine()
    let inventory = try enumerateMachine(
      firmware: [
        firmwareDevice(50, "\\_SB_.BAD0"),
        firmwareDevice(51, "\\_SB_.OK0"),
      ], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertNil(try XCTUnwrap(inventory.device(.firmware(50))).group)
    XCTAssertNotNil(try XCTUnwrap(inventory.device(.firmware(51))).group)
  }

  /// A row covering more identifiers than the expansion bound cannot be
  /// partial coverage: the device publishes no translation evidence at all.
  func testIortNamedComponentPastTheStreamBoundIsUncovered() throws {
    var unit = UInt64(0)
    let host = iortPlatformHost({ starts in
      [
        iortSmmuv3(),
        iortNamedComponent(
          name: "\\_SB_.WIDE",
          mappings: [
            iortMapping(0, UInt64(maximumMachineIortPlatformStreams) + 1, 0, starts[0])
          ]),
      ]
    }, unit: &unit)
    var sim = SimMachine()
    let inventory = try enumerateMachine(
      firmware: [firmwareDevice(50, "\\_SB_.WIDE")], hosts: [host], access: &sim,
      stableIdentity: identities())
    XCTAssertNil(inventory.iommuTranslations[.firmware(50)])
    XCTAssertNil(try XCTUnwrap(inventory.device(.firmware(50))).group)
  }

  /// Streams of distinct units are never aliases, so a platform device
  /// whose rows terminate at two units is a mixed-unit refusal exactly as
  /// the device-tree mixed evidence is.
  func testIortPlatformDeviceSpanningTwoUnitsIsRefused() throws {
    var unit = UInt64(0)
    let host = iortPlatformHost({ starts in
      [
        iortSmmuv3(),
        iortSmmuv3(base: 0x0000_0002_b402_0000),
        iortNamedComponent(
          name: "\\_SB_.MIXD",
          mappings: [
            iortMapping(0, 1, 0x8000, starts[0]),
            iortMapping(1, 1, 0x8000, starts[1]),
          ]),
      ]
    }, unit: &unit)
    var sim = SimMachine()
    let inventory = try enumerateMachine(
      firmware: [firmwareDevice(50, "\\_SB_.MIXD")], hosts: [host], access: &sim,
      stableIdentity: identities())
    let published = try XCTUnwrap(inventory.device(.firmware(50)))
    let group = try XCTUnwrap(published.group)
    guard case .refuse(let refusal) = MachineIommuAttachmentSet(inventory: inventory)
      .decision(forGroup: group)
    else { return XCTFail("mixed-unit platform device must not attach") }
    XCTAssertTrue(refusal.mixedUnits)
  }

  // MARK: ACPI DMAR coverage composition

  /// One segment-zero host carrying the machine's validated DMAR as its
  /// translation evidence.
  private func vtdHost(scopes: [[UInt8]], all: Bool = false) -> MachinePciHost {
    MachinePciHost(
      segment: 0, firstBus: 0, lastBus: 255,
      iommu: .vtd(FirmwareVtdSet(table: dmarTable(scopes: scopes, all: all, segment: 0))))
  }

  /// Legacy VT-d translation preserves the requester as the unit programming
  /// identity, while the unit's register page is kernel-owned evidence and
  /// cannot become a driver aperture.
  func testVtdTranslationAndUnitWindowEnterInventory() throws {
    let host = vtdHost(scopes: [], all: true)
    var sim = SimMachine()
    sim.add(endpoint().bar32(0, base: 0xfed9_0000, size: 0x1000), bus: 0, device: 0)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let location = pci(0, 0)
    XCTAssertEqual(
      inventory.iommuTranslations[location], .vtdRequester(unit: 48, requester: 0))
    XCTAssertTrue(
      inventory.kernelRanges.contains(DeviceRange(base: 0xfed9_0000, length: 0x1000)))
    let device = try XCTUnwrap(inventory.device(location))
    XCTAssertTrue(Array(device.mmio).isEmpty)
    XCTAssertEqual(
      inventory.withheld.filter { $0.reason == .overlap }.map(\.location), [location])
    let group = try XCTUnwrap(device.group)
    guard case .attach(let plan) = MachineIommuAttachmentSet(inventory: inventory)
      .decision(forGroup: group)
    else { return XCTFail("covered VT-d requester has no attachment plan") }
    XCTAssertEqual(plan.unit, .vtd(unit: 48))
    XCTAssertEqual(plan.requesters, [0])
  }

  /// Multiple DRHD units retain their table-relative identities through
  /// inventory: each endpoint receives the programming identity of the unit
  /// whose scope covers it, and every unit register page is kernel-owned.
  func testVtdMultipleUnitsEnterInventoryWithExactProgrammingIdentity() throws {
    let first = dmarDrhd(
      scopes: [dmarScope(1, id: 0)], segment: 0, base: 0xfed9_0000)
    let second = dmarDrhd(
      scopes: [dmarScope(1, id: 8)], segment: 0, base: 0xfeda_0000)
    let host = MachinePciHost(
      segment: 0, firstBus: 0, lastBus: 255,
      iommu: .vtd(FirmwareVtdSet(table: dmarTable(structures: [first, second]))))
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    sim.add(endpoint(), bus: 0, device: 1)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertEqual(
      inventory.iommuTranslations[pci(0, 0)], .vtdRequester(unit: 48, requester: 0))
    XCTAssertEqual(
      inventory.iommuTranslations[pci(0, 1)],
      .vtdRequester(unit: UInt64(48 + first.count), requester: 8))
    XCTAssertTrue(
      inventory.kernelRanges.contains(DeviceRange(base: 0xfed9_0000, length: 0x1000)))
    XCTAssertTrue(
      inventory.kernelRanges.contains(DeviceRange(base: 0xfeda_0000, length: 0x1000)))
  }

  /// INCLUDE_PCI_ALL covers ordinary endpoints without merging their
  /// requester identities: unlike device-tree or IORT streams, legacy VT-d
  /// translation names the requester itself and creates no firmware alias.
  func testVtdIncludeAllCoversWithoutJoiningRequesters() throws {
    let host = vtdHost(scopes: [], all: true)
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    sim.add(endpoint(), bus: 0, device: 1)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let first = try XCTUnwrap(inventory.device(pci(0, 0)))
    let second = try XCTUnwrap(inventory.device(pci(0, 1)))
    XCTAssertNotNil(first.group)
    XCTAssertNotNil(second.group)
    XCTAssertNotEqual(first.group, second.group)
  }

  /// DMAR PCI sub-hierarchy coverage is resolved against the enumerated
  /// bridge topology, not guessed from the target requester number. The
  /// function below the scoped root port receives the unit's programming
  /// identity while the sibling outside the hierarchy remains uncovered.
  func testVtdSubhierarchyScopeUsesEnumeratedBridgeTopology() throws {
    let scope = dmarPathScope(2, startBus: 0, steps: [(4, 0)])
    let host = vtdHost(scopes: [scope])
    var sim = SimMachine()
    sim.add(rootPort(1, acs: true), bus: 0, device: 4)
    sim.add(endpoint(), bus: 1, device: 2)
    sim.add(endpoint(), bus: 0, device: 5)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let covered = pci(1, 2)
    XCTAssertEqual(
      inventory.iommuTranslations[covered], .vtdRequester(unit: 48, requester: 0x0110))
    XCTAssertNotNil(try XCTUnwrap(inventory.device(covered)).group)
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 5))).group)
  }

  /// If one function of a multi-function device lacks a direct endpoint
  /// scope, the whole inseparable hardware group loses coverage rather than
  /// the covered function receiving authority over the uncovered half.
  func testVtdUncoveredMemberUncoversItsWholeInseparableGroup() throws {
    let host = vtdHost(scopes: [dmarScope(1, id: 0)])
    var sim = SimMachine()
    sim.add(endpoint().multifunction, bus: 0, device: 0, function: 0)
    sim.add(endpoint(), bus: 0, device: 0, function: 1)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0, 0))).group)
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0, 1))).group)
  }

  /// A requester-shaped interrupt-source identifier is not PCI endpoint
  /// coverage even under INCLUDE_PCI_ALL; the ordinary endpoint beside it
  /// remains covered.
  func testVtdInterruptSourceIdentifierIsNotSlotCoverage() throws {
    let excluded = UInt16(4 << 3)
    let host = vtdHost(scopes: [dmarScope(3, id: excluded, number: 2)], all: true)
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 4)
    sim.add(endpoint(), bus: 0, device: 5)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 4))).group)
    XCTAssertNotNil(try XCTUnwrap(inventory.device(pci(0, 5))).group)
  }

  /// A table that fails validation is not partially trusted: enumeration
  /// still lists the function, but it can never receive a slot.
  func testMalformedVtdRefusesEveryFunctionBehindTheHost() throws {
    let table = dmarTable(scopes: [], all: true, segment: 0)
    var bytes = table.bytes
    bytes[20] ^= 0xff
    let host = MachinePciHost(
      segment: 0, firstBus: 0, lastBus: 255,
      iommu: .vtd(FirmwareVtdSet(table: DmarTableBytes(bytes: bytes))))
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0))).group)
  }

  // MARK: ACPI IVRS coverage composition

  /// One segment-zero host carrying the machine's validated IVRS as its
  /// translation evidence.
  private func ivrsHost(_ entries: [UInt8]) -> MachinePciHost {
    MachinePciHost(
      segment: 0, firstBus: 0, lastBus: 255,
      iommu: .ivrs(FirmwareIvrsSet(table: ivrsTable([ivrsBlock(entries)]))))
  }

  /// AMD IVRS translation preserves the device-table index to program and
  /// keeps the unit's 16 KiB register window out of driver apertures.
  func testIvrsTranslationAndUnitWindowEnterInventory() throws {
    let host = ivrsHost(ivrsSelect(0))
    var sim = SimMachine()
    sim.add(endpoint().bar32(0, base: 0xfeb8_0000, size: 0x1000), bus: 0, device: 0)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let location = pci(0, 0)
    XCTAssertEqual(
      inventory.iommuTranslations[location], .ivrsDeviceIndex(unit: 48, deviceIndex: 0))
    XCTAssertTrue(
      inventory.kernelRanges.contains(DeviceRange(base: 0xfeb8_0000, length: 0x4000)))
    let device = try XCTUnwrap(inventory.device(location))
    XCTAssertTrue(Array(device.mmio).isEmpty)
    XCTAssertEqual(
      inventory.withheld.filter { $0.reason == .overlap }.map(\.location), [location])
    let group = try XCTUnwrap(device.group)
    guard case .attach(let plan) = MachineIommuAttachmentSet(inventory: inventory)
      .decision(forGroup: group)
    else { return XCTFail("covered IVRS requester has no attachment plan") }
    XCTAssertEqual(plan.unit, .ivrs(unit: 48))
    XCTAssertEqual(plan.requesters, [0])
  }

  /// AMD IOMMU aliases are device-table identities: requesters firmware
  /// delivers under one index are inseparable however their ACS evidence
  /// looks, while a requester no entry covers cannot receive a slot.
  func testIvrsAliasesJoinGroupsAndUncoveredRequestersFailClosed() throws {
    let host = ivrsHost(ivrsSelect(0) + ivrsAliasSelect(0x0008, alias: 0) + ivrsSelect(0x0010))
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    sim.add(endpoint(), bus: 0, device: 1)
    sim.add(endpoint(), bus: 0, device: 2)
    sim.add(endpoint(), bus: 0, device: 4)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let first = try XCTUnwrap(inventory.device(pci(0, 0)))
    let aliased = try XCTUnwrap(inventory.device(pci(0, 1)))
    let distinct = try XCTUnwrap(inventory.device(pci(0, 2)))
    let uncovered = try XCTUnwrap(inventory.device(pci(0, 4)))
    XCTAssertNotNil(first.group)
    XCTAssertEqual(first.group, aliased.group)
    XCTAssertNotNil(distinct.group)
    XCTAssertNotEqual(first.group, distinct.group)
    XCTAssertNil(uncovered.group)
  }

  /// The same device-table number at two different AMD IOMMU units is not
  /// shared identity: unit ownership is part of the stream key.
  func testIvrsSameDeviceIndexAtDifferentUnitsDoesNotJoinGroups() throws {
    let table = ivrsTable([
      ivrsBlock(base: 0xfeb8_0000, ivrsAliasSelect(0, alias: 0)),
      ivrsBlock(base: 0xfec8_0000, ivrsAliasSelect(0x0008, alias: 0)),
    ])
    let host = MachinePciHost(
      segment: 0, firstBus: 0, lastBus: 255, iommu: .ivrs(FirmwareIvrsSet(table: table)))
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    sim.add(endpoint(), bus: 0, device: 1)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let first = try XCTUnwrap(inventory.device(pci(0, 0)))
    let second = try XCTUnwrap(inventory.device(pci(0, 1)))
    XCTAssertNotNil(first.group)
    XCTAssertNotNil(second.group)
    XCTAssertNotEqual(first.group, second.group)
  }

  /// If one function of a multi-function device is outside IVRS coverage,
  /// the whole inseparable hardware group loses its slot eligibility.
  func testIvrsUncoveredMemberUncoversItsWholeInseparableGroup() throws {
    let host = ivrsHost(ivrsSelect(0))
    var sim = SimMachine()
    sim.add(endpoint().multifunction, bus: 0, device: 0, function: 0)
    sim.add(endpoint(), bus: 0, device: 0, function: 1)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0, 0))).group)
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0, 1))).group)
  }

  /// A structurally invalid table is not partially trusted: enumeration
  /// still lists the function but no coverage can be guessed for it.
  func testMalformedIvrsRefusesEveryFunctionBehindTheHost() throws {
    let table = ivrsTable([ivrsBlock(ivrsAll())])
    var bytes = table.bytes
    bytes[20] ^= 0xff
    let host = MachinePciHost(
      segment: 0, firstBus: 0, lastBus: 255,
      iommu: .ivrs(FirmwareIvrsSet(table: IvrsTableBytes(bytes: bytes))))
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    XCTAssertNil(try XCTUnwrap(inventory.device(pci(0, 0))).group)
  }

  func testGroupsFollowIsolationEvidence() throws {
    var sim = SimMachine()
    // Two endpoints behind ports that enforce ACS: each alone.
    sim.add(rootPort(1, acs: true), bus: 0, device: 1)
    sim.add(endpoint(), bus: 1, device: 0)
    sim.add(rootPort(2, acs: true), bus: 0, device: 2)
    sim.add(endpoint(), bus: 2, device: 0)
    // A port without ACS: it and everything below it are one group.
    sim.add(rootPort(3, acs: false), bus: 0, device: 3)
    sim.add(endpoint().multifunction, bus: 3, device: 0, function: 0)
    sim.add(endpoint(), bus: 3, device: 0, function: 1)
    // A multi-function device behind an isolating port: its functions can
    // reach each other unless each has ACS.
    sim.add(rootPort(4, acs: true), bus: 0, device: 4)
    sim.add(endpoint().multifunction, bus: 4, device: 0, function: 0)
    sim.add(endpoint(), bus: 4, device: 0, function: 1)
    sim.add(rootPort(5, acs: true), bus: 0, device: 5)
    sim.add(endpoint().multifunction.acs(implements: allAcs), bus: 5, device: 0, function: 0)
    sim.add(endpoint().acs(implements: allAcs), bus: 5, device: 0, function: 1)
    // A PCIe-to-PCI bridge: the conventional bus behind it has one requester.
    sim.add(rootPort(6, last: 7, acs: true), bus: 0, device: 6)
    sim.add(
      SimFunction(device: 0x8892, classCode: 0x060400, header: 1)
        .bridge(primary: 6, secondary: 7, subordinate: 7).express(7), bus: 6, device: 0)
    sim.add(SimFunction(device: 0x8139, classCode: 0x020000), bus: 7, device: 1)
    sim.add(SimFunction(device: 0x8139, classCode: 0x020000), bus: 7, device: 2)

    let inventory = try enumerateMachine(firmware: [], hosts: [host()], access: &sim, stableIdentity: identities())
    func group(_ location: DeviceLocation) throws -> UInt64 {
      try XCTUnwrap(XCTUnwrap(inventory.device(location)).group)
    }
    XCTAssertNotEqual(try group(pci(1, 0)), try group(pci(2, 0)))
    XCTAssertNotEqual(try group(pci(1, 0)), try group(pci(0, 1)))
    XCTAssertEqual(try group(pci(0, 3)), try group(pci(3, 0, 0)))
    XCTAssertEqual(try group(pci(3, 0, 0)), try group(pci(3, 0, 1)))
    XCTAssertEqual(try group(pci(4, 0, 0)), try group(pci(4, 0, 1)))
    XCTAssertNotEqual(try group(pci(4, 0, 0)), try group(pci(0, 4)))
    XCTAssertNotEqual(try group(pci(5, 0, 0)), try group(pci(5, 0, 1)))
    XCTAssertEqual(try group(pci(6, 0)), try group(pci(7, 1)))
    XCTAssertEqual(try group(pci(7, 1)), try group(pci(7, 2)))
    XCTAssertNotEqual(try group(pci(6, 0)), try group(pci(0, 6)))
    // Distinct groups never share a number with one another.
    let all = Set(inventory.devices.compactMap(\.group))
    XCTAssertEqual(all.count, 4 + 1 + 2 + 3 + 2)
  }

  func testRequesterAliasJoinsGroups() throws {
    func groups(aliases: [PciRequesterAlias]) throws -> (UInt64?, UInt64?) {
      var sim = SimMachine()
      sim.add(rootPort(1, acs: true), bus: 0, device: 1)
      sim.add(endpoint(), bus: 1, device: 0)
      sim.add(rootPort(2, acs: true), bus: 0, device: 2)
      sim.add(endpoint(), bus: 2, device: 0)
      var bridge = host()
      bridge.aliases = aliases
      let inventory = try enumerateMachine(firmware: [], hosts: [bridge], access: &sim, stableIdentity: identities())
      return (inventory.device(pci(1, 0))?.group, inventory.device(pci(2, 0))?.group)
    }
    let apart = try groups(aliases: [])
    XCTAssertNotEqual(apart.0, apart.1)
    let joined = try groups(aliases: [PciRequesterAlias(0x0100, 0x0200)])
    XCTAssertNotNil(joined.0)
    XCTAssertEqual(joined.0, joined.1)
  }

  func testFirmwareDevicesGroupAloneUnlessTheIommuOwnerJoinsThem() throws {
    var sim = SimMachine()
    let inventory = try enumerateMachine(
      firmware: [
        firmwareDevice(1, "/soc"),
        firmwareDevice(2, parent: 1, "/soc/uart@1000"),
        firmwareDevice(3, parent: 1, "/soc/dsi@2000", dmaGroup: 7),
        firmwareDevice(4, parent: 1, "/soc/dpu@3000", dmaGroup: 7),
        firmwareDevice(5, parent: 1, "/soc/gic@4000", kernelOwned: true),
        firmwareDevice(6, parent: 1, "/soc/broken@5000", unusable: true),
      ], hosts: [], access: &sim, stableIdentity: identities())
    func group(_ id: UInt64) -> UInt64? { inventory.device(.firmware(id))?.group }
    XCTAssertNotNil(group(2))
    XCTAssertNotEqual(group(2), group(1))
    XCTAssertNotEqual(group(2), group(3))
    XCTAssertEqual(group(3), group(4))
    XCTAssertNotNil(group(3))
    XCTAssertNotNil(inventory.device(.firmware(5)))
    XCTAssertNil(group(5))
    XCTAssertNil(group(6))
  }

  // MARK: Composition

  /// The composed inventory is what the registry stages: a host bridge from
  /// firmware, its functions below it, an ACPI companion folded into its
  /// function, and a driver can be given a slot for a device in it.
  func testInventoryStagesAndBindsInTheRegistry() throws {
    var sim = SimMachine()
    sim.add(rootPort(1, acs: true).power(pme: 0x1f), bus: 0, device: 1)
    sim.add(
      endpoint().bar64(0, base: 0x8_0000_0000, size: 0x4000).subsystem(0x0001_1af4)
        .power(), bus: 1, device: 0)
    sim.add(
      SimFunction(device: 0x1050, classCode: 0x030000)
        .bar32(0, base: 0xfd00_0000, size: 0x100_0000, prefetchable: true)
        .bar32(1, base: 0xfe00_0000, size: 0x1000), bus: 0, device: 2)
    let firmware = [
      firmwareDevice(10, "\\_SB", kernelOwned: false),
      firmwareDevice(11, parent: 10, "\\_SB.PCI0", kernelOwned: true),
      // Companion of 00:01.0, with a child companion of 01:00.0 that adds
      // firmware power control, and an object for an empty slot.
      firmwareDevice(12, parent: 11, "\\_SB.PCI0.RP01", address: 0x0001_0000),
      firmwareDevice(
        13, parent: 12, "\\_SB.PCI0.RP01.NIC0", address: 0,
        powerStates: DevicePowerState.d0.bit | DevicePowerState.d3cold.bit, wake: true),
      firmwareDevice(14, parent: 11, "\\_SB.PCI0.RP09", address: 0x0009_0000),
      firmwareDevice(15, parent: 14, "\\_SB.PCI0.RP09.SSD0", address: 0),
      firmwareDevice(
        16, parent: 10, "\\_SB.UAR0", memory: [DeviceRange(base: 0xfed0_0000, length: 0x1000)],
        interrupts: [wire(4)]),
    ]
    let inventory = try enumerateMachine(
      firmware: firmware, hosts: [host(11)], access: &sim, stableIdentity: identities())

    // Parents come first and every parent is in the snapshot.
    var seen: Set<DeviceLocation> = []
    for device in inventory.devices {
      if let parent = device.parent { XCTAssertTrue(seen.contains(parent)) }
      XCTAssertTrue(seen.insert(device.location).inserted)
    }
    XCTAssertEqual(inventory.device(pci(0, 1))?.parent, .firmware(11))
    XCTAssertEqual(inventory.device(pci(1, 0))?.parent, pci(0, 1))
    // Companions are the function, not devices of their own; an object for
    // an empty slot is no device, nor is what it encloses.
    for id in [12, 13, 14, 15] as [UInt64] { XCTAssertNil(inventory.device(.firmware(id))) }
    XCTAssertEqual(inventory.companions[pci(1, 0)], 13)
    let nic = try XCTUnwrap(inventory.device(pci(1, 0)))
    XCTAssertNotEqual(nic.powerStates & DevicePowerState.d3cold.bit, 0)
    XCTAssertNotEqual(nic.powerStates & DevicePowerState.d3hot.bit, 0)
    XCTAssertTrue(nic.wakeCapable)
    XCTAssertEqual(nic.identity & 0xffff_ffff, 0x1041_1af4)
    XCTAssertEqual(nic.identity >> 32, 0x0001_1af4)
    XCTAssertEqual(nic.deviceClass, 0x020000)
    XCTAssertEqual(nic.revision, 1)
    XCTAssertEqual(Array(nic.mmio).map(\.range), [DeviceRange(base: 0x8_0000_0000, length: 0x4000)])
    // Only a display controller's prefetchable aperture is a frame buffer.
    let display = try XCTUnwrap(inventory.device(pci(0, 2)))
    XCTAssertEqual(Array(display.mmio).map(\.frameBuffer), [true, false])
    XCTAssertEqual(Array(nic.mmio).map(\.frameBuffer), [false])
    XCTAssertEqual(inventory.wired(.firmware(16)), [wire(4)])
    XCTAssertEqual(inventory.device(.firmware(16))?.wiredInterrupts, 1)

    var registry = HardwareRegistry(limit: 64)!
    var teardown = NoTeardown()
    XCTAssertTrue(registry.stage(inventory.devices, reason: .orderly))
    XCTAssertTrue(registry.commit(&teardown))
    guard case .snapshot(_, let nodes) = registry.changes(deviceRoot: true, after: nil) else {
      return XCTFail("no snapshot")
    }
    XCTAssertEqual(nodes.count, inventory.devices.count)
    let node = try XCTUnwrap(nodes.first { $0.device.stable == nic.stable })
    XCTAssertNotNil(
      registry.assign(deviceRoot: true, node: node.id, process: 9, isolate: { _, _ in true }))
    // The host bridge is the kernel's: listed, never bound.
    let bridge = try XCTUnwrap(
      nodes.first { $0.device.location == .firmware(11) })
    XCTAssertNil(
      registry.assign(deviceRoot: true, node: bridge.id, process: 10, isolate: { _, _ in true }))
  }

  /// Enumerating an unchanged machine again gives the same snapshot.
  func testEnumerationIsRepeatable() throws {
    var sim = SimMachine()
    sim.add(rootPort(1, acs: true), bus: 0, device: 1)
    sim.add(endpoint().bar32(0, base: 0xfe00_0000, size: 0x1000).pin(1), bus: 1, device: 0)
    let firmware = [firmwareDevice(1, "\\_SB.PCI0", kernelOwned: true)]
    let first = try enumerateMachine(firmware: firmware, hosts: [host(1)], access: &sim, stableIdentity: identities())
    let second = try enumerateMachine(firmware: firmware, hosts: [host(1)], access: &sim, stableIdentity: identities())
    XCTAssertEqual(first, second)
    XCTAssertFalse(first.devices.isEmpty)
  }

  func testOverlappingAndOutOfWindowAperturesAreWithheld() throws {
    var sim = SimMachine()
    sim.add(
      endpoint().bar32(0, base: 0xe000_0000, size: 0x1000)
        .bar32(1, base: 0xe000_2000, size: 0x1000), bus: 0, device: 1)
    // Overlaps the first function's BAR 0.
    sim.add(endpoint().bar32(0, base: 0xe000_0000, size: 0x2000), bus: 0, device: 2)
    // Overlaps a range the kernel keeps.
    sim.add(endpoint().bar32(0, base: 0xe010_0000, size: 0x1000), bus: 0, device: 3)
    // Outside what the host bridge forwards.
    sim.add(endpoint().bar32(0, base: 0x1000_0000, size: 0x1000), bus: 0, device: 4)
    let inventory = try enumerateMachine(
      firmware: [
        firmwareDevice(
          1, "/timer", memory: [DeviceRange(base: 0xe020_0000, length: 0x1000)], kernelOwned: true),
        firmwareDevice(2, "/uart", memory: [DeviceRange(base: 0xe020_0800, length: 0x100)]),
      ],
      hosts: [host(windows: [MachinePciWindow(bus: DeviceRange(base: 0xe000_0000, length: 0x1000_0000))])],
      reserved: [DeviceRange(base: 0xe010_0000, length: 0x10_0000)], access: &sim, stableIdentity: identities())
    func ranges(_ location: DeviceLocation) -> [DeviceRange] {
      inventory.device(location).map { Array($0.mmio).map(\.range) } ?? []
    }
    XCTAssertEqual(ranges(pci(0, 1)), [DeviceRange(base: 0xe000_2000, length: 0x1000)])
    XCTAssertEqual(ranges(pci(0, 2)), [])
    XCTAssertEqual(ranges(pci(0, 3)), [])
    XCTAssertEqual(ranges(pci(0, 4)), [])
    XCTAssertEqual(ranges(.firmware(2)), [])
    XCTAssertEqual(
      Set(inventory.withheld.filter { $0.reason == .overlap }.map(\.location)),
      [pci(0, 1), pci(0, 2), pci(0, 3), .firmware(2)])
    XCTAssertEqual(
      inventory.withheld.filter { $0.reason == .outsideBridgeWindow }.map(\.location), [pci(0, 4)])
    var registry = HardwareRegistry(limit: 16)!
    XCTAssertTrue(registry.stage(inventory.devices, reason: .orderly))
  }

  /// A pin is looked up where firmware first describes it: on the device's
  /// own bus when its bridge has a routing table, otherwise rotated through
  /// each bridge up to the host's table. A pin nothing describes is no
  /// interrupt.
  func testInterruptPinRouting() throws {
    var sim = SimMachine()
    sim.add(rootPort(1, acs: true), bus: 0, device: 3)
    sim.add(endpoint().pin(1), bus: 1, device: 2)  // INTA on device 2 below 00:03
    sim.add(rootPort(2, acs: true), bus: 0, device: 4)
    sim.add(endpoint().pin(2), bus: 2, device: 0)  // below a bridge with its own table
    sim.add(endpoint().pin(3), bus: 0, device: 5)  // on the root bus
    sim.add(endpoint().pin(4), bus: 0, device: 6)  // firmware lists no route
    sim.add(endpoint(), bus: 0, device: 7)  // no pin at all
    var root = MachinePciRouting()
    // (INTA + 2) & 3 = INTC at the bridge's device 3.
    root.set(device: 3, pin: 2, wire(40))
    root.set(device: 3, pin: 0, wire(41))
    root.set(device: 5, pin: 2, wire(42))
    root.set(device: 4, pin: 1, wire(43))
    var below = MachinePciRouting()
    below.set(device: 0, pin: 1, wire(50))
    let firmware = [
      firmwareDevice(1, "\\_SB.PCI0", kernelOwned: true),
      firmwareDevice(2, parent: 1, "\\_SB.PCI0.RP04", address: 0x0004_0000),
    ]
    let inventory = try enumerateMachine(
      firmware: firmware, hosts: [host(1)], routing: [1: root, 2: below], access: &sim, stableIdentity: identities())
    XCTAssertEqual(inventory.wired(pci(1, 2)), [wire(40)])
    XCTAssertEqual(inventory.wired(pci(2, 0)), [wire(50)])
    XCTAssertEqual(inventory.wired(pci(0, 5)), [wire(42)])
    XCTAssertEqual(inventory.wired(pci(0, 6)), [])
    XCTAssertEqual(inventory.wired(pci(0, 7)), [])
    XCTAssertEqual(inventory.device(pci(1, 2))?.wiredInterrupts, 1)
    XCTAssertEqual(inventory.device(pci(0, 6))?.wiredInterrupts, 0)
  }

  /// A host bridge whose bus addresses are not processor addresses: the
  /// aperture a driver maps is the translated one.
  func testBridgeWindowTranslatesBusAddresses() throws {
    var sim = SimMachine()
    sim.add(endpoint().bar32(0, base: 0x1000_0000, size: 0x4000), bus: 0, device: 1)
    let inventory = try enumerateMachine(
      firmware: [],
      hosts: [
        host(windows: [
          MachinePciWindow(
            bus: DeviceRange(base: 0x1000_0000, length: 0x1000_0000), translation: 0x40_0000_0000)
        ])
      ], access: &sim, stableIdentity: identities())
    XCTAssertEqual(
      inventory.device(pci(0, 1)).map { Array($0.mmio).map(\.range) },
      [DeviceRange(base: 0x40_1000_0000, length: 0x4000)])
  }

  /// The whole path on an ACPI machine: the namespace's devices, its host
  /// bridge and its `_PRT` feed the registry.
  func testAcpiNamespaceFeedsTheInventory() throws {
    var acpi = acpiLoaded(acpiMachineTable)
    acpi.host.poke(space: AcpiRegionSpace.systemMemory, 0xfed4_0000, 1)
    _ = acpi.initialize()
    let described = acpi.devices()
    let root = try XCTUnwrap(described.first { $0.pciRoot != nil })
    let bridge = try XCTUnwrap(MachinePciHost(acpi: root, lastBus: 0x3f))
    XCTAssertNil(MachinePciHost(acpi: try XCTUnwrap(described.last), lastBus: 0x3f))
    let table = try XCTUnwrap(acpi.interruptRouting(of: root.node).get())
    let route = try XCTUnwrap(table.routes.first { $0.interrupt != nil })

    var sim = SimMachine()
    // NIC0 is device 3 function 1 of the root bus; a function at the routed
    // device raises the routed pin.
    sim.add(
      endpoint().multifunction, segment: bridge.segment, bus: UInt32(bridge.firstBus), device: 3)
    sim.add(
      endpoint().bar64(0, base: 0x8_0000_0000, size: 0x4000), segment: bridge.segment,
      bus: UInt32(bridge.firstBus), device: 3, function: 1)
    if route.device != 3 {
      sim.add(
        endpoint().pin(UInt32(route.pin) + 1), segment: bridge.segment,
        bus: UInt32(bridge.firstBus), device: UInt32(route.device))
    }
    let inventory = try enumerateMachine(
      firmware: described.map { MachineFirmwareDevice(acpi: $0) }, hosts: [bridge],
      routing: [root.firmwareLocation: MachinePciRouting(acpi: table)], access: &sim, stableIdentity: identities())

    func firmware(_ path: String) -> HardwareDevice? {
      described.first { $0.path == acpiText(path) }.flatMap {
        inventory.device(.firmware($0.firmwareLocation))
      }
    }
    let nic = pci(UInt16(bridge.firstBus), 3, 1, segment: bridge.segment)
    let function = try XCTUnwrap(inventory.device(nic))
    XCTAssertEqual(function.parent, .firmware(root.firmwareLocation))
    XCTAssertNil(firmware("\\_SB_.PCI0.NIC0"), "a companion is its function")
    XCTAssertNotNil(inventory.companions[nic])
    let nicDescription = try XCTUnwrap(described.first { $0.path == acpiText("\\_SB_.PCI0.NIC0") })
    XCTAssertEqual(
      inventory.matchEvidence[nic],
      .acpi(
        hardwareID: nicDescription.hardwareID, compatibleIDs: nicDescription.compatibleIDs,
        uniqueID: nicDescription.uniqueID, address: nicDescription.address))
    // Firmware says NIC0 wakes and can be powered off.
    XCTAssertTrue(function.wakeCapable)
    XCTAssertNotEqual(function.powerStates & DevicePowerState.d3hot.bit, 0)
    XCTAssertEqual(
      Array(function.mmio).map(\.range), [DeviceRange(base: 0x8_0000_0000, length: 0x4000)])
    // BRG0 and SSD0 describe a slot nothing answers in.
    XCTAssertNil(firmware("\\_SB_.PCI0.BRG0"))
    XCTAssertNil(firmware("\\_SB_.PCI0.BRG0.SSD0"))
    // The host bridge is listed and is not a driver's.
    let listed = try XCTUnwrap(firmware("\\_SB_.PCI0"))
    XCTAssertNil(listed.group)
    // A platform device keeps its memory, interrupts and exact match evidence.
    let timerDescription = try XCTUnwrap(described.first { $0.path == acpiText("\\_SB_.HPET") })
    let timerLocation = DeviceLocation.firmware(timerDescription.firmwareLocation)
    XCTAssertEqual(
      inventory.matchEvidence[timerLocation],
      .acpi(
        hardwareID: timerDescription.hardwareID, compatibleIDs: timerDescription.compatibleIDs,
        uniqueID: timerDescription.uniqueID, address: timerDescription.address))
    let timer = try XCTUnwrap(firmware("\\_SB_.HPET"))
    XCTAssertNotNil(timer.group)
    XCTAssertEqual(Array(timer.mmio).map(\.range), [DeviceRange(base: 0xfed0_0000, length: 0x400)])
    XCTAssertEqual(Int(timer.wiredInterrupts), 2)
    // A device whose description failed is listed and cannot be bound.
    let broken = try XCTUnwrap(firmware("\\_SB_.BAD0"))
    XCTAssertNil(broken.group)
    if route.device != 3, let interrupt = route.interrupt {
      let routed = pci(UInt16(bridge.firstBus), UInt16(route.device), segment: bridge.segment)
      XCTAssertEqual(inventory.wired(routed).map(\.number), [interrupt.number])
    }
    var registry = HardwareRegistry(limit: 64)!
    XCTAssertTrue(registry.stage(inventory.devices, reason: .orderly))
  }

  /// A device the identity owner cannot name, or names as it named another,
  /// stops the enumeration: the registry is never given a guessed identity.
  func testDeviceTreeNodesFeedTheInventory() throws {
    var tree = InterruptTree()
    tree.root()
    tree.begin("interrupt-controller@8000000")
    tree.prop("compatible", Array("arm,gic-v3\0".utf8))
    tree.prop("interrupt-controller", [])
    tree.prop("#interrupt-cells", interruptCellsBE(3))
    tree.prop("phandle", interruptCellsBE(17))
    tree.end()
    tree.begin("serial@9000000")
    tree.prop("compatible", Array("vendor,serial-port\0".utf8))
    tree.prop("reg", interruptCellsBE(0, 0x900_0000, 0x1000))
    tree.prop("interrupts", interruptCellsBE(0, 42, 4))
    tree.prop("wakeup-source", [])
    tree.end()
    tree.begin("broken@a000000")
    tree.prop("compatible", Array("vendor,broken\0".utf8))
    tree.prop("reg", interruptCellsBE(0, 0xa00_0000, 0x1000))
    tree.prop("interrupts", interruptCellsBE(0, 42))
    tree.end()
    tree.end()
    let blob = tree.blob()
    let nodes = try XCTUnwrap(firmwarePlatformNodes(blob))
    let controllers = try XCTUnwrap(firmwareInterruptControllers(blob, nodes))
    let interruptMaps = try XCTUnwrap(FirmwareInterruptMapSet(blob))
    let firmware = nodes.map {
      MachineFirmwareDevice(
        deviceTree: $0, source: blob, controllers: controllers, interruptMaps: interruptMaps)
    }
    var sim = SimMachine()
    let inventory = try enumerateMachine(
      firmware: firmware, hosts: [], access: &sim, stableIdentity: identities())
    XCTAssertEqual(inventory.devices.count, nodes.count)
    func node(_ name: String) throws -> FirmwarePlatformNode {
      try XCTUnwrap(nodes.first { String(decoding: $0.path, as: UTF8.self).hasSuffix(name) })
    }
    let serialNode = try node("serial@9000000")
    let serial = try XCTUnwrap(inventory.device(.firmware(serialNode.node)))
    XCTAssertNotNil(serial.group)
    XCTAssertEqual(Array(serial.mmio).map(\.range), [DeviceRange(base: 0x900_0000, length: 0x1000)])
    XCTAssertTrue(serial.wakeCapable)
    XCTAssertEqual(serial.stable, identities()(serialNode.path))
    XCTAssertEqual(serial.identity, firmwareIdentity(Array("vendor,serial-port".utf8)))
    XCTAssertEqual(
      inventory.matchEvidence[.firmware(serialNode.node)],
      .deviceTree(path: serialNode.path, compatibleIDs: [Array("vendor,serial-port".utf8)]))
    // SPI 42 is interrupt 74 at the GIC, level triggered, active high.
    let wired = inventory.wired(.firmware(serialNode.node))
    XCTAssertEqual(wired.count, 1)
    XCTAssertEqual(wired.first?.number, 74)
    XCTAssertEqual(wired.first?.levelTriggered, true)
    XCTAssertEqual(wired.first?.activeLow, false)
    XCTAssertEqual(wired.first?.wakeCapable, true)
    // The interrupt controller is the kernel's; a node whose interrupts do
    // not decode is listed and can never be bound.
    for name in ["interrupt-controller@8000000", "broken@a000000"] {
      let device = try XCTUnwrap(inventory.device(.firmware(try node(name).node)))
      XCTAssertNil(device.group, name)
      XCTAssertEqual(Array(device.mmio).count, 0, name)
      XCTAssertEqual(device.wiredInterrupts, 0, name)
    }
    var registry = HardwareRegistry(limit: 16)!
    XCTAssertTrue(registry.stage(inventory.devices, reason: .orderly))
  }

  /// Direct device-tree `iommus` evidence forms exact aliases, publishes
  /// the programming specifiers and keeps the translation unit itself out
  /// of driver hands with its registers reserved.
  func testDeviceTreeDirectIommusComposeGroupsTranslationsAndUnitOwnership() throws {
    var tree = InterruptTree()
    tree.root()
    tree.begin("iommu@fd800000")
    tree.prop("compatible", Array("arm,smmu-v3\0".utf8))
    tree.prop("phandle", interruptCellsBE(31))
    tree.prop("#iommu-cells", interruptCellsBE(1))
    tree.prop("reg", interruptCellsBE(0, 0xfd80_0000, 0x2_0000))
    tree.end()
    tree.begin("first@9000000")
    tree.prop("compatible", Array("vendor,first\0".utf8))
    tree.prop("reg", interruptCellsBE(0, 0x900_0000, 0x1000))
    tree.prop("iommus", interruptCellsBE(31, 0x4000, 31, 0x4001))
    tree.end()
    tree.begin("second@9010000")
    tree.prop("compatible", Array("vendor,second\0".utf8))
    tree.prop("reg", interruptCellsBE(0, 0x901_0000, 0x1000))
    tree.prop("iommus", interruptCellsBE(31, 0x4001))
    tree.end()
    tree.begin("third@9020000")
    tree.prop("compatible", Array("vendor,third\0".utf8))
    tree.prop("reg", interruptCellsBE(0, 0x902_0000, 0x1000))
    tree.prop("iommus", interruptCellsBE(31, 0x4002))
    tree.end()
    tree.end()

    let blob = tree.blob()
    let nodes = try XCTUnwrap(firmwarePlatformNodes(blob))
    let controllers = try XCTUnwrap(firmwareInterruptControllers(blob, nodes))
    let interruptMaps = try XCTUnwrap(FirmwareInterruptMapSet(blob))
    let iommus = try XCTUnwrap(FirmwareIommuSet(blob))
    let firmware = nodes.map {
      MachineFirmwareDevice(
        deviceTree: $0, source: blob, controllers: controllers, interruptMaps: interruptMaps)
    }
    func node(_ name: String) throws -> FirmwarePlatformNode {
      try XCTUnwrap(nodes.first { String(decoding: $0.path, as: UTF8.self).hasSuffix(name) })
    }
    let unitNode = try node("iommu@fd800000")
    let unitDescription = try XCTUnwrap(firmware.first { $0.id == unitNode.node })
    XCTAssertTrue(unitDescription.kernelOwned)

    var sim = SimMachine()
    let inventory = try enumerateMachine(
      firmware: firmware, hosts: [], deviceTreeIommus: iommus, access: &sim,
      stableIdentity: identities())
    let firstNode = try node("first@9000000")
    let secondNode = try node("second@9010000")
    let thirdNode = try node("third@9020000")
    let firstLocation = DeviceLocation.firmware(firstNode.node)
    let secondLocation = DeviceLocation.firmware(secondNode.node)
    let thirdLocation = DeviceLocation.firmware(thirdNode.node)
    let first = try XCTUnwrap(inventory.device(firstLocation))
    let second = try XCTUnwrap(inventory.device(secondLocation))
    let third = try XCTUnwrap(inventory.device(thirdLocation))
    XCTAssertNotNil(first.group)
    XCTAssertEqual(first.group, second.group)
    XCTAssertNotNil(third.group)
    XCTAssertNotEqual(first.group, third.group)

    guard case .deviceTreeSpecifiers(let firstSpecifiers) = inventory.iommuTranslations[firstLocation]
    else { return XCTFail("first device lost its direct translation evidence") }
    XCTAssertEqual(firstSpecifiers.map(\.cells), [[0x4000], [0x4001]])
    guard case .deviceTreeSpecifiers(let thirdSpecifiers) = inventory.iommuTranslations[thirdLocation]
    else { return XCTFail("third device lost its direct translation evidence") }
    XCTAssertEqual(thirdSpecifiers.map(\.cells), [[0x4002]])

    let unit = try XCTUnwrap(inventory.device(.firmware(unitNode.node)))
    XCTAssertNil(unit.group)
    XCTAssertEqual(Array(unit.mmio).count, 0)
    XCTAssertTrue(inventory.kernelRanges.contains(DeviceRange(base: 0xfd80_0000, length: 0x2_0000)))
  }

  /// Malformed direct evidence fails exactly that device closed; unrelated
  /// valid specifiers continue to compose.
  func testMalformedDeviceTreeDirectIommusUncoversOnlyThatDevice() throws {
    var tree = InterruptTree()
    tree.root()
    tree.begin("iommu@fd800000")
    tree.prop("compatible", Array("arm,smmu-v3\0".utf8))
    tree.prop("phandle", interruptCellsBE(31))
    tree.prop("#iommu-cells", interruptCellsBE(1))
    tree.end()
    tree.begin("bad@9000000")
    tree.prop("compatible", Array("vendor,bad\0".utf8))
    tree.prop("iommus", interruptCellsBE(99, 0x4000))
    tree.end()
    tree.begin("good@9010000")
    tree.prop("compatible", Array("vendor,good\0".utf8))
    tree.prop("iommus", interruptCellsBE(31, 0x4000))
    tree.end()
    tree.end()

    let blob = tree.blob()
    let nodes = try XCTUnwrap(firmwarePlatformNodes(blob))
    let controllers = try XCTUnwrap(firmwareInterruptControllers(blob, nodes))
    let interruptMaps = try XCTUnwrap(FirmwareInterruptMapSet(blob))
    let iommus = try XCTUnwrap(FirmwareIommuSet(blob))
    let firmware = nodes.map {
      MachineFirmwareDevice(
        deviceTree: $0, source: blob, controllers: controllers, interruptMaps: interruptMaps)
    }
    func node(_ name: String) throws -> FirmwarePlatformNode {
      try XCTUnwrap(nodes.first { String(decoding: $0.path, as: UTF8.self).hasSuffix(name) })
    }
    var sim = SimMachine()
    let inventory = try enumerateMachine(
      firmware: firmware, hosts: [], deviceTreeIommus: iommus, access: &sim,
      stableIdentity: identities())
    let badLocation = DeviceLocation.firmware(try node("bad@9000000").node)
    let goodLocation = DeviceLocation.firmware(try node("good@9010000").node)
    XCTAssertNil(try XCTUnwrap(inventory.device(badLocation)).group)
    XCTAssertNil(inventory.iommuTranslations[badLocation])
    XCTAssertNotNil(try XCTUnwrap(inventory.device(goodLocation)).group)
    XCTAssertNotNil(inventory.iommuTranslations[goodLocation])
  }

  /// The translated stream, never the bus/device/function number, is what
  /// the unit attaches; aliases name that one stream exactly once.
  func testDeviceTreePciAttachmentPlanUsesTranslatedStreamNotRequesterNumber() throws {
    let rows = interruptCellsBE(0, 31, 0x8000, 0x10)
      + interruptCellsBE(0x10, 31, 0x8000, 0x10)
    let (_, host) = try deviceTreeHost(iommuRows: rows)
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 0)
    sim.add(endpoint(), bus: 0, device: 2)
    let inventory = try enumerateMachine(
      firmware: [], hosts: [host], access: &sim, stableIdentity: identities())
    let first = try XCTUnwrap(inventory.device(pci(0, 0)))
    let shared = try XCTUnwrap(inventory.device(pci(0, 2)))
    let group = try XCTUnwrap(first.group)
    XCTAssertEqual(group, shared.group)
    guard case .map(let nexus) = host.iommu else { return XCTFail("host lost its iommu-map") }
    let controller = try XCTUnwrap(nexus.rows.first?.controllerNode)
    guard case .attach(let plan) = MachineIommuAttachmentSet(inventory: inventory)
      .decision(forGroup: group)
    else { return XCTFail("covered device-tree stream has no attachment plan") }
    XCTAssertEqual(plan.unit, .deviceTree(controllerNode: controller))
    XCTAssertEqual(plan.requesters, [0x8000])
    XCTAssertEqual(plan.members, [pci(0, 0), pci(0, 2)])
  }

  /// The trusted unit owner reduces direct specifiers for its own binding;
  /// the composition joins every scalar stream a member may use and keeps
  /// repeated aliases unique.
  func testDirectDeviceTreeSpecifiersComposeScalarRequesterAttachments() throws {
    var tree = InterruptTree()
    tree.root()
    tree.begin("iommu@fd800000")
    tree.prop("compatible", Array("arm,smmu-v3\0".utf8))
    tree.prop("phandle", interruptCellsBE(31))
    tree.prop("#iommu-cells", interruptCellsBE(1))
    tree.end()
    tree.begin("first@9000000")
    tree.prop("compatible", Array("vendor,first\0".utf8))
    tree.prop("iommus", interruptCellsBE(31, 0x4000, 31, 0x4001))
    tree.end()
    tree.begin("second@9010000")
    tree.prop("compatible", Array("vendor,second\0".utf8))
    tree.prop("iommus", interruptCellsBE(31, 0x4001))
    tree.end()
    tree.end()

    let blob = tree.blob()
    let nodes = try XCTUnwrap(firmwarePlatformNodes(blob))
    let controllers = try XCTUnwrap(firmwareInterruptControllers(blob, nodes))
    let interruptMaps = try XCTUnwrap(FirmwareInterruptMapSet(blob))
    let iommus = try XCTUnwrap(FirmwareIommuSet(blob))
    let firmware = nodes.map {
      MachineFirmwareDevice(
        deviceTree: $0, source: blob, controllers: controllers, interruptMaps: interruptMaps)
    }
    func node(_ name: String) throws -> FirmwarePlatformNode {
      try XCTUnwrap(nodes.first { String(decoding: $0.path, as: UTF8.self).hasSuffix(name) })
    }
    var sim = SimMachine()
    let inventory = try enumerateMachine(
      firmware: firmware, hosts: [], deviceTreeIommus: iommus, access: &sim,
      stableIdentity: identities())
    let firstLocation = DeviceLocation.firmware(try node("first@9000000").node)
    let secondLocation = DeviceLocation.firmware(try node("second@9010000").node)
    let unitNode = try node("iommu@fd800000")
    let first = try XCTUnwrap(inventory.device(firstLocation))
    let second = try XCTUnwrap(inventory.device(secondLocation))
    let group = try XCTUnwrap(first.group)
    XCTAssertEqual(group, second.group)

    guard case .refuse(let opaqueRefusal) = MachineIommuAttachmentSet(inventory: inventory)
      .decision(forGroup: group)
    else { return XCTFail("opaque direct specifiers attached without unit evidence") }
    XCTAssertEqual(opaqueRefusal.opaqueSpecifiers.count, 3)

    let attachments = MachineIommuAttachmentSet(inventory: inventory) { _, cells in
      cells.count == 1 ? cells[0] : nil
    }
    guard case .attach(let plan) = attachments.decision(forGroup: group)
    else { return XCTFail("decoded direct specifiers have no attachment plan") }
    XCTAssertEqual(plan.unit, .deviceTree(controllerNode: unitNode.node))
    XCTAssertEqual(plan.requesters, [0x4000, 0x4001])
    XCTAssertEqual(plan.members, [firstLocation, secondLocation])
  }

  /// Refusal ownership is exact: a member with no translation evidence,
  /// the exact opaque specifier and every conflicting unit are reported
  /// together instead of guessing a partial attachment.
  func testIommuAttachmentRefusalOwnsMissingOpaqueAndMixedUnitEvidence() throws {
    var tree = InterruptTree()
    tree.root()
    tree.begin("iommu-a@fd800000")
    tree.prop("compatible", Array("arm,smmu-v3\0".utf8))
    tree.prop("phandle", interruptCellsBE(31))
    tree.prop("#iommu-cells", interruptCellsBE(1))
    tree.end()
    tree.begin("iommu-b@fd820000")
    tree.prop("compatible", Array("arm,smmu-v3\0".utf8))
    tree.prop("phandle", interruptCellsBE(32))
    tree.prop("#iommu-cells", interruptCellsBE(1))
    tree.end()
    tree.begin("missing@9000000")
    tree.prop("compatible", Array("vendor,missing\0".utf8))
    tree.end()
    tree.begin("opaque@9010000")
    tree.prop("compatible", Array("vendor,opaque\0".utf8))
    tree.prop("iommus", interruptCellsBE(31, 0x5000))
    tree.end()
    tree.begin("mixed@9020000")
    tree.prop("compatible", Array("vendor,mixed\0".utf8))
    tree.prop("iommus", interruptCellsBE(31, 0x4000, 32, 0x4000))
    tree.end()
    tree.end()

    let blob = tree.blob()
    let nodes = try XCTUnwrap(firmwarePlatformNodes(blob))
    let controllers = try XCTUnwrap(firmwareInterruptControllers(blob, nodes))
    let interruptMaps = try XCTUnwrap(FirmwareInterruptMapSet(blob))
    let iommus = try XCTUnwrap(FirmwareIommuSet(blob))
    var firmware = nodes.map {
      MachineFirmwareDevice(
        deviceTree: $0, source: blob, controllers: controllers, interruptMaps: interruptMaps)
    }
    for index in firmware.indices where firmware[index].memory.isEmpty && !firmware[index].kernelOwned {
      firmware[index].dmaGroup = 9
    }
    func node(_ name: String) throws -> FirmwarePlatformNode {
      try XCTUnwrap(nodes.first { String(decoding: $0.path, as: UTF8.self).hasSuffix(name) })
    }
    var sim = SimMachine()
    let inventory = try enumerateMachine(
      firmware: firmware, hosts: [], deviceTreeIommus: iommus, access: &sim,
      stableIdentity: identities())
    let missingLocation = DeviceLocation.firmware(try node("missing@9000000").node)
    let opaqueLocation = DeviceLocation.firmware(try node("opaque@9010000").node)
    let firstUnit = try node("iommu-a@fd800000").node
    let secondUnit = try node("iommu-b@fd820000").node
    let missing = try XCTUnwrap(inventory.device(missingLocation))
    let group = try XCTUnwrap(missing.group)
    let attachments = MachineIommuAttachmentSet(inventory: inventory) { _, cells in
      cells == [0x5000] ? nil : cells.first
    }
    guard case .refuse(let refusal) = attachments.decision(forGroup: group)
    else { return XCTFail("a mixed uncovered group received an attachment plan") }
    XCTAssertEqual(refusal.missingTranslations, [missingLocation])
    XCTAssertEqual(
      refusal.opaqueSpecifiers,
      [MachineIommuOpaqueSpecifier(member: opaqueLocation, controllerNode: firstUnit, cells: [0x5000])])
    XCTAssertEqual(
      refusal.units, [.deviceTree(controllerNode: firstUnit), .deviceTree(controllerNode: secondUnit)])
    XCTAssertTrue(refusal.mixedUnits)
  }

  /// Composition is one pass over the machine and later group lookup is
  /// direct, neither a scan per group nor work that grows with hot-plug
  /// history.
  func testIommuAttachmentCompositionAndLookupBenchmarkScales() throws {
    func machine(_ count: Int) throws -> (MachineInventory, UInt64) {
      var sim = SimMachine()
      let firmware = (1...count).map { firmwareDevice(UInt64($0), "/device\($0)") }
      let inventory = try enumerateMachine(
        firmware: firmware, hosts: [], access: &sim, stableIdentity: identities())
      return (inventory, try XCTUnwrap(inventory.devices.last?.group))
    }
    func composeTime(_ count: Int) throws -> UInt64 {
      let (inventory, _) = try machine(count)
      let start = Self.nanoseconds()
      let attachments = MachineIommuAttachmentSet(inventory: inventory)
      let elapsed = Self.nanoseconds() - start
      XCTAssertEqual(attachments.groups.count, count)
      return elapsed
    }
    _ = try composeTime(64)
    let smallCompose = try (0..<3).map { _ in try composeTime(256) }.min()!
    let largeCompose = try (0..<3).map { _ in try composeTime(4096) }.min()!
    print("iommu attachment composition benchmark: \(smallCompose) ns at 256, \(largeCompose) ns at 4096")
    XCTAssertLessThanOrEqual(
      largeCompose, smallCompose * 16 * 4 + 5_000_000, "composition grew faster than the machine")

    let (smallInventory, smallGroup) = try machine(256)
    let (largeInventory, largeGroup) = try machine(4096)
    let smallSet = MachineIommuAttachmentSet(inventory: smallInventory)
    let largeSet = MachineIommuAttachmentSet(inventory: largeInventory)
    func lookupTime(_ set: MachineIommuAttachmentSet, _ group: UInt64) -> UInt64 {
      var found = 0
      let start = Self.nanoseconds()
      for _ in 0..<1000 where set.decision(forGroup: group) != nil { found += 1 }
      let elapsed = Self.nanoseconds() - start
      XCTAssertEqual(found, 1000)
      return elapsed / 1000
    }
    let smallLookup = lookupTime(smallSet, smallGroup)
    let largeLookup = lookupTime(largeSet, largeGroup)
    print("iommu attachment lookup benchmark: \(smallLookup) ns at 256, \(largeLookup) ns at 4096")
    XCTAssertLessThanOrEqual(
      largeLookup, smallLookup * 4 + 500, "group lookup grew with unrelated devices")
  }

  func testMissingOrRepeatedStableIdentityIsRefused() {
    var sim = SimMachine()
    sim.add(endpoint(), bus: 0, device: 1)
    sim.add(endpoint(), bus: 0, device: 2)
    func attempt(_ identity: ([UInt8]) -> StableDeviceID?) -> MachineEnumerationError? {
      do {
        _ = try enumerateMachine(
          firmware: [], hosts: [host()], access: &sim, stableIdentity: identity)
        return nil
      } catch { return error }
    }
    XCTAssertNil(attempt(identities()))
    XCTAssertEqual(attempt { _ in nil }, .stableIdentity)
    XCTAssertEqual(attempt { _ in StableDeviceID(high: 0, low: 0) }, .stableIdentity)
    XCTAssertEqual(attempt { _ in StableDeviceID(high: 1, low: 1) }, .stableIdentity)
  }

  func testMalformedEvidenceIsRefused() {
    var sim = SimMachine()
    func attempt(_ firmware: [MachineFirmwareDevice], _ hosts: [MachinePciHost] = [], limit: Int = 64)
      -> MachineEnumerationError?
    {
      do {
        _ = try enumerateMachine(
          firmware: firmware, hosts: hosts, limit: limit, access: &sim, stableIdentity: identities())
        return nil
      } catch { return error }
    }
    XCTAssertEqual(
      attempt([firmwareDevice(1, "/a"), firmwareDevice(1, "/b")]), .duplicateFirmwareDevice(1))
    XCTAssertEqual(
      attempt([firmwareDevice(1, "/a"), firmwareDevice(2, "/a")]), .duplicateFirmwareDevice(2))
    XCTAssertEqual(
      attempt([firmwareDevice(1, parent: 2, "/a"), firmwareDevice(2, parent: 1, "/b")]),
      .firmwareParentCycle)
    XCTAssertEqual(
      attempt(
        [],
        [
          MachinePciHost(segment: 0, firstBus: 0, lastBus: 31),
          MachinePciHost(segment: 0, firstBus: 16, lastBus: 63),
        ]), .pciHost(segment: 0))
    sim.add(endpoint(), bus: 0, device: 1)
    sim.add(endpoint(), bus: 0, device: 2)
    XCTAssertEqual(attempt([firmwareDevice(1, "/a")], [host()], limit: 2), .tooManyDevices)
    XCTAssertNil(attempt([firmwareDevice(1, "/a")], [host()], limit: 3))
  }

  // MARK: Scale

  /// Enumeration costs the devices it finds: a machine with many times the
  /// functions and firmware devices takes proportionally longer, not
  /// quadratically.
  func testEnumerationBenchmarkScalesLinearly() throws {
    func measure(ports: UInt32) throws -> UInt64 {
      var sim = SimMachine()
      var firmware = [firmwareDevice(1, "\\_SB.PCI0", kernelOwned: true)]
      var routing = MachinePciRouting()
      // `ports` root ports spread over devices and functions of bus 0, each
      // with a four-function endpoint below it.
      for index in 0..<ports {
        let device = index / 8, function = index % 8
        var port = rootPort(index + 1, acs: true)
        if function == 0 { port = port.multifunction }
        sim.add(port, bus: 0, device: device, function: function)
        for below in 0..<4 as Range<UInt32> {
          var item = endpoint().acs(implements: allAcs).pin(below + 1)
            .bar64(0, base: 0x10_0000_0000 + UInt64(index * 4 + below) << 20, size: 0x4000)
          if below == 0 { item = item.multifunction }
          sim.add(item, bus: index + 1, device: 0, function: below)
        }
        for pin in 0..<4 as Range<UInt8> { routing.set(device: UInt8(device), pin: pin, wire(32 + index)) }
        firmware.append(
          firmwareDevice(
            UInt64(100 + index), "\\_SB.DEV\(index)",
            memory: [DeviceRange(base: 0x1_0000_0000 + UInt64(index) << 12, length: 0x1000)],
            interrupts: [wire(1000 + index)]))
      }
      // The host is device-tree shaped too, so the scale number includes one
      // stream translation for every probed function, not only ACPI routing.
      var bridge = try deviceTreeHost(
        ranges: interruptCellsBE(0x0300_0000, 0x10, 0, 0x10, 0, 0x20, 0)).host
      bridge.firmware = 1
      let start = Self.nanoseconds()
      let inventory = try enumerateMachine(
        firmware: firmware, hosts: [bridge], routing: [1: routing], access: &sim, stableIdentity: identities())
      let elapsed = Self.nanoseconds() - start
      XCTAssertEqual(inventory.devices.count, Int(ports) * 6 + 1)
      XCTAssertTrue(inventory.withheld.isEmpty)
      XCTAssertEqual(Set(inventory.devices.compactMap(\.group)).count, Int(ports) * 6)
      var registry = HardwareRegistry(limit: HardwareRegistry.maximumLimit)!
      XCTAssertTrue(registry.stage(inventory.devices, reason: .orderly))
      return elapsed
    }
    _ = try measure(ports: 8)
    // The machine is shared: the least of a few runs is the cost.
    let small = try (0..<3).map { _ in try measure(ports: 16) }.min()!
    let large = try (0..<3).map { _ in try measure(ports: 240) }.min()!
    print("machine enumeration benchmark: \(small) ns at 96 devices, \(large) ns at 1440 devices")
    XCTAssertLessThanOrEqual(
      large, small * 15 * 4 + 50_000_000, "enumeration grew faster than the machine")
  }
}
