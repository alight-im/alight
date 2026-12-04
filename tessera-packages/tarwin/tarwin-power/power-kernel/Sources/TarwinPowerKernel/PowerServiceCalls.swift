import TarwinABI
import TarwinCallKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinPower
import TarwinPowerPolicy
import TarwinSyscall

// What the power service asks of the kernel through its `Power` resource
// (Tarwin §9.4, §26.2; decision PW-110): the train-private calls of the
// banks at 0x10900, 0x10910, 0x10920 and 0x10930. `Power.wakeLocks` is how
// "the power service sees who holds what", and `Power.revokeWakeLock` is
// its revocation under thermal or battery policy. The thermal calls (§26.4;
// decision PW-111) carry a sensor driver's zones and samples to the kernel's
// zones and give the service the thermal state in force, which it publishes
// in the power page. The polling calls (§10.5 rule 2; decision PW-112) grant
// and withdraw the dedicated polling CPUs of system services, and
// `Power.setFrequencyCeiling` (§9.4; decision PW-113) is the service's CPU
// power policy for one frequency cluster.

/// How one call of the power service ended.
public enum PowerServiceOutcome: Equatable, Sendable {
  /// The two result words of the call.
  case done(first: UInt64, second: UInt64)
  case invalidArgument
  case invalidHandle
  case wrongType
  case accessDenied
  /// The buffer cannot hold one record; the value is a record's size.
  case bufferTooSmall(UInt64)
  /// The lock named no longer holds power.
  case notFound
  /// The cursor names a lock that stopped holding power since the page it
  /// ended: the reader starts again from zero.
  case badState
  /// The kernel's zone table is full.
  case outOfMemory
  /// The CPU a polling grant names is allowed to another process; the value
  /// is that process's koid.
  case cpuTaken(UInt64)
  /// The process a polling grant names already holds another CPU; the value
  /// is that CPU. One process polls on one CPU.
  case processHolds(UInt64)
}

/// Kernel boundary of the power service's calls. The context proves that the
/// handle is the registered `Power` resource before it reads or changes
/// anything.
public protocol PowerServiceContext {
  var userRange: Range<UInt64> { get }
  /// One page of the wake locks that hold power, oldest first, written to
  /// the caller's `bytes` bytes at `address` as version-1 records.
  mutating func wakeLocks(resource: UInt64, cursor: UInt64, address: UInt64, bytes: UInt64)
    -> PowerServiceOutcome
  mutating func revokeWakeLock(resource: UInt64, lock: UInt64) -> PowerServiceOutcome
  /// A sensor driver's zone, owned by the calling process. The first result
  /// word is the zone's identifier.
  mutating func registerThermalZone(
    resource: UInt64, role: ThermalZoneRole, fair: Int, serious: Int, critical: Int,
    staleAfter: UInt64
  ) -> PowerServiceOutcome
  /// One sample of a zone the calling process registered, taken as read now.
  mutating func recordThermalSample(resource: UInt64, zone: UInt64, millidegrees: Int)
    -> PowerServiceOutcome
  mutating func removeThermalZone(resource: UInt64, zone: UInt64) -> PowerServiceOutcome
  /// The thermal state in force, as `ThermalStateWord` packs it, and the
  /// Boot-clock time of the evaluation that set it.
  mutating func thermalState(resource: UInt64) -> PowerServiceOutcome
  /// Allow the system service `process` a dedicated polling CPU (§10.5
  /// rule 2). `cpu` already fits 32 bits; the decoder checked.
  mutating func allowPolling(resource: UInt64, process: UInt64, cpu: UInt32)
    -> PowerServiceOutcome
  /// Withdraw a process's polling allowance.
  mutating func withdrawPolling(resource: UInt64, process: UInt64) -> PowerServiceOutcome
  /// Set or clear (zero) one frequency cluster's policy ceiling (§9.4).
  /// `cluster` already fits 32 bits; the decoder checked.
  mutating func setFrequencyCeiling(resource: UInt64, cluster: UInt32, hertz: UInt64)
    -> PowerServiceOutcome
}

/// The first result word of `Power.thermalState`: bits 0 to 7 the state (0
/// nominal, 1 fair, 2 serious, 3 critical, the numbering of LibTessera's
/// thermal state), bit 8 set when every zone that applies had a fresh
/// sample, bits 16 to 31 the number of applicable zones without one and
/// bits 32 to 63 the number of applicable zones, each saturating. A state
/// with bit 8 clear is Critical because the kernel does not know, not
/// because a zone is hot.
public enum ThermalStateWord {
  public static func pack(_ evaluation: ThermalZoneEvaluation) -> UInt64 {
    let band: UInt64 =
      switch evaluation.band {
      case .nominal: 0
      case .fair: 1
      case .serious: 2
      case .critical: 3
      }
    let stale = UInt64(evaluation.staleCount < 0xffff ? evaluation.staleCount : 0xffff)
    let zones = UInt64(
      evaluation.zoneCount < 0xffff_ffff ? evaluation.zoneCount : 0xffff_ffff)
    return band | (evaluation.complete ? 1 << 8 : 0) | stale << 16 | zones << 32
  }
}

/// What `Power.registerThermalZone` and `Power.recordThermalSample` accept:
/// temperatures are signed millidegrees Celsius that fit 32 bits, as a
/// devicetree trip states them.
public enum ThermalReport {
  public static func millidegrees(_ word: UInt64) -> Int? {
    let value = Int64(bitPattern: word)
    guard value >= Int64(Int32.min), value <= Int64(Int32.max) else { return nil }
    return Int(value)
  }
}

/// The version-1 record of `Power.wakeLocks`, 112 little-endian bytes: the
/// lock's identifier (what `Power.revokeWakeLock` takes) and the acquiring
/// process's koid as `UInt64`; the kind (LibTessera §18.1) and the scope (0
/// the system, 1 one device) as `UInt32`; the device the scope names (zero
/// for the system), the Boot-clock deadline (zero when the lock has none) and
/// the reason's length as `UInt64`; and the reason in 64 bytes.
public enum WakeLockListing {
  public static let version: UInt64 = 1
  public static let recordBytes = 112
  /// The most records one call writes: what the kernel builds in its own
  /// scratch while the power state is held, before it touches user memory.
  public static let pageRecords = 16
}

/// `Power.wakeLocks(power, version, cursor, address, bytes)` and
/// `Power.revokeWakeLock(power, lock)`. The first answers the number of
/// records written and the cursor of the next page, zero when the list ended.
/// `Power.registerThermalZone(power, role, fair, serious, critical,
/// staleAfter)` (role 0 a platform zone, 1 a skin zone; thresholds in
/// millidegrees, strictly rising; the freshness window in nanoseconds)
/// answers the zone; `Power.recordThermalSample(power, zone, millidegrees)`
/// and `Power.removeThermalZone(power, zone)` name it; and
/// `Power.thermalState(power)` answers the state in force.
public struct PowerServiceCalls<C: PowerServiceContext>: CallProvider {
  public var context: C
  public init(context: C) { self.context = context }
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.powerWakeLocks: 5
    case TarwinCall.powerRevokeWakeLock: 2
    case TarwinCall.powerRegisterThermalZone: 6
    case TarwinCall.powerRecordThermalSample: 3
    case TarwinCall.powerRemoveThermalZone: 2
    case TarwinCall.powerThermalState: 1
    case TarwinCall.powerAllowPolling: 3
    case TarwinCall.powerWithdrawPolling: 2
    case TarwinCall.powerSetFrequencyCeiling: 3
    default: nil
    }
  }
  public func copyUserWords(from: UInt64, into: UnsafeMutableBufferPointer<UInt64>) -> Bool { false }

  private static func error(_ code: UInt32, detail: UInt64 = 0) -> CallResult {
    CallResult(status: syscallStatus(code, 1), detail: detail)
  }

  private static func map(_ outcome: PowerServiceOutcome) -> CallResult {
    switch outcome {
    case .done(let first, let second): CallResult(first: first, second: second)
    case .invalidArgument: error(1)
    case .invalidHandle: error(2)
    case .wrongType: error(3)
    case .accessDenied: error(4)
    case .bufferTooSmall(let needed): error(7, detail: needed)
    case .notFound: error(20)
    case .badState: error(23)
    case .outOfMemory: error(30)
    case .cpuTaken(let process): error(22, detail: process)
    case .processHolds(let cpu): error(23, detail: cpu)
    }
  }

  // Invariant: `words` holds exactly this call's argument count, checked
  // before any word is read, so every index is inside it. A user address is
  // never turned into a pointer here.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard let count = argumentCount(for: number) else { return Self.error(10) }
    guard words.count == Int(count) else { return Self.error(1) }
    switch number {
    case TarwinCall.powerRevokeWakeLock:
      guard unsafe words[1] != 0 else { return Self.error(1) }
      return unsafe Self.map(context.revokeWakeLock(resource: words[0], lock: words[1]))
    case TarwinCall.powerRegisterThermalZone:
      // A window of all ones is a firmware event channel's, never a sensor
      // that is polled.
      guard let role = unsafe ThermalZoneRole(rawValue: UInt32(exactly: words[1]) ?? .max),
        let fair = unsafe ThermalReport.millidegrees(words[2]),
        let serious = unsafe ThermalReport.millidegrees(words[3]),
        let critical = unsafe ThermalReport.millidegrees(words[4]),
        fair < serious, serious < critical, unsafe words[5] != 0, unsafe words[5] != .max
      else { return Self.error(1) }
      return unsafe Self.map(
        context.registerThermalZone(
          resource: words[0], role: role, fair: fair, serious: serious, critical: critical,
          staleAfter: words[5]))
    case TarwinCall.powerRecordThermalSample:
      guard unsafe words[1] != 0, let value = unsafe ThermalReport.millidegrees(words[2])
      else { return Self.error(1) }
      return unsafe Self.map(
        context.recordThermalSample(resource: words[0], zone: words[1], millidegrees: value))
    case TarwinCall.powerRemoveThermalZone:
      guard unsafe words[1] != 0 else { return Self.error(1) }
      return unsafe Self.map(context.removeThermalZone(resource: words[0], zone: words[1]))
    case TarwinCall.powerThermalState:
      return unsafe Self.map(context.thermalState(resource: words[0]))
    case TarwinCall.powerAllowPolling:
      guard unsafe words[1] != 0, unsafe words[2] <= UInt64(UInt32.max)
      else { return Self.error(1) }
      return unsafe Self.map(
        context.allowPolling(resource: words[0], process: words[1], cpu: UInt32(words[2])))
    case TarwinCall.powerWithdrawPolling:
      guard unsafe words[1] != 0 else { return Self.error(1) }
      return unsafe Self.map(context.withdrawPolling(resource: words[0], process: words[1]))
    case TarwinCall.powerSetFrequencyCeiling:
      guard unsafe words[1] <= UInt64(UInt32.max) else { return Self.error(1) }
      return unsafe Self.map(
        context.setFrequencyCeiling(resource: words[0], cluster: UInt32(words[1]), hertz: words[2]))
    default: break
    }
    guard unsafe words[1] == WakeLockListing.version,
      unsafe userBufferInRange(
        words[3], words[4], context.userRange.lowerBound, context.userRange.upperBound)
    else { return Self.error(1) }
    return unsafe Self.map(
      context.wakeLocks(resource: words[0], cursor: words[2], address: words[3], bytes: words[4]))
  }
}

/// The power service's calls over the native call context: the caller's
/// handle table, the kernel's power space and the sealed resource directory.
/// A kernel registers
///
///     PowerServiceCalls(
///       context: KernelPowerServiceContext(
///         calls: calls, space: power, thermal: thermal, policy: policy,
///         resources: resources))
///
/// for the call numbers of the banks at 0x10900, 0x10910, 0x10920 and
/// 0x10930.
@safe
public struct KernelPowerServiceContext<M: PowerCallMachine>: PowerServiceContext {
  public var calls: KernelCallContext<M>
  public let space: UnsafePointer<KernelPowerSpace>
  public let thermal: UnsafePointer<KernelThermalSpace>
  public let policy: UnsafePointer<KernelPowerPolicySpace>
  public let resources: UnsafePointer<ResourceDirectory>

  /// `space`, `thermal`, `policy` and `resources` are pinned kernel storage
  /// that outlives the call; `space` is built over the object space `calls`
  /// uses.
  // Invariant: The caller's promise above, taken once.
  public init(
    calls: KernelCallContext<M>, space: UnsafePointer<KernelPowerSpace>,
    thermal: UnsafePointer<KernelThermalSpace>, policy: UnsafePointer<KernelPowerPolicySpace>,
    resources: UnsafePointer<ResourceDirectory>
  ) {
    self.calls = calls
    unsafe self.space = space
    unsafe self.thermal = thermal
    unsafe self.policy = policy
    unsafe self.resources = resources
  }

  public var userRange: Range<UInt64> { calls.userRange }

  /// Nil when `name` is a handle of the caller to the registered `Power`
  /// resource carrying `Inspect`, the only right besides `Transfer` a
  /// resource handle has; otherwise the refusal. The type is decided before
  /// the rights (Tarwin §9.3.2), and the answer that admits the call comes
  /// from one lookup, so a name closed and reused between the two cannot
  /// borrow the resource's authority.
  // Invariant: `resources` is the pinned directory; a header is read only
  // inside the lookup that pins it.
  private mutating func refusal(_ name: UInt64) -> PowerServiceOutcome? {
    let resources = unsafe self.resources
    let typed = unsafe calls.withObject(named: name, need: 0) { header in
      unsafe header.pointee.kind == TarwinKind.resource
    }
    switch typed {
    case .invalidHandle: return .invalidHandle
    case .wrongType, .value(false): return .wrongType
    case .accessDenied: return .accessDenied
    case .value(true): break
    }
    let proven = unsafe calls.withObject(named: name, need: TarwinRights.inspect) { header in
      unsafe header.pointee.kind == TarwinKind.resource
        && resources.pointee.authorizes(header.pointee, kind: .power)
    }
    switch proven {
    case .value(true): return nil
    case .invalidHandle: return .invalidHandle
    case .wrongType: return .wrongType
    case .accessDenied, .value(false): return .accessDenied
    }
  }

  /// The page is built in kernel scratch with the power state held and
  /// leaves through the fault-recoverable accessor after it is released, so
  /// a fault in the caller's buffer never sleeps under the power lock.
  /// Locks whose deadline has passed are ended first: the listing holds
  /// only what still holds power.
  // Invariant: `space` is the pinned power space. Every record offset is
  // inside the scratch: at most `pageRecords` records are yielded.
  public mutating func wakeLocks(
    resource: UInt64, cursor: UInt64, address: UInt64, bytes: UInt64
  ) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    let size = WakeLockListing.recordBytes
    guard bytes >= UInt64(size) else { return .bufferTooSmall(UInt64(size)) }
    let room = bytes / UInt64(size)
    let limit =
      room < UInt64(WakeLockListing.pageRecords) ? Int(room) : WakeLockListing.pageRecords
    var page = InlineArray<1792, UInt8>(repeating: 0)
    var count = 0
    let next: UInt64? = unsafe space.pointee.withState(machine: calls.machine) { locks, _ in
      locks.holders(after: cursor, limit: limit) { holder in
        let base = count * size
        func put(_ value: UInt64, _ offset: Int, _ width: Int) {
          for i in 0..<width {
            page[base + offset + i] = UInt8(truncatingIfNeeded: value >> UInt64(i * 8))
          }
        }
        put(holder.id, 0, 8)
        put(holder.process, 8, 8)
        put(UInt64(holder.kind.rawValue), 16, 4)
        switch holder.scope {
        case .system: break
        case .device(let device):
          put(1, 20, 4)
          put(device, 24, 8)
        }
        put(holder.deadline ?? 0, 32, 8)
        var length = 0
        while length < WakeLockReason.maximumBytes, let byte = holder.reason.byte(at: length) {
          page[base + 48 + length] = byte
          length += 1
        }
        put(UInt64(length), 40, 8)
        count += 1
      }
    }
    guard let next else { return .badState }
    if count != 0 {
      var calls = self.calls
      let written = withUnsafeBytes(of: &page) { raw in
        unsafe calls.writeBytes(
          to: address, from: UnsafeRawBufferPointer(rebasing: raw[0..<(count * size)]))
      }
      guard written else { return .invalidArgument }
    }
    return .done(first: UInt64(count), second: next)
  }

  /// The lock stops holding power, its handles assert PEER_CLOSED and its
  /// information reports the revocation (`KernelPowerSpace.revoke`).
  // Invariant: `space` is the pinned power space.
  public mutating func revokeWakeLock(resource: UInt64, lock: UInt64) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    return unsafe space.pointee.revoke(lock, machine: calls.machine)
      ? .done(first: 0, second: 0) : .notFound
  }

  // The zones the service registers are its process's: a zone of a service
  // that exited is not refreshed by its successor under the old name.
  // Invariant: The process state is the pinned one of the call context;
  // `thermal` is the pinned thermal space.
  public mutating func registerThermalZone(
    resource: UInt64, role: ThermalZoneRole, fair: Int, serious: Int, critical: Int,
    staleAfter: UInt64
  ) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    let zone = unsafe thermal.pointee.register(
      owner: calls.process.pointee.koid, role: role, fair: fair, serious: serious,
      critical: critical, staleAfter: staleAfter)
    return zone == 0 ? .outOfMemory : .done(first: zone, second: 0)
  }

  // Invariant: As for `registerThermalZone`.
  public mutating func recordThermalSample(resource: UInt64, zone: UInt64, millidegrees: Int)
    -> PowerServiceOutcome
  {
    if let refused = refusal(resource) { return refused }
    let machine = calls.machine
    let change = unsafe thermal.pointee.record(
      owner: calls.process.pointee.koid, zone: zone, millidegrees: millidegrees,
      bootTime: { machine.bootTime() })
    return change == .done ? .done(first: 0, second: 0) : .notFound
  }

  // Invariant: As for `registerThermalZone`.
  public mutating func removeThermalZone(resource: UInt64, zone: UInt64) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    let change = unsafe thermal.pointee.remove(owner: calls.process.pointee.koid, zone: zone)
    return change == .done ? .done(first: 0, second: 0) : .notFound
  }

  // Invariant: `thermal` is the pinned thermal space.
  public mutating func thermalState(resource: UInt64) -> PowerServiceOutcome {
    if let refused = refusal(resource) { return refused }
    let state = unsafe thermal.pointee.inForce
    return .done(first: ThermalStateWord.pack(state.evaluation), second: state.evaluatedAt)
  }

  /// What `refusal` decided, with the authority the proof makes when it
  /// admits the call: the operations of the `Power` resource's policy take
  /// one (PW-112). The authority is an empty proof value; the validation
  /// that makes it is exactly `refusal`'s.
  // Invariant: As for `refusal`.
  private mutating func provenAuthority(_ name: UInt64) -> (
    authority: PowerAuthority?, refusal: PowerServiceOutcome?
  ) {
    let resources = unsafe self.resources
    let typed = unsafe calls.withObject(named: name, need: 0) { header in
      unsafe header.pointee.kind == TarwinKind.resource
    }
    switch typed {
    case .invalidHandle: return (nil, .invalidHandle)
    case .wrongType, .value(false): return (nil, .wrongType)
    case .accessDenied: return (nil, .accessDenied)
    case .value(true): break
    }
    var authority: PowerAuthority? = nil
    let proven = unsafe calls.withObject(named: name, need: TarwinRights.inspect) { header in
      if unsafe header.pointee.kind == TarwinKind.resource {
        authority = unsafe PowerAuthority(resource: header.pointee, directory: resources.pointee)
      }
      return authority != nil
    }
    switch proven {
    case .value(true): return (authority, nil)
    case .invalidHandle: return (nil, .invalidHandle)
    case .wrongType: return (nil, .wrongType)
    case .accessDenied, .value(false): return (nil, .accessDenied)
    }
  }

  /// §10.5 rule 2: a dedicated polling CPU is a system service's. The
  /// machine answers what the process is; an application is refused
  /// whatever the power service asks. A grant the policy newly makes is
  /// effectuated in the polling directory under the same hold of the
  /// power-policy lock, and a repeated grant of the same pair is the
  /// success it already was.
  // Invariant: `policy` is the pinned policy space.
  public mutating func allowPolling(resource: UInt64, process: UInt64, cpu: UInt32)
    -> PowerServiceOutcome
  {
    let (authority, refused) = provenAuthority(resource)
    if let refused { return refused }
    guard let authority else { return .accessDenied }
    let machine = calls.machine
    let allowance = unsafe policy.pointee.allowPolling(
      authority, machine: machine, process: process,
      isSystemService: machine.powerSystemService(process: process), cpu: cpu)
    switch allowance {
    case .allowed, .unchanged: return .done(first: 0, second: 0)
    case .invalid: return .invalidArgument
    case .notSystemService: return .accessDenied
    case .cpuTaken(let holder): return .cpuTaken(holder)
    case .processHolds(let held): return .processHolds(UInt64(held))
    }
  }

  // Invariant: `policy` is the pinned policy space.
  public mutating func withdrawPolling(resource: UInt64, process: UInt64) -> PowerServiceOutcome {
    let (authority, refused) = provenAuthority(resource)
    if let refused { return refused }
    guard let authority else { return .accessDenied }
    let withdrawn = unsafe policy.pointee.withdrawPolling(
      authority, machine: calls.machine, process: process)
    return withdrawn == nil ? .notFound : .done(first: 0, second: 0)
  }

  /// §9.4: the service's CPU power policy lowers a cluster below what the
  /// thermal band allows, and zero lifts that policy ceiling again. The
  /// machine applies it to the cluster's real governor under the
  /// power-policy lock; an actuator refusal leaves the governor fail-closed
  /// and is the `BadState` answer the service must log and retry policy
  /// against.
  // Invariant: `policy` is the pinned policy space.
  public mutating func setFrequencyCeiling(resource: UInt64, cluster: UInt32, hertz: UInt64)
    -> PowerServiceOutcome
  {
    let (authority, refused) = provenAuthority(resource)
    if let refused { return refused }
    guard let authority else { return .accessDenied }
    switch unsafe policy.pointee.setFrequencyCeiling(
      authority, machine: calls.machine, cluster: cluster, hertz: hertz)
    {
    case .applied: return .done(first: 0, second: 0)
    case .noSuchCluster, .unsatisfiable: return .invalidArgument
    case .actuatorRefused: return .badState
    }
  }
}
