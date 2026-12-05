import Testing

@testable import TVMM

private func iommuMachine(maxMappings: Int = 8) -> VirtioIommuMachine {
  VirtioIommuMachine(
    inputStart: 0, inputEnd: 0xffff_ffff, domainStart: 1, domainEnd: 64,
    pageSize: 4096, maxMappingsPerDomain: maxMappings,
    ram: GuestAperture(base: 0, length: 1 << 20))!
}

private func iommuRequest(_ type: UInt8, _ body: [(offset: Int, value: UInt64, width: Int)], length: Int)
  -> [UInt8]
{
  var bytes = [UInt8](repeating: 0, count: length)
  bytes[0] = type
  for field in body {
    for index in 0..<field.width {
      bytes[field.offset + index] = UInt8(truncatingIfNeeded: field.value >> UInt64(index * 8))
    }
  }
  return bytes
}

private func attachRequest(domain: UInt32, endpoint: UInt32, flags: UInt64 = 0, reserved: UInt8 = 0)
  -> [UInt8]
{
  var request = iommuRequest(
    1,
    [(4, UInt64(domain), 4), (8, UInt64(endpoint), 4), (12, flags, 4)],
    length: 20)
  request[16] = reserved
  return request
}

private func mapRequest(domain: UInt32, start: UInt64 = 0x1000, end: UInt64 = 0x1fff,
  physical: UInt64 = 0x4000, flags: UInt64 = 3) -> [UInt8]
{
  iommuRequest(
    3,
    [(4, UInt64(domain), 4), (8, start, 8), (16, end, 8), (24, physical, 8), (32, flags, 4)],
    length: 36)
}

private func unmapRequest(domain: UInt32, start: UInt64 = 0x1000, end: UInt64 = 0x1fff) -> [UInt8]
{
  iommuRequest(
    4,
    [(4, UInt64(domain), 4), (8, start, 8), (16, end, 8)],
    length: 28)
}

private func detachRequest(domain: UInt32, endpoint: UInt32, reserved: UInt8 = 0) -> [UInt8] {
  var request = iommuRequest(
    2,
    [(4, UInt64(domain), 4), (8, UInt64(endpoint), 4)],
    length: 20)
  request[12] = reserved
  return request
}

private func exists(_ endpoint: UInt32) -> Bool { endpoint == 8 || endpoint == 9 }

private func probeRequest(endpoint: UInt32, reservedByte: UInt8 = 0) -> [UInt8] {
  var request = [UInt8](repeating: 0, count: 72)
  request[0] = 5
  for index in 0..<4 {
    request[4 + index] = UInt8(truncatingIfNeeded: endpoint >> UInt32(index * 8))
  }
  request[8] = reservedByte
  return request
}

private func expectedReservedProperty(subtype: UInt8, start: UInt64, end: UInt64) -> [UInt8] {
  var bytes: [UInt8] = [1, 0, 20, 0, subtype, 0, 0, 0]
  for index in 0..<8 {
    bytes.append(UInt8(truncatingIfNeeded: start >> UInt64(index * 8)))
  }
  for index in 0..<8 {
    bytes.append(UInt8(truncatingIfNeeded: end >> UInt64(index * 8)))
  }
  return bytes
}

@Test func virtioIommuProbePublishesCanonicalReservedMemoryProperties() throws {
  let machine = iommuMachine()
  let reserved = try #require(
    VirtioIommuReservedMemory(subtype: 0, start: 0x1000, end: 0x1fff))
  let msi = try #require(
    VirtioIommuReservedMemory(subtype: 1, start: 0x8000, end: 0x8fff))
  let answer = try #require(
    machine.probe(
      probeRequest(endpoint: 8, reservedByte: 99), endpointExists: exists,
      reservedMemory: { _ in [msi, reserved] }))
  #expect(answer.status == 0)
  #expect(answer.properties.count == VirtioIommuMachine.probeSize)
  #expect(
    Array(answer.properties[0..<24])
      == expectedReservedProperty(subtype: 0, start: 0x1000, end: 0x1fff))
  #expect(
    Array(answer.properties[24..<48])
      == expectedReservedProperty(subtype: 1, start: 0x8000, end: 0x8fff))
  #expect(answer.properties[48...].allSatisfy { $0 == 0 })

  let missing = try #require(
    machine.probe(
      probeRequest(endpoint: 10), endpointExists: exists, reservedMemory: { _ in [] }))
  #expect(missing.status == 6)
  #expect(missing.properties.allSatisfy { $0 == 0 })
  #expect(
    machine.probe(
      Array(probeRequest(endpoint: 8).dropLast()), endpointExists: exists,
      reservedMemory: { _ in [] }) == nil)
}

@Test func virtioIommuProbeRejectsUnrepresentableOrIncoherentHostProperties() throws {
  let machine = iommuMachine()
  let region = try #require(VirtioIommuReservedMemory(subtype: 0, start: 0x1000, end: 0x1fff))
  let overlapping = try #require(VirtioIommuReservedMemory(subtype: 0, start: 0x1800, end: 0x27ff))
  let msi = try #require(VirtioIommuReservedMemory(subtype: 1, start: 0x8000, end: 0x8fff))
  let msi2 = try #require(VirtioIommuReservedMemory(subtype: 1, start: 0x9000, end: 0x9fff))

  let overlap = try #require(
    machine.probe(
      probeRequest(endpoint: 8), endpointExists: exists,
      reservedMemory: { _ in [region, overlapping] }))
  #expect(overlap.status == 3)
  #expect(overlap.properties.allSatisfy { $0 == 0 })

  let duplicateMsi = try #require(
    machine.probe(
      probeRequest(endpoint: 8), endpointExists: exists,
      reservedMemory: { _ in [msi, msi2] }))
  #expect(duplicateMsi.status == 3)

  let tooMany = try #require(
    machine.probe(
      probeRequest(endpoint: 8), endpointExists: exists,
      reservedMemory: { _ in [VirtioIommuReservedMemory](repeating: region, count: 22) }))
  #expect(tooMany.status == 4)
}

@Test func virtioIommuAttachCompatibilityAndMapReservedMemoryValidation() throws {
  var machine = iommuMachine()
  let reserved = try #require(
    VirtioIommuReservedMemory(subtype: 0, start: 0x1000, end: 0x1fff))
  let other = try #require(VirtioIommuReservedMemory(subtype: 0, start: 0x2000, end: 0x2fff))
  var installed = 0
  func install(_ domains: [VirtioIommuDomainState]) -> Bool {
    installed += 1
    return true
  }
  func properties(_ endpoint: UInt32) -> [VirtioIommuReservedMemory] {
    endpoint == 8 ? [reserved] : [other]
  }

  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: exists, reservedMemory: properties, install: install) == 0)
  #expect(machine.domains[0].endpointReservations[8] == [reserved])
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 9), mapUnmapNegotiated: true,
      endpointExists: exists, reservedMemory: properties, install: install) == 2)
  #expect(machine.domains.count == 1 && machine.domains[0].endpoints == [8])

  // A MAP overlapping the endpoint's reserved virtual addresses fails before
  // host installation; a disjoint mapping remains available.
  #expect(
    machine.command(
      mapRequest(domain: 1), mapUnmapNegotiated: true,
      endpointExists: exists, reservedMemory: properties, install: install) == 5)
  #expect(machine.domains[0].translations.maps.isEmpty)
  #expect(installed == 1)
  #expect(
    machine.command(
      mapRequest(domain: 1, start: 0x4000, end: 0x4fff, physical: 0x4000),
      mapUnmapNegotiated: true, endpointExists: exists, reservedMemory: properties,
      install: install) == 0)
  #expect(machine.domains[0].translations.maps.count == 1)
}

@Test func virtioIommuProbeCostDoesNotGrowWithCommandHistory() throws {
  var machine = iommuMachine()
  let region = try #require(VirtioIommuReservedMemory(subtype: 0, start: 0x1000, end: 0x1fff))
  func install(_ domains: [VirtioIommuDomainState]) -> Bool { true }
  for endpoint in [UInt32(8), UInt32(9)] {
    #expect(
      machine.command(
        attachRequest(domain: endpoint == 8 ? 1 : 2, endpoint: endpoint),
        mapUnmapNegotiated: true, endpointExists: exists,
        reservedMemory: { _ in [region] }, install: install) == 0)
  }
  let startTime = ContinuousClock.now
  var checksum = 0
  for _ in 0..<200 {
    let answer = machine.probe(
      probeRequest(endpoint: 8), endpointExists: exists, reservedMemory: { _ in [region] })
    checksum += Int(answer?.status ?? 99) + (answer?.properties.count ?? 0)
  }
  #expect(ContinuousClock.now - startTime < .milliseconds(20))
  #expect(checksum == 200 * VirtioIommuMachine.probeSize)
}

@Test func virtioIommuDetachUsesTheWholeArchitecturalReadableRequest() {
  var machine = iommuMachine()
  func install(_ domains: [VirtioIommuDomainState]) -> Bool { true }
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
  #expect(
    machine.command(
      Array(detachRequest(domain: 1, endpoint: 8).dropLast()), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == nil)
  #expect(
    machine.command(
      detachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
}

@Test func virtioIommuAttachMapUnmapAndDetachCommitExactSnapshots() {
  var machine = iommuMachine()
  var snapshots: [[VirtioIommuDomainState]] = []
  func install(_ domains: [VirtioIommuDomainState]) -> Bool {
    snapshots.append(domains)
    return true
  }

  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
  #expect(machine.domains.count == 1 && machine.domains[0].endpoints == [8])
  #expect(snapshots.count == 1 && snapshots[0].count == 1)

  #expect(
    machine.command(
      mapRequest(domain: 1), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
  #expect(machine.domains[0].translations.maps.count == 1)
  let translation = machine.domains[0].translations.maps[0]
  #expect(
    translation.start == 0x1000 && translation.end == 0x1fff
      && translation.physical == 0x4000 && translation.flags == 3)

  #expect(
    machine.command(
      unmapRequest(domain: 1), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
  #expect(machine.domains[0].translations.maps.isEmpty)

  #expect(
    machine.command(
      detachRequest(domain: 1, endpoint: 8, reserved: 99), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
  #expect(machine.domains.isEmpty)
}

@Test func virtioIommuMovesEndpointsWithoutDuplicationAndRejectsBeforeEffects() {
  var machine = iommuMachine()
  var installAllowed = true
  func install(_ domains: [VirtioIommuDomainState]) -> Bool { installAllowed }

  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 9), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
  #expect(machine.domains.count == 1 && machine.domains[0].endpoints == [8, 9])

  #expect(
    machine.command(
      attachRequest(domain: 2, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
  #expect(machine.domains.count == 2)
  #expect(machine.domains[0].endpoints == [9] && machine.domains[1].endpoints == [8])

  installAllowed = false
  #expect(
    machine.command(
      attachRequest(domain: 3, endpoint: 9), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 3)
  #expect(machine.domains.count == 2)
  #expect(machine.domains[0].endpoints == [9] && machine.domains[1].endpoints == [8])

  #expect(
    machine.command(
      attachRequest(domain: 3, endpoint: 9, flags: 1), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 4)
  #expect(
    machine.command(
      attachRequest(domain: 65, endpoint: 9), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 5)
  #expect(
    machine.command(
      attachRequest(domain: 3, endpoint: 10), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 6)
  #expect(machine.domains.count == 2)
}

@Test func virtioIommuMapValidationAndMalformedFramesHaveNoDeviceEffects() {
  var machine = iommuMachine()
  func install(_ domains: [VirtioIommuDomainState]) -> Bool { true }
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)

  #expect(
    machine.command(
      mapRequest(domain: 1), mapUnmapNegotiated: false,
      endpointExists: exists, install: install) == 2)
  #expect(
    machine.command(
      mapRequest(domain: 2), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 6)
  #expect(
    machine.command(
      mapRequest(domain: 1, end: 0x1_0000_0000), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 5)
  #expect(
    machine.command(
      mapRequest(domain: 1, flags: 4), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 4)
  #expect(machine.domains.count == 1 && machine.domains[0].translations.maps.isEmpty)

  #expect(
    machine.command(
      [9, 0, 0, 0], mapUnmapNegotiated: true, endpointExists: exists, install: install) == nil)
  #expect(
    machine.command(
      Array(attachRequest(domain: 1, endpoint: 8).dropLast()), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == nil)
}


@Test func virtioIommuMmioMappingsRequireFeatureAndAuthorizedApertures() throws {
  var machine = iommuMachine()
  func install(_ domains: [VirtioIommuDomainState]) -> Bool { true }
  let aperture = try #require(VirtioIommuMemoryAperture(start: 0x20_0000, end: 0x20_3fff))
  let apertures: (UInt32) -> [VirtioIommuMemoryAperture] = { _ in [aperture] }
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: exists, mmioApertures: apertures, install: install) == 0)

  // The feature gate rejects MMIO flags before any address validation or host
  // installation, even when machine composition authorizes the aperture.
  #expect(
    machine.command(
      mapRequest(domain: 1, physical: aperture.start, flags: 7),
      mapUnmapNegotiated: true, mmioNegotiated: false,
      endpointExists: exists, mmioApertures: apertures, install: install) == 4)
  // Unknown flag bits are still invalid, and authorized apertures are exact
  // page-granular extents rather than broad device-memory hints.
  #expect(
    machine.command(
      mapRequest(domain: 1, physical: aperture.start, flags: 11),
      mapUnmapNegotiated: true, mmioNegotiated: true,
      endpointExists: exists, mmioApertures: apertures, install: install) == 4)
  #expect(
    machine.command(
      mapRequest(domain: 1, start: 0x1000, end: 0x2fff, physical: aperture.end - 4095, flags: 7),
      mapUnmapNegotiated: true, mmioNegotiated: true,
      endpointExists: exists, mmioApertures: apertures, install: install) == 5)
  #expect(
    machine.command(
      mapRequest(domain: 1, physical: aperture.start + 2048, flags: 7),
      mapUnmapNegotiated: true, mmioNegotiated: true,
      endpointExists: exists, mmioApertures: apertures, install: install) == 5)
  #expect(machine.domains[0].translations.maps.isEmpty)

  #expect(
    machine.command(
      mapRequest(domain: 1, physical: aperture.start, flags: 7),
      mapUnmapNegotiated: true, mmioNegotiated: true,
      endpointExists: exists, mmioApertures: apertures, install: install) == 0)
  let translation = machine.domains[0].translations.maps[0]
  #expect(translation.physical == aperture.start && translation.flags == 7)

  // A normal RAM translation retains the RAM-only rule after an MMIO mapping:
  // aperture authorization does not silently expand ordinary DMA authority.
  #expect(
    machine.command(
      mapRequest(domain: 1, start: 0x3000, end: 0x3fff, physical: aperture.start, flags: 3),
      mapUnmapNegotiated: true, mmioNegotiated: true,
      endpointExists: exists, mmioApertures: apertures, install: install) == 5)
}

@Test func virtioIommuMmioApertureAttachmentValidationAndCompatibility() throws {
  var machine = iommuMachine()
  func install(_ domains: [VirtioIommuDomainState]) -> Bool { true }
  let first = try #require(VirtioIommuMemoryAperture(start: 0x20_0000, end: 0x20_3fff))
  let disjoint = try #require(VirtioIommuMemoryAperture(start: 0x21_0000, end: 0x21_0fff))
  func endpoints(_ endpoint: UInt32) -> Bool { endpoint == 8 || endpoint == 9 }

  // Misaligned, overlapping and RAM-intersecting aperture composition is
  // incoherent host state: attachment is DEVERR and publishes no endpoint.
  var apertureSets: [UInt32: [VirtioIommuMemoryAperture]] = [
    8: [try #require(VirtioIommuMemoryAperture(start: 0x20_0800, end: 0x20_4fff))]
  ]
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: endpoints,
      mmioApertures: { apertureSets[$0] ?? [] }, install: install) == 3)
  apertureSets[8] = [first, try #require(VirtioIommuMemoryAperture(start: 0x20_2000, end: 0x20_2fff))]
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: endpoints,
      mmioApertures: { apertureSets[$0] ?? [] }, install: install) == 3)
  apertureSets[8] = [try #require(VirtioIommuMemoryAperture(start: 0x8000, end: 0x8fff))]
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: endpoints,
      mmioApertures: { apertureSets[$0] ?? [] }, install: install) == 3)
  #expect(machine.domains.isEmpty)

  apertureSets[8] = [first, disjoint]
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: endpoints,
      mmioApertures: { apertureSets[$0] ?? [] }, install: install) == 0)
  #expect(machine.domains[0].endpointMmioApertures[8] == [first, disjoint])

  // Endpoints may share one domain only for the exact same canonical aperture
  // set. A different device-memory footprint is UNSUPP rather than implicitly
  // widened to the union or narrowed to the intersection.
  apertureSets[9] = [first]
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 9), mapUnmapNegotiated: true,
      endpointExists: endpoints,
      mmioApertures: { apertureSets[$0] ?? [] }, install: install) == 2)
  apertureSets[9] = [disjoint, first]
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 9), mapUnmapNegotiated: true,
      endpointExists: endpoints,
      mmioApertures: { apertureSets[$0] ?? [] }, install: install) == 0)
  #expect(machine.domains[0].endpoints == [8, 9])

  // The fixed composition bound keeps validation cost independent of host
  // history. Excessively fragmented aperture composition is DEVERR.
  apertureSets[9] = (0..<65).map {
    VirtioIommuMemoryAperture(
      start: 0x20_0000 + UInt64($0) * 8192,
      end: 0x20_0000 + UInt64($0) * 8192 + 4095)!
  }
  #expect(
    machine.command(
      attachRequest(domain: 2, endpoint: 9), mapUnmapNegotiated: true,
      endpointExists: endpoints,
      mmioApertures: { apertureSets[$0] ?? [] }, install: install) == 3)
}

private final class IommuHostFixture: IommuHost {
  let ram = GuestAperture(base: 0, length: 1 << 20)
  var memory: [UInt64: UInt8] = [:]
  var installed: [[VirtioIommuDomainState]] = []
  var installResult = true
  var reservations: [VirtioIommuReservedMemory] = []
  var apertures: [VirtioIommuMemoryAperture] = []

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func reset() -> Bool { true }
  func setBusMaster(_ enabled: Bool) -> Bool { true }
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    body()
  }
  func readByte(_ address: UInt64) -> UInt8 { memory[address] ?? 0 }
  func writeByte(_ address: UInt64, _ value: UInt8) { memory[address] = value }
  func endpointExists(_ endpoint: UInt32) -> Bool { endpoint == 8 }
  func reservedMemory(for endpoint: UInt32) -> [VirtioIommuReservedMemory] { reservations }
  func mmioApertures(for endpoint: UInt32) -> [VirtioIommuMemoryAperture] { apertures }
  func installTranslations(_ domains: [VirtioIommuDomainState]) -> Bool {
    installed.append(domains)
    return installResult
  }
  func schedule(waitingForHost: Bool) {}
  func inject(message: UInt64, data: UInt32) -> Bool { true }
  func setINTx(asserted: Bool) {}
  func load16Acquire(_ guest: UInt64) -> UInt16 { 0 }
  func store16Release(_ guest: UInt64, _ value: UInt16) {}
  func read(_ guest: UInt64, count: Int) -> [UInt8] { [] }
  func store32(_ guest: UInt64, _ value: UInt32) {}
  func beforeNotificationCheck() {}
}

@Test func virtioIommuUnmapFollowsWholeMappingBoundarySemantics() {
  var machine = iommuMachine()
  func install(_ domains: [VirtioIommuDomainState]) -> Bool { true }
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
  #expect(
    machine.command(
      mapRequest(domain: 1), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)

  // An unaligned range that covers the entire mapping succeeds and removes it.
  #expect(
    machine.command(
      unmapRequest(domain: 1, start: 0x800, end: 0x27ff), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
  #expect(machine.domains[0].translations.maps.isEmpty)

  #expect(
    machine.command(
      mapRequest(domain: 1), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
  // A boundary inside the mapping would split it: the command fails atomically.
  #expect(
    machine.command(
      unmapRequest(domain: 1, start: 0x1800, end: 0x27ff), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 5)
  #expect(machine.domains[0].translations.maps.count == 1)

  // Overlapping MAP is INVAL, distinct from a split-UNMAP RANGE failure.
  #expect(
    machine.command(
      mapRequest(domain: 1), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 4)
  #expect(machine.domains[0].translations.maps.count == 1)
}

@Test func virtioIommuWireReplyUsesExactTailAndPublishesAtomicState() {
  let host = IommuHostFixture()
  var machine = iommuMachine()
  let request = attachRequest(domain: 1, endpoint: 8)
  for (index, byte) in request.enumerated() { host.memory[0x1000 + UInt64(index)] = byte }
  let segments = [
    Segment(address: 0x1000, length: UInt64(request.count), writable: false),
    Segment(address: 0x2000, length: 4, writable: true),
  ]
  #expect(
    VirtioIOMMU.transfer(
      segments: segments, host: host, machine: &machine, mapUnmapNegotiated: true)
      == .complete(4))
  #expect(host.memory[0x2000] == 0 && host.memory[0x2001] == 0)
  #expect(machine.domains.count == 1 && host.installed.count == 1)

  for (index, byte) in request.enumerated() { host.memory[0x3000 + UInt64(index)] = byte }
  host.memory[0x3000] = 99
  let unknown = [
    Segment(address: 0x3000, length: UInt64(request.count), writable: false),
    Segment(address: 0x2004, length: 4, writable: true),
  ]
  #expect(
    VirtioIOMMU.transfer(
      segments: unknown, host: host, machine: &machine, mapUnmapNegotiated: true)
      == .complete(0))
  #expect(host.memory[0x2004] == nil)

  let mixed = [
    Segment(address: 0x2008, length: 4, writable: true),
    Segment(address: 0x1000, length: UInt64(request.count), writable: false),
  ]
  #expect(
    VirtioIOMMU.transfer(
      segments: mixed, host: host, machine: &machine, mapUnmapNegotiated: true) == .invalid)
}

@Test func virtioIommuProbeWireUsesFeatureGateExactPropertiesAndTail() throws {
  let host = IommuHostFixture()
  let region = try #require(VirtioIommuReservedMemory(subtype: 1, start: 0x8000, end: 0x8fff))
  host.reservations = [region]
  var machine = iommuMachine()
  let request = probeRequest(endpoint: 8)
  for (index, byte) in request.enumerated() { host.memory[0x1000 + UInt64(index)] = byte }
  for index in 0..<(VirtioIommuMachine.probeSize + 4) {
    host.memory[0x3000 + UInt64(index)] = 0xaa
  }
  let segments = [
    Segment(address: 0x1000, length: UInt64(request.count), writable: false),
    Segment(
      address: 0x3000, length: UInt64(VirtioIommuMachine.probeSize + 4), writable: true),
  ]

  #expect(
    VirtioIOMMU.transfer(
      segments: segments, host: host, machine: &machine, mapUnmapNegotiated: true,
      probeNegotiated: false) == .complete(0))
  #expect(host.memory[0x3000] == 0xaa)

  #expect(
    VirtioIOMMU.transfer(
      segments: segments, host: host, machine: &machine, mapUnmapNegotiated: true,
      probeNegotiated: true) == .complete(UInt64(VirtioIommuMachine.probeSize + 4)))
  let expected = expectedReservedProperty(subtype: 1, start: 0x8000, end: 0x8fff)
  for (index, byte) in expected.enumerated() { #expect(host.memory[0x3000 + UInt64(index)] == byte) }
  #expect(host.memory[0x3000 + 24] == 0)
  let tail = UInt64(VirtioIommuMachine.probeSize)
  #expect(host.memory[0x3000 + tail] == 0)
  #expect(host.memory[0x3000 + tail + 1] == 0)
  #expect(host.memory[0x3000 + tail + 2] == 0)
  #expect(host.memory[0x3000 + tail + 3] == 0)

  let shortRequest = [
    Segment(address: 0x1000, length: UInt64(request.count - 1), writable: false),
    Segment(
      address: 0x3000, length: UInt64(VirtioIommuMachine.probeSize + 4), writable: true),
  ]
  #expect(
    VirtioIOMMU.transfer(
      segments: shortRequest, host: host, machine: &machine, mapUnmapNegotiated: true,
      probeNegotiated: true) == .complete(0))
}

private final class IommuQueuePort: QueueTestRAM, IommuHost {
  let ram = GuestAperture(base: 0, length: 4096)
  var payloadPinned = false
  var line = false
  var installed: [[VirtioIommuDomainState]] = []
  var apertures: [VirtioIommuMemoryAperture] = []

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool { true }
  func reset() -> Bool { true }
  func setBusMaster(_ enabled: Bool) -> Bool { true }
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer {
    payloadPinned = true
    defer { payloadPinned = false }
    return body()
  }
  func readByte(_ address: UInt64) -> UInt8 { bytes[Int(address)] }
  func writeByte(_ address: UInt64, _ value: UInt8) {
    #expect(payloadPinned)
    bytes[Int(address)] = value
  }
  func endpointExists(_ endpoint: UInt32) -> Bool { endpoint == 8 }
  func mmioApertures(for endpoint: UInt32) -> [VirtioIommuMemoryAperture] { apertures }
  func installTranslations(_ domains: [VirtioIommuDomainState]) -> Bool {
    installed.append(domains)
    return true
  }
  func schedule(waitingForHost: Bool) {}
  func inject(message: UInt64, data: UInt32) -> Bool { true }
  func setINTx(asserted: Bool) { line = asserted }
}


@Test func virtioIommuPciNegotiatesAndTransfersMmioMappings() throws {
  let host = IommuQueuePort()
  let aperture = try #require(VirtioIommuMemoryAperture(start: 0x2_0000, end: 0x2_0fff))
  host.apertures = [aperture]
  let device = try #require(
    VirtioIOMMU(
      queueSize: 4, vectors: 4, host: host,
      inputStart: 0, inputEnd: 0xffff_ffff,
      domainStart: 1, domainEnd: 64,
      pageSize: 4096, maxMappingsPerDomain: 8))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  // INPUT_RANGE, DOMAIN_RANGE, MAP_UNMAP, MMIO and VERSION_1. Omitting MMIO
  // below leaves only the exact same wire request INVAL.
  try #require(put(8, 4, 0) && put(12, 4, 1 | 2 | 4 | 32))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1) && put(20, 1, 15))

  func descriptor(_ index: UInt64, _ address: UInt64, _ length: UInt64, _ flags: UInt64, _ next: UInt64) {
    let at = index * 16
    host.put(at, address, 8)
    host.put(at + 8, length, 4)
    host.put(at + 12, flags, 2)
    host.put(at + 14, next, 2)
  }
  func loadRequest(_ request: [UInt8]) {
    for (index, byte) in request.enumerated() { host.bytes[512 + index] = byte }
  }
  func publishAvail(_ index: UInt64, _ head: UInt64) {
    host.put(64 + 2, index + 1, 2)
    host.put(68 + index * 2, head, 2)
  }

  loadRequest(attachRequest(domain: 1, endpoint: 8))
  descriptor(0, 512, 20, 1, 1)
  descriptor(1, 600, 4, 2, 0)
  publishAvail(0, 0)
  #expect(put(4096, 2, 0))
  #expect(host.bytes[600] == 0)
  #expect(host.installed.count == 1)

  loadRequest(
    mapRequest(domain: 1, start: 0x1000, end: 0x1fff, physical: aperture.start, flags: 7))
  descriptor(2, 512, 36, 1, 3)
  descriptor(3, 604, 4, 2, 0)
  publishAvail(1, 2)
  #expect(put(4096, 2, 0))
  #expect(host.bytes[604] == 0)
  #expect(host.installed.last?.first?.translations.maps.first?.flags == 7)

  // Reset withdraws all feature state; after renegotiating the mandatory
  // features but deliberately not MMIO, the same MAP is invalid and no new
  // host snapshot is installed.
  #expect(put(20, 1, 0))
  let installedBeforeReset = host.installed.count
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 1 | 2 | 4))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1) && put(20, 1, 15))
  loadRequest(attachRequest(domain: 1, endpoint: 8))
  descriptor(0, 512, 20, 1, 1)
  descriptor(1, 600, 4, 2, 0)
  publishAvail(0, 0)
  #expect(put(4096, 2, 0))
  loadRequest(
    mapRequest(domain: 1, start: 0x1000, end: 0x1fff, physical: aperture.start, flags: 7))
  descriptor(2, 512, 36, 1, 3)
  descriptor(3, 604, 4, 2, 0)
  publishAvail(1, 2)
  #expect(put(4096, 2, 0))
  #expect(host.bytes[604] == 4)
  #expect(host.installed.count == installedBeforeReset + 1)
}

@Test func virtioIommuMmioValidationCostDoesNotGrowWithApertureCount() throws {
  var machine = iommuMachine(maxMappings: 64)
  func install(_ domains: [VirtioIommuDomainState]) -> Bool { true }
  let apertures = try (0..<64).map {
    try #require(
      VirtioIommuMemoryAperture(
        start: 0x20_0000 + UInt64($0) * 8192,
        end: 0x20_0000 + UInt64($0) * 8192 + 4095))
  }
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: exists, mmioApertures: { _ in apertures }, install: install) == 0)
  let last = try #require(apertures.last)
  let startTime = ContinuousClock.now
  var checksum: UInt64 = 0
  for _ in 0..<100 {
    checksum &+= UInt64(
      machine.command(
        mapRequest(domain: 1, physical: last.end + 1, flags: 7),
        mapUnmapNegotiated: true, mmioNegotiated: true,
        endpointExists: exists, install: install) ?? 99)
  }
  #expect(ContinuousClock.now - startTime < .milliseconds(20))
  // Every iteration scans past all 64 authorized apertures and is RANGE; the
  // benchmark proves a fixed small bound with no mutation or history growth.
  #expect(checksum == 500)
}

@Test func virtioIommuPublishesHostFaultsInOrderWithoutSplittingReports() throws {
  let host = IommuQueuePort()
  let device = try #require(
    VirtioIOMMU(
      queueSize: 4, vectors: 4, host: host,
      inputStart: 0, inputEnd: 0xffff_ffff,
      domainStart: 1, domainEnd: 64,
      pageSize: 4096, maxMappingsPerDomain: 8))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 7) && put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))

  // Configure and enable queue one (eventq): descriptors at 512, driver ring
  // at 640, device ring at 768. Buffer zero is intentionally too small;
  // buffer one is a conforming independent 24-byte event buffer.
  try #require(put(22, 2, 1) && put(32, 8, 512) && put(40, 8, 640) && put(48, 8, 768))
  try #require(put(28, 2, 1) && put(20, 1, 15))
  host.put(512, 1024, 8)
  host.put(520, 8, 4)
  host.put(524, 2, 2)
  host.put(528, 1044, 8)
  host.put(536, 24, 4)
  host.put(540, 2, 2)
  host.put(644, 0, 2)
  host.put(646, 1, 2)
  host.put(642, 2, 2)

  // With no host fault, the undersized buffer returns unused but the valid
  // posted buffer remains device-owned rather than completing empty.
  #expect(device.function.common.transport.ready())
  #expect(device.function.common.queues[1].enabled)
  #expect(device.function.common.queues[1].descriptor == 512)
  #expect(device.function.common.queues[1].driver == 640)
  #expect(device.function.common.queues[1].device == 768)
  #expect(put(4096 + 4, 2, 1))
  #expect(host.load16Acquire(770) == 1)
  #expect(vword(host.bytes, 772, 4) == 0 && vword(host.bytes, 776, 4) == 0)

  let fault = try #require(
    VirtioIommuFault(reason: 2, flags: 0x103, endpoint: 8, address: 0x1234_5678_9abc_def0))
  #expect(device.reportFault(fault))
  #expect(host.load16Acquire(770) == 2)
  #expect(vword(host.bytes, 780, 4) == 1 && vword(host.bytes, 784, 4) == 24)
  #expect(host.bytes[1044] == 2 && host.bytes[1045...1047] == [0, 0, 0])
  #expect(host.bytes[1048...1051] == [3, 1, 0, 0])
  #expect(host.bytes[1052...1055] == [8, 0, 0, 0])
  #expect(host.bytes[1056...1059] == [0, 0, 0, 0])
  #expect(host.bytes[1060...1067] == [0xf0, 0xde, 0xbc, 0x9a, 0x78, 0x56, 0x34, 0x12])
  #expect(host.line)

  // Fault construction is closed to unknown reasons and flags.
  #expect(VirtioIommuFault(reason: 3, flags: 0, endpoint: 8, address: 0) == nil)
  #expect(VirtioIommuFault(reason: 2, flags: 4, endpoint: 8, address: 0) == nil)
}

@Test func virtioIommuKeepsAHostFaultUntilTheDriverIsReady() throws {
  let host = IommuQueuePort()
  let device = try #require(
    VirtioIOMMU(
      queueSize: 4, vectors: 4, host: host,
      inputStart: 0, inputEnd: 0xffff_ffff,
      domainStart: 1, domainEnd: 64,
      pageSize: 4096, maxMappingsPerDomain: 8))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 7) && put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  // The event queue is enabled and holds one 24-byte buffer, but the
  // driver has not written DRIVER_OK.
  try #require(put(22, 2, 1) && put(32, 8, 512) && put(40, 8, 640) && put(48, 8, 768))
  try #require(put(28, 2, 1))
  host.put(512, 1044, 8)
  host.put(520, 24, 4)
  host.put(524, 2, 2)
  host.put(644, 0, 2)
  host.put(642, 1, 2)
  let fault = try #require(
    VirtioIommuFault(reason: 2, flags: 0x103, endpoint: 8, address: 0x1000))
  // The device takes the fault and leaves the driver's buffer alone.
  #expect(device.reportFault(fault))
  #expect(host.load16Acquire(770) == 0 && host.bytes[1044] == 0)
  // Once the driver is ready the fault is delivered, once.
  try #require(put(20, 1, 15))
  device.resume()
  #expect(host.load16Acquire(770) == 1 && host.bytes[1044] == 2)
  #expect(vword(host.bytes, 772, 4) == 0 && vword(host.bytes, 776, 4) == 24)
  device.resume()
  #expect(host.load16Acquire(770) == 1)
  // A driver that gave up is written to no more.
  host.put(642, 2, 2)
  try #require(put(20, 1, 0x8f))
  #expect(device.reportFault(fault))
  #expect(host.load16Acquire(770) == 1)
}

@Test func virtioIommuPublishesExactConfigurationAndFeatureProfile() throws {
  let host = IommuHostFixture()
  let device = try #require(
    VirtioIOMMU(
      queueSize: 16, vectors: 4, host: host,
      inputStart: 0x1000, inputEnd: 0xffff_ffff,
      domainStart: 1, domainEnd: 64,
      pageSize: 16384, maxMappingsPerDomain: 8))
  #expect(device.function.common.transport.offered & 7 == 7)
  #expect(device.function.common.transport.offered & 16 != 0)
  #expect(device.function.common.transport.offered & 32 != 0)
  #expect(device.function.common.transport.offered & 64 != 0)
  #expect(device.function.common.transport.offered & (1 << 32) != 0)
  #expect(device.function.read(256, 8) == 1 << 14)
  #expect(device.function.read(264, 8) == 0x1000)
  #expect(device.function.read(272, 8) == 0xffff_ffff)
  #expect(device.function.read(280, 4) == 1)
  #expect(device.function.read(284, 4) == 64)
  #expect(device.function.read(288, 4) == UInt64(VirtioIommuMachine.probeSize))
  #expect(device.function.write(280, 4, 2) == false)
}

@Test func virtioIommuSaturatedCommandCostIsBounded() {
  var machine = iommuMachine(maxMappings: 64)
  func install(_ domains: [VirtioIommuDomainState]) -> Bool { true }
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 0)
  for index in 0..<64 {
    let start = UInt64(index + 1) * 4096
    #expect(
      machine.command(
        mapRequest(domain: 1, start: start, end: start + 4095, physical: start),
        mapUnmapNegotiated: true, endpointExists: exists, install: install) == 0)
  }
  let startTime = ContinuousClock.now
  var checksum: UInt64 = 0
  for _ in 0..<100 {
    checksum &+= UInt64(
      machine.command(
        mapRequest(domain: 1, start: 0x1000, end: 0x1fff),
        mapUnmapNegotiated: true, endpointExists: exists, install: install) ?? 99)
  }
  #expect(ContinuousClock.now - startTime < .milliseconds(20))
  #expect(checksum == 400)  // overlapping saturated mappings are INVAL (4), with no growth or mutation
}

@Test func virtioIommuBypassDomainsFollowTheNegotiatedWireContract() {
  var machine = iommuMachine()
  var snapshots: [[VirtioIommuDomainState]] = []
  func install(_ domains: [VirtioIommuDomainState]) -> Bool {
    snapshots.append(domains)
    return true
  }

  // ATTACH_F_BYPASS is unknown before BYPASS_CONFIG is negotiated.
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8, flags: 1), mapUnmapNegotiated: true,
      endpointExists: exists, install: install) == 4)
  #expect(machine.domains.isEmpty && snapshots.isEmpty)

  // Once negotiated it creates a bypass domain, and the exact snapshot the
  // host receives names that authority rather than a fake identity MAP entry.
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 8, flags: 1), mapUnmapNegotiated: true,
      bypassConfigNegotiated: true, endpointExists: exists, install: install) == 0)
  #expect(machine.domains.count == 1 && machine.domains[0].bypass)
  #expect(machine.domains[0].translations.maps.isEmpty)
  #expect(snapshots.count == 1 && snapshots[0].first?.bypass == true)

  // MAP and UNMAP are invalid on a bypass domain; neither mutates its empty
  // translation list nor causes another host installation.
  #expect(
    machine.command(
      mapRequest(domain: 1), mapUnmapNegotiated: true,
      bypassConfigNegotiated: true, endpointExists: exists, install: install) == 4)
  #expect(
    machine.command(
      unmapRequest(domain: 1), mapUnmapNegotiated: true,
      bypassConfigNegotiated: true, endpointExists: exists, install: install) == 4)
  #expect(machine.domains[0].translations.maps.isEmpty && snapshots.count == 1)

  // The bypass flag is part of the domain's identity: attaching the other
  // endpoint without it does not silently downgrade the existing domain.
  #expect(
    machine.command(
      attachRequest(domain: 1, endpoint: 9), mapUnmapNegotiated: true,
      bypassConfigNegotiated: true, endpointExists: exists, install: install) == 4)
  #expect(machine.domains.count == 1 && machine.domains[0].endpoints == [8])
}

@Test func virtioIommuStoppedStateCarriesTranslationsAndPendingFaults() throws {
  let host = IommuQueuePort()
  let aperture = try #require(VirtioIommuMemoryAperture(start: 0x2_0000, end: 0x2_0fff))
  host.apertures = [aperture]
  let device = try #require(
    VirtioIOMMU(
      queueSize: 4, vectors: 4, host: host,
      inputStart: 0, inputEnd: 0xffff_ffff,
      domainStart: 1, domainEnd: 64,
      pageSize: 4096, maxMappingsPerDomain: 8))
  let base: UInt64 = 0xc000_0000
  let bridge = try #require(VirtioPCIBridge(aperture: .init(base: base, length: 1 << 20)))
  try #require(bridge.install(device.function, slot: 0))
  func put(_ at: UInt64, _ width: Int, _ value: UInt64) -> Bool {
    bridge.write(address: base + at, width: width, value: value)
  }
  try #require(bridge.configWrite(offset: 16, width: 4, value: base))
  try #require(bridge.configWrite(offset: 4, width: 2, value: 6))
  try #require(put(20, 1, 1) && put(20, 1, 3))
  try #require(put(8, 4, 0) && put(12, 4, 1 | 2 | 4 | 32 | 64))
  try #require(put(8, 4, 1) && put(12, 4, 1))
  try #require(put(20, 1, 11))
  try #require(put(22, 2, 0) && put(32, 8, 0) && put(40, 8, 64) && put(48, 8, 128))
  try #require(put(28, 2, 1) && put(20, 1, 15))
  try #require(put(256 + 36, 1, 1))

  func descriptor(_ index: UInt64, _ address: UInt64, _ length: UInt64, _ flags: UInt64, _ next: UInt64) {
    let at = index * 16
    host.put(at, address, 8)
    host.put(at + 8, length, 4)
    host.put(at + 12, flags, 2)
    host.put(at + 14, next, 2)
  }
  func publishAvail(_ index: UInt64, _ head: UInt64) {
    host.put(64 + 2, index + 1, 2)
    host.put(68 + index * 2, head, 2)
  }
  func loadRequest(_ request: [UInt8]) {
    for (index, byte) in request.enumerated() { host.bytes[512 + index] = byte }
  }

  loadRequest(attachRequest(domain: 1, endpoint: 8))
  descriptor(0, 512, 20, 1, 1)
  descriptor(1, 600, 4, 2, 0)
  publishAvail(0, 0)
  #expect(put(4096, 2, 0))
  loadRequest(
    mapRequest(domain: 1, start: 0x1000, end: 0x1fff, physical: aperture.start, flags: 7))
  descriptor(2, 512, 36, 1, 3)
  descriptor(3, 604, 4, 2, 0)
  publishAvail(1, 2)
  #expect(put(4096, 2, 0))
  let fault = try #require(
    VirtioIommuFault(reason: 1, flags: 0x101, endpoint: 8, address: 0x1000))
  #expect(device.reportFault(fault))

  let record = try #require(device.function.stoppedState())
  let unauthorizedHost = IommuQueuePort()
  let unauthorized = try #require(
    VirtioIOMMU(
      queueSize: 4, vectors: 4, host: unauthorizedHost,
      inputStart: 0, inputEnd: 0xffff_ffff,
      domainStart: 1, domainEnd: 64,
      pageSize: 4096, maxMappingsPerDomain: 8))
  #expect(!unauthorized.function.restoreStoppedState(record))
  #expect(unauthorizedHost.installed.isEmpty)

  // Truncation and an architecturally impossible fault reason are input, not
  // state: neither reaches the host translation boundary.
  for variant in [Array(record.dropLast()), record.enumerated().map {
    $0.offset == record.count - 24 ? 3 : $0.element
  }] {
    let rejectedHost = IommuQueuePort()
    rejectedHost.apertures = [aperture]
    let rejected = try #require(
      VirtioIOMMU(
        queueSize: 4, vectors: 4, host: rejectedHost,
        inputStart: 0, inputEnd: 0xffff_ffff,
        domainStart: 1, domainEnd: 64,
        pageSize: 4096, maxMappingsPerDomain: 8))
    #expect(!rejected.function.restoreStoppedState(variant))
    #expect(rejectedHost.installed.isEmpty)
  }

  // The transport copy and device-model copy of PCI bus mastering are one
  // reachable fact. A record that separates them is refused before any host
  // translation installation.
  var splitMaster = record
  splitMaster[1] &= ~4
  let splitHost = IommuQueuePort()
  splitHost.apertures = [aperture]
  let split = try #require(
    VirtioIOMMU(
      queueSize: 4, vectors: 4, host: splitHost,
      inputStart: 0, inputEnd: 0xffff_ffff,
      domainStart: 1, domainEnd: 64,
      pageSize: 4096, maxMappingsPerDomain: 8))
  #expect(!split.function.restoreStoppedState(splitMaster))
  #expect(splitHost.installed.isEmpty)

  let restoredHost = IommuQueuePort()
  restoredHost.apertures = [aperture]
  let restored = try #require(
    VirtioIOMMU(
      queueSize: 4, vectors: 4, host: restoredHost,
      inputStart: 0, inputEnd: 0xffff_ffff,
      domainStart: 1, domainEnd: 64,
      pageSize: 4096, maxMappingsPerDomain: 8))
  #expect(restored.function.restoreStoppedState(record))
  #expect(restoredHost.installed.count == 1)
  let domain = try #require(restoredHost.installed.last?.first)
  #expect(domain.endpoints == [8])
  #expect(domain.translations.maps.count == 1)
  #expect(domain.translations.maps[0].physical == aperture.start)
  #expect(domain.translations.maps[0].flags == 7)
  #expect(restored.function.stoppedState() == record)
}

