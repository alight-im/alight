public struct VirtioIommuReservedMemory: Equatable, Sendable {
  public let subtype: UInt8
  public let start: UInt64
  public let end: UInt64

  /// One RESV_MEM value. Addresses use the wire contract's inclusive end;
  /// subtype zero is reserved platform memory and subtype one the MSI doorbell.
  public init?(subtype: UInt8, start: UInt64, end: UInt64) {
    guard subtype <= 1, start <= end else { return nil }
    self.subtype = subtype
    self.start = start
    self.end = end
  }

  func encode(into bytes: inout [UInt8]) {
    bytes.append(1)  // RESV_MEM, with the property header's reserved high bits zero
    bytes.append(0)
    bytes.append(20)  // value bytes after the four-byte property header
    bytes.append(0)
    bytes.append(subtype)
    bytes.append(0)
    bytes.append(0)
    bytes.append(0)
    for index in 0..<8 {
      bytes.append(UInt8(truncatingIfNeeded: start >> UInt64(index * 8)))
    }
    for index in 0..<8 {
      bytes.append(UInt8(truncatingIfNeeded: end >> UInt64(index * 8)))
    }
  }
}

/// Canonical endpoint property lists are bounded by one probe buffer, sorted,
/// non-overlapping and contain at most one MSI doorbell. The ordering is a
/// device canonicalization, not guest-visible semantic ordering.
public func canonicalIommuReservedMemory(
  _ input: [VirtioIommuReservedMemory], probeSize: Int
) -> [VirtioIommuReservedMemory]? {
  guard probeSize >= 0, input.count <= probeSize / 24 else { return nil }
  let sorted = input.sorted {
    ($0.start, $0.end, $0.subtype) < ($1.start, $1.end, $1.subtype)
  }
  var sawMsi = false
  var previous: VirtioIommuReservedMemory?
  for region in sorted {
    if region.subtype == 1 {
      guard !sawMsi else { return nil }
      sawMsi = true
    }
    if let previous, region.start <= previous.end { return nil }
    previous = region
  }
  return sorted
}

public struct VirtioIommuMemoryAperture: Equatable, Sendable {
  public let start: UInt64
  public let end: UInt64

  /// One page-granular inclusive guest-physical MMIO extent that machine
  /// composition authorizes for nested translation. It confers no authority by
  /// itself: the host IOMMU installation remains the ownership boundary.
  public init?(start: UInt64, end: UInt64) {
    guard start <= end else { return nil }
    self.start = start
    self.end = end
  }
}

/// Aperture lists are bounded, sorted and non-overlapping so attachment and
/// MAP validation do not grow with machine composition history.
public func canonicalIommuMemoryApertures(
  _ input: [VirtioIommuMemoryAperture]
) -> [VirtioIommuMemoryAperture]? {
  guard input.count <= 64 else { return nil }
  let sorted = input.sorted { ($0.start, $0.end) < ($1.start, $1.end) }
  var previous: VirtioIommuMemoryAperture?
  for aperture in sorted {
    if let previous, aperture.start <= previous.end { return nil }
    previous = aperture
  }
  return sorted
}

func apertureContains(_ aperture: VirtioIommuMemoryAperture, _ address: UInt64, _ size: UInt64)
  -> Bool
{
  guard size != 0, address >= aperture.start else { return false }
  let offset = address - aperture.start
  let width = aperture.end - aperture.start
  return offset <= width && size - 1 <= width - offset
}

func apertureOverlapsRam(_ aperture: VirtioIommuMemoryAperture, _ ram: GuestAperture) -> Bool {
  guard ram.length != 0 else { return false }
  // An escaping RAM aperture is incoherent composition; treat it as overlapping
  // everything rather than letting memory type become ambiguous.
  guard ram.length - 1 <= 0xffff_ffff_ffff_ffff - ram.base else { return true }
  // A window in the gap of RAM is not RAM.
  for extent in ram.extents where extent.length != 0 {
    let end = extent.base + extent.length - 1
    if aperture.start <= end && aperture.end >= extent.base { return true }
  }
  return false
}

public struct GuestTranslation {
  public let start: UInt64
  public let end: UInt64
  public let physical: UInt64
  public let flags: UInt64

  public init(start: UInt64, end: UInt64, physical: UInt64, flags: UInt64) {
    self.start = start
    self.end = end
    self.physical = physical
    self.flags = flags
  }
}
public struct GuestDomain {
  public let id: UInt64
  public let pageSize: UInt64
  public let maxMappings: Int
  public let ram: GuestAperture
  public internal(set) var maps: [GuestTranslation] = []

  public init(id: UInt64, pageSize: UInt64, maxMappings: Int, ram: GuestAperture) {
    self.id = id
    self.pageSize = pageSize
    self.maxMappings = maxMappings
    self.ram = ram
  }

  // Handle MAP and UNMAP on one existing attached domain. Endpoints and the
  // actual host IOMMU domain are fixed by the VM's DeviceSlot lease, never by
  // the domain number in the message. BYPASS is not advertised; MMIO mappings
  // are exact authorized aperture extents when their feature is negotiated.
  public mutating func command(
    _ b: [UInt8],
    reservedMemory: [VirtioIommuReservedMemory] = [],
    mmioApertures: [VirtioIommuMemoryAperture] = [], mmioNegotiated: Bool = false,
    _ updateNestedAndInvalidate: ([GuestTranslation]) -> Bool
  ) -> UInt64 {
    if b.count < 8 || pageSize < 4096 || (pageSize & (pageSize - 1)) != 0 { return 4 }
    let op = b[0]
    if (op == 3 && b.count != 36) || (op == 4 && b.count != 28) { return 4 }
    if op != 3 && op != 4 { return 2 }
    if vword(b, 4, 4) != id { return 6 }
    let start = vword(b, 8, 8)
    let end = vword(b, 16, 8)
    // Page alignment is a MAP requirement. UNMAP deliberately has no such
    // requirement: an unaligned boundary outside mappings removes exactly the
    // whole mappings it covers, while a boundary inside one fails as a split.
    if start > end { return 5 }
    if op == 3 && (start % pageSize != 0 || end % pageSize != pageSize - 1) { return 5 }
    if op == 3 {
      for region in reservedMemory where start <= region.end && region.start <= end {
        return 5
      }
    }
    var next: [GuestTranslation] = []
    for m in maps {
      if start > m.end || m.start > end {
        next.append(m)
        continue
      }
      if op == 3 { return 4 }  // an existing mapping intersects the requested MAP range
      if m.start < start || end < m.end { return 5 }  // a split UNMAP is atomic failure
    }
    if op == 3 {
      if maps.count >= maxMappings { return 8 }
      let physical = vword(b, 24, 8)
      let flags = vword(b, 32, 4)
      if flags == 0 || flags & ~7 != 0 { return 4 }
      let isMmio = flags & 4 != 0
      if isMmio && !mmioNegotiated { return 4 }
      if physical % pageSize != 0 || end - start == 0xffff_ffff_ffff_ffff { return 5 }
      let size = end - start + 1
      if isMmio {
        var authorized = false
        for aperture in mmioApertures where apertureContains(aperture, physical, size) {
          authorized = true
          break
        }
        guard authorized else { return 5 }
      } else if !containsSpan(ram, physical, size) {
        return 5
      }
      next.append(GuestTranslation(start: start, end: end, physical: physical, flags: flags))
    }
    if !updateNestedAndInvalidate(next) { return 3 }
    maps = next
    return 0
  }
}

/// One attached endpoint set and its translation domain. Endpoint identifiers
/// are platform requester IDs supplied by machine composition, never by the
/// guest driver. Arrays stay sorted so snapshot equality and host-table
/// generation do not depend on command history order.
public struct VirtioIommuDomainState {
  /// Whether every access of this domain's endpoints is identity-translated
  /// (virtio-iommu BYPASS_CONFIG). A bypass domain never carries MAP entries.
  public let bypass: Bool
  public internal(set) var endpoints: [UInt32]
  /// Canonical probe properties keyed by endpoint. Attachment admits exactly
  /// matching property sets into one domain, so the first endpoint's list is
  /// the domain's MAP restriction list.
  public internal(set) var endpointReservations: [UInt32: [VirtioIommuReservedMemory]] = [:]
  /// Canonical authorized MMIO apertures keyed by endpoint. Their compatibility
  /// rule is the same exact-set rule as probe properties.
  public internal(set) var endpointMmioApertures: [UInt32: [VirtioIommuMemoryAperture]] = [:]
  public internal(set) var translations: GuestDomain

  public init(id: UInt32, pageSize: UInt64, maxMappings: Int, ram: GuestAperture, bypass: Bool = false) {
    self.bypass = bypass
    endpoints = []
    translations = GuestDomain(
      id: UInt64(id), pageSize: pageSize, maxMappings: maxMappings, ram: ram)
  }
}

/// The control-plane state of one virtio-iommu. BYPASS_CONFIG is offered
/// with unattached bypass initially off; bypass authority enters only through
/// the guest-visible configuration byte or an explicitly attached bypass
/// domain. Every mutation is prepared as
/// a complete snapshot and installed through the host IOMMU callback before
/// it becomes visible here; a definite false answer leaves the prior snapshot
/// intact and retryable.
public struct VirtioIommuMachine {
  public static let probeSize = 512

  public let inputStart: UInt64
  public let inputEnd: UInt64
  public let domainStart: UInt32
  public let domainEnd: UInt32
  public let pageSize: UInt64
  public let maxMappingsPerDomain: Int
  public let ram: GuestAperture
  public internal(set) var domains: [VirtioIommuDomainState] = []

  public init?(
    inputStart: UInt64, inputEnd: UInt64, domainStart: UInt32, domainEnd: UInt32,
    pageSize: UInt64, maxMappingsPerDomain: Int, ram: GuestAperture
  ) {
    guard inputStart <= inputEnd, domainStart != 0, domainStart <= domainEnd,
      UInt64(domainEnd - domainStart) < 64,
      pageSize >= 4096, pageSize & (pageSize - 1) == 0,
      (1...1024).contains(maxMappingsPerDomain)
    else { return nil }
    self.inputStart = inputStart
    self.inputEnd = inputEnd
    self.domainStart = domainStart
    self.domainEnd = domainEnd
    self.pageSize = pageSize
    self.maxMappingsPerDomain = maxMappingsPerDomain
    self.ram = ram
  }

  private func domainIndex(_ id: UInt32) -> Int? {
    domains.firstIndex { $0.translations.id == UInt64(id) }
  }

  private func endpointLocation(_ endpoint: UInt32) -> (domain: Int, index: Int)? {
    for domain in domains.indices {
      if let index = domains[domain].endpoints.firstIndex(of: endpoint) {
        return (domain, index)
      }
    }
    return nil
  }

  private static func insertSorted(_ endpoint: UInt32, into endpoints: inout [UInt32]) {
    var at = endpoints.count
    for index in endpoints.indices where endpoints[index] > endpoint {
      at = index
      break
    }
    endpoints.insert(endpoint, at: at)
  }

  private static func sortedDomains(_ input: [VirtioIommuDomainState]) -> [VirtioIommuDomainState] {
    input.sorted { $0.translations.id < $1.translations.id }
  }

  private mutating func attach(
    _ request: [UInt8], bypassConfigNegotiated: Bool, endpointExists: (UInt32) -> Bool,
    reservedMemory: (UInt32) -> [VirtioIommuReservedMemory],
    mmioApertures: (UInt32) -> [VirtioIommuMemoryAperture],
    install: ([VirtioIommuDomainState]) -> Bool
  ) -> UInt8 {
    let domain = UInt32(vword(request, 4, 4))
    let endpoint = UInt32(vword(request, 8, 4))
    let flags = vword(request, 12, 4)
    // VIRTIO_IOMMU_ATTACH_F_BYPASS is the only defined flag and exists only
    // once BYPASS_CONFIG is negotiated.
    guard flags & ~1 == 0, flags == 0 || bypassConfigNegotiated else { return 4 }
    let wantsBypass = flags & 1 != 0
    for byte in request[16..<20] where byte != 0 { return 4 }
    guard domain >= domainStart, domain <= domainEnd else { return 5 }
    guard endpointExists(endpoint) else { return 6 }
    guard let properties = canonicalIommuReservedMemory(
      reservedMemory(endpoint), probeSize: Self.probeSize),
      let apertures = canonicalIommuMemoryApertures(mmioApertures(endpoint))
    else { return 3 }
    for aperture in apertures {
      guard aperture.start % pageSize == 0, aperture.end % pageSize == pageSize - 1,
        !apertureOverlapsRam(aperture, ram)
      else { return 3 }
    }

    if let location = endpointLocation(endpoint), domains[location.domain].translations.id == UInt64(domain) {
      return 0
    }
    var next = domains
    if let location = endpointLocation(endpoint) {
      next[location.domain].endpoints.remove(at: location.index)
      next[location.domain].endpointReservations[endpoint] = nil
      next[location.domain].endpointMmioApertures[endpoint] = nil
      if next[location.domain].endpoints.isEmpty {
        next.remove(at: location.domain)
      }
    }
    if let index = next.firstIndex(where: { $0.translations.id == UInt64(domain) }) {
      guard next[index].bypass == wantsBypass else { return 4 }
      guard !next[index].endpoints.contains(endpoint), next[index].endpoints.count < 256 else {
        return 8
      }
      if let first = next[index].endpoints.first,
        next[index].endpointReservations[first] != properties
          || next[index].endpointMmioApertures[first] != apertures
      {
        return 2
      }
      Self.insertSorted(endpoint, into: &next[index].endpoints)
      next[index].endpointReservations[endpoint] = properties
      next[index].endpointMmioApertures[endpoint] = apertures
    } else {
      guard next.count < 64 else { return 8 }
      var created = VirtioIommuDomainState(
        id: domain, pageSize: pageSize, maxMappings: maxMappingsPerDomain, ram: ram,
        bypass: wantsBypass)
      created.endpoints.append(endpoint)
      created.endpointReservations[endpoint] = properties
      created.endpointMmioApertures[endpoint] = apertures
      next.append(created)
      next = Self.sortedDomains(next)
    }
    guard install(next) else { return 3 }
    domains = next
    return 0
  }

  private mutating func detach(
    _ request: [UInt8], endpointExists: (UInt32) -> Bool,
    install: ([VirtioIommuDomainState]) -> Bool
  ) -> UInt8 {
    let domain = UInt32(vword(request, 4, 4))
    let endpoint = UInt32(vword(request, 8, 4))
    guard endpointExists(endpoint) else { return 6 }
    guard let location = endpointLocation(endpoint),
      domains[location.domain].translations.id == UInt64(domain)
    else { return 4 }
    var next = domains
    next[location.domain].endpoints.remove(at: location.index)
    next[location.domain].endpointReservations[endpoint] = nil
    next[location.domain].endpointMmioApertures[endpoint] = nil
    if next[location.domain].endpoints.isEmpty {
      next.remove(at: location.domain)
    }
    guard install(next) else { return 3 }
    domains = next
    return 0
  }

  /// Execute one exact request payload. Nil means the type or shape is not a
  /// recognizable request with a locatable tail; virtio then publishes used
  /// length zero without device effects. A nonnil result is the architectural
  /// status byte. The closure boundary is atomic for the whole resulting
  /// attach/detach/map/unmap snapshot.
  public mutating func command(
    _ request: [UInt8], mapUnmapNegotiated: Bool, mmioNegotiated: Bool = false,
    bypassConfigNegotiated: Bool = false,
    endpointExists: (UInt32) -> Bool,
    reservedMemory: (UInt32) -> [VirtioIommuReservedMemory] = { _ in [] },
    mmioApertures: (UInt32) -> [VirtioIommuMemoryAperture] = { _ in [] },
    install: ([VirtioIommuDomainState]) -> Bool
  ) -> UInt8? {
    guard request.count >= 4 else { return nil }
    let type = request[0]
    let exactLength: Int
    switch type {
    case 1: exactLength = 20
    case 2: exactLength = 20
    case 3: exactLength = 36
    case 4: exactLength = 28
    default: return nil
    }
    guard request.count == exactLength else { return nil }
    switch type {
    case 1:
      return attach(
        request, bypassConfigNegotiated: bypassConfigNegotiated, endpointExists: endpointExists,
        reservedMemory: reservedMemory, mmioApertures: mmioApertures, install: install)
    case 2:
      return detach(request, endpointExists: endpointExists, install: install)
    case 3, 4:
      guard mapUnmapNegotiated else { return 2 }
      let domain = UInt32(vword(request, 4, 4))
      guard domain >= domainStart, domain <= domainEnd else { return 5 }
      guard let index = domainIndex(domain) else { return 6 }
      // MAP and UNMAP are invalid on a bypass domain: identity translation
      // is the domain's whole meaning, not a mapping to edit.
      guard !domains[index].bypass else { return 4 }
      let start = vword(request, 8, 8)
      let end = vword(request, 16, 8)
      guard start >= inputStart, end <= inputEnd else { return 5 }
      var translations = domains[index].translations
      let domainReservations: [VirtioIommuReservedMemory]
      let domainMmioApertures: [VirtioIommuMemoryAperture]
      if let first = domains[index].endpoints.first {
        domainReservations = domains[index].endpointReservations[first] ?? []
        domainMmioApertures = domains[index].endpointMmioApertures[first] ?? []
      } else {
        domainReservations = []
        domainMmioApertures = []
      }
      let status = translations.command(
        request, reservedMemory: domainReservations,
        mmioApertures: domainMmioApertures, mmioNegotiated: mmioNegotiated
      ) { replacement in
        var candidate = domains
        candidate[index].translations.maps = replacement
        return install(candidate)
      }
      if status == 0 {
        domains[index].translations = translations
      }
      return UInt8(status)
    default:
      return nil
    }
  }

  /// Validate and answer one PROBE request's readable bytes. The returned
  /// property field is always exactly probe_size bytes: unsuccessful answers
  /// carry zero properties, while a successful answer pads its canonical list
  /// with zeroes as §5.13.6.7 requires.
  public func probe(
    _ request: [UInt8], endpointExists: (UInt32) -> Bool,
    reservedMemory: (UInt32) -> [VirtioIommuReservedMemory]
  ) -> (status: UInt8, properties: [UInt8])? {
    guard request.count == 72 else { return nil }
    let endpoint = UInt32(vword(request, 4, 4))
    var properties = [UInt8](repeating: 0, count: Self.probeSize)
    guard endpointExists(endpoint) else { return (6, properties) }
    let supplied = reservedMemory(endpoint)
    guard supplied.count <= Self.probeSize / 24 else { return (4, properties) }
    guard let canonical = canonicalIommuReservedMemory(supplied, probeSize: Self.probeSize)
    else { return (3, properties) }
    var encoded: [UInt8] = []
    for region in canonical { region.encode(into: &encoded) }
    guard encoded.count <= Self.probeSize else { return (3, properties) }
    for index in encoded.indices { properties[index] = encoded[index] }
    return (0, properties)
  }
}

/// One virtio-iommu fault report, exactly the 24-byte §5.13.6.9 wire record.
/// Construction rejects undefined reasons and flag bits rather than letting a
/// host fault source publish meaningless context to the guest.
public struct VirtioIommuFault: Equatable, Sendable {
  public let reason: UInt8
  public let flags: UInt32
  public let endpoint: UInt32
  public let address: UInt64

  public init?(reason: UInt8, flags: UInt32, endpoint: UInt32, address: UInt64) {
    guard reason <= 2, flags & ~0x103 == 0 else { return nil }
    self.reason = reason
    self.flags = flags
    self.endpoint = endpoint
    self.address = flags & 0x100 == 0 ? 0 : address
  }

  var bytes: [UInt8] {
    var result = [UInt8](repeating: 0, count: 24)
    result[0] = reason
    for index in 0..<4 {
      result[4 + index] = UInt8(truncatingIfNeeded: flags >> UInt32(index * 8))
      result[8 + index] = UInt8(truncatingIfNeeded: endpoint >> UInt32(index * 8))
    }
    for index in 0..<8 {
      result[16 + index] = UInt8(truncatingIfNeeded: address >> UInt64(index * 8))
    }
    return result
  }
}

// Virtio 1.3 §5.13. One request queue and one event queue. BYPASS_CONFIG is
// advertised with unattached endpoints initially outside bypass mode. PROBE is advertised
// with the fixed 512-byte property window used by the reference virtio
// implementation; MMIO mappings are advertised and accepted only inside exact
// machine-authorized page-granular apertures. Faults enter only through
// reportFault from the nested host-IOMMU fault path; none is fabricated or
// inferred from control traffic.
public struct VirtioIOMMU {
  public let function: VirtioPCIFunction
  private let backend: IommuBackend

  public init?(
    queueSize: UInt16, vectors: UInt16, host: any IommuHost,
    inputStart: UInt64, inputEnd: UInt64,
    domainStart: UInt32, domainEnd: UInt32,
    pageSize: UInt64, maxMappingsPerDomain: Int
  ) {
    guard
      let machine = VirtioIommuMachine(
        inputStart: inputStart, inputEnd: inputEnd,
        domainStart: domainStart, domainEnd: domainEnd,
        pageSize: pageSize, maxMappingsPerDomain: maxMappingsPerDomain,
        ram: host.ram)
    else { return nil }
    let backend = IommuBackend(host, machine: machine)
    var config: [UInt8] = []
    for _ in 0..<40 { config.append(0) }
    Self.putConfig(&config, 0, pageSize, 8)
    Self.putConfig(&config, 8, inputStart, 8)
    Self.putConfig(&config, 16, inputEnd, 8)
    Self.putConfig(&config, 24, UInt64(domainStart), 4)
    Self.putConfig(&config, 28, UInt64(domainEnd), 4)
    Self.putConfig(&config, 32, UInt64(VirtioIommuMachine.probeSize), 4)
    backend.configuration = config
    guard
      let function = VirtioPCIFunction(
        device: 23, classCode: 0xff0000,
        features: (1 << 32) | VirtioPCITransportFeature.standardRingFeatures
          | 1 | 2 | 4 | 16 | 32 | 64,
        queues: [queueSize, queueSize], vectors: vectors,
        configLength: 40, backend: backend)
    else { return nil }
    self.backend = backend
    self.function = function
    backend.function = function
  }

  @discardableResult public func resume() -> Bool {
    guard function.common.transport.ready(), function.common.queues.indices.contains(0)
    else { return false }
    var ok = backend.kick(queue: 0, layout: function.common.queues[0])
    if function.common.queues.indices.contains(1) {
      ok = backend.kick(queue: 1, layout: function.common.queues[1]) && ok
    }
    return ok
  }

  /// Report one host-IOMMU translation fault on the serialized VM device
  /// loop. True means the bounded device queue accepted it; false means the
  /// endpoint is not managed here, the event queue is broken or the bounded
  /// queue is full; in every false case the host fault source keeps ownership
  /// and may drop or retry it. A fault
  /// is never duplicated after acceptance.
  @discardableResult public func reportFault(_ fault: VirtioIommuFault) -> Bool {
    guard backend.host.endpointExists(fault.endpoint) else { return false }
    return backend.enqueueFault(fault)
  }

  private static func putConfig(_ bytes: inout [UInt8], _ at: Int, _ value: UInt64, _ width: Int) {
    for index in 0..<width {
      bytes[at + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
  }

  static func transfer(
    segments: [Segment], host: any IommuHost, machine: inout VirtioIommuMachine,
    mapUnmapNegotiated: Bool, probeNegotiated: Bool = false, mmioNegotiated: Bool = false,
    bypassConfigNegotiated: Bool = false
  ) -> QueueTransfer {
    var writable = false
    var writableSpace: UInt64 = 0
    var readableSpace: UInt64 = 0
    for span in segments {
      guard span.length <= DeviceIoLimit.bytes - (span.writable ? writableSpace : readableSpace),
        span.length == 0 || span.length - 1 <= UInt64.max - span.address
      else { return .invalid }
      if span.writable {
        writable = true
        writableSpace += span.length
      } else {
        guard !writable else { return .invalid }
        readableSpace += span.length
      }
    }
    guard readableSpace != 0 else { return .invalid }
    return host.withPinnedPayload(segments) {
      guard let request = gatherDeviceRequest(segments, host.readByte) else { return .invalid }
      if request.first == 5 {
        // Without negotiated PROBE the device writes nothing and uses length
        // zero. With it, the writable portion is properties[probe_size] then
        // the ordinary four-byte tail, never a split or shortened report.
        guard probeNegotiated else { return .complete(0) }
        guard let answer = machine.probe(
          request, endpointExists: host.endpointExists, reservedMemory: host.reservedMemory(for:))
        else { return .complete(0) }
        var reply = answer.properties
        reply.append(contentsOf: [answer.status, 0, 0, 0])
        guard scatterDeviceReply(segments, reply, host.writeByte) else { return .invalid }
        return .complete(UInt64(reply.count))
      }
      guard writableSpace >= 4,
        let status = machine.command(
          request, mapUnmapNegotiated: mapUnmapNegotiated, mmioNegotiated: mmioNegotiated,
          bypassConfigNegotiated: bypassConfigNegotiated,
          endpointExists: host.endpointExists, reservedMemory: host.reservedMemory(for:),
          mmioApertures: host.mmioApertures(for:), install: host.installTranslations)
      else { return .complete(0) }
      guard scatterDeviceReply(segments, [status, 0, 0, 0], host.writeByte) else {
        return .invalid
      }
      return .complete(4)
    }
  }
}

/// Host boundary for one VM's IOMMU. `installTranslations` is an atomic,
/// definite answer: false means no part of the replacement was installed. A
/// translation carrying the MMIO flag must be installed with device-memory
/// semantics for its exact aperture or the whole snapshot must fail; treating
/// it as ordinary RAM is not a valid host implementation. Endpoint existence
/// comes from machine PCI ownership, not driver input.
public protocol IommuHost: AnyObject, PinnedQueueMemory {
  var ram: GuestAperture { get }
  func pin(queue: Int, layout: SplitQueueLayout) -> Bool
  /// Drain queue/DMA activity, drop ring pins and withdraw the nested
  /// translation snapshot as one definite host operation. False means no part
  /// committed and the operation may be retried.
  func reset() -> Bool
  func setBusMaster(_ enabled: Bool) -> Bool
  func withPinnedPayload(_ spans: [Segment], _ body: () -> QueueTransfer) -> QueueTransfer
  func readByte(_ address: UInt64) -> UInt8
  func writeByte(_ address: UInt64, _ value: UInt8)
  func endpointExists(_ endpoint: UInt32) -> Bool
  /// Platform-reserved virtual address ranges for one endpoint. The default
  /// is no reserved memory; implementations must return semantically static
  /// machine facts, not driver-controlled data.
  func reservedMemory(for endpoint: UInt32) -> [VirtioIommuReservedMemory]
  /// Page-aligned inclusive guest-physical MMIO apertures this endpoint may
  /// translate. The default is none; these are static machine-grant facts.
  func mmioApertures(for endpoint: UInt32) -> [VirtioIommuMemoryAperture]
  func installTranslations(_ domains: [VirtioIommuDomainState]) -> Bool
  func schedule(waitingForHost: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

extension IommuHost {
  public func reservedMemory(for endpoint: UInt32) -> [VirtioIommuReservedMemory] { [] }
  public func mmioApertures(for endpoint: UInt32) -> [VirtioIommuMemoryAperture] { [] }
}

private final class IommuBackend: VirtioPCIBackend {
  let host: any IommuHost
  var machine: VirtioIommuMachine
  var configuration: [UInt8] = []
  weak var function: VirtioPCIFunction?
  var requestPump: QueuePump?
  var eventPump: QueuePump?
  var pendingFaults: [VirtioIommuFault] = []
  /// The driver had written DRIVER_OK at the last transport change.
  private var driverReady = false
  var master = false
  var mapUnmapNegotiated = false
  var probeNegotiated = false
  var mmioNegotiated = false
  var bypassConfigNegotiated = false
  var ram: GuestAperture { host.ram }

  init(_ host: any IommuHost, machine: VirtioIommuMachine) {
    self.host = host
    self.machine = machine
  }

  func pin(queue: Int, layout: SplitQueueLayout) -> Bool {
    if queue == 0 {
      guard requestPump == nil, host.pin(queue: queue, layout: layout) else { return false }
      requestPump = QueuePump(slots: Int(layout.size))
      return true
    }
    guard queue == 1, eventPump == nil, host.pin(queue: queue, layout: layout) else { return false }
    eventPump = QueuePump(slots: Int(layout.size))
    return true
  }

  func resetQueue(queue: Int) -> Bool {
    guard queue == 0 || queue == 1 else { return false }
    if queue == 0 { requestPump = nil } else { eventPump = nil }
    // Translation domains and accepted fault reports are device state rather
    // than ring state; completed control effects and undelivered faults
    // survive resetting one queue exactly as virtio requires.
    return true
  }

  func reset() -> Bool {
    // The host reset contract includes quiescing endpoint DMA and withdrawing
    // the nested translation snapshot together with ring pins. A definite
    // failure has committed no destructive half and the entire device state
    // remains retryable.
    guard host.reset() else { return false }
    machine.domains = []
    requestPump = nil
    eventPump = nil
    pendingFaults = []
    mapUnmapNegotiated = false
    probeNegotiated = false
    mmioNegotiated = false
    bypassConfigNegotiated = false
    return true
  }

  func setBusMaster(_ enabled: Bool) -> Bool {
    guard host.setBusMaster(enabled) else { return false }
    master = enabled
    if enabled && (requestPump != nil || eventPump != nil) {
      host.schedule(waitingForHost: false)
    }
    return true
  }

  func transportStateDidChange() {
    let accepted = function?.common.transport.accepted ?? 0
    mapUnmapNegotiated = accepted & 4 != 0
    probeNegotiated = accepted & 16 != 0
    mmioNegotiated = accepted & 32 != 0
    bypassConfigNegotiated = accepted & 64 != 0
    // A fault that arrived before DRIVER_OK was kept: the driver's event
    // buffers are the device's to use from now.
    let ready = function?.common.transport.ready() ?? false
    if ready, !driverReady, master, !pendingFaults.isEmpty {
      host.schedule(waitingForHost: false)
    }
    driverReady = ready
  }

  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard master, let function else { return false }
    if queue == 1 { return drainEvents() }
    guard queue == 0, var pump = requestPump else { return false }
    var delivered = true
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: {
        VirtioIOMMU.transfer(
          segments: $0, host: host, machine: &machine,
          mapUnmapNegotiated: mapUnmapNegotiated, probeNegotiated: probeNegotiated,
          mmioNegotiated: mmioNegotiated, bypassConfigNegotiated: bypassConfigNegotiated)
      },
      interrupt: { delivered = function.queueInterrupt(0) })
    requestPump = pump
    if result == .waiting || result == .reschedule {
      host.schedule(waitingForHost: result == .waiting)
    }
    return result != .broken && delivered
  }

  /// Accept a host fault into the bounded device queue. Delivery outcome is
  /// deliberately not folded into the answer: after acceptance the device owns
  /// exactly one copy, and reporting transport trouble must never cause the
  /// host source to retry and duplicate the fault.
  func enqueueFault(_ fault: VirtioIommuFault) -> Bool {
    if let pump = eventPump, pump.broken { return false }
    guard pendingFaults.count < 64 else { return false }
    pendingFaults.append(fault)
    _ = drainEvents()
    return true
  }

  private func eventTransfer(segments: [Segment]) -> QueueTransfer {
    var space: UInt64 = 0
    for span in segments {
      guard span.writable, span.length <= DeviceIoLimit.bytes - space,
        span.length == 0 || span.length - 1 <= UInt64.max - span.address
      else { return .invalid }
      space += span.length
    }
    // Fault reports are never split across eventq buffers. Too-small buffers
    // are returned unused; conforming drivers post buffers of at least 24 bytes.
    guard space >= 24 else { return .complete(0) }
    guard let fault = pendingFaults.first else { return .waitForHost }
    return host.withPinnedPayload(segments) {
      guard scatterDeviceReply(segments, fault.bytes, host.writeByte) else { return .invalid }
      pendingFaults.removeFirst()
      return .complete(24)
    }
  }

  func drainEvents() -> Bool {
    guard master else { return true }
    // No buffer is consumed before DRIVER_OK or after FAILED; the fault
    // stays in the bounded queue.
    guard let function, function.common.transport.ready() else { return true }
    // Use the transport's current enabled layout, not the pre-enable copy
    // passed to the pin callback; pin only proves ownership of its spans.
    guard function.common.queues.indices.contains(1), var pump = eventPump
    else { return true }
    let layout = function.common.queues[1]
    var delivered = true
    let result = pump.notify(
      layout, in: ram,
      eventIndex: (function.common.transport.accepted
        & VirtioPCITransportFeature.eventIndex) != 0,
      indirectDescriptors: (function.common.transport.accepted
        & VirtioPCITransportFeature.indirectDescriptors) != 0,
      memory: host,
      attempt: { eventTransfer(segments: $0) },
      interrupt: { delivered = function.queueInterrupt(1) })
    eventPump = pump
    // Waiting here means a valid posted buffer is reserved for a future fault.
    // It must not schedule a spinning continuation; reportFault itself retries.
    if result == .reschedule { host.schedule(waitingForHost: false) }
    return result != .broken && delivered
  }

  func inject(message: UInt64, data: UInt32) -> Bool {
    host.inject(message: message, data: data)
  }
  func setINTx(asserted: Bool) { host.setINTx(asserted: asserted) }

  func readConfig(offset: Int, width: Int) -> UInt64? {
    guard width == 1 || width == 2 || width == 4 || width == 8, offset >= 0,
      UInt64(offset) + UInt64(width) <= UInt64(configuration.count), offset % width == 0
    else { return nil }
    var value: UInt64 = 0
    for index in 0..<width {
      value |= UInt64(configuration[offset + index]) << UInt64(index * 8)
    }
    return value
  }

  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool {
    // BYPASS_CONFIG makes exactly one configuration byte writable. Its value
    // is architectural only as zero or one; other fields remain immutable.
    guard bypassConfigNegotiated, offset == 36, width == 1, value <= 1 else { return false }
    configuration[36] = UInt8(value)
    return true
  }

  // MARK: Stopped state (VM-046)

  /// The control-plane state is part of the machine: translations are what
  /// isolate every assigned endpoint, and a fault the device accepted but
  /// has not yet put in an event buffer is exactly-once device state. Host
  /// endpoint properties and MMIO apertures are not carried; they are
  /// machine-composition facts and are re-derived and compared here, so a
  /// record cannot smuggle a different authority set onto another machine.
  func stoppedState() -> [UInt8]? {
    guard stoppedMasterMatches(master, function: function) else { return nil }
    var out = StateWriter()
    out.put(counted: encodeQueues([requestPump, eventPump], master: master))
    out.put(UInt64(configuration[36]), 1)
    out.put(UInt64(machine.domains.count), 1)
    for domain in machine.domains {
      out.put(UInt64(domain.translations.id), 4)
      out.put(domain.bypass)
      out.put(UInt64(domain.endpoints.count), 2)
      for endpoint in domain.endpoints { out.put(UInt64(endpoint), 4) }
      let translations = domain.translations.maps.sorted {
        ($0.start, $0.end, $0.physical, $0.flags) < ($1.start, $1.end, $1.physical, $1.flags)
      }
      out.put(UInt64(translations.count), 2)
      for translation in translations {
        out.put(translation.start, 8)
        out.put(translation.end, 8)
        out.put(translation.physical, 8)
        out.put(translation.flags, 4)
        out.put(0, 4)
      }
    }
    out.put(UInt64(pendingFaults.count), 2)
    for fault in pendingFaults {
      out.put(UInt64(fault.reason), 1)
      out.put(0, 3)
      out.put(UInt64(fault.flags), 4)
      out.put(UInt64(fault.endpoint), 4)
      out.put(0, 4)
      out.put(fault.address, 8)
    }
    return out.bytes
  }

  private func endpointFacts(
    _ endpoint: UInt32
  ) -> (reservations: [VirtioIommuReservedMemory], apertures: [VirtioIommuMemoryAperture])? {
    guard host.endpointExists(endpoint),
      let reservations = canonicalIommuReservedMemory(
        host.reservedMemory(for: endpoint), probeSize: VirtioIommuMachine.probeSize),
      let apertures = canonicalIommuMemoryApertures(host.mmioApertures(for: endpoint))
    else { return nil }
    for aperture in apertures {
      guard aperture.start % machine.pageSize == 0,
        aperture.end % machine.pageSize == machine.pageSize - 1,
        !apertureOverlapsRam(aperture, machine.ram)
      else { return nil }
    }
    return (reservations, apertures)
  }

  private func translationIsValid(
    _ translation: GuestTranslation,
    reservations: [VirtioIommuReservedMemory],
    apertures: [VirtioIommuMemoryAperture],
    mmioNegotiated: Bool
  ) -> Bool {
    guard translation.start >= machine.inputStart, translation.end <= machine.inputEnd,
      translation.start <= translation.end,
      translation.start % machine.pageSize == 0,
      translation.end % machine.pageSize == machine.pageSize - 1,
      translation.flags != 0, translation.flags & ~7 == 0,
      translation.physical % machine.pageSize == 0,
      translation.end - translation.start != UInt64.max
    else { return false }
    for region in reservations where translation.start <= region.end && region.start <= translation.end {
      return false
    }
    let size = translation.end - translation.start + 1
    if translation.flags & 4 != 0 {
      return mmioNegotiated
        && apertures.contains { apertureContains($0, translation.physical, size) }
    }
    return containsSpan(machine.ram, translation.physical, size)
  }

  /// Restore the control plane into a device that has not run. Everything
  /// is decoded and validated before the host nested-translation snapshot is
  /// replaced; if queue-pinning or bus-mastering then fails, the virtio reset
  /// path withdraws that snapshot again, so no partial authority survives a
  /// refused record.
  func restoreStoppedState(_ bytes: [UInt8], queues: [SplitQueueLayout]) -> Bool {
    guard machine.domains.isEmpty, pendingFaults.isEmpty,
      requestPump == nil, eventPump == nil
    else { return false }
    // decodeTransport has already installed the transport record. Make its
    // accepted feature bits visible here before validating model state, so a
    // record cannot pair an MMIO mapping or bypass domain with a negotiation
    // that could never have produced it.
    transportStateDidChange()
    var input = StateReader(bytes)
    guard let queueState = decodeQueues(input.counted(), count: 2, layouts: queues),
      stoppedMasterMatches(queueState.master, function: function)
    else { return false }
    let bypassConfiguration = input.flag()
    guard !bypassConfiguration || bypassConfigNegotiated else { return false }

    let domainCount = Int(input.take(1))
    guard domainCount <= 64, !input.failed else { return false }
    var restoredDomains: [VirtioIommuDomainState] = []
    var previousDomain: UInt64 = 0
    var seenEndpoints = Set<UInt32>()
    for _ in 0..<domainCount {
      let domainID = input.take(4)
      let bypass = input.flag()
      let endpointCount = Int(input.take(2))
      guard domainID >= UInt64(machine.domainStart), domainID <= UInt64(machine.domainEnd),
        domainID > previousDomain, endpointCount > 0, endpointCount <= 256
      else { return false }
      previousDomain = domainID
      var endpoints: [UInt32] = []
      var endpointReservations: [UInt32: [VirtioIommuReservedMemory]] = [:]
      var endpointApertures: [UInt32: [VirtioIommuMemoryAperture]] = [:]
      var previousEndpoint: UInt32 = 0
      for endpointIndex in 0..<endpointCount {
        let endpoint = UInt32(input.take(4))
        guard endpointIndex == 0 || endpoint > previousEndpoint,
          seenEndpoints.insert(endpoint).inserted,
          let facts = endpointFacts(endpoint)
        else { return false }
        previousEndpoint = endpoint
        if let first = endpoints.first,
          endpointReservations[first] != facts.reservations
            || endpointApertures[first] != facts.apertures
        { return false }
        endpoints.append(endpoint)
        endpointReservations[endpoint] = facts.reservations
        endpointApertures[endpoint] = facts.apertures
      }

      let translationCount = Int(input.take(2))
      guard translationCount <= machine.maxMappingsPerDomain,
        translationCount == 0 || mapUnmapNegotiated,
        !bypass || (bypassConfigNegotiated && translationCount == 0)
      else { return false }
      let first = endpoints[0]
      let reservations = endpointReservations[first] ?? []
      let apertures = endpointApertures[first] ?? []
      var translations: [GuestTranslation] = []
      var previousEnd: UInt64?
      for _ in 0..<translationCount {
        let start = input.take(8)
        let end = input.take(8)
        let physical = input.take(8)
        let flags = input.take(4)
        guard input.take(4) == 0, !input.failed else { return false }
        let translation = GuestTranslation(start: start, end: end, physical: physical, flags: flags)
        guard translationIsValid(
          translation, reservations: reservations, apertures: apertures,
          mmioNegotiated: mmioNegotiated),
          previousEnd.map({ start > $0 }) ?? true
        else { return false }
        previousEnd = end
        translations.append(translation)
      }
      var domain = VirtioIommuDomainState(
        id: UInt32(domainID), pageSize: machine.pageSize,
        maxMappings: machine.maxMappingsPerDomain, ram: machine.ram, bypass: bypass)
      domain.endpoints = endpoints
      domain.endpointReservations = endpointReservations
      domain.endpointMmioApertures = endpointApertures
      domain.translations.maps = translations
      restoredDomains.append(domain)
    }

    let faultCount = Int(input.take(2))
    guard faultCount <= 64, !input.failed else { return false }
    var restoredFaults: [VirtioIommuFault] = []
    for _ in 0..<faultCount {
      let reason = UInt8(input.take(1))
      guard input.take(3) == 0 else { return false }
      let flags = UInt32(input.take(4))
      let endpoint = UInt32(input.take(4))
      guard input.take(4) == 0, !input.failed else { return false }
      let address = input.take(8)
      guard host.endpointExists(endpoint),
        let fault = VirtioIommuFault(
          reason: reason, flags: flags, endpoint: endpoint, address: address)
      else { return false }
      restoredFaults.append(fault)
    }
    guard input.finished, host.installTranslations(restoredDomains) else { return false }

    machine.domains = restoredDomains
    pendingFaults = restoredFaults
    configuration[36] = bypassConfiguration ? 1 : 0
    // Which queues exist depends on what the driver negotiated.
    transportStateDidChange()
    for (queue, position) in queueState.queues.enumerated() {
      guard let position else { continue }
      guard pin(queue: queue, layout: queues[queue]) else {
        _ = reset()
        return false
      }
      if queue == 0 {
        requestPump?.nextAvail = position.nextAvail
        requestPump?.nextUsed = position.nextUsed
        requestPump?.broken = position.broken
      } else {
        eventPump?.nextAvail = position.nextAvail
        eventPump?.nextUsed = position.nextUsed
        eventPump?.broken = position.broken
      }
    }
    guard setBusMaster(queueState.master) else {
      _ = reset()
      return false
    }
    return true
  }
}
