/// virtio-iommu constants (virtio 1.3 section 5.13).
public enum VirtioIOMMUFeature {
  public static let inputRange: UInt64 = 1 << 0
  public static let domainRange: UInt64 = 1 << 1
  public static let mapUnmap: UInt64 = 1 << 2
  public static let bypass: UInt64 = 1 << 3
  public static let probe: UInt64 = 1 << 4
  public static let mmio: UInt64 = 1 << 5
  public static let bypassConfig: UInt64 = 1 << 6
}

public enum VirtioIOMMURequestType {
  public static let attach: UInt8 = 1
  public static let detach: UInt8 = 2
  public static let map: UInt8 = 3
  public static let unmap: UInt8 = 4
  public static let probe: UInt8 = 5
}

public enum VirtioIOMMUStatus {
  public static let ok: UInt8 = 0
  public static let ioerr: UInt8 = 1
  public static let unsupp: UInt8 = 2
  public static let deverr: UInt8 = 3
  public static let inval: UInt8 = 4
  public static let range: UInt8 = 5
  public static let noent: UInt8 = 6
  public static let fault: UInt8 = 7
  public static let nomem: UInt8 = 8
}

public enum VirtioIOMMUMapFlag {
  public static let read: UInt32 = 1 << 0
  public static let write: UInt32 = 1 << 1
  public static let mmio: UInt32 = 1 << 2
}

public enum VirtioIOMMUAttachFlag {
  public static let bypass: UInt32 = 1 << 0
}

public enum VirtioIOMMUFaultReason {
  public static let unknown: UInt8 = 0
  public static let domain: UInt8 = 1
  public static let mapping: UInt8 = 2
}

public enum VirtioIOMMUFaultFlag {
  public static let read: UInt32 = 1 << 0
  public static let write: UInt32 = 1 << 1
  public static let address: UInt32 = 1 << 8
}

public enum VirtioIOMMUProbePropertyType {
  public static let resvMem: UInt16 = 1
}

public enum VirtioIOMMUResvMemSubtype {
  public static let reserved: UInt8 = 0
  public static let msi: UInt8 = 1
}

/// One reserved-memory region of a probed endpoint (§5.13.6.8.1).
public struct VirtioIOMMUResvMem: Equatable, Sendable {
  public let subtype: UInt8
  public let start: UInt64
  public let end: UInt64

  public init(subtype: UInt8, start: UInt64, end: UInt64) {
    self.subtype = subtype
    self.start = start
    self.end = end
  }

  /// Property bytes including the 4-byte property header: type in bits
  /// 0-11 of the first le16, length covering only the value.
  public var propertyBytes: [UInt8] {
    bytesLE16(VirtioIOMMUProbePropertyType.resvMem) + bytesLE16(16)
      + [subtype, 0, 0, 0] + bytesLE64(start) + bytesLE64(end)
  }

  public static let propertyByteCount = 4 + 16
}

public enum VirtioIOMMUError: Error, Equatable, Sendable {
  case requestContainsMixedDirection
  case eventContainsReadableBuffer
  case lengthDoesNotFitHost
}

/// The platform knowledge behind an iommu device: which endpoints exist and
/// which reserved-memory regions each of them carries. Endpoint identity is
/// platform specific by specification; everything wire-visible stays in the
/// device model.
public protocol VirtioIOMMUBackend: Sendable {
  func iommuEndpointExists(_ endpoint: UInt32) -> Bool
  func iommuReservedMemory(for endpoint: UInt32) -> [VirtioIOMMUResvMem]
}

extension VirtioIOMMUBackend {
  public func iommuReservedMemory(for endpoint: UInt32) -> [VirtioIOMMUResvMem] { [] }
}

/// One mapping created by a MAP request. Mappings are never split: the
/// device-visible object is exactly the range one request created.
public struct VirtioIOMMUMapping: Equatable, Sendable {
  public let virtualStart: UInt64
  public let virtualEnd: UInt64
  public let physicalStart: UInt64
  public let flags: UInt32

  public init(virtualStart: UInt64, virtualEnd: UInt64, physicalStart: UInt64, flags: UInt32) {
    self.virtualStart = virtualStart
    self.virtualEnd = virtualEnd
    self.physicalStart = physicalStart
    self.flags = flags
  }

  public func contains(virtualAddress address: UInt64) -> Bool {
    address >= virtualStart && address <= virtualEnd
  }

  public func intersects(start: UInt64, end: UInt64) -> Bool {
    start <= virtualEnd && end >= virtualStart
  }
}

public struct VirtioIOMMUDomain: Equatable, Sendable {
  public let id: UInt32
  public let bypass: Bool
  public var endpoints: Set<UInt32>
  public var mappings: [VirtioIOMMUMapping]

  public init(id: UInt32, bypass: Bool) {
    self.id = id
    self.bypass = bypass
    endpoints = []
    mappings = []
  }
}

/// The result of an endpoint access translation.
public enum VirtioIOMMUTranslation: Equatable, Sendable {
  case physical(UInt64)
  case faulted
}

/// virtio-iommu device, device ID 23 (virtio 1.3 section 5.13). Two
/// virtqueues: requestq and eventq. The model implements the exact request
/// validation order of §5.13.6, the mapping/unmapping semantics of
/// §5.13.6.5-6 (mappings are atomic, unmap of a partial mapping fails
/// without removing anything), bypass-mode resolution of §5.13.6, probe
/// property serialization and fault reporting on the event queue.
public struct VirtioIOMMUDevice: Equatable, Sendable {
  public static let deviceID: UInt16 = 23

  public private(set) var state: VirtioDeviceState
  public private(set) var requestQueue: SplitVirtqueue
  public private(set) var eventQueue: SplitVirtqueue

  public let pageSizeMask: UInt64
  public let inputRangeStart: UInt64
  public let inputRangeEnd: UInt64
  public let domainRangeStart: UInt32
  public let domainRangeEnd: UInt32
  public let probeSize: UInt32
  /// The configuration's bypass field (§5.13.4): whether unattached
  /// endpoints are in bypass mode. Driver-writable when BYPASS_CONFIG is
  /// negotiated; survives device reset, restored on system reset.
  public private(set) var bypassConfiguration: UInt8

  public private(set) var domains: [UInt32: VirtioIOMMUDomain]
  public private(set) var attachment: [UInt32: UInt32]
  private var pendingFaults: [[UInt8]]

  public init(
    pageSizeMask: UInt64 = 1 << 12,
    inputRange: (start: UInt64, end: UInt64)? = (0, UInt64.max),
    domainRange: (start: UInt32, end: UInt32)? = (0, UInt32.max),
    probeSize: UInt32 = 512,
    initialBypass: Bool = false,
    commonFeatures: UInt64 = VirtioFeature.ringIndirectDescriptor | VirtioFeature.ringEventIndex
  ) {
    precondition(pageSizeMask != 0)
    var features = commonFeatures | VirtioIOMMUFeature.mapUnmap
      | VirtioIOMMUFeature.mmio | VirtioIOMMUFeature.bypassConfig
      | VirtioIOMMUFeature.probe
    if inputRange != nil { features |= VirtioIOMMUFeature.inputRange }
    if domainRange != nil { features |= VirtioIOMMUFeature.domainRange }
    state = VirtioDeviceState(offeredFeatures: features)
    requestQueue = SplitVirtqueue()
    eventQueue = SplitVirtqueue()
    self.pageSizeMask = pageSizeMask
    inputRangeStart = inputRange?.start ?? 0
    inputRangeEnd = inputRange?.end ?? UInt64.max
    domainRangeStart = domainRange?.start ?? 0
    domainRangeEnd = domainRange?.end ?? UInt32.max
    self.probeSize = probeSize
    bypassConfiguration = initialBypass ? 1 : 0
    domains = [:]
    attachment = [:]
    pendingFaults = []
  }

  /// The page granularity: the least significant bit of page_size_mask.
  public var pageGranularity: UInt64 {
    pageSizeMask & (~pageSizeMask &+ 1)
  }

  public mutating func reset() {
    state.reset()
    requestQueue.reset()
    eventQueue.reset()
    domains = [:]
    attachment = [:]
    pendingFaults = []
    // bypassConfiguration deliberately survives device reset (§5.13.4.2).
  }

  public mutating func writeStatus(_ value: UInt8) throws {
    if value == 0 { reset() } else { try state.writeStatus(value) }
  }

  public mutating func selectFeatures(_ selection: UInt64) throws {
    try state.selectFeatures(selection)
  }

  /// Write the driver-writable bypass configuration field. Only 0 and 1 are
  /// valid device-visible values.
  public mutating func writeBypassConfiguration(_ value: UInt8) throws {
    precondition(value <= 1)
    bypassConfiguration = value
    state.configurationChanged()
  }

  /// Device configuration bytes exactly as the transport exposes them.
  /// Fields are present in order only when their feature is offered.
  public var configurationBytes: [UInt8] {
    var bytes = bytesLE64(pageSizeMask)
    if state.offeredFeatures & VirtioIOMMUFeature.inputRange != 0 {
      bytes += bytesLE64(inputRangeStart) + bytesLE64(inputRangeEnd)
    }
    if state.offeredFeatures & VirtioIOMMUFeature.domainRange != 0 {
      bytes += bytesLE32(domainRangeStart) + bytesLE32(domainRangeEnd)
    }
    if state.offeredFeatures & VirtioIOMMUFeature.probe != 0 {
      bytes += bytesLE32(probeSize)
    }
    if state.offeredFeatures & VirtioIOMMUFeature.bypassConfig != 0 {
      bytes += [bypassConfiguration, 0, 0, 0]
    }
    return bytes
  }

  /// Whether an endpoint is in bypass mode, resolving the full rule of
  /// §5.13.6: bypass configuration for unattached endpoints, the attach
  /// flag for bypass domains.
  public func endpointInBypass(_ endpoint: UInt32) -> Bool {
    if let domainID = attachment[endpoint], let domain = domains[domainID] {
      return domain.bypass
    }
    if state.acceptedFeatures & VirtioIOMMUFeature.bypass != 0 { return true }
    return bypassConfiguration == 1
  }

  // MARK: - Request processing

  /// Process one request buffer. Request layout is one device-readable part
  /// (head plus type-specific body) followed by one device-writable part
  /// (tail, preceded by probe properties for PROBE). When the request
  /// cannot be parsed the buffers complete unwritten with used length zero,
  /// per §5.13.6.
  ///
  /// Returns nil when no buffer is available; otherwise whether the
  /// completion requires an interrupt.
  @discardableResult
  public mutating func processRequestOne(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioIOMMUBackend
  ) throws -> Bool? {
    guard let chain = try requestQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }

    let readable = try gatherReadableBytes(chain, memory: memory)
    guard readable.count >= 4 else {
      return try finishUnparseable(chain, layout: layout, memory: memory)
    }
    let type = readable[0]
    // The head's reserved bytes are ignored by the device (§5.13.6.2).
    let body = Array(readable.dropFirst(4))

    switch type {
    case VirtioIOMMURequestType.attach:
      return try processAttach(chain, body: body, layout: layout, memory: memory, backend: backend)
    case VirtioIOMMURequestType.detach:
      return try processDetach(chain, body: body, layout: layout, memory: memory, backend: backend)
    case VirtioIOMMURequestType.map:
      return try processMap(chain, body: body, layout: layout, memory: memory, backend: backend)
    case VirtioIOMMURequestType.unmap:
      return try processUnmap(chain, body: body, layout: layout, memory: memory, backend: backend)
    case VirtioIOMMURequestType.probe:
      return try processProbe(chain, body: body, layout: layout, memory: memory, backend: backend)
    default:
      // Unrecognized request type: buffers complete unwritten.
      return try finishUnparseable(chain, layout: layout, memory: memory)
    }
  }

  /// Complete a chain without writing anything: the unparsable-request
  /// contract of §5.13.6 and the unknown-type rule of §5.13.6.2.
  private mutating func finishUnparseable(
    _ chain: VirtioDescriptorChain, layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> Bool {
    try requestQueue.complete(
      chain, bytesWritten: 0, layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }

  /// Write the tail status into the writable stream at the given offset and
  /// complete with the used length covering everything written.
  private mutating func finishWithStatus(
    _ chain: VirtioDescriptorChain, status: UInt8, tailOffset: UInt64,
    propertiesBytes: Int, layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> Bool {
    var written: [UInt8] = []
    if propertiesBytes != 0 {
      written = [UInt8](repeating: 0, count: propertiesBytes)
    }
    // The tail's reserved bytes are zero; only byte 0 carries the status.
    let tail = [status, 0, 0, 0]
    if propertiesBytes != 0 {
      try writeWritableBytes(written, at: 0, into: chain, memory: memory)
    }
    try writeWritableBytes(tail, at: tailOffset, into: chain, memory: memory)
    return try requestQueue.complete(
      chain, bytesWritten: tailOffset + 4, layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }

  private func unusedWritableTailOffset(
    _ chain: VirtioDescriptorChain, type: UInt8
  ) -> UInt64? {
    // For PROBE the tail follows probe_size bytes of properties; for every
    // other request the writable stream begins with the tail.
    if type == VirtioIOMMURequestType.probe { return UInt64(probeSize) }
    return 0
  }

  private mutating func processAttach(
    _ chain: VirtioDescriptorChain, body: [UInt8],
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioIOMMUBackend
  ) throws -> Bool {
    // domain le32, endpoint le32, flags le32, reserved[4] = 16 bytes.
    guard body.count >= 16, chain.writableBytes >= 4 else {
      return try finishUnparseable(chain, layout: layout, memory: memory)
    }
    let domain = le32(body[0..<4])
    let endpoint = le32(body[4..<8])
    let flags = le32(body[8..<12])
    let reserved = body[12..<16]

    var status = VirtioIOMMUStatus.ok
    if reserved.contains(where: { $0 != 0 }) || flags & ~VirtioIOMMUAttachFlag.bypass != 0 {
      status = VirtioIOMMUStatus.inval
    } else if !backend.iommuEndpointExists(endpoint) {
      status = VirtioIOMMUStatus.noent
    } else {
      let wantsBypass = flags & VirtioIOMMUAttachFlag.bypass != 0
      if state.acceptedFeatures & VirtioIOMMUFeature.bypassConfig == 0, wantsBypass {
        status = VirtioIOMMUStatus.inval
      } else if let existing = domains[domain], existing.bypass != wantsBypass,
        !existing.endpoints.isEmpty
      {
        status = VirtioIOMMUStatus.inval
      } else {
        // Re-attachment detaches first, exactly as if the driver had
        // issued DETACH followed by ATTACH (§5.13.6.3.2).
        if let oldDomainID = attachment[endpoint], var old = domains[oldDomainID] {
          old.endpoints.remove(endpoint)
          domains[oldDomainID] = old.endpoints.isEmpty ? nil : old
          attachment[endpoint] = nil
        }
        var target = domains[domain] ?? VirtioIOMMUDomain(id: domain, bypass: wantsBypass)
        target.endpoints.insert(endpoint)
        domains[domain] = target
        attachment[endpoint] = domain
      }
    }
    return try finishWithStatus(
      chain, status: status, tailOffset: 0, propertiesBytes: 0,
      layout: layout, memory: memory)
  }

  private mutating func processDetach(
    _ chain: VirtioDescriptorChain, body: [UInt8],
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioIOMMUBackend
  ) throws -> Bool {
    // domain le32, endpoint le32, reserved[8] = 16 bytes.
    guard body.count >= 16, chain.writableBytes >= 4 else {
      return try finishUnparseable(chain, layout: layout, memory: memory)
    }
    let domain = le32(body[0..<4])
    let endpoint = le32(body[4..<8])

    var status = VirtioIOMMUStatus.ok
    if !backend.iommuEndpointExists(endpoint) {
      status = VirtioIOMMUStatus.noent
    } else if attachment[endpoint] != domain {
      status = VirtioIOMMUStatus.inval
    } else {
      var target = domains[domain]!
      target.endpoints.remove(endpoint)
      domains[domain] = target.endpoints.isEmpty ? nil : target
      attachment[endpoint] = nil
    }
    return try finishWithStatus(
      chain, status: status, tailOffset: 0, propertiesBytes: 0,
      layout: layout, memory: memory)
  }

  private mutating func processMap(
    _ chain: VirtioDescriptorChain, body: [UInt8],
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioIOMMUBackend
  ) throws -> Bool {
    // domain le32, virt_start le64, virt_end le64, phys_start le64,
    // flags le32 = 32 bytes.
    guard body.count >= 32, chain.writableBytes >= 4 else {
      return try finishUnparseable(chain, layout: layout, memory: memory)
    }
    if state.acceptedFeatures & VirtioIOMMUFeature.mapUnmap == 0 {
      return try finishWithStatus(
        chain, status: VirtioIOMMUStatus.unsupp, tailOffset: 0,
        propertiesBytes: 0, layout: layout, memory: memory)
    }
    let domain = le32(body[0..<4])
    let virtualStart = le64(body[4..<12])
    let virtualEnd = le64(body[12..<20])
    let physicalStart = le64(body[20..<28])
    let flags = le32(body[28..<32])

    let knownFlags = VirtioIOMMUMapFlag.read | VirtioIOMMUMapFlag.write
      | VirtioIOMMUMapFlag.mmio
    var status = VirtioIOMMUStatus.ok
    if flags & ~knownFlags != 0 {
      status = VirtioIOMMUStatus.inval
    } else if flags & VirtioIOMMUMapFlag.mmio != 0,
      state.acceptedFeatures & VirtioIOMMUFeature.mmio == 0
    {
      status = VirtioIOMMUStatus.inval
    } else if virtualEnd <= virtualStart {
      status = VirtioIOMMUStatus.inval
    } else if state.offeredFeatures & VirtioIOMMUFeature.inputRange != 0,
      virtualStart < inputRangeStart || virtualEnd > inputRangeEnd
    {
      status = VirtioIOMMUStatus.range
    } else if state.offeredFeatures & VirtioIOMMUFeature.domainRange != 0,
      domain < domainRangeStart || domain > domainRangeEnd
    {
      status = VirtioIOMMUStatus.range
    } else if !alignedToGranularity(virtualStart) || !alignedToGranularity(physicalStart)
      || !alignedToGranularity(virtualEnd &+ 1)
    {
      status = VirtioIOMMUStatus.range
    } else if domains[domain] == nil {
      status = VirtioIOMMUStatus.noent
    } else if domains[domain]!.bypass {
      status = VirtioIOMMUStatus.inval
    } else {
      // Overlap with an existing mapping, or with a reserved region of any
      // endpoint attached to the domain, is a rejection.
      let existing = domains[domain]!
      var rejected = false
      for mapping in existing.mappings
      where mapping.intersects(start: virtualStart, end: virtualEnd) {
        status = VirtioIOMMUStatus.inval
        rejected = true
        break
      }
      if !rejected {
        for endpoint in existing.endpoints {
          for region in backend.iommuReservedMemory(for: endpoint)
          where virtualStart <= region.end && virtualEnd >= region.start {
            status = VirtioIOMMUStatus.inval
            rejected = true
            break
          }
          if rejected { break }
        }
      }
      if !rejected {
        var target = existing
        target.mappings.append(
          VirtioIOMMUMapping(
            virtualStart: virtualStart, virtualEnd: virtualEnd,
            physicalStart: physicalStart, flags: flags))
        domains[domain] = target
      }
    }
    return try finishWithStatus(
      chain, status: status, tailOffset: 0, propertiesBytes: 0,
      layout: layout, memory: memory)
  }

  private func alignedToGranularity(_ address: UInt64) -> Bool {
    address % pageGranularity == 0
  }

  private mutating func processUnmap(
    _ chain: VirtioDescriptorChain, body: [UInt8],
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioIOMMUBackend
  ) throws -> Bool {
    // domain le32, virt_start le64, virt_end le64, reserved[4] = 24 bytes.
    guard body.count >= 24, chain.writableBytes >= 4 else {
      return try finishUnparseable(chain, layout: layout, memory: memory)
    }
    if state.acceptedFeatures & VirtioIOMMUFeature.mapUnmap == 0 {
      return try finishWithStatus(
        chain, status: VirtioIOMMUStatus.unsupp, tailOffset: 0,
        propertiesBytes: 0, layout: layout, memory: memory)
    }
    let domain = le32(body[0..<4])
    let virtualStart = le64(body[4..<12])
    let virtualEnd = le64(body[12..<20])

    var status = VirtioIOMMUStatus.ok
    if domains[domain] == nil {
      status = VirtioIOMMUStatus.noent
    } else if domains[domain]!.bypass {
      status = VirtioIOMMUStatus.inval
    } else {
      var target = domains[domain]!
      // A range that would split any mapping fails atomically (§5.13.6.6.2).
      for mapping in target.mappings
      where mapping.intersects(start: virtualStart, end: virtualEnd) {
        if mapping.virtualStart < virtualStart || mapping.virtualEnd > virtualEnd {
          return try finishWithStatus(
            chain, status: VirtioIOMMUStatus.range, tailOffset: 0,
            propertiesBytes: 0, layout: layout, memory: memory)
        }
      }
      target.mappings.removeAll { $0.intersects(start: virtualStart, end: virtualEnd) }
      domains[domain] = target
    }
    return try finishWithStatus(
      chain, status: status, tailOffset: 0, propertiesBytes: 0,
      layout: layout, memory: memory)
  }

  private mutating func processProbe(
    _ chain: VirtioDescriptorChain, body: [UInt8],
    layout: SplitVirtqueueLayout, memory: any VirtioMemory,
    backend: any VirtioIOMMUBackend
  ) throws -> Bool {
    // endpoint le32, reserved[64] = 68 readable bytes minimum.
    if state.acceptedFeatures & VirtioIOMMUFeature.probe == 0 {
      // PROBE without the feature: buffer completes unwritten (§5.13.6.7.2).
      return try finishUnparseable(chain, layout: layout, memory: memory)
    }
    guard body.count >= 68 else {
      return try finishUnparseable(chain, layout: layout, memory: memory)
    }
    let endpoint = le32(body[0..<4])
    guard backend.iommuEndpointExists(endpoint) else {
      guard chain.writableBytes >= UInt64(probeSize) + 4 else {
        return try finishUnparseable(chain, layout: layout, memory: memory)
      }
      return try finishWithStatus(
        chain, status: VirtioIOMMUStatus.noent, tailOffset: UInt64(probeSize),
        propertiesBytes: 0, layout: layout, memory: memory)
    }
    // Serialize this endpoint's properties. If they do not fit probe_size,
    // no property is written and the request fails with INVAL (§5.13.6.7.2).
    var properties: [UInt8] = []
    for region in backend.iommuReservedMemory(for: endpoint) {
      properties += region.propertyBytes
    }
    guard properties.count <= Int(probeSize) else {
      guard chain.writableBytes >= UInt64(probeSize) + 4 else {
        return try finishUnparseable(chain, layout: layout, memory: memory)
      }
      return try finishWithStatus(
        chain, status: VirtioIOMMUStatus.inval, tailOffset: UInt64(probeSize),
        propertiesBytes: 0, layout: layout, memory: memory)
    }
    guard chain.writableBytes >= UInt64(probeSize) + 4 else {
      return try finishUnparseable(chain, layout: layout, memory: memory)
    }
    // Property bytes, zero-filled to probe_size, then the tail.
    var padded = properties
    padded += [UInt8](repeating: 0, count: Int(probeSize) - properties.count)
    try writeWritableBytes(padded, at: 0, into: chain, memory: memory)
    try writeWritableBytes(
      [VirtioIOMMUStatus.ok, 0, 0, 0], at: UInt64(probeSize), into: chain, memory: memory)
    return try requestQueue.complete(
      chain, bytesWritten: UInt64(probeSize) + 4, layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }

  // MARK: - Translation and fault reporting

  /// Translate one endpoint access exactly as the IOMMU would. An access
  /// must lie entirely within one mapping; an access crossing a mapping
  /// boundary faults because no single translation covers it. Bypass
  /// endpoints translate through the identity function.
  @discardableResult
  public mutating func translate(
    endpoint: UInt32, virtualAddress: UInt64, byteCount: UInt64, write: Bool
  ) -> VirtioIOMMUTranslation {
    guard byteCount != 0, validSpan(virtualAddress, byteCount) else {
      reportFault(endpoint: endpoint, address: virtualAddress, write: write,
        reason: VirtioIOMMUFaultReason.mapping)
      return .faulted
    }
    if endpointInBypass(endpoint) {
      return .physical(virtualAddress)
    }
    guard let domainID = attachment[endpoint], let domain = domains[domainID] else {
      reportFault(endpoint: endpoint, address: virtualAddress, write: write,
        reason: VirtioIOMMUFaultReason.domain)
      return .faulted
    }
    let lastByte = virtualAddress &+ byteCount &- 1
    for mapping in domain.mappings where mapping.contains(virtualAddress: virtualAddress) {
      guard mapping.contains(virtualAddress: lastByte) else { break }
      let needed = write ? VirtioIOMMUMapFlag.write : VirtioIOMMUMapFlag.read
      // WRITE without READ may still permit reads on some architectures;
      // this reference model implements the strict permission bits.
      guard mapping.flags & needed != 0 else { break }
      return .physical(virtualAddress - mapping.virtualStart + mapping.physicalStart)
    }
    reportFault(endpoint: endpoint, address: virtualAddress, write: write,
      reason: VirtioIOMMUFaultReason.mapping)
    return .faulted
  }

  /// Enqueue a fault report for the event queue, bytes exactly as
  /// struct virtio_iommu_fault serializes them.
  public mutating func reportFault(
    endpoint: UInt32, address: UInt64, write: Bool, reason: UInt8
  ) {
    var flags = VirtioIOMMUFaultFlag.address
    flags |= write ? VirtioIOMMUFaultFlag.write : VirtioIOMMUFaultFlag.read
    let bytes = [reason, 0, 0, 0] + bytesLE32(flags) + bytesLE32(endpoint)
      + bytesLE32(0) + bytesLE64(address)
    pendingFaults.append(bytes)
  }

  /// Fill one eventq buffer with a pending fault report. A buffer too small
  /// for the 24-byte report completes empty so the driver can post a
  /// correct one; reports are never split across buffers.
  @discardableResult
  public mutating func processEventOne(
    layout: SplitVirtqueueLayout, memory: any VirtioMemory
  ) throws -> Bool? {
    guard !pendingFaults.isEmpty else { return nil }
    guard let chain = try eventQueue.pop(
      layout: layout, memory: memory, features: state.acceptedFeatures)
    else { return nil }

    guard chain.readableBytes == 0 else {
      throw VirtioIOMMUError.eventContainsReadableBuffer
    }
    let fault = pendingFaults[0]
    guard chain.writableBytes >= UInt64(fault.count) else {
      return try eventQueue.complete(
        chain, bytesWritten: 0, layout: layout, memory: memory,
        features: state.acceptedFeatures)
    }
    try scatterWritableBytes(fault, into: chain, memory: memory)
    pendingFaults.removeFirst()
    return try eventQueue.complete(
      chain, bytesWritten: UInt64(fault.count), layout: layout, memory: memory,
      features: state.acceptedFeatures)
  }

  public var hasPendingFaults: Bool { !pendingFaults.isEmpty }
  public var pendingFaultCount: Int { pendingFaults.count }
}
