import TarwinArchHostedMachine
import TarwinDevice

// The hosted IOMMU as tarwin-device's `DmaTranslation` (Tarwin.md section
// 19.4 rule 1): one translation unit the kernel's DMA path drives exactly as
// it drives an SMMUv3, a VT-d unit, an AMD-Vi unit or a RISC-V IOMMU. Where
// the hardware backends walk and publish table memory of their own, this
// unit's tables live inside the hosted machine model, so the backend
// programs them through the unit's interface; the effect on a device's DMA
// is the machine's, never the backend's.
//
// The hosted machine's memory is the host's memory: a frame the kernel
// pins is the host address of the page's base, which is what the unit's
// tables carry. The unit has a write-only page encoding, so `mapPage`
// installs exactly the access it is given and never widens a device-write
// page into a readable one. Identifiers the kernel chooses are the device
// identities the machine's interrupt remapping already uses.

/// One domain of the hosted unit: the machine's domain handle under the
/// kernel-chosen nonzero identifier. Noncopyable because destroying the
/// domain is the composition's exactly-once teardown.
public struct HostedDmaDomain: ~Copyable {
  /// The kernel-chosen identifier, 1...domainLimit.
  public let id: UInt16
  let handle: HostedDMADomain
}

/// One requester bound to a hosted domain. The machine attaches the device
/// only when `activate` runs: before that every access of the requester is
/// the unit's no-domain refusal, as a blocked stream's is on hardware.
public struct HostedDmaBinding: ~Copyable {
  /// The requester identifier the kernel bound.
  public let requester: UInt32
  let device: UInt64
  let domain: HostedDMADomain
  let translationCache: Bool
  var attached = false
}

/// What the domain's tables hold for one page, as the kernel last
/// programmed them. The machine is the only writer of its own tables and
/// this backend is the only driver of the machine, so the record of a
/// page is the table's content; the detached record is the quarantine
/// marker an invalid nonzero entry is on hardware, occupying the address
/// until the drain clears it.
private enum HostedDmaLeafRecord {
  case live(UInt64)
  case detached(UInt64)
}

public struct HostedDmaTranslation: DmaTranslation {
  /// The hosted unit this backend programs.
  public let unit: HostedIOMMU
  private var leaves: [HostedDMADomain: [UInt64: HostedDmaLeafRecord]] = [:]

  public init(unit: HostedIOMMU) {
    self.unit = unit
  }

  /// The I/O virtual addresses a domain of this unit translates. Page zero
  /// is never one of them, as on every hardware backend.
  public var aperture: DeviceRange {
    let page = UInt64(unit.pageBytes)
    return DeviceRange(base: page, length: (UInt64(1) << UInt64(unit.addressBits)) - page)
  }

  public var pageBytes: UInt64 { UInt64(unit.pageBytes) }

  /// The unit's domains are kernel-identified 1...domainLimit; the machine
  /// caps the count, and the identifier space caps it further.
  public var domainLimit: UInt16 {
    UInt16(min(UInt64(unit.domainCapacity), UInt64(UInt16.max)))
  }

  /// A requester may keep an address translation cache of its own.
  public var deviceCaches: Bool { true }

  /// A fresh, empty domain under `id`. Nil when the identifier is outside
  /// the unit's space or the machine has no domain left.
  public mutating func makeDomain(id: UInt16) -> HostedDmaDomain? {
    guard id != 0, id <= domainLimit, let handle = unit.createDomain() else { return nil }
    return HostedDmaDomain(id: id, handle: handle)
  }

  /// Destroys a domain whose every binding was retired and whose mappings
  /// are drained, the composition's teardown outside the protocol. False is
  /// the machine's refusal while a device is still attached.
  @discardableResult
  public mutating func destroyDomain(_ domain: consuming HostedDmaDomain) -> Bool {
    guard unit.destroyDomain(domain.handle) else { return false }
    leaves.removeValue(forKey: domain.handle)
    return true
  }

  /// Bind a blocked requester. The machine attach is deferred to
  /// `activate`: until then the requester has no domain at all, and nothing
  /// it does reaches memory. A requester is one device identity of the
  /// machine, so it binds at most once at a time.
  public mutating func bind(
    _ domain: borrowing HostedDmaDomain, requester: UInt32, deviceCache: Bool
  ) -> HostedDmaBinding? {
    HostedDmaBinding(
      requester: requester, device: UInt64(requester), domain: domain.handle,
      translationCache: deviceCache)
  }

  /// Publish the binding: the machine attaches the device to the domain,
  /// with its own translation cache when the kernel offered one. False
  /// leaves the binding unactivated for the kernel's retry or teardown.
  public mutating func activate(_ binding: inout HostedDmaBinding) -> Bool {
    guard !binding.attached else { return false }
    guard
      unit.attach(
        device: binding.device, to: binding.domain, translationCache: binding.translationCache)
    else { return false }
    binding.attached = true
    return true
  }

  /// Detach a stopped and drained requester; what it cached is gone with
  /// the attachment and accesses in flight have ended when this returns.
  public mutating func retire(_ binding: inout HostedDmaBinding) -> Bool {
    guard binding.attached else { return false }
    guard unit.detach(device: binding.device) else { return false }
    binding.attached = false
    return true
  }

  private func pageIndex(_ iova: UInt64) -> UInt64? {
    let page = UInt64(unit.pageBytes)
    guard iova != 0, iova & (page - 1) == 0, aperture.contains(DeviceRange(base: iova, length: page))
    else { return nil }
    return iova / page
  }

  /// What the domain holds at `iova`, read without changing anything.
  public func leaf(_ domain: borrowing HostedDmaDomain, iova: UInt64) -> DmaLeaf {
    guard let page = pageIndex(iova) else { return .damaged }
    switch leaves[domain.handle]?[page] {
    case .none: return .vacant
    case .live(let frame): return .live(frame)
    case .detached(let frame): return .detached(frame)
    }
  }

  /// Install one pinned frame with exactly `access`. The hosted unit
  /// encodes device-write without device-read, so no read authority is
  /// needed for a write-only page and `memoryReadable` changes nothing.
  /// An occupied or quarantined page is never overwritten.
  public mutating func mapPage(
    _ domain: borrowing HostedDmaDomain, iova: UInt64, frame: UInt64, access: DmaAccess,
    memoryReadable: Bool
  ) -> Bool {
    let page = UInt64(unit.pageBytes)
    guard
      let index = pageIndex(iova),
      frame != 0, frame & (page - 1) == 0, let host = UInt(exactly: frame),
      case .none = leaves[domain.handle]?[index]
    else { return false }
    let width: HostedDMAAccess
    switch access {
    case .deviceRead: width = .deviceRead
    case .deviceWrite: width = .deviceWrite
    case .both: width = [.deviceRead, .deviceWrite]
    }
    guard
      unit.map(
        domain.handle, address: iova, host: UnsafeMutableRawPointer(bitPattern: host)!,
        pageCount: 1, access: width)
    else { return false }
    leaves[domain.handle, default: [:]][index] = .live(frame)
    return true
  }

  /// Remove the live translation of one page, leaving its quarantine
  /// marker. The machine drops the table entry; translations the unit or
  /// the devices already cached stay usable until the drain, which is the
  //  hazard the marker exists to quarantine.
  public mutating func detach(_ domain: borrowing HostedDmaDomain, iova: UInt64, frame: UInt64)
    -> Bool
  {
    guard
      let index = pageIndex(iova),
      case .live(let installed) = leaves[domain.handle]?[index], installed == frame,
      unit.unmap(domain.handle, address: iova, pageCount: 1) == 1
    else { return false }
    leaves[domain.handle]?[index] = .detached(frame)
    return true
  }

  /// Invalidate the unit's cached translation of a detached page, wait out
  /// the requests it translated, and clear the marker. Device caches are
  /// the caller's separate `invalidateDeviceCache` step, exactly as on the
  /// hardware units.
  public mutating func drainDetached(
    _ domain: borrowing HostedDmaDomain, iova: UInt64, frame: UInt64
  ) -> Bool {
    guard
      let index = pageIndex(iova),
      case .detached(let quarantined) = leaves[domain.handle]?[index], quarantined == frame,
      unit.invalidate(domain.handle, address: iova, pageCount: 1)
    else { return false }
    leaves[domain.handle]?[index] = nil
    return true
  }

  /// Invalidate 2^span pages at `address` in one requester's own address
  /// translation cache and wait for its answer. Refused for a requester
  /// the unit has not attached; a requester that keeps no cache answers
  /// without doing anything, as the machine reports. A span the unit's
  /// address width cannot express is refused rather than truncated.
  public mutating func invalidateDeviceCache(requester: UInt32, address: UInt64, span: UInt8)
    -> Bool
  {
    guard span < 32 else { return false }
    let pageCount = 1 << Int(span)
    return unit.invalidateDevice(UInt64(requester), address: address, pageCount: pageCount)
  }
}
