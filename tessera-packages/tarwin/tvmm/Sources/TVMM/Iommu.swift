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
  // the domain number in the message. No BYPASS or MMIO mapping is advertised.
  public mutating func command(
    _ b: [UInt8],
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
      if flags == 0 || flags > 3 { return 4 }
      if physical % pageSize != 0 || end - start == 0xffff_ffff_ffff_ffff
        || !containsSpan(ram, physical, end - start + 1)
      {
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
  public internal(set) var endpoints: [UInt32]
  public internal(set) var translations: GuestDomain

  public init(id: UInt32, pageSize: UInt64, maxMappings: Int, ram: GuestAperture) {
    endpoints = []
    translations = GuestDomain(
      id: UInt64(id), pageSize: pageSize, maxMappings: maxMappings, ram: ram)
  }
}

/// The control-plane state of one virtio-iommu. tvmm never offers bypass:
/// unattached endpoints have no DMA authority. Every mutation is prepared as
/// a complete snapshot and installed through the host IOMMU callback before
/// it becomes visible here; a definite false answer leaves the prior snapshot
/// intact and retryable.
public struct VirtioIommuMachine {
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
    _ request: [UInt8], endpointExists: (UInt32) -> Bool,
    install: ([VirtioIommuDomainState]) -> Bool
  ) -> UInt8 {
    let domain = UInt32(vword(request, 4, 4))
    let endpoint = UInt32(vword(request, 8, 4))
    let flags = vword(request, 12, 4)
    // tvmm does not offer BYPASS_CONFIG. Until it does, no attach flag exists.
    guard flags == 0 else { return 4 }
    for byte in request[16..<20] where byte != 0 { return 4 }
    guard domain >= domainStart, domain <= domainEnd else { return 5 }
    guard endpointExists(endpoint) else { return 6 }

    if let location = endpointLocation(endpoint), domains[location.domain].translations.id == UInt64(domain) {
      return 0
    }
    var next = domains
    if let location = endpointLocation(endpoint) {
      next[location.domain].endpoints.remove(at: location.index)
      if next[location.domain].endpoints.isEmpty {
        next.remove(at: location.domain)
      }
    }
    if let index = next.firstIndex(where: { $0.translations.id == UInt64(domain) }) {
      guard !next[index].endpoints.contains(endpoint), next[index].endpoints.count < 256 else {
        return 8
      }
      Self.insertSorted(endpoint, into: &next[index].endpoints)
    } else {
      guard next.count < 64 else { return 8 }
      var created = VirtioIommuDomainState(
        id: domain, pageSize: pageSize, maxMappings: maxMappingsPerDomain, ram: ram)
      created.endpoints.append(endpoint)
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
    _ request: [UInt8], mapUnmapNegotiated: Bool,
    endpointExists: (UInt32) -> Bool,
    install: ([VirtioIommuDomainState]) -> Bool
  ) -> UInt8? {
    guard request.count >= 4 else { return nil }
    let type = request[0]
    let exactLength: Int
    switch type {
    case 1: exactLength = 20
    case 2: exactLength = 16
    case 3: exactLength = 36
    case 4: exactLength = 28
    default: return nil
    }
    guard request.count == exactLength else { return nil }
    switch type {
    case 1:
      return attach(request, endpointExists: endpointExists, install: install)
    case 2:
      return detach(request, endpointExists: endpointExists, install: install)
    case 3, 4:
      guard mapUnmapNegotiated else { return 2 }
      let domain = UInt32(vword(request, 4, 4))
      guard domain >= domainStart, domain <= domainEnd else { return 5 }
      guard let index = domainIndex(domain) else { return 6 }
      let start = vword(request, 8, 8)
      let end = vword(request, 16, 8)
      guard start >= inputStart, end <= inputEnd else { return 5 }
      var translations = domains[index].translations
      let status = translations.command(request) { replacement in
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

// Virtio 1.3 §5.13. One request queue and one event queue. PROBE, bypass and
// MMIO-memory-type features are not advertised: endpoints are machine-supplied,
// unattached endpoints have no authority, and nested assignment uses normal
// memory translations. Faults enter only through reportFault from the nested
// host-IOMMU fault path; none is fabricated or inferred from control traffic.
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
    for _ in 0..<32 { config.append(0) }
    Self.putConfig(&config, 0, pageSize, 8)
    Self.putConfig(&config, 8, inputStart, 8)
    Self.putConfig(&config, 16, inputEnd, 8)
    Self.putConfig(&config, 24, UInt64(domainStart), 4)
    Self.putConfig(&config, 28, UInt64(domainEnd), 4)
    backend.configuration = config
    guard
      let function = VirtioPCIFunction(
        device: 23, classCode: 0xff0000,
        features: (1 << 32) | 1 | 2 | 4,
        queues: [queueSize, queueSize], vectors: vectors,
        configLength: 32, backend: backend)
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
    mapUnmapNegotiated: Bool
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
      guard writableSpace >= 4,
        let status = machine.command(
          request, mapUnmapNegotiated: mapUnmapNegotiated,
          endpointExists: host.endpointExists, install: host.installTranslations)
      else { return .complete(0) }
      guard scatterDeviceReply(segments, [status, 0, 0, 0], host.writeByte) else {
        return .invalid
      }
      return .complete(4)
    }
  }
}

/// Host boundary for one VM's IOMMU. `installTranslations` is an atomic,
/// definite answer: false means no part of the replacement was installed.
/// Endpoint existence comes from machine PCI ownership, not driver input.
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
  func installTranslations(_ domains: [VirtioIommuDomainState]) -> Bool
  func schedule(waitingForHost: Bool)
  func inject(message: UInt64, data: UInt32) -> Bool
  func setINTx(asserted: Bool)
}

private final class IommuBackend: VirtioPCIBackend {
  let host: any IommuHost
  var machine: VirtioIommuMachine
  var configuration: [UInt8] = []
  weak var function: VirtioPCIFunction?
  var requestPump: QueuePump?
  var eventPump: QueuePump?
  var pendingFaults: [VirtioIommuFault] = []
  var master = false
  var mapUnmapNegotiated = false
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
    mapUnmapNegotiated = (function?.common.transport.accepted ?? 0) & 4 != 0
  }

  func kick(queue: Int, layout: SplitQueueLayout) -> Bool {
    guard master, let function else { return false }
    if queue == 1 { return drainEvents() }
    guard queue == 0, var pump = requestPump else { return false }
    var delivered = true
    let result = pump.notify(
      layout, in: ram, eventIndex: false, memory: host,
      attempt: {
        VirtioIOMMU.transfer(
          segments: $0, host: host, machine: &machine,
          mapUnmapNegotiated: mapUnmapNegotiated)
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
    // Use the transport's current enabled layout, not the pre-enable copy
    // passed to the pin callback; pin only proves ownership of its spans.
    guard let function, function.common.queues.indices.contains(1), var pump = eventPump
    else { return true }
    let layout = function.common.queues[1]
    var delivered = true
    let result = pump.notify(
      layout, in: ram, eventIndex: false, memory: host,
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

  func writeConfig(offset: Int, width: Int, value: UInt64) -> Bool { false }
}
