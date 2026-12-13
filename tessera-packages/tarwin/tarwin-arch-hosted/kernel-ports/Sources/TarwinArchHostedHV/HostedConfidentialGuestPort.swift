import TarwinArchHostedMachine
import TarwinHV
import TarwinHVNested

// §23.6 confidential guests over the hosted machine. The machine model is
// the vendor hardware: it owns private-page contents, measurement, CPU
// formation, activation and authenticated report bytes. This port composes
// that hardware with tarwin-hv's machine-independent lifecycle, whose radix
// index and frame ownership prove publication order, anti-substitution and
// exact rollback. It does not reimplement either authority.

/// Machine-wide confidential-frame ownership for host-backed frames.
///
/// Hosted backing frames are identified by their pinned addresses rather
/// than by one contiguous physical range. The unit's registry is therefore
/// exact for every frame shape the hosted machine can receive and is shared
/// by every confidential machine object on that unit. The registry serializes
/// machine-wide ownership internally; each lifecycle value that uses it
/// remains serialized on its virtual-machine lane as
/// `ConfidentialFrameOwnership` specifies.
public struct HostedConfidentialFrameOwnership: ConfidentialFrameOwnership {
  private let registry: HostedConfidentialFrameRegistry

  public init(registry: HostedConfidentialFrameRegistry) {
    self.registry = registry
  }

  public mutating func takeFrame(_ frame: UInt64) -> Bool {
    registry.take(frame: frame)
  }

  public mutating func giveFrame(_ frame: UInt64) {
    registry.give(frame: frame)
  }

  /// Diagnostic ownership evidence; lifecycle authority remains `takeFrame`.
  public func holdsFrame(_ frame: UInt64) -> Bool { registry.holds(frame: frame) }
}

/// The hosted confidential machine as tarwin-hv's vendor-platform port.
/// Each method delegates one atomic hardware operation and preserves the
/// hardware CPU objects it forms so the run port can enter exactly the
/// measured vCPUs rather than ordinary mutable-state CPUs.
public struct HostedConfidentialGuestPlatform: ConfidentialGuestPlatform {
  public let guest: HostedConfidentialGuest
  private var cpus: [UInt64: HostedGuestCPU] = [:]

  public init(guest: HostedConfidentialGuest) {
    self.guest = guest
  }

  public mutating func populatePrivate(
    address: UInt64, frame: UInt64, source: UnsafeRawPointer?, measured: Bool
  ) -> Bool {
    // The lifecycle's measurement phase and the hardware construction state
    // are separate authorities only when they agree. If direct hardware
    // manipulation has diverged them, donation must fail before either side
    // publishes memory under the other's measurement assumptions.
    guard measured == guest.isNew,
      let framePointer = UnsafeMutableRawPointer(bitPattern: UInt(frame))
    else { return false }
    return guest.populate(address, frame: framePointer, from: source)
  }

  public mutating func reclaimPrivate(address: UInt64, frame: UInt64) -> Bool {
    guard let reclaimed = guest.reclaim(address) else { return false }
    return UInt64(UInt(bitPattern: reclaimed)) == frame
  }

  public mutating func makeCPU(index: UInt64, entry: UInt64) -> Bool {
    guard cpus[index] == nil, let cpu = guest.makeCPU(entry: entry) else { return false }
    cpus[index] = cpu
    return true
  }

  public mutating func activate() -> Bool { guest.activate() }

  public mutating func destroy() -> Bool {
    guard !guest.isDestroyed else { return true }
    guest.destroy()
    return guest.isDestroyed
  }

  /// The hardware CPU formed for one lifecycle index. Nil means either no
  /// successful creation or an index outside the measured construction
  /// sequence; the port never substitutes a newly created unmeasured CPU.
  public func cpu(at index: UInt64) -> HostedGuestCPU? { cpus[index] }

  public mutating func attestationReport(
    challenge: TVISAAttestationChallenge
  ) -> TVISAAttestationReport? {
    withUnsafeTemporaryAllocation(
      byteCount: TVISAAttestationFormat.challengeByteCount, alignment: 1
    ) { challengeBuffer in
      for index in 0..<TVISAAttestationFormat.challengeByteCount {
        challengeBuffer[index] = challenge[index]
      }
      return withUnsafeTemporaryAllocation(
        byteCount: TVISAAttestationFormat.reportByteCount, alignment: 1
      ) { encodedBuffer in
        guard guest.attestationReport(
          challenge: UnsafeRawBufferPointer(challengeBuffer), into: encodedBuffer)
        else { return nil }
        var report = TVISAAttestationReport()
        for index in 0..<TVISAAttestationFormat.reportByteCount {
          report[index] = encodedBuffer[index]
        }
        return report
      }
    }
  }
}

/// Fixed-shape private-memory access for tarwin-hv's attestation transfer.
/// The hosted security processor performs the actual bounded transfers;
/// this value only adapts them to the machine-independent lifecycle. It
/// exposes no general private-memory read or write primitive to the host.
public struct HostedConfidentialGuestMemoryPort: ConfidentialGuestMemoryPort {
  public let guest: HostedConfidentialGuest

  public init(guest: HostedConfidentialGuest) {
    self.guest = guest
  }

  public mutating func loadAttestationChallenge(address: UInt64) -> TVISAAttestationChallenge? {
    withUnsafeTemporaryAllocation(
      byteCount: TVISAAttestationFormat.challengeByteCount, alignment: 1
    ) { buffer in
      guard guest.readAttestationChallenge(address: address, into: buffer) else { return nil }
      var challenge = TVISAAttestationChallenge()
      for index in 0..<TVISAAttestationFormat.challengeByteCount {
        challenge[index] = buffer[index]
      }
      return challenge
    }
  }

  public mutating func validateAttestationReportDestination(address: UInt64) -> Bool {
    guest.validateAttestationReportDestination(address: address)
  }

  public mutating func storeAttestationReport(
    address: UInt64, report: TVISAAttestationReport
  ) -> Bool {
    withUnsafeTemporaryAllocation(
      byteCount: TVISAAttestationFormat.reportByteCount, alignment: 1
    ) { buffer in
      for index in 0..<TVISAAttestationFormat.reportByteCount {
        buffer[index] = report[index]
      }
      return guest.writeAttestationReport(
        address: address, from: UnsafeRawBufferPointer(buffer))
    }
  }
}

/// One complete confidential-machine composition on hosted hardware.
///
/// The class owns the pinned radix storage the allocation-free lifecycle
/// references. `radixNodeCapacity` is a machine-composition sizing fact: one
/// node is exactly 512 words and the first is the root. Sixteen nodes are
/// enough for the small hosted compositions and preserve fixed-cost sparse
/// insertion behavior; larger callers choose the capacity with the same
/// memory-accounting rules as any stage-two metadata allocation.
public final class HostedConfidentialMachinePort: @unchecked Sendable {
  public static let defaultRadixNodeCapacity = 16

  public let hardware: HostedConfidentialGuest
  public let geometry: ConfidentialGuestGeometry
  public private(set) var machine: ConfidentialGuestMachine
  private var index: ConfidentialGuestPageIndex
  private var platform: HostedConfidentialGuestPlatform
  private var ownership: HostedConfidentialFrameOwnership
  private let indexStorage: UnsafeMutableBufferPointer<UInt64>

  /// Compose one confidential machine at an exact architectural width. Nil
  /// means the width cannot be implemented, radix sizing overflowed or the
  /// fixed index storage cannot represent the geometry; creation never
  /// silently widens or narrows the measured private/shared split.
  public init?(
    unit: HostedVirtualizationUnit, addressBits: Int? = nil,
    radixNodeCapacity: Int = defaultRadixNodeCapacity
  ) {
    let width = addressBits ?? unit.guestAddressBits
    let (storageWords, storageOverflow) = radixNodeCapacity.multipliedReportingOverflow(
      by: ConfidentialGuestPageIndex.nodeSlots)
    guard radixNodeCapacity > 0, !storageOverflow,
      let hardware = unit.makeConfidentialGuest(addressBits: width),
      let geometry = ConfidentialGuestGeometry(
        pageBytes: UInt64(unit.pageBytes),
        privateLimit: hardware.privateLimit,
        addressBits: UInt64(hardware.addressBits))
    else { return nil }

    let storage = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: storageWords)
    storage.initialize(repeating: 0)
    guard let pageIndex = ConfidentialGuestPageIndex(storage: storage, geometry: geometry) else {
      storage.deallocate()
      return nil
    }

    self.hardware = hardware
    self.geometry = geometry
    machine = ConfidentialGuestMachine(geometry: geometry)
    index = pageIndex
    platform = HostedConfidentialGuestPlatform(guest: hardware)
    ownership = HostedConfidentialFrameOwnership(registry: unit.confidentialFrameRegistry)
    indexStorage = storage
  }

  deinit {
    if machine.phase != .destroyed {
      _ = machine.destroy(platform: &platform)
    }
    if machine.phase == .destroyed {
      _ = machine.reclaimAll(index: &index, platform: &platform, ownership: &ownership)
    } else if machine.phase == .quarantined {
      // Hosted hardware reclaim is synchronous and exact: success means the
      // hardware copy is gone and the donated frame has been scrubbed. That
      // is the vendor quarantine drain the machine-independent lifecycle
      // deliberately leaves outside its ordinary state machine. Failed or
      // corrupt entries remain reserved rather than being silently reused.
      _ = index.reconcilePopulatedPages { page in
        guard platform.reclaimPrivate(address: page.address, frame: page.frame)
        else { return false }
        ownership.giveFrame(page.frame)
        return true
      }
    }
    indexStorage.deallocate()
  }

  /// Donate one pinned host frame as a private guest page through the
  /// production lifecycle. Before activation `source` is copied into the
  /// hardware page and measured; after activation only a nil zeroed source
  /// can succeed. The frame address itself is the ownership token: it must
  /// remain pinned until a successful reclaim returns it.
  @discardableResult
  public func populatePrivatePage(
    address: UInt64, frame: UnsafeMutableRawPointer, source: UnsafeRawPointer? = nil
  ) -> ConfidentialPopulationOutcome {
    machine.populate(
      index: &index, address: address, frame: UInt64(UInt(bitPattern: frame)), source: source,
      platform: &platform, ownership: &ownership)
  }

  /// Reclaim one private page after the hardware has ended guest use and
  /// scrubbed the frame. Active-machine reclaims leave the architectural
  /// tombstone in tarwin-hv's radix evidence as well as in the hardware.
  @discardableResult
  public func reclaimPrivatePage(address: UInt64) -> Bool {
    machine.reclaim(index: &index, address: address, platform: &platform, ownership: &ownership)
  }

  /// Whether the production machine-wide owner currently reserves a frame.
  public func frameIsDonated(_ frame: UnsafeMutableRawPointer) -> Bool {
    ownership.holdsFrame(UInt64(UInt(bitPattern: frame)))
  }

  /// Form the next measured confidential vCPU. The lifecycle index is the
  /// dense creation sequence because measurement order is architectural
  /// evidence; it is deliberately not the virtual machine's sparse object
  /// number, which production vCPU admission handles above this port.
  public func makeConfidentialCPU(entry: UInt64) -> (
    outcome: ConfidentialCPUOutcome, cpu: HostedGuestCPU?
  ) {
    let lifecycleIndex = machine.cpuCount
    let outcome = machine.makeCPU(
      entry: entry, entryAlignment: UInt64(HostedGuestInstruction.byteCount), platform: &platform)
    guard outcome == .created else { return (outcome, nil) }
    return (outcome, platform.cpu(at: lifecycleIndex))
  }

  /// Close construction and finalize the hardware measurement.
  @discardableResult
  public func activate() -> Bool {
    machine.activate(platform: &platform)
  }

  /// End architectural execution. Private frames remain explicitly owned
  /// until `reclaimPrivatePage` or `reclaimAll` returns them.
  @discardableResult
  public func destroy() -> Bool {
    machine.destroy(platform: &platform)
  }

  /// Reclaim every frame still donated after destruction. False means at
  /// least one hardware reclaim failed and ownership was not forgotten.
  @discardableResult
  public func reclaimAll() -> Bool {
    machine.reclaimAll(index: &index, platform: &platform, ownership: &ownership)
  }

  /// Produce hardware-authenticated report evidence for an exact challenge
  /// after activation. This does not expose private memory; it is the
  /// platform report operation whose bytes a guest or nested composition may
  /// choose to publish.
  public func attestationReport(
    challenge: TVISAAttestationChallenge
  ) -> TVISAAttestationReport? {
    platform.attestationReport(challenge: challenge)
  }

  /// Execute tarwin-hv's fixed-shape guest attestation transfer through
  /// bounded security-processor memory operations. Lifecycle geometry and
  /// activation decide the outcome before platform evidence is requested;
  /// missing challenge memory, missing report memory and publication failure
  /// remain distinct instead of being flattened into a platform refusal.
  public func guestAttestation(
    challengeAddress: UInt64, reportAddress: UInt64
  ) -> ConfidentialAttestationOutcome {
    var memory = HostedConfidentialGuestMemoryPort(guest: hardware)
    return machine.attestation(
      challengeAddress: challengeAddress, reportAddress: reportAddress,
      memory: &memory, platform: &platform)
  }
}
