import TarwinSyscallExact

/// Exact wire edges of the train-private observability calls: Probe.attach,
/// the PerformanceSession calls and Debug.answerException. These validators
/// cover facts carried by the trap words or by immutable byte/word snapshots
/// copied once at entry. Object existence, exact handle type and rights,
/// registered-resource identity, hook-point occupancy, probe authentication
/// and canonical-image meaning, counter availability, session ownership,
/// exception-lane state and exchange freshness remain implementation
/// evidence.

public enum ExceptionResponseWire: UInt64, Equatable, Sendable {
  case unhandled = 0
  case resumeThread = 1
  case terminateThread = 2
}

public enum ExceptionAnswerWireAssessment: Equatable, Sendable {
  case valid(ExceptionResponseWire)
  case refusedUnknownResponse(UInt64)
}

/// Debug.answerException's response word is the closed §11.4 vocabulary:
/// unhandled, resume-thread and terminate-thread. The thread koid, exchange
/// serial and handler-channel evidence deliberately remain object-state
/// facts: even zero or never-issued values are an absent exchange, not a
/// differently shaped response.
public func assessDebugAnswerExceptionWire(
  response: UInt64
) -> ExceptionAnswerWireAssessment {
  guard let answer = ExceptionResponseWire(rawValue: response) else {
    return .refusedUnknownResponse(response)
  }
  return .valid(answer)
}

public enum ProbeHookWire: UInt64, Equatable, Sendable {
  case tracepoint = 1
  case entry = 2
  case exit = 3
  case scheduler = 4
  case sysEnter = 5
  case sysExit = 6
  case block = 7
  case fileEvent = 8
  case packet = 9
  case endpoint = 10
  case audit = 11
}

/// Whether this hook family is a network filter and therefore must carry
/// the Network resource in the eighth word. Every other hook must carry zero
/// there so no unintended authority is attached silently.
public func probeHookWireUsesNetworkAuthority(_ hook: ProbeHookWire) -> Bool {
  hook == .packet || hook == .endpoint
}

public struct ProbeAttachWireFacts: Equatable, Sendable {
  public var hook: ProbeHookWire
  public var point: UInt64
  public var imageByteCount: UInt64
  public var mapCount: UInt64
  public var usesNetworkAuthority: Bool

  public init(
    hook: ProbeHookWire, point: UInt64, imageByteCount: UInt64, mapCount: UInt64,
    usesNetworkAuthority: Bool
  ) {
    self.hook = hook
    self.point = point
    self.imageByteCount = imageByteCount
    self.mapCount = mapCount
    self.usesNetworkAuthority = usesNetworkAuthority
  }
}

public enum ProbeAttachWireIssue: Equatable, Sendable {
  case unknownHook(UInt64)
  case zeroHookPoint
  case imageNotLargerThanSignature(UInt64)
  case authorityShapeMismatch(hook: ProbeHookWire, network: UInt64)
  case tooManyMaps(UInt64)
  case invalidImageSpan(UserSpanRefusal)
  case imageCopyFailed
  case invalidMapSpan(UserSpanRefusal)
  case mapCopyFailed
  case duplicateMap(UInt64)
}

public enum ProbeAttachWireAssessment: Equatable, Sendable {
  case valid(ProbeAttachWireFacts)
  case refused(ProbeAttachWireIssue)
}

/// Probe.attach's caller-controlled wire shape. The image is one byte
/// string containing the canonical ELF immediately followed by the fixed
/// 3,373-byte detached hybrid signature; therefore every admissible wire is
/// strictly longer than 3,373 bytes, while the composition's slot capacity
/// remains resource evidence rather than a malformed-wire ceiling. The map
/// extent is a byte-granular copy of up to 64 handle words: the call contract
/// does not impose natural alignment on the user address because the kernel
/// copies bytes once into its own word array.
///
/// `imageCopySucceeded` is the fault-recoverable copy outcome of the whole
/// image wire. `mapWords`, when non-nil, is the immutable kernel snapshot of
/// exactly `mapCount` copied handle words; nil models the copy failure of a
/// nonzero count. A zero count performs no copy and needs no snapshot.
/// Duplicate names are malformed before any handle is resolved because the
/// call contract makes one map named twice invalid input.
public func assessProbeAttachWire(
  hookWord: UInt64, point: UInt64,
  imageAddress: UInt64, imageByteCount: UInt64, imageCopySucceeded: Bool,
  mapAddress: UInt64, mapCount: UInt64, mapWords: UnsafeBufferPointer<UInt64>?,
  network: UInt64, userRange: Range<UInt64>
) -> ProbeAttachWireAssessment {
  guard hookWord <= UInt64(UInt8.max), let hook = ProbeHookWire(rawValue: hookWord) else {
    return .refused(.unknownHook(hookWord))
  }
  guard point != 0 else { return .refused(.zeroHookPoint) }
  // PR-018/PR-048: 64 bytes of Ed25519 plus 3,309 bytes of ML-DSA-65.
  let signatureBytes = UInt64(64 + 3_309)
  guard imageByteCount > signatureBytes else {
    return .refused(.imageNotLargerThanSignature(imageByteCount))
  }
  let needsNetwork = probeHookWireUsesNetworkAuthority(hook)
  guard needsNetwork == (network != 0) else {
    return .refused(.authorityShapeMismatch(hook: hook, network: network))
  }
  guard mapCount <= 64 else { return .refused(.tooManyMaps(mapCount)) }

  switch assessUserByteSpan(
    address: imageAddress, byteCount: imageByteCount, userRange: userRange)
  {
  case .valid:
    break
  case .zeroLengthNoAccess:
    // The length check above makes this case unreachable for well-formed
    // arithmetic, but keep the refusal explicit rather than relying on that
    // ordering in a future edit.
    return .refused(.invalidImageSpan(.emptyUserRange))
  case .refused(let refusal):
    return .refused(.invalidImageSpan(refusal))
  }
  guard imageCopySucceeded else { return .refused(.imageCopyFailed) }

  let mapByteCount = mapCount * 8
  switch assessUserByteSpan(
    address: mapAddress, byteCount: mapByteCount, userRange: userRange)
  {
  case .valid:
    break
  case .zeroLengthNoAccess:
    guard mapCount == 0 else { return .refused(.invalidMapSpan(.emptyUserRange)) }
  case .refused(let refusal):
    return .refused(.invalidMapSpan(refusal))
  }
  if mapCount != 0 {
    guard let copied = unsafe mapWords, copied.count == Int(mapCount) else {
      return .refused(.mapCopyFailed)
    }
    if copied.count > 1 {
      for index in 1..<copied.count {
        let word = unsafe copied[index]
        var earlier = 0
        while earlier < index {
          if unsafe copied[earlier] == word { return .refused(.duplicateMap(word)) }
          earlier += 1
        }
      }
    }
  }

  return .valid(
    ProbeAttachWireFacts(
      hook: hook, point: point, imageByteCount: imageByteCount, mapCount: mapCount,
      usesNetworkAuthority: needsNetwork))
}

public struct PerformanceSessionCreateWireFacts: Equatable, Sendable {
  public var scope: UInt64
  public var sampleRing: Bool

  public init(scope: UInt64, sampleRing: Bool) {
    self.scope = scope
    self.sampleRing = sampleRing
  }
}

public enum PerformanceSessionCreateWireIssue: Equatable, Sendable {
  case unknownScopeBits(UInt64)
  case unknownScope(UInt64)
}

public enum PerformanceSessionCreateWireAssessment: Equatable, Sendable {
  case valid(PerformanceSessionCreateWireFacts)
  case refused(PerformanceSessionCreateWireIssue)
}

/// PerformanceSession.create's scope word has scope 1...3 in its low bits
/// and the sampling-ring request in bit 8. Every other bit is malformed.
/// The target handle and the exact authority each scope requires are object
/// evidence.
public func assessPerformanceSessionCreateWire(
  scopeWord: UInt64
) -> PerformanceSessionCreateWireAssessment {
  let sampleRingBit = UInt64(1) << 8
  let validMask = UInt64(0x3) | sampleRingBit
  let unknown = scopeWord & ~validMask
  guard unknown == 0 else { return .refused(.unknownScopeBits(unknown)) }
  let scope = scopeWord & 0xff
  guard scope >= 1 && scope <= 3 else { return .refused(.unknownScope(scope)) }
  return .valid(
    PerformanceSessionCreateWireFacts(scope: scope, sampleRing: scopeWord & sampleRingBit != 0))
}

public enum CounterEventWire: UInt64, Equatable, Sendable {
  case cycles = 1
  case instructions = 2
  case branches = 3
  case branchMisses = 4
  case cacheReferences = 5
  case cacheMisses = 6
  case raw = 255
}

public struct CounterSelectionWireFacts: Equatable, Sendable {
  public var event: CounterEventWire
  public var raw: UInt64
  public var user: Bool
  public var kernel: Bool
  public var period: UInt64

  public init(
    event: CounterEventWire, raw: UInt64, user: Bool, kernel: Bool, period: UInt64
  ) {
    self.event = event
    self.raw = raw
    self.user = user
    self.kernel = kernel
    self.period = period
  }
}

public enum CounterSelectionWireIssue: Equatable, Sendable {
  case reservedWordBits(UInt64)
  case unknownEvent(UInt64)
  case noPrivilegeSelected
  case nonzeroRawForArchitectedEvent(UInt64)
  case samplingPeriodTooShort(UInt64)
  case samplingPeriodTooLong(UInt64)
}

public enum CounterSelectionWireAssessment: Equatable, Sendable {
  case valid(CounterSelectionWireFacts)
  case refused(CounterSelectionWireIssue)
}

/// PerformanceSession.start's packed counter selection. Bits 0...7 are the
/// closed event vocabulary, bit 8 user and bit 9 kernel; at least one
/// privilege must be selected. A nonzero raw event number is meaningful only
/// for event 255. A nonzero sampling period is the closed 4,096...2^31
/// interval. Whether kernel counting is allowed for the session's scope and
/// whether the CPU can count the selection remain implementation evidence.
public func assessPerformanceSessionStartWire(
  word: UInt64, raw: UInt64, period: UInt64
) -> CounterSelectionWireAssessment {
  let reserved = word >> 10
  guard reserved == 0 else { return .refused(.reservedWordBits(reserved)) }
  let eventNumber = word & 0xff
  guard let event = CounterEventWire(rawValue: eventNumber) else {
    return .refused(.unknownEvent(eventNumber))
  }
  let user = word & (1 << 8) != 0
  let kernel = word & (1 << 9) != 0
  guard user || kernel else { return .refused(.noPrivilegeSelected) }
  guard event == .raw || raw == 0 else {
    return .refused(.nonzeroRawForArchitectedEvent(raw))
  }
  if period != 0 {
    guard period >= 4_096 else { return .refused(.samplingPeriodTooShort(period)) }
    guard period <= UInt64(1) << 31 else { return .refused(.samplingPeriodTooLong(period)) }
  }
  return .valid(
    CounterSelectionWireFacts(
      event: event, raw: raw, user: user, kernel: kernel, period: period))
}
