import TarwinObject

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
public enum ProbeHook: UInt8, Sendable {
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
// `mapRead` is no mutation of the map and is therefore available to every
// hook, including filters. `mapAccess` is the mutating array/hash access;
// the name is kept for the established verifier-artifact encoding.
public enum ProbeEffect: Sendable {
  case readContext, mapRead, mapAccess, ringWrite, pass, drop, redirect, mark
}
@inlinable @inline(__always)
public func effectAllowed(_ hook: ProbeHook, _ action: ProbeEffect) -> Bool {
  if action == .readContext || action == .mapRead { return true }
  if hook == .packet {
    return action == .pass || action == .drop || action == .redirect || action == .mark
  }
  if hook == .endpoint { return action == .pass || action == .drop }
  return action == .mapAccess || action == .ringWrite
}
public enum ProbeMapKind: UInt8, Sendable {
  case arrayMap = 1
  case hashTable = 2
  case perCpu = 3
  case ring = 4
}
public struct ProbeMapShape: Equatable, Sendable {
  public let kind: ProbeMapKind
  public let capacity: UInt64
  public let elementSize: UInt64

  public init(kind: ProbeMapKind, capacity: UInt64, elementSize: UInt64) {
    self.kind = kind
    self.capacity = capacity
    self.elementSize = elementSize
  }
}
public func validProbeMapShape(_ shape: ProbeMapShape) -> Bool {
  if shape.capacity == 0 || shape.capacity > ProbeLimit.entries || shape.elementSize == 0 {
    return false
  }
  if shape.kind == .hashTable && shape.elementSize != ProbeHashMap.entryBytes { return false }
  if shape.kind == .ring
    && (shape.capacity < 64 || shape.capacity > 65_536
      || (shape.capacity & (shape.capacity - 1)) != 0 || shape.elementSize > 256)
  {
    return false
  }
  return true
}

public func validMap(_ shape: ProbeMapShape, _ cpus: UInt64, _ byteQuota: UInt64) -> Bool {
  if !validProbeMapShape(shape) { return false }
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

/// A resolved probe-map kernel object presented for attachment. `object` is
/// the nonzero kernel-object identity or handle already resolved by the
/// attaching service; probe source never supplies a memory address.
public struct ProbeMapObject: Equatable, Sendable {
  public let object: UInt64
  public let shape: ProbeMapShape

  public init(object: UInt64, shape: ProbeMapShape) {
    self.object = object
    self.shape = shape
  }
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

public struct ProbeAttachment: ~Copyable {
  public internal(set) var image: UInt64 = 0
  public internal(set) var hookToken: UInt64 = 0
  public internal(set) var hook = ProbeHook.tracepoint
  /// Kernel-object identifier of the Probe object whose handles keep this
  /// attachment alive. Zero means the attachment is not yet bound at the
  /// public object boundary; hook dispatch never treats the integer itself as
  /// authority.
  public internal(set) var objectKoid: UInt64 = 0
  public internal(set) var verifiedCost: UInt64 = 0
  public internal(set) var mapPinCount: UInt64 = 0
  private var mapPins: InlineArray<64, UInt64> = .init(repeating: 0)

  public init() {}

  public func pinnedMap(_ index: UInt64) -> UInt64 {
    return index < mapPinCount ? mapPins[Int(index)] : 0
  }

  // The verifier callback authenticates the immutable image, device key/probe role,
  // train, architecture, signed manifest, hook schema, map handles and hardening
  // before returning a pin. This type itself checks the manifest facts attachment
  // can compare: hook kind, worst-case budget and exact map declaration. Every
  // resolved map object is pinned before the hook is published and remains pinned
  // until after hook drainage; a probe can therefore never execute against a
  // destroyed or reused map object.
  public mutating func attach(
    _ hasProbeResource: Bool, _ request: ProbeAttachmentRequest,
    _ declaredMap: (UInt64) -> ProbeMapShape?,
    _ attachmentMap: (UInt64) -> ProbeMapObject?,
    _ pinMap: (UInt64) -> UInt64, _ unpinMap: (UInt64) -> Void,
    _ verifyAndPin: (UInt64, UInt64) -> UInt64,
    _ publish: (UInt64, UInt64) -> Bool, _ unpin: (UInt64) -> Void
  ) -> Bool {
    if !hasProbeResource || image != 0 || request.module == 0 || request.hookToken == 0
      || request.hook != request.declaredHook || request.worstCaseCost == 0
      || request.worstCaseCost > ProbeLimit.instructions || request.mapCount > 64
      || request.cpus == 0 || request.cpus > 4096
    {
      return false
    }

    var pins: InlineArray<64, UInt64> = .init(repeating: 0)
    var objects: InlineArray<64, UInt64> = .init(repeating: 0)
    var pinCount: UInt64 = 0
    var total: UInt64 = 0
    var invalid = false
    while pinCount < request.mapCount {
      guard let declared = declaredMap(pinCount), let object = attachmentMap(pinCount),
        object.object != 0 && sameProbeMap(declared, object.shape)
      else {
        invalid = true
        break
      }
      var prior: UInt64 = 0
      while prior < pinCount {
        if objects[Int(prior)] == object.object { invalid = true }
        prior += 1
      }
      if invalid { break }
      objects[Int(pinCount)] = object.object
      guard let backing = ProbeMapBackingPlan(
        shape: declared, cpus: request.cpus, byteQuota: request.byteQuota)
      else {
        invalid = true
        break
      }
      if backing.bytes > 0xffff_ffff_ffff_ffff - total {
        invalid = true
        break
      }
      total += backing.bytes
      if total > request.byteQuota {
        invalid = true
        break
      }
      let pin = pinMap(object.object)
      if pin == 0 {
        invalid = true
        break
      }
      pins[Int(pinCount)] = pin
      pinCount += 1
    }
    if invalid {
      var rollback: UInt64 = 0
      while rollback < pinCount {
        unpinMap(pins[Int(rollback)])
        rollback += 1
      }
      return false
    }

    let verified = verifyAndPin(request.module, request.hookToken)
    if verified == 0 {
      var rollback: UInt64 = 0
      while rollback < pinCount {
        unpinMap(pins[Int(rollback)])
        rollback += 1
      }
      return false
    }
    if !publish(request.hookToken, verified) {
      unpin(verified)
      var rollback: UInt64 = 0
      while rollback < pinCount {
        unpinMap(pins[Int(rollback)])
        rollback += 1
      }
      return false
    }
    image = verified
    hookToken = request.hookToken
    hook = request.hook
    verifiedCost = request.worstCaseCost
    mapPins = pins
    mapPinCount = pinCount
    return true
  }
  public mutating func detach(
    _ unpublishAndDrain: (UInt64, UInt64) -> Bool,
    _ unpin: (UInt64) -> Void, _ unpinMap: (UInt64) -> Void
  ) -> Bool {
    if image == 0 || !unpublishAndDrain(hookToken, image) { return false }
    unpin(image)
    var index: UInt64 = 0
    while index < mapPinCount {
      unpinMap(mapPins[Int(index)])
      mapPins[Int(index)] = 0
      index += 1
    }
    mapPinCount = 0
    image = 0
    hookToken = 0
    hook = .tracepoint
    objectKoid = 0
    verifiedCost = 0
    return true
  }

  /// §27/§9 last-close lifetime transition. The handle table reports the
  /// one-to-zero closeable-handle transition separately from destruction; only
  /// that exact report for this attachment's Probe object unpublishes and
  /// drains the hook before pins are released. Destruction, a wrong koid or a
  /// non-last close changes no hook state.
  public mutating func detachForLastHandleClose(
    _ outcome: HandleCloseOutcome,
    _ unpublishAndDrain: (UInt64, UInt64) -> Bool,
    _ unpin: (UInt64) -> Void, _ unpinMap: (UInt64) -> Void
  ) -> Bool {
    guard outcome.closed, outcome.lastHandle, outcome.kind == TarwinKind.probe,
      outcome.koid == objectKoid, objectKoid != 0
    else { return false }
    return detach(unpublishAndDrain, unpin, unpinMap)
  }
}
