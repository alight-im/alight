import TarwinABI
import TarwinObject
import TarwinSyscall

/// Kernel-only services under the VM/domain lock. A successful pin owns the
/// resolved Memory pages (including COW and quota) until explicit unpin.
public protocol DmaCallPlatform: ~Copyable {
  mutating func size(of memory: UnsafePointer<ObjectHeader>) -> UInt64?
  mutating func randomWord() -> UInt64?
  mutating func pin(_ memory: UnsafePointer<ObjectHeader>, span: DmaSpan) -> UInt64
  /// Install the pinned pages at `address` in the domain's translation
  /// tables. `memoryReadable` is whether the caller's Memory handle carries
  /// read authority: a translation unit without a write-only page encoding
  /// (SMMUv3 stage 1, AMD-Vi, the RISC-V IOMMU's first stage) makes a
  /// device-writable page device-readable too, so its `mapPage` needs this
  /// to refuse the mapping instead of widening what the handle allowed.
  mutating func mapPinned(
    domain: UInt64, address: UInt64, pin: UInt64, span: DmaSpan, memoryReadable: Bool
  ) -> Bool
  /// Supply a fresh Manage-only DmaBuffer with one initial reference. Its
  /// finalizer must find this domain even after group removal or process exit.
  mutating func allocateBuffer(job: UInt64, domain: UInt64) -> UnsafePointer<ObjectHeader>?
  mutating func reclaimUnpublished(_ buffer: UnsafePointer<ObjectHeader>)
  /// Infallibly record work, not a synchronous re-entry into the domain.
  mutating func quarantine(domain: UInt64, mapping: UInt64)
  /// DeviceKit.md section 20.2 developer-mode recording. The implementation
  /// forwards this already validated successful translation to the kernel's
  /// recorder with its own monotonic timestamp; when no session matches the
  /// exact lease this is a cheap no-op. It must never allocate, block or fail
  /// the driver's completed mapping.
  mutating func recordDmaMap(lease: GroupLease, memory: UInt64, span: DmaSpan, iova: UInt64)
}

/// The two hardware services a peer-aperture installation needs. They are
/// separate from `DmaCallPlatform` because no Memory object, pin or
/// DmaBuffer object participates in the transfer.
public protocol DmaPeerCallPlatform: ~Copyable {
  /// Acquire one mapping's reference to a peer consent reservation before
  /// its entry exists. False refuses before hardware is touched.
  mutating func acquirePeerConsent(_ consent: UInt64) -> Bool
  /// Install exact bus physical frames of one peer-device aperture. False
  /// leaves the domain entry in the same quarantine as any failed mapping.
  mutating func mapPeer(
    domain: UInt64, address: UInt64, aperture: DeviceRange, access: DmaAccess
  ) -> Bool
}

private func dmaError(_ code: UInt32) -> CallResult { CallResult(status: syscallStatus(code, 5)) }

public struct DmaCreateQuery {
  fileprivate let domainName: UInt64, memoryName: UInt64, span: DmaSpan

  /// The Memory handle and the span the call names, for a kernel that
  /// makes the pages resident before it takes the locks `issue` runs under.
  public var memoryHandle: UInt64 { memoryName }
  public var memorySpan: DmaSpan { span }

  public func issue<B: DmaCallPlatform & ~Copyable>(
    to process: inout ProcessExecution, tree: borrowing JobTree,
    registry: borrowing HardwareRegistry, platform: inout B,
    withDomain: (UnsafePointer<ObjectHeader>, (SlotDomainBinding, inout SlotDomain) -> CallResult)
      -> CallResult
  ) -> CallResult {
    let owner = process.member.id
    let job = process.header.pointee.ownerJob
    return process.withHandles(tree: tree) { table in
      issue(
        owner: owner, job: job, table: &table, registry: registry, platform: &platform,
        withDomain: withDomain)
    } ?? dmaError(23)
  }

  /// The same call for a composition that holds the caller's table itself:
  /// `owner` is the identity the slot's lease names its driver process by,
  /// `job` the job a new DmaBuffer is charged to, and `table` that process's
  /// table under its writer lock. `withDomain` answers its own status when
  /// the header is not a live domain and otherwise the visitor's.
  public func issue<B: DmaCallPlatform & ~Copyable>(
    owner: UInt64, job: UInt64, table: inout HandleTable,
    registry: borrowing HardwareRegistry, platform: inout B,
    withDomain: (UnsafePointer<ObjectHeader>, (SlotDomainBinding, inout SlotDomain) -> CallResult)
      -> CallResult
  ) -> CallResult {
    switch table.reader.pinWithinEpoch(domainName, kind: TarwinKind.iommuDomain, need: 512) {
      case .invalidHandle: return dmaError(2)
      case .wrongType: return dmaError(3)
      case .accessDenied: return dmaError(4)
      case .found(let d):
        let header = d.header
        // Both table entries stay live under the process writer lock.
        d.drop { _ in preconditionFailure("domain lost its handle") }
        return withDomain(header) { binding, backing in
          guard !backing.revoking, binding.domain == header, backing.koid == header.pointee.koid,
            backing.group == binding.lease.group, backing.epoch == binding.lease.epoch
          else { return dmaError(70) }
          guard binding.lease.process == owner else { return dmaError(4) }
          guard
            let slot = registry.activeSlot(binding.lease, process: owner, node: binding.lease.node)
          else { return dmaError(70) }
          switch table.reader.pinWithinEpoch(
            memoryName, kind: TarwinKind.memory, need: span.access.memoryRights)
          {
          case .invalidHandle: return dmaError(2)
          case .wrongType: return dmaError(3)
          case .accessDenied: return dmaError(4)
          case .found(let m):
            let memory = m.header
            let rights = m.rights
            m.drop { _ in preconditionFailure("memory lost its handle") }
            guard deviceAligned(span.offset, backing.page), deviceAligned(span.bytes, backing.page)
            else { return dmaError(1) }
            guard let size = platform.size(of: memory) else { return dmaError(23) }
            guard span.offset < size, span.bytes <= size - span.offset,
              span.bytes <= backing.aperture.length
            else { return dmaError(6) }
            guard table.freeCount > 0 else { return dmaError(33) }
            guard backing.hasCapacity else { return dmaError(31) }
            guard let buffer = platform.allocateBuffer(job: job, domain: backing.koid)
            else { return dmaError(30) }
            defer {
              if buffer.pointee.release() == .destroy { platform.reclaimUnpublished(buffer) }
            }
            guard buffer.pointee.kind == TarwinKind.dmaBuffer, buffer.pointee.ownerJob == job,
              buffer.pointee.maximumRights == 512
            else { return dmaError(90) }
            let domainGrant = PinnedIoHandle(koid: backing.koid, kind: .iommuDomain, rights: 512)
            let memoryGrant = PinnedIoHandle(
              koid: memory.pointee.koid, kind: .memory, rights: rights)
            for _ in 0..<16 {
              guard let word = platform.randomWord() else { return dmaError(24) }
              switch backing.create(
                domainGrant, memoryGrant, slot, owner, size, span, word,
                { _, range in platform.pin(memory, span: range) },
                {
                  platform.mapPinned(
                    domain: $0, address: $1, pin: $2, span: $3,
                    memoryReadable: rights & TarwinRights.read != 0)
                })
              {
              case .retry: continue
              case .refused: return dmaError(30)
              case .quarantined(let id):
                platform.quarantine(domain: backing.koid, mapping: id)
                return dmaError(70)
              case .mapped(let mapping):
                backing.bindLastMapping(mapping.id, buffer: buffer.pointee.koid)
                platform.recordDmaMap(
                  lease: binding.lease, memory: memory.pointee.koid, span: span,
                  iova: mapping.address)
                guard case .installed(let name) = table.install(buffer, rights: 512) else {
                  platform.quarantine(domain: backing.koid, mapping: mapping.id)
                  return dmaError(90)
                }
                return CallResult(first: name, second: mapping.address)
              }
            }
            return dmaError(24)
          }
        }
      }
  }
}

/// One authenticated peer-aperture installation beneath DeviceKit's consent
/// transport. This is not a driver call object: the consent is already the
/// exact agreement evidence, while the registry composition supplies the
/// live slot state, domain and platform isolation verdict. The value exists
/// inside the device model so the domain grant it constructs is proof of the
/// composition's own lookup rather than a value a caller fabricated.
public struct PeerDmaInstallation {
  fileprivate let consent: PeerDmaConsent

  public init(consent: PeerDmaConsent) { self.consent = consent }

  /// Install into `backing` under its domain lock. `slot` must be the live
  /// slot state of the consent's exact target lease; `randomWord` is one
  /// unbiased word for this attempt. The answer is exactly the domain
  /// operation's: refusal before an entry exists, retry for a colliding
  /// address choice, quarantine for a failed installation and mapped for
  /// success.
  public func issue<B: DmaPeerCallPlatform & ~Copyable>(
    slot: DeviceSlotState, backing: inout SlotDomain, randomWord: UInt64,
    platform: inout B,
    validateConsent: (PeerDmaConsent) -> Bool,
    isolatedPath: (PeerDmaConsent) -> Bool
  ) -> MapDma {
    let grant = PinnedIoHandle(koid: backing.koid, kind: .iommuDomain, rights: 512)
    return backing.createPeer(
      grant, slot, consent.target.process, consent, randomWord,
      { platform.acquirePeerConsent($0) }, validateConsent, isolatedPath,
      { domain, address, aperture, access in
        platform.mapPeer(domain: domain, address: address, aperture: aperture, access: access)
      })
  }
}

extension SlotDomain {
  /// Called by the finalizer under the domain lock. Retain the payload and
  /// retry on a failed drain; never accept a driver-provided mapping ID.
  public mutating func retireBuffer(
    _ header: borrowing ObjectHeader,
    detach: (UInt64, UInt64, UInt64) -> Bool, invalidate: (UInt64, UInt64, UInt64) -> Bool,
    drainAtcs: (UInt64, UInt64, UInt64) -> Bool, drainWrites: (UInt64, UInt64, UInt64) -> Bool,
    recordUnmap: (UInt64, UInt64) -> Void,
    releasePin: (UInt64) -> Bool
  ) -> Bool {
    guard header.kind == TarwinKind.dmaBuffer, let id = mapping(forBuffer: header.koid),
      let extent = extent(for: id)
    else {
      return false
    }
    let retired = retire(id, detach, invalidate, drainAtcs, drainWrites) { reservation in
      guard case .memoryPin(let pin) = reservation else { return false }
      return releasePin(pin)
    }
    if retired { recordUnmap(extent.base, extent.bytes) }
    return retired
  }
}

public protocol DmaCreateContext {
  /// Serialize current-process, job, registry, VM and domain access; the
  /// registry selects the backing using the retained domain object header.
  mutating func withLockedCaller(_ query: DmaCreateQuery) -> CallResult
}

public struct DmaCreateCall<C: DmaCreateContext>: CallProvider {
  public var context: C
  public init(_ context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    number == TarwinCall.dmaBufferCreate ? 5 : nil
  }
  public mutating func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool
  { false }
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard number == TarwinCall.dmaBufferCreate else { return dmaError(10) }
    guard words.count == 5, words[3] != 0 else { return dmaError(1) }
    let access: DmaAccess
    switch words[4] {
    case 1: access = .deviceRead
    case 2: access = .deviceWrite
    case 3: access = .both
    default: return dmaError(1)
    }
    return context.withLockedCaller(
      .init(
        domainName: words[0], memoryName: words[1],
        span: .init(offset: words[2], bytes: words[3], access: access)))
  }
}
