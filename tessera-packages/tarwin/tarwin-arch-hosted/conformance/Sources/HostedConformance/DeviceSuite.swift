import TarwinArchHostedDevice
import TarwinArchHostedMachine
import TarwinDevice
import TarwinDeviceKernel
import TarwinFirmware
import TarwinObject

// The Devices cases execute tarwin-device's production PCI enumeration,
// MSI and MSI-X programming sequencers and activation verification on a
// hosted virtual CPU, against the hosted PCI Express hierarchy and the
// machine's interrupt remapping. Nothing is scripted: the sequencers make
// the accesses, the hosted functions answer as their registers dictate,
// and a vector is evidence only because the machine delivered it on the
// target CPU. Hosted evidence remains development evidence under HS-017.

/// Every interrupt delivery the machine made, recorded on the CPU the case
/// already runs on: the handler and the poller are the same virtual CPU, so
/// the log needs no exclusion of its own.
private final class DeviceInterruptLog: @unchecked Sendable {
  private(set) var vectors: [Int] = []
  private(set) var sequences: [Int: UInt64] = [:]

  func append(cpu: Int, vector: Int, sequence: UInt64) {
    guard cpu == 0 else { return }
    vectors.append(vector)
    sequences[vector] = sequence
  }

  func sequence(of vector: Int) -> UInt64? {
    sequences[vector]
  }
}

private final class DeviceSuiteCard: HostedDeviceRegisters, @unchecked Sendable {
  func load(offset: UInt64, width: Int) -> UInt64 { 0 }
  func store(offset: UInt64, width: Int, value: UInt64) {}
}

func deviceOutcome(
  _ behavior: String, _ failures: [String], machineFaults: UInt64
) -> HostedCaseOutcome {
  let passed = failures.isEmpty
  let outcome = passed && machineFaults == 0 ? "completed-passed" : "completed-failed"
  let rows = ["device-behavior\t\(behavior)\t\(outcome)"]
  if machineFaults != 0 {
    return .failed("machine-frame-faults:\(machineFaults)", rows: rows)
  }
  return passed
    ? .passed("every behavior held", rows: rows)
    : .failed(failures.joined(separator: ","), rows: rows)
}

/// The host pages behind the memory pins of the DMA case. Their addresses
/// are the hosted machine's frames: the hosted IOMMU translates them as host
/// memory, exactly as a pin's physical frames are translated on hardware.
private final class DmaConformancePages {
  private var allocations: [UnsafeMutableRawPointer] = []

  func frame(pageBytes: Int) -> UInt64 {
    let memory = UnsafeMutableRawPointer.allocate(byteCount: pageBytes, alignment: pageBytes)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: pageBytes)
    allocations.append(memory)
    return UInt64(UInt(bitPattern: memory))
  }

  func store(frame: UInt64, offset: Int = 0, bytes: [UInt8]) -> Bool {
    guard let base = UnsafeMutableRawPointer(bitPattern: UInt(frame)) else { return false }
    return bytes.withUnsafeBytes { source in
      guard let address = source.baseAddress else { return bytes.isEmpty }
      base.advanced(by: offset).copyMemory(from: address, byteCount: bytes.count)
      return true
    }
  }

  func bytes(frame: UInt64, offset: Int = 0, count: Int) -> [UInt8]? {
    guard let base = UnsafeRawPointer(bitPattern: UInt(frame)) else { return nil }
    return (0..<count).map { base.load(fromByteOffset: offset + $0, as: UInt8.self) }
  }

  deinit {
    for allocation in allocations { allocation.deallocate() }
  }
}

/// The memory-pin boundary the kernel DMA adapter needs. The case itself
/// registers the pins after making their frames. No Memory object exists in
/// this composition, so object lookup and object pinning correctly refuse an
/// unknown object; frame lookup, unpinning and random words are the behavior
/// the production adapter uses here.
private struct HostedDmaPinning: DmaMemoryPins {
  private var pinFrames: [UInt64: [UInt64]] = [:]
  private var releasedPins: Set<UInt64> = []
  private var randomState: UInt64 = 0x9e37_79b9_7f4a_7c15

  mutating func register(pin: UInt64, frames: [UInt64]) {
    pinFrames[pin] = frames
  }

  func wasReleased(_ pin: UInt64) -> Bool {
    releasedPins.contains(pin)
  }

  mutating func bytes(of memory: UnsafePointer<ObjectHeader>) -> UInt64? { nil }

  mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64 { 0 }

  mutating func frame(pin: UInt64, page: UInt64) -> UInt64? {
    guard let frames = pinFrames[pin], page < UInt64(frames.count) else { return nil }
    return frames[Int(page)]
  }

  mutating func unpin(_ pin: UInt64) -> Bool {
    guard pinFrames[pin] != nil, !releasedPins.contains(pin) else { return false }
    releasedPins.insert(pin)
    return true
  }

  mutating func releasePeerConsent(_ consent: UInt64) -> Bool { false }

  mutating func randomWord() -> UInt64? {
    randomState ^= randomState << 13
    randomState ^= randomState >> 7
    randomState ^= randomState << 17
    return randomState
  }
}

/// The production kernel DMA composition over the hosted unit: the group
/// domain records and their attach/detach indexing, the adapter that carries
/// out detach, unit invalidation, device-cache invalidation and write-drain
/// steps, and the pinned slabs those records live in. The slabs are storage
/// the composition owns for the whole case, as the kernel's pinned storage
/// outlives one lease.
private final class HostedDmaConformanceRig {
  typealias Translation = HostedDmaTranslation

  let iommu: HostedIOMMU
  let domains: IommuDomains<Translation>
  var dma: IommuDma<Translation, HostedDmaPinning>
  private let storage: [UnsafeMutableRawPointer]

  private init(
    iommu: HostedIOMMU, domains: IommuDomains<Translation>,
    dma: IommuDma<Translation, HostedDmaPinning>, storage: [UnsafeMutableRawPointer]
  ) {
    self.iommu = iommu
    self.domains = domains
    self.dma = dma
    self.storage = storage
  }

  static func make(machine: HostedMachine) -> HostedDmaConformanceRig? {
    guard
      let iommu = HostedIOMMU(
        pageBytes: 4096, addressBits: 48, domainCapacity: 4,
        translationCacheEntries: 64, machine: machine, faultLine: 0)
    else { return nil }
    let translation = Translation(unit: iommu)
    let groupCount = 2
    let requestersPerGroup = 2
    let records = UnsafeMutableBufferPointer<IommuGroupRecord<Translation>>.allocate(
      capacity: groupCount)
    for index in records.indices {
      records.initializeElement(at: index, to: IommuGroupRecord())
    }
    let bound = UnsafeMutableBufferPointer<IommuRequesterRecord<Translation>>.allocate(
      capacity: groupCount * requestersPerGroup)
    for index in bound.indices {
      bound.initializeElement(at: index, to: IommuRequesterRecord())
    }
    let index = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 4)
    index.initialize(repeating: 0)
    guard
      let domains = IommuDomains(records: records, requesters: bound, index: index),
      let recordsBase = records.baseAddress, let boundBase = bound.baseAddress,
      let indexBase = index.baseAddress
    else {
      records.baseAddress?.deallocate()
      bound.baseAddress?.deallocate()
      index.baseAddress?.deallocate()
      return nil
    }
    let storage = [
      UnsafeMutableRawPointer(recordsBase), UnsafeMutableRawPointer(boundBase),
      UnsafeMutableRawPointer(indexBase),
    ]
    let dma = IommuDma(
      domains: domains, unit: translation, pins: HostedDmaPinning())
    return HostedDmaConformanceRig(iommu: iommu, domains: domains, dma: dma, storage: storage)
  }

  func attach(group: UInt64, epoch: UInt64, requesters: [UInt32], deviceCaches: Bool) -> Bool {
    requesters.withUnsafeBufferPointer {
      domains.attach(
        group: group, epoch: epoch, requesters: $0, deviceCaches: deviceCaches,
        unit: &dma.unit)
    }
  }

  deinit {
    for pointer in storage { pointer.deallocate() }
  }
}

private func dmaRead(
  _ unit: HostedIOMMU, device: UInt32, address: UInt64, count: Int
) -> (bytes: [UInt8], moved: Int) {
  let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: 1)
  defer { buffer.deallocate() }
  buffer.initializeMemory(as: UInt8.self, repeating: 0)
  let moved = unit.deviceRead(device: UInt64(device), address: address, into: buffer)
  return (Array(buffer), moved)
}

private func dmaWrite(
  _ unit: HostedIOMMU, device: UInt32, address: UInt64, bytes: [UInt8]
) -> Int {
  bytes.withUnsafeBytes { unit.deviceWrite(device: UInt64(device), address: address, from: $0) }
}

private func dmaFault(
  _ unit: HostedIOMMU, device: UInt32, address: UInt64, write: Bool,
  reason: HostedDMAFaultReason
) -> Bool {
  guard let fault = unit.takeFault() else { return false }
  return fault.device == UInt64(device) && fault.address == address && fault.write == write
    && fault.reason == reason && unit.takeFault() == nil
}

/// `device.dma-isolation`: the production kernel DMA composition over the
/// hosted IOMMU. A blocked requester reaches nothing before its lease, the
/// production address choice and mapping path install exactly the pinned
/// frames and directions, a foreign group's empty domain cannot reach them,
/// and closing the mapping drives the production retirement state machine:
/// detach, unit invalidation, device-cache invalidation, write drain and only
/// then pin release. The deliberately refused first device-cache step leaves
/// the translation stale in the device's own cache, proving why the order is
/// mandatory; the completed retirement makes the address fault and only then
/// permits safe reuse.
func makeDmaIsolationCase() -> HostedCase {
  HostedCase(
    key: "device.dma-isolation", suite: HostedSuiteName.devices,
    title: "kernel DMA isolation, retirement ordering and safe IOVA reuse",
    cpuCount: 1, lineCount: 1
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var failures: [String] = []
      let machine = context.machine
      guard let rig = HostedDmaConformanceRig.make(machine: machine) else {
        return .notVerified("the hosted IOMMU or kernel DMA records could not be built")
      }
      let unit = rig.iommu
      let pages = DmaConformancePages()
      let lease = GroupLease(node: 1, group: 7, process: 2, epoch: 1)
      let neighbourLease = GroupLease(node: 2, group: 8, process: 2, epoch: 1)
      let page = rig.dma.unit.pageBytes

      // Before the lease is attached the requester is blocked as a stream
      // with no domain, however plausible the address it names is.
      let prelease = dmaRead(unit, device: 0x108, address: page, count: 1)
      if prelease.moved != 0
        || !dmaFault(unit, device: 0x108, address: page, write: false, reason: .noDomain)
      {
        failures.append("pre-lease-requester-not-blocked")
      }

      guard rig.attach(
        group: lease.group, epoch: lease.epoch, requesters: [0x108, 0x109], deviceCaches: true),
        rig.attach(
          group: neighbourLease.group, epoch: neighbourLease.epoch, requesters: [0x110],
          deviceCaches: false)
      else { return .notVerified("the production group attachment refused the hosted unit") }

      var occupied: [DeviceRange] = []
      func choose(_ bytes: UInt64) -> UInt64? {
        for _ in 0..<16 {
          guard let word = rig.dma.randomWord() else { return nil }
          if case .selected(let address) = chooseDmaAddress(
            rig.dma.unit.aperture, bytes, page, word, occupied)
          {
            occupied.append(DeviceRange(base: address, length: bytes))
            return address
          }
        }
        return nil
      }
      guard let readAddress = choose(page), let writeAddress = choose(page),
        let unusedAddress = choose(page)
      else { return .notVerified("the production DMA address choice found no IOVA") }

      let readFrame = pages.frame(pageBytes: Int(page))
      let writeFrame = pages.frame(pageBytes: Int(page))
      let replacementFrame = pages.frame(pageBytes: Int(page))
      let readPattern = (0..<64).map { UInt8(($0 * 19 + 7) & 0xff) }
      let writePattern = (0..<32).map { UInt8(0xa0 + $0) }
      let replacementPattern = (0..<64).map { UInt8(($0 * 31 + 3) & 0xff) }
      if !pages.store(frame: readFrame, bytes: readPattern)
        || !pages.store(frame: replacementFrame, bytes: replacementPattern)
      {
        return .notVerified("the DMA evidence frames could not be prepared")
      }

      rig.dma.pins.register(pin: 1, frames: [readFrame])
      if !rig.dma.map(
        lease: lease, address: readAddress, pin: 1,
        span: DmaSpan(offset: 0, bytes: page, access: .deviceRead), memoryReadable: true)
      {
        failures.append("device-read-mapping-refused")
      }
      rig.dma.pins.register(pin: 2, frames: [writeFrame])
      if !rig.dma.map(
        lease: lease, address: writeAddress, pin: 2,
        span: DmaSpan(offset: 0, bytes: page, access: .deviceWrite), memoryReadable: false)
      {
        failures.append("device-write-mapping-refused")
      }

      // The function and its alias reach exactly the bytes of the readable
      // mapping. The page after nothing was mapped refuses in both directions.
      let firstRead = dmaRead(unit, device: 0x108, address: readAddress, count: 64)
      let aliasRead = dmaRead(unit, device: 0x109, address: readAddress, count: 64)
      if firstRead.moved != 64 || firstRead.bytes != readPattern
        || aliasRead.moved != 64 || aliasRead.bytes != readPattern
      {
        failures.append("mapped-read-not-exact")
      }
      if unit.takeFault() != nil { failures.append("unexpected-fault-for-mapped-read") }
      let outsideRead = dmaRead(unit, device: 0x108, address: unusedAddress, count: 1)
      if outsideRead.moved != 0
        || !dmaFault(
          unit, device: 0x108, address: unusedAddress, write: false, reason: .notMapped)
      {
        failures.append("unmapped-read-reached-memory")
      }
      if dmaWrite(unit, device: 0x108, address: unusedAddress, bytes: [0xff]) != 0
        || !dmaFault(
          unit, device: 0x108, address: unusedAddress, write: true, reason: .notMapped)
      {
        failures.append("unmapped-write-reached-memory")
      }

      // Direction is exact: a device-read page cannot be written and a
      // device-write page is not implicitly readable on this unit.
      if dmaWrite(unit, device: 0x108, address: readAddress, bytes: [0xff]) != 0
        || !dmaFault(unit, device: 0x108, address: readAddress, write: true, reason: .permission)
        || pages.bytes(frame: readFrame, count: 64) != readPattern
      {
        failures.append("read-direction-not-enforced")
      }
      let forbiddenRead = dmaRead(unit, device: 0x108, address: writeAddress, count: 1)
      if forbiddenRead.moved != 0
        || !dmaFault(unit, device: 0x108, address: writeAddress, write: false, reason: .permission)
      {
        failures.append("write-only-page-became-readable")
      }
      if dmaWrite(unit, device: 0x108, address: writeAddress, bytes: writePattern)
        != writePattern.count
        || pages.bytes(frame: writeFrame, count: writePattern.count) != writePattern
      {
        failures.append("write-only-page-did-not-take-exact-write")
      }
      if unit.takeFault() != nil { failures.append("unexpected-fault-for-device-write") }

      // The neighbouring group has its own empty domain: the same IOVA is
      // not a window into the first group's memory in either direction.
      let neighbourRead = dmaRead(unit, device: 0x110, address: readAddress, count: 1)
      if neighbourRead.moved != 0
        || !dmaFault(unit, device: 0x110, address: readAddress, write: false, reason: .notMapped)
      {
        failures.append("neighbour-read-crossed-domain")
      }
      if dmaWrite(unit, device: 0x110, address: readAddress, bytes: [0xee]) != 0
        || !dmaFault(unit, device: 0x110, address: readAddress, write: true, reason: .notMapped)
      {
        failures.append("neighbour-write-crossed-domain")
      }

      func runRetirement(_ retirement: inout DmaRetirement, refuseDeviceFlush: Bool = false)
        -> Bool
      {
        var refused = false
        return retirement.retire(
          { _, base, bytes in
            rig.dma.detach(
              group: lease.group, epoch: lease.epoch, base: base, bytes: bytes)
          },
          { _, base, bytes in
            rig.dma.invalidateTranslations(
              group: lease.group, epoch: lease.epoch, base: base, bytes: bytes)
          },
          { _, base, bytes in
            if refuseDeviceFlush && !refused {
              refused = true
              return false
            }
            return rig.dma.invalidateDeviceCaches(
              group: lease.group, epoch: lease.epoch, base: base, bytes: bytes)
          },
          { _, base, bytes in
            rig.dma.drainWrites(
              group: lease.group, epoch: lease.epoch, base: base, bytes: bytes)
          },
          { pin in rig.dma.release(.memoryPin(pin)) })
      }

      // Close the readable mapping. Refusing the device-cache flush once is
      // not a simulated device defect outside the case: it is how the
      // production resumable retirement machine is held at the exact hazard
      // point. The table entry and the unit cache are gone, yet the device's
      // own cache still reads the old page, so the pin must survive.
      var retirement = DmaRetirement(
        domain: lease.group, pin: 1, base: readAddress, bytes: page, phase: .mapped)
      if runRetirement(&retirement, refuseDeviceFlush: true) || retirement.phase != .ioFlushed {
        failures.append("retirement-did-not-stop-at-device-cache-flush")
      }
      let staleRead = dmaRead(unit, device: 0x108, address: readAddress, count: 64)
      if staleRead.moved != 64 || staleRead.bytes != readPattern {
        failures.append("stale-device-cache-did-not-preserve-pre-invalidation-access")
      }
      if rig.dma.pins.wasReleased(1) {
        failures.append("pin-released-before-device-cache-invalidation")
      }

      if !runRetirement(&retirement) || retirement.phase != .released {
        failures.append("retirement-did-not-complete")
      }
      let retiredRead = dmaRead(unit, device: 0x108, address: readAddress, count: 1)
      if retiredRead.moved != 0
        || !dmaFault(unit, device: 0x108, address: readAddress, write: false, reason: .notMapped)
      {
        failures.append("retired-mapping-remained-reachable")
      }
      if !rig.dma.pins.wasReleased(1) {
        failures.append("pin-not-released-after-complete-retirement")
      }

      // Only the completed sequence may reuse the address. The replacement
      // is a different frame and the device reads its bytes, not stale ones.
      rig.dma.pins.register(pin: 3, frames: [replacementFrame])
      if !rig.dma.map(
        lease: lease, address: readAddress, pin: 3,
        span: DmaSpan(offset: 0, bytes: page, access: .deviceRead), memoryReadable: true)
      {
        failures.append("completed-retirement-address-could-not-be-reused")
      }
      let replacementRead = dmaRead(unit, device: 0x108, address: readAddress, count: 64)
      if replacementRead.moved != 64 || replacementRead.bytes != replacementPattern {
        failures.append("reused-address-read-stale-or-wrong-frame")
      }
      if unit.takeFault() != nil { failures.append("unexpected-fault-for-reused-address") }

      // Retire the remaining mappings through the same production machine,
      // then the group's requesters. After the lease ends every stream is
      // blocked again, including the alias that shared the domain.
      var writeRetirement = DmaRetirement(
        domain: lease.group, pin: 2, base: writeAddress, bytes: page, phase: .mapped)
      var replacementRetirement = DmaRetirement(
        domain: lease.group, pin: 3, base: readAddress, bytes: page, phase: .mapped)
      if !runRetirement(&writeRetirement) || !runRetirement(&replacementRetirement) {
        failures.append("remaining-mappings-did-not-retire")
      }
      if rig.domains.pages(group: lease.group, epoch: lease.epoch) != 0 {
        failures.append("group-page-accounting-not-empty")
      }
      if !rig.domains.detach(group: lease.group, unit: &rig.dma.unit) {
        failures.append("group-requesters-did-not-detach")
      }
      let ended = dmaRead(unit, device: 0x108, address: readAddress, count: 1)
      let requesterFaulted = dmaFault(
        unit, device: 0x108, address: readAddress, write: false, reason: .noDomain)
      let aliasEnded = dmaRead(unit, device: 0x109, address: readAddress, count: 1)
      let aliasFaulted = dmaFault(
        unit, device: 0x109, address: readAddress, write: false, reason: .noDomain)
      if ended.moved != 0 || !requesterFaulted {
        failures.append("retired-requester-remained-attached")
      }
      if aliasEnded.moved != 0 || !aliasFaulted {
        failures.append("retired-alias-remained-attached")
      }
      _ = rig.domains.detach(group: neighbourLease.group, unit: &rig.dma.unit)

      return deviceOutcome("dma-isolation", failures, machineFaults: machine.frameFaultCount)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

/// `device.interrupts`: enumeration discovers the hierarchy with
/// tarwin-device's own ECAM walk and probe, the production MSI and MSI-X
/// programming sequencers enable exactly the vectors the machine's
/// remapping then delivers on the target CPU, masked vectors pend rather
/// than deliver, activation refuses a substituted message without
/// publishing it, and the wired pin delivers, masks in service and
/// re-delivers a level after completion.
func makeInterruptDeliveryCase() -> HostedCase {
  HostedCase(
    key: "device.interrupts", suite: HostedSuiteName.devices,
    title: "production MSI, MSI-X and pin interrupt delivery through the remapper",
    cpuCount: 1, lineCount: 4, messageVectorCount: 16
  ) { context in
    guard let outcome = context.onCPU(0, {
      () -> HostedCaseOutcome in
      var failures: [String] = []
      let machine = context.machine

      guard let bridge = HostedPCIHostBridge(
        machine: machine, firstBus: 0, lastBus: 7,
        memoryBase: 0x8000_0000, memoryBytes: 0x1000_0000),
        let msiPort = bridge.addRootPort(device: 1),
        let msixPort = bridge.addRootPort(device: 2)
      else { return .notVerified("the hosted hierarchy could not be built") }

      let card = DeviceSuiteCard()
      guard let msiBar = HostedPCIBar(byteCount: 0x1000, registers: card)
      else { return .notVerified("the endpoint BARs could not be described") }
      var msiDescription = HostedPCIFunctionDescription(
        vendor: 0x1af4, device: 0x1001, classCode: 0x01_0802)
      msiDescription.messageVectors = 4
      msiDescription.interruptLine = 2
      msiDescription.bars[0] = msiBar
      var msixDescription = HostedPCIFunctionDescription(
        vendor: 0x1af4, device: 0x1002, classCode: 0x01_0802)
      msixDescription.messageTableVectors = 4
      msixDescription.messageTableBar = 0

      guard let msiEndpoint = bridge.insert(msiDescription, below: msiPort),
        let msixEndpoint = bridge.insert(msixDescription, below: msixPort)
      else { return .notVerified("the hosted endpoints could not be inserted") }
      machine.advanceCounter(by: 100_000_000)

      var enumeration = HostedPCIEnumeration(bridge: bridge)
      var access = enumeration.configurationAccess
      guard let msiPortRequester = msiPort.address?.requester,
        let msixPortRequester = msixPort.address?.requester
      else { return .notVerified("the hierarchy did not number its ports") }

      // Enumeration policy numbers the buses and opens the apertures, as on
      // hardware: bus 0 primary, 1 and 2 secondary below the two root ports.
      // An endpoint's requester exists only once the port above it has been
      // numbered, exactly as on hardware.
      access.write32(
        segment: bridge.segment, requester: msiPortRequester, offset: 0x18,
        value: 0 | 1 << 8 | 1 << 16)
      access.write32(
        segment: bridge.segment, requester: msixPortRequester, offset: 0x18,
        value: 0 | 2 << 8 | 2 << 16)
      guard let msiRequester = msiEndpoint.address?.requester,
        let msixRequester = msixEndpoint.address?.requester
      else { return .notVerified("the hierarchy did not number its functions") }
      access.write32(
        segment: bridge.segment, requester: msiPortRequester, offset: 0x20,
        value: 0x8000_8000)
      access.write32(
        segment: bridge.segment, requester: msixPortRequester, offset: 0x20,
        value: 0x8000_8000)
      access.write32(segment: bridge.segment, requester: msiPortRequester, offset: 4, value: 6)
      access.write32(segment: bridge.segment, requester: msixPortRequester, offset: 4, value: 6)
      access.write32(segment: bridge.segment, requester: msiRequester, offset: 4, value: 6)
      access.write32(segment: bridge.segment, requester: msixRequester, offset: 4, value: 6)
      access.write32(
        segment: bridge.segment, requester: msixRequester, offset: 0x10, value: 0x8000_4000)

      // Production enumeration: the walk visits both ports and both
      // endpoints and the probe reads the pin, the identities and the port
      // types.
      var scratch = PciWalkScratch()
      var visited: [PciFunction] = []
      guard enumeration.visitFunctions(scratch: &scratch, visit: { function in
        visited.append(function)
        return true
      })
      else { return .notVerified("the production ECAM walk refused the hierarchy") }
      if visited.count != 4 { failures.append("enumeration-walk-count") }
      var bridges = 0
      var endpoints = 0
      var pins = 0
      var identities = 0
      for visit in visited {
        let evidence = enumeration.probe(function: visit)
        if evidence.isBridge {
          bridges += 1
          if evidence.portType != .rootPort { failures.append("probe-port-type") }
        } else {
          endpoints += 1
          if evidence.portType != .endpoint { failures.append("probe-endpoint-type") }
          if evidence.interruptPin == 1 { pins += 1 }
          if visit.identity == 0x1001_1af4 || visit.identity == 0x1002_1af4 {
            identities += 1
          }
        }
      }
      if bridges != 2 || endpoints != 2 { failures.append("probe-function-population") }
      if pins != 1 { failures.append("probe-interrupt-pin") }
      if identities != 2 { failures.append("probe-endpoint-identities") }

      // The interrupt evidence: every delivery the machine makes on the
      // CPU the case runs on.
      let log = DeviceInterruptLog()
      machine.setInterruptHandler { interrupt in
        if case .line(let vector) = interrupt.source {
          log.append(cpu: interrupt.cpu, vector: vector, sequence: interrupt.sequence)
        }
      }
      machine.restoreInterrupts(0)

      // The wired pin: the asserted level delivers once and is masked in
      // service; completing that exact delivery unmasks, and the still
      // asserted level delivers again.
      guard machine.enableLine(2, target: 0, trigger: .level) else {
        return .notVerified("the machine refused the pin line")
      }
      let beforePin = log.vectors.count
      if !msiEndpoint.setInterruptPin(asserted: true) {
        failures.append("pin-assertion-refused")
      }
      machine.pollInterrupts()
      if log.vectors.count - beforePin != 1 {
        failures.append("pin-first-delivery")
      }
      if !machine.lineInService(2) { failures.append("pin-not-masked-in-service") }
      machine.pollInterrupts()
      if log.vectors.count - beforePin != 1 {
        failures.append("pin-redelivered-while-in-service")
      }
      guard let pinSequence = log.sequence(of: 2) else {
        return .notVerified("the pin delivery carried no sequence")
      }
      if !machine.completeLine(2, sequence: pinSequence) {
        failures.append("pin-completion-refused")
      }
      machine.pollInterrupts()
      if log.vectors.count - beforePin != 2 {
        failures.append("pin-level-redelivery-after-completion")
      }
      if msiEndpoint.setInterruptPin(asserted: false),
        let secondSequence = log.sequence(of: 2)
      {
        _ = machine.completeLine(2, sequence: secondSequence)
        machine.pollInterrupts()
      }
      if log.vectors.count - beforePin != 2 {
        failures.append("pin-deasserted-level-redelivered")
      }

      // MSI: production programming of four vectors, pending while masked,
      // exact delivery after activation, no republication of a substituted
      // message.
      let msiSlot = bridge.messageSlot(requester: msiRequester)
      guard let msiVectors = machine.allocateMessageVectors(slot: msiSlot, count: 4, target: 0),
        let msiAssignment = MsiVectorAssignment(
          count: 4, messageAddress: HostedPCIHostBridge.messageAddress,
          messageData: UInt16(msiVectors[0]))
      else { return .notVerified("the machine refused the MSI vector allocation") }
      let msiCapability = MsiCapability(
        offset: 0x50, capableVectorCount: 4, uses64BitAddress: true,
        perVectorMasking: true, maskOffset: 0x60, pendingOffset: 0x64)
      guard var msiPlatform = HostedPCIMsiConfig(bridge: bridge, requester: msiRequester),
        var msiProgramming = MsiVectorProgramming(
          capability: msiCapability, assignment: msiAssignment)
      else { return .notVerified("the MSI programming sequence could not be built") }
      if !msiProgramming.advance(platform: &msiPlatform) {
        failures.append("msi-programming-sequence")
      }
      if msiEndpoint.signalMessage(2) != .pending {
        failures.append("msi-masked-vector-not-pending")
      }
      guard var msiActivation = MsiVectorActivation(
        capability: msiCapability, assignment: msiAssignment, vector: 2)
      else { return .notVerified("the MSI activation sequence could not be built") }
      if !msiActivation.advance(platform: &msiPlatform) {
        failures.append("msi-activation-sequence")
      }
      let msiBaseline = log.vectors.count
      machine.pollInterrupts()
      if Array(log.vectors[msiBaseline...]) != [msiVectors[2]] {
        failures.append("msi-delivery-exact-on-target")
      }

      // A substituted message is not unmasked by mistake: production
      // activation verifies first and leaves the vector masked.
      if msiEndpoint.signalMessage(1) != .pending {
        failures.append("msi-second-vector-not-pending")
      }
      access.write32(
        segment: bridge.segment, requester: msiRequester, offset: 0x5c, value: 0)
      guard var wrongActivation = MsiVectorActivation(
        capability: msiCapability, assignment: msiAssignment, vector: 1)
      else { return .notVerified("the MSI activation sequence could not be rebuilt") }
      if wrongActivation.advance(platform: &msiPlatform) {
        failures.append("msi-substituted-message-activated")
      }
      machine.pollInterrupts()
      if Array(log.vectors[msiBaseline...]) != [msiVectors[2]] {
        failures.append("msi-substituted-message-delivered")
      }

      // MSI-X: batch programming leaves entries masked, activation proves
      // and publishes each entry, and delivery is exactly the programmed
      // vector in activation order.
      let msixTable = MsiXBarStructure(barIndex: 0, offset: 0, bytes: 64)
      let msixCapability = MsiXCapability(
        offset: 0x70, tableSize: 4, table: msixTable,
        pendingBits: MsiXBarStructure(barIndex: 0, offset: 4096, bytes: 8))
      let msixSlot = bridge.messageSlot(requester: msixRequester)
      guard let msixVectors = machine.allocateMessageVectors(slot: msixSlot, count: 2, target: 0),
        let firstEntry = MsiXVectorAssignment(
          vector: 0, messageAddress: HostedPCIHostBridge.messageAddress,
          messageData: UInt32(msixVectors[0])),
        let thirdEntry = MsiXVectorAssignment(
          vector: 2, messageAddress: HostedPCIHostBridge.messageAddress,
          messageData: UInt32(msixVectors[1])),
        var msixPlatform = HostedPCIMsiXTable(
          bridge: bridge, requester: msixRequester, capability: msixCapability)
      else { return .notVerified("the machine refused the MSI-X vector allocation") }
      var assignments = [thirdEntry, firstEntry]
      let msixProgrammed: Bool = assignments.withUnsafeMutableBufferPointer { buffer in
        guard var programming = MsiXVectorProgramming(
          capability: msixCapability, assignments: buffer)
        else { return false }
        return programming.advance(platform: &msixPlatform)
      }
      if !msixProgrammed { failures.append("msix-programming-sequence") }
      if msixEndpoint.signalMessage(0) != .pending {
        failures.append("msix-masked-entry-not-pending")
      }
      guard var firstActivation = MsiXEntryActivation(
        capability: msixCapability, assignment: firstEntry),
        var thirdActivation = MsiXEntryActivation(
          capability: msixCapability, assignment: thirdEntry)
      else { return .notVerified("the MSI-X activation sequences could not be built") }
      if !firstActivation.advance(platform: &msixPlatform) {
        failures.append("msix-first-activation")
      }
      machine.pollInterrupts()
      if Array(log.vectors[msiBaseline...]) != [msiVectors[2], msixVectors[0]] {
        failures.append("msix-first-delivery")
      }
      if msixEndpoint.signalMessage(2) != .pending {
        failures.append("msix-third-entry-not-pending")
      }
      if !thirdActivation.advance(platform: &msixPlatform) {
        failures.append("msix-third-activation")
      }
      machine.pollInterrupts()
      if Array(log.vectors[msiBaseline...]) != [msiVectors[2], msixVectors[0], msixVectors[1]] {
        failures.append("msix-delivery-order")
      }

      return deviceOutcome(
        "interrupt-delivery", failures, machineFaults: machine.frameFaultCount)
    })
    else { return .notVerified("the machine refused the cpu entry") }
    return outcome
  }
}

func deviceCases() -> [HostedCase] {
  [
    makeDmaIsolationCase(),
    makeInterruptDeliveryCase(),
    makeDeviceRestartUnderLoadCase(),
    makeHotplugRemovalCase(),
    makeHostedNVMeDriverCase(), makeHostedDeviceInterruptCase(),
    makeHostedDeviceFirmwareCase(), makeHostedDoorbellCase(),
  ]
}
