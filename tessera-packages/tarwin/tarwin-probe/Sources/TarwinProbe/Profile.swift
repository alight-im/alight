// §27 conservative cost algebra over compiler-verified structured Embedded
// Swift control flow. Values above the limit poison the enclosing expression.
public enum ProbeLimit {
  public static let instructions: UInt64 = 1_000_000
  public static let invalid: UInt64 = 1_000_001
  public static let entries: UInt64 = 16_777_216
}
public func sequentialCost(_ a: UInt64, _ b: UInt64) -> UInt64 {
  if a > ProbeLimit.instructions || b > ProbeLimit.instructions - a { return ProbeLimit.invalid }
  return a + b
}
public func branchCost(_ yes: UInt64, _ no: UInt64) -> UInt64 {
  return sequentialCost(1, yes > no ? yes : no)
}
public func loopCost(_ body: UInt64, _ provenBound: UInt64) -> UInt64 {
  let iteration = sequentialCost(body, 1)
  if iteration > ProbeLimit.instructions || provenBound > (ProbeLimit.instructions - 1) / iteration
  {
    return ProbeLimit.invalid
  }
  return 1 + iteration * provenBound
}
public enum ProbeHook: Sendable {
  case tracepoint, entry, exit, scheduler, sysEnter, sysExit, block, fileEvent, packet, endpoint,
    audit
}
public enum ProbeEffect: Sendable { case readContext, mapAccess, ringWrite, pass, drop, redirect, mark }
public func effectAllowed(_ hook: ProbeHook, _ action: ProbeEffect) -> Bool {
  if action == .readContext { return true }
  if hook == .packet {
    return action == .pass || action == .drop || action == .redirect || action == .mark
  }
  if hook == .endpoint { return action == .pass || action == .drop }
  return action == .mapAccess || action == .ringWrite
}
public enum ProbeMapKind: Sendable { case arrayMap, hashTable, perCpu, ring }
public struct ProbeMapShape: Sendable {
  public let kind: ProbeMapKind
  public let capacity: UInt64
  public let elementSize: UInt64

  public init(kind: ProbeMapKind, capacity: UInt64, elementSize: UInt64) {
    self.kind = kind
    self.capacity = capacity
    self.elementSize = elementSize
  }
}
public func validMap(_ shape: ProbeMapShape, _ cpus: UInt64, _ byteQuota: UInt64) -> Bool {
  if shape.capacity == 0 || shape.capacity > ProbeLimit.entries || shape.elementSize == 0 {
    return false
  }
  if shape.kind == .ring
    && (shape.capacity < 64 || shape.capacity > 65_536
      || (shape.capacity & (shape.capacity - 1)) != 0 || shape.elementSize > 256)
  {
    return false
  }
  let copies = shape.kind == .perCpu ? cpus : UInt64(1)
  return copies != 0 && copies <= 4096 && shape.elementSize <= byteQuota / copies / shape.capacity
}

// A declared map is an already resolved immutable kernel object, never an unchecked probe address.
public func mapOffset(
  _ shape: ProbeMapShape, _ cpu: UInt64, _ cpus: UInt64, _ index: UInt64,
  _ byteQuota: UInt64
) -> UInt64 {
  if !validMap(shape, cpus, byteQuota) || index >= shape.capacity || cpu >= cpus
    || (shape.kind != .perCpu && cpu != 0)
  {
    return 0xffff_ffff_ffff_ffff
  }
  return (cpu * shape.capacity + index) * shape.elementSize
}

public struct ProbeAttachmentRequest: Sendable {
  public let module: UInt64
  public let hookToken: UInt64
  public let hook: ProbeHook
  public let declaredHook: ProbeHook
  public let worstCaseCost: UInt64
  public let mapCount: UInt64
  public let cpus: UInt64
  public let byteQuota: UInt64

  public init(
    module: UInt64, hookToken: UInt64, hook: ProbeHook, declaredHook: ProbeHook,
    worstCaseCost: UInt64, mapCount: UInt64, cpus: UInt64, byteQuota: UInt64
  ) {
    self.module = module
    self.hookToken = hookToken
    self.hook = hook
    self.declaredHook = declaredHook
    self.worstCaseCost = worstCaseCost
    self.mapCount = mapCount
    self.cpus = cpus
    self.byteQuota = byteQuota
  }
}

public struct ProbeAttachment {
  public internal(set) var image: UInt64 = 0
  public internal(set) var hookToken: UInt64 = 0
  public internal(set) var hook = ProbeHook.tracepoint
  public internal(set) var verifiedCost: UInt64 = 0

  public init() {}

  // The verifier callback authenticates the immutable image, device key/probe role,
  // train, architecture, signed manifest, hook schema, map handles and hardening
  // before returning a pin. This type itself checks the manifest facts attachment
  // can compare: hook kind, worst-case budget and exact map declaration.
  public mutating func attach(
    _ hasProbeResource: Bool, _ request: ProbeAttachmentRequest,
    _ declaredMap: (UInt64) -> ProbeMapShape?,
    _ attachmentMap: (UInt64) -> ProbeMapShape?,
    _ verifyAndPin: (UInt64, UInt64) -> UInt64,
    _ publish: (UInt64, UInt64) -> Bool, _ unpin: (UInt64) -> Void
  ) -> Bool {
    if !hasProbeResource || image != 0 || request.module == 0 || request.hookToken == 0
      || request.hook != request.declaredHook || request.worstCaseCost == 0
      || request.worstCaseCost > ProbeLimit.instructions
      || !probeMapsMatch(
        request.mapCount, declaredMap, attachmentMap, request.cpus, request.byteQuota)
    {
      return false
    }
    let verified = verifyAndPin(request.module, request.hookToken)
    if verified == 0 { return false }
    if !publish(request.hookToken, verified) {
      unpin(verified)
      return false
    }
    image = verified
    hookToken = request.hookToken
    hook = request.hook
    verifiedCost = request.worstCaseCost
    return true
  }
  public mutating func detach(
    _ unpublishAndDrain: (UInt64, UInt64) -> Bool,
    _ unpin: (UInt64) -> Void
  ) -> Bool {
    if image == 0 || !unpublishAndDrain(hookToken, image) { return false }
    unpin(image)
    image = 0
    hookToken = 0
    hook = .tracepoint
    verifiedCost = 0
    return true
  }
}
