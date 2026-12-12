import TarwinABI
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import TarwinTaskCore

private enum LifecycleJobControlOutcome {
  case ok, loose, failed, noSlots, installed(UInt64)
}

/// Job creation, replacement, kill, freeze and thaw for lifecycle
/// composition. Object type, rights, handle-table installation, tree mutation
/// and member kicks remain exactly where the object owner put them; this
/// provider replaces only the wire half of the generic boundary. Policy-bearing
/// scalar shape is made canonical by `JobPolicyScalarContract`, while the
/// one-word kill/freeze/thaw shapes are owned by `JobLifecycleScalarContract`;
/// fixed input is decoded and domain-checked by `JobPolicyWire`, and
/// zero/default resolution uses `JobPolicyWireRequest` rather than a
/// provider-private copy of those rules.
///
/// The object job tree's `JobLimits` is the live owner representation. The
/// canonical core policy is used as the normalization lattice at the edge and
/// then translated back without changing owner state: public-wire-absent
/// internal axes are inherited unchanged, while hard CPU accounting fields
/// have no representation in this object tree and therefore no value to
/// mutate. That translation is deliberately explicit rather than a second
/// scalar interpretation of the wire.
///
/// Job registration and policy storage share the object tree's realtime
/// accounting rows. Every bounded registration, removal or policy store is
/// therefore bracketed by the context's realtime serialization rather than
/// treated as an unsynchronized tree-private write. Creation also passes the
/// context's exact parallel-registration memory width into the tree so fixed
/// job-control storage is charged to the owner job once, at the same atomic
/// admission edge as the object header and job node.
public struct LifecycleJobControlCalls<C: JobControlContext>: CallProvider {
  public var context: C

  public init(context: C) { self.context = context }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch number {
    case TarwinCall.jobCreate, TarwinCall.jobSetPolicy: 2
    case TarwinCall.jobKill, TarwinCall.jobFreeze, TarwinCall.jobThaw: 1
    default: nil
    }
  }

  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool { false }

  private static func error(_ code: UInt32) -> CallResult {
    CallResult(status: syscallStatus(code, 1))
  }

  private static func storeUInt32(
    _ value: UInt32, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    for index in 0..<4 {
      unsafe output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt32(index * 8))
    }
  }

  private static func storeUInt64(
    _ value: UInt64, into output: UnsafeMutableRawBufferPointer, at offset: Int
  ) {
    for index in 0..<8 {
      unsafe output[offset + index] = UInt8(truncatingIfNeeded: value >> UInt64(index * 8))
    }
  }

  // Invariant: `words` is kernel scratch holding exactly eight copied input
  // words. Reconstruction is byte canonicalization only; it does not sample
  // user memory again or replace the decoded input with different authority.
  private static func canonicalBytes(
    from words: UnsafeBufferPointer<UInt64>, into output: UnsafeMutableRawBufferPointer
  ) {
    unsafe Self.storeUInt64(words[0], into: output, at: 0)
    unsafe Self.storeUInt64(words[1], into: output, at: 8)
    unsafe Self.storeUInt64(words[2], into: output, at: 16)
    unsafe Self.storeUInt64(words[3], into: output, at: 24)
    unsafe Self.storeUInt64(words[4], into: output, at: 32)
    unsafe Self.storeUInt64(words[5], into: output, at: 40)
    unsafe Self.storeUInt64(words[6], into: output, at: 48)
    unsafe Self.storeUInt64(words[7], into: output, at: 56)
  }

  // Invariant: `address` has already been validated by
  // `JobPolicyScalarContract`; this edge must not restate that geometry. The
  // user address is never made a pointer. Eight words are the complete fixed
  // policy record and are copied before the canonical parse.
  private mutating func decodeRequest(_ address: UInt64) -> JobPolicyWireRequest? {
    var wordStorage = InlineArray<8, UInt64>(repeating: 0)
    return withUnsafeMutableBytes(of: &wordStorage) { rawWords in
      let words = unsafe rawWords.bindMemory(to: UInt64.self)
      guard unsafe context.readWords(from: address, into: words) else { return nil }
      var byteStorage = InlineArray<64, UInt8>(repeating: 0)
      return withUnsafeMutableBytes(of: &byteStorage) { rawBytes in
        let immutableWords = UnsafeBufferPointer(words)
        unsafe Self.canonicalBytes(from: immutableWords, into: rawBytes)
        switch unsafe JobPolicyWire.parse(UnsafeRawBufferPointer(rawBytes)) {
        case .valid(let request): return request
        case .refused: return nil
        }
      }
    }
  }

  /// Translate the object owner's effective ceiling into the canonical core
  /// lattice. The hard CPU fields are placeholders that are inherited unchanged
  /// and then dropped by the reverse translation because this owner has no
  /// such axes; every represented axis is exact.
  private static func coreCeiling(_ ceiling: JobLimits) -> JobPolicy? {
    JobPolicy(
      memoryLimit: ceiling.footprint,
      jetsamBand: UInt32(ceiling.jetsamBand),
      qosCeiling: ceiling.maxQos,
      cpuShare: ceiling.cpuShare,
      cpuLimitPpb: 1_000_000_000,
      cpuWindowNS: 1,
      ioCeiling: ceiling.ioRank,
      maximumProcesses: ceiling.processes,
      maximumThreadsPerProcess: ceiling.threadsPerProcess,
      maximumHandlesPerProcess: ceiling.handlesPerProcess,
      entitlementCeiling: ceiling.entitlements,
      killOnClose: ceiling.killOnClose,
      denials: ceiling.denials,
      realtimeLimitPpb: ceiling.realtimeLimitPpb ?? .max)
  }

  /// Translate the canonical normalized public axes back to the object
  /// owner's representation. Owner-only axes absent from version-one wire
  /// input are copied from the exact original ceiling rather than round-tripped
  /// through the core lattice; in particular optional realtime evidence keeps
  /// the owner's distinction between no additional constraint and an explicit
  /// `.max` ceiling.
  private static func objectLimits(_ policy: JobPolicy, ownerCeiling ceiling: JobLimits) -> JobLimits {
    JobLimits(
      processes: policy.maximumProcesses,
      threadsPerProcess: policy.maximumThreadsPerProcess,
      handlesPerProcess: policy.maximumHandlesPerProcess,
      footprint: policy.memoryLimit,
      cpuShare: policy.cpuShare,
      realtimeLimitPpb: ceiling.realtimeLimitPpb,
      maxQos: policy.qosCeiling,
      jetsamBand: ceiling.jetsamBand,
      ioRank: ceiling.ioRank,
      entitlements: ceiling.entitlements,
      denials: policy.denials,
      killOnClose: ceiling.killOnClose)
  }

  private static func normalizedLimits(
    for request: JobPolicyWireRequest, inheriting ceiling: JobLimits, creating: Bool
  ) -> JobLimits? {
    guard let core = coreCeiling(ceiling),
      let normalized = request.tightenedPolicy(
        inheriting: core,
        creating: creating,
        defaultThreadsPerProcess: ThreadLayout.defaultPerProcess,
        defaultHandlesPerProcess: HandleLayout.defaultSlots)
    else { return nil }
    return objectLimits(normalized, ownerCeiling: ceiling)
  }

  // Invariant: object headers named by this edge are pinned by the object
  // owner's lookup, held grant or fresh mint for the whole use. User memory
  // is copied only after the Manage-right proof required by section 9.3.2.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    guard argumentCount(for: number) != nil else { return Self.error(10) }

    let jobWord: UInt64
    var optionsAddress: UInt64 = 0
    if number == TarwinCall.jobCreate || number == TarwinCall.jobSetPolicy {
      guard case .valid(let scalar) = unsafe JobPolicyScalarContract.assess(
        words: words, userRange: context.userRange)
      else { return Self.error(1) }
      jobWord = scalar.job
      optionsAddress = scalar.optionsAddress
    } else {
      let assessment: JobLifecycleScalarAssessment
      switch number {
      case TarwinCall.jobKill:
        assessment = unsafe JobLifecycleScalarContract.assessKill(words: words)
      case TarwinCall.jobFreeze:
        assessment = unsafe JobLifecycleScalarContract.assessFreeze(words: words)
      case TarwinCall.jobThaw:
        assessment = unsafe JobLifecycleScalarContract.assessThaw(words: words)
      default:
        return Self.error(10)
      }
      guard case .valid(let operation) = assessment else { return Self.error(1) }
      switch operation {
      case .kill(let job), .freeze(let job), .thaw(let job):
        jobWord = job
      }
    }

    var ownerJob: UInt64 = 0
    switch unsafe context.withJobAndRealtimeSerialization(named: jobWord, need: TarwinRights.manage, { key, _, _, _, _ in key.id }) {
    case .invalidHandle: return Self.error(2)
    case .wrongType: return Self.error(3)
    case .accessDenied: return Self.error(4)
    case .value(let id): ownerJob = id
    }

    if number == TarwinCall.jobKill || number == TarwinCall.jobFreeze || number == TarwinCall.jobThaw {
      switch unsafe context.withJobAndRealtimeSerialization(named: jobWord, need: TarwinRights.manage, { key, tree, _, kick, _ in
        let transition: JobStateTransition
        switch number {
        case TarwinCall.jobKill:
          transition = tree.killTransition(key)
        case TarwinCall.jobFreeze:
          transition = tree.frozenTransition(true, job: key)
        default:
          transition = tree.frozenTransition(false, job: key)
        }
        guard transition != .refused else { return false }
        if transition == .changed { tree.visitMembers(of: key) { kick($0) } }
        return true
      }) {
      case .value(let ok): return ok ? CallResult() : Self.error(23)
      case .invalidHandle: return Self.error(2)
      case .wrongType: return Self.error(3)
      case .accessDenied: return Self.error(4)
      }
    }

    guard let request = unsafe decodeRequest(optionsAddress) else { return Self.error(1) }
    if number == TarwinCall.jobSetPolicy {
      switch unsafe context.withJobAndRealtimeSerialization(named: jobWord, need: TarwinRights.manage, { key, tree, _, kick, realtimeSerialization in
        guard let ceiling = tree.policy(key),
          let limits = Self.normalizedLimits(for: request, inheriting: ceiling, creating: false)
        else { return LifecycleJobControlOutcome.loose }
        realtimeSerialization.lock()
        let tightened = tree.tighten(key, to: limits)
        realtimeSerialization.unlock()
        guard tightened else { return .failed }
        if limits != ceiling { tree.visitMembers(of: key) { kick($0) } }
        return .ok
      }) {
      case .value(.ok): return CallResult()
      case .value(.loose): return Self.error(4)
      case .value(.failed), .value(.noSlots), .value(.installed): return Self.error(23)
      case .invalidHandle: return Self.error(2)
      case .wrongType: return Self.error(3)
      case .accessDenied: return Self.error(4)
      }
    }

    guard let header = unsafe context.mintJob(ownerJob: ownerJob) else { return Self.error(30) }
    let additionalOccupiedBytes = context.additionalOccupiedJobMemory
    let outcome = unsafe context.withJobAndRealtimeSerialization(named: jobWord, need: TarwinRights.manage) { key, tree, table, _, realtimeSerialization in
      guard let ceiling = tree.policy(key),
        let limits = Self.normalizedLimits(for: request, inheriting: ceiling, creating: true)
      else { return LifecycleJobControlOutcome.loose }
      realtimeSerialization.lock()
      let createdKey = unsafe tree.create(
        header.pointee, under: key, policy: limits,
        additionalOccupiedBytes: additionalOccupiedBytes)
      realtimeSerialization.unlock()
      guard let child = createdKey else { return .noSlots }
      switch unsafe table.install(header, rights: TarwinRights.defaultCreated) {
      case .installed(let name): return .installed(name)
      default:
        realtimeSerialization.lock()
        _ = tree.remove(child)
        realtimeSerialization.unlock()
        return .noSlots
      }
    }
    switch outcome {
    case .value(.installed(let name)): return CallResult(first: name)
    case .value(.loose):
      unsafe context.unmint(header)
      return Self.error(4)
    case .value(.noSlots):
      unsafe context.unmint(header)
      return Self.error(33)
    case .value(.ok), .value(.failed):
      unsafe context.unmint(header)
      return Self.error(23)
    case .invalidHandle:
      unsafe context.unmint(header)
      return Self.error(2)
    case .wrongType:
      unsafe context.unmint(header)
      return Self.error(3)
    case .accessDenied:
      unsafe context.unmint(header)
      return Self.error(4)
    }
  }
}
