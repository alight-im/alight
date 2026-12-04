import FuzzCore
import TarwinABI
import TarwinNet
import TarwinObject
import TarwinSyscall

/// Malformed-input harness for the synchronous `Endpoint.create` syscall
/// (Tarwin sections 10, 15 and 34.1). Creation is the endpoint lattice's
/// entry point: argument validation must happen before entitlement use, no
/// user memory or handle pin is involved, a refused call must not leave
/// network-endpoint state behind, and a successful object must carry exactly
/// the family, protocol, dual-stack and background facts the call supplied.
///
/// Input layout: two control bytes followed by little-endian family,
/// protocol, option and entitlement words. Control bits select raw or
/// boundary-shaped argument words, mint failure and caller QoS. Shaping keeps
/// ordinary mutations near the valid ranges while raw mode remains full-width.
public enum EndpointCreateFuzz: FuzzTarget {
  public static let name = "endpoint-create"
  public static let surface = "endpoint-create-syscall"
  public static let maximumInputBytes = 2 + 4 * 8
  // KernelEntitlement bit positions are wire-contract facts of the caller,
  // not implementation details borrowed from the worker under test.
  static let clientEntitlement: UInt64 = 1 << 1
  static let serverEntitlement: UInt64 = 1 << 2
  static let localEntitlement: UInt64 = 1 << 3
  static let vpnEntitlement: UInt64 = 1 << 4
  static let rawEntitlement: UInt64 = 1 << 9
  public static let failureVocabulary = [
    "wrong-status", "detail-nonzero", "error-result-nonzero",
    "success-value-differs", "mint-count-differs", "mint-rights-differ",
    "endpoint-state-differs", "refused-call-left-endpoint",
    "unexpected-user-memory-access", "unexpected-pin", "unexpected-completion",
  ]

  final class Context: EndpointCallContext {
    let worker = NetWorker(capacity: 4, interface: 7, epoch: 0x6565) { (0x5eed_0002, nil) }
    var entitlements: UInt64 = 0
    var background = false
    var mintFails = false
    var nextKoid: UInt64 = 0x4500_0000
    var mintAttempts = 0
    var minted: [(koid: UInt64, handle: UInt64, rights: UInt64)] = []
    var memoryAccesses = 0
    var pins = 0
    var completions = 0

    func pinCaller(_ visit: (HandleReadView) -> PinResult) -> PinResult {
      pins += 1
      return .invalidHandle
    }
    func callerEntitlements() -> UInt64 { entitlements }
    func callerIsBackground() -> Bool { background }
    func copyIn(address: UInt64, bytes: Int) -> [UInt8]? {
      memoryAccesses += 1
      return nil
    }
    func copyOut(address: UInt64, bytes: [UInt8]) -> Bool {
      memoryAccesses += 1
      return false
    }
    func copyOutSlice(address: UInt64, bytes: ArraySlice<UInt8>) -> Bool {
      memoryAccesses += 1
      return false
    }
    func mintEndpoint(rights: UInt64) -> (koid: UInt64, handle: UInt64)? {
      mintAttempts += 1
      guard !mintFails else { return nil }
      let koid = nextKoid
      nextKoid += 1
      let handle = 0x7100_0000 + UInt64(minted.count)
      minted.append((koid, handle, rights))
      return (koid, handle)
    }
    func retire(_ object: UnsafePointer<ObjectHeader>) {}
    func postCompletion(
      port: UInt64, key: UInt64, error: UInt64, result0: UInt64, result1: UInt64, aux: UInt64
    ) { completions += 1 }
  }

  static func input(
    control: UInt8, entitlementControl: UInt8, family: UInt64, proto: UInt64,
    options: UInt64, entitlements: UInt64
  ) -> [UInt8] {
    var writer = FuzzWriter()
    writer.u8(control)
    writer.u8(entitlementControl)
    writer.u64(family)
    writer.u64(proto)
    writer.u64(options)
    writer.u64(entitlements)
    return writer.bytes
  }

  public static func seeds() -> [[UInt8]] {
    let client = clientEntitlement
    let server = serverEntitlement
    let raw = rawEntitlement
    return [
      // TCP over IPv4 with client authority.
      input(control: 0, entitlementControl: 0, family: 0, proto: 0, options: 0,
        entitlements: client),
      // UDP over IPv6 with every defined option, including dual-stack.
      input(control: 0, entitlementControl: 0, family: 1, proto: 1, options: 3,
        entitlements: server),
      // Dual-stack is not an IPv4 option, even with sufficient authority.
      input(control: 0, entitlementControl: 0, family: 0, proto: 0, options: 2,
        entitlements: client),
      // Malformed family, protocol and reserved option cases validate before
      // entitlement use.
      input(control: 0, entitlementControl: 0, family: 2, proto: 0, options: 0,
        entitlements: 0),
      input(control: 0, entitlementControl: 0, family: 0, proto: 4, options: 0,
        entitlements: 0),
      input(control: 0, entitlementControl: 0, family: 0, proto: 0, options: 4,
        entitlements: 0),
      // Raw/ICMP creation requires raw authority; client authority is the
      // wrong kind and raw authority succeeds.
      input(control: 0, entitlementControl: 0, family: 0, proto: 2, options: 0,
        entitlements: client | server),
      input(control: 0, entitlementControl: 0, family: 1, proto: 3, options: 0,
        entitlements: raw),
      input(control: 0, entitlementControl: 0, family: 0, proto: 0, options: 0,
        entitlements: 0),
      // VPN authority names tunnel service access, not permission to create an
      // ordinary TCP endpoint.
      input(control: 0, entitlementControl: 0, family: 0, proto: 0, options: 0,
        entitlements: vpnEntitlement),
      // Object-table exhaustion is QuotaExceeded, with no network state.
      input(control: 0x40, entitlementControl: 0, family: 0, proto: 0, options: 0,
        entitlements: client),
      // A background caller's endpoint remains background.
      input(control: 0x80, entitlementControl: 0, family: 0, proto: 0, options: 0,
        entitlements: client),
      // Exercise the shaped boundary modes.
      input(control: 0x15, entitlementControl: 2, family: .max, proto: .max,
        options: .max, entitlements: .max),
      input(control: 0x2a, entitlementControl: 3, family: .max, proto: .max,
        options: .max, entitlements: .max),
      input(control: 0x3f, entitlementControl: 1, family: .max, proto: .max,
        options: .max, entitlements: .max),
    ]
  }

  static func choose(_ raw: UInt64, _ values: [UInt64]) -> UInt64 {
    values[Int(raw % UInt64(values.count))]
  }

  static func shapedFamily(_ raw: UInt64, mode: UInt8) -> UInt64 {
    switch mode & 3 {
    case 1: return raw & 1
    case 2: return choose(raw, [0, 1, 2, .max])
    case 3: return raw % 3
    default: return raw
    }
  }

  static func shapedProtocol(_ raw: UInt64, mode: UInt8) -> UInt64 {
    switch mode & 3 {
    case 1: return raw % 4
    case 2: return choose(raw, [0, 1, 2, 3, 4, .max])
    case 3: return raw % 6
    default: return raw
    }
  }

  static func shapedOptions(_ raw: UInt64, mode: UInt8) -> UInt64 {
    switch mode & 3 {
    case 1: return raw & 3
    case 2: return (raw & 3) | 4
    case 3: return choose(raw, [0, 1, 2, 3, 4, .max])
    default: return raw
    }
  }

  static func shapedEntitlements(_ raw: UInt64, mode: UInt8, proto: UInt64) -> UInt64 {
    switch mode & 3 {
    case 1:
      return 0
    case 2:
      if proto >= 2 {
        return rawEntitlement | (raw & 1 == 0 ? 0 : clientEntitlement)
      }
      return choose(raw, [
        clientEntitlement, serverEntitlement, localEntitlement,
        clientEntitlement | serverEntitlement,
      ])
    case 3:
      return proto >= 2
        ? clientEntitlement | serverEntitlement : rawEntitlement
    default:
      return raw
    }
  }

  static func argumentsValid(family: UInt64, proto: UInt64, options: UInt64) -> Bool {
    family <= 1 && proto <= 3 && options & ~UInt64(3) == 0
      && !(options & 2 != 0 && family != 1)
  }

  static func entitled(proto: UInt64, entitlements: UInt64) -> Bool {
    if proto >= 2 { return entitlements & rawEntitlement != 0 }
    return entitlements
      & (clientEntitlement | serverEntitlement | localEntitlement) != 0
  }

  static func status(_ code: UInt64) -> UInt64 {
    code == 0 ? 0 : code | UInt64(6) << 32
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let control = reader.u8()
    let entitlementControl = reader.u8()
    let rawFamily = reader.u64()
    let rawProto = reader.u64()
    let rawOptions = reader.u64()
    let rawEntitlements = reader.u64()

    let familyMode = control & 3
    let protoMode = control >> 2 & 3
    let optionsMode = control >> 4 & 3
    let family = shapedFamily(rawFamily, mode: familyMode)
    let proto = shapedProtocol(rawProto, mode: protoMode)
    let options = shapedOptions(rawOptions, mode: optionsMode)
    let entitlements = shapedEntitlements(
      rawEntitlements, mode: entitlementControl, proto: proto)
    let mintFails = control & 0x40 != 0
    let background = control & 0x80 != 0

    let valid = argumentsValid(family: family, proto: proto, options: options)
    let allowed = entitled(proto: proto, entitlements: entitlements)
    let expectedCode: UInt64 = !valid ? 1 : !allowed ? 5 : mintFails ? 32 : 0

    var result = FuzzEvaluation(outcome: expectedCode == 0 ? "created" : "error-\(expectedCode)")
    result.edge(
      "family-mode:\(familyMode):proto-mode:\(protoMode):options-mode:\(optionsMode):entitlement-mode:\(entitlementControl & 3)"
    )
    result.edge(
      "arguments-valid:\(valid):entitled:\(allowed):mint-fails:\(mintFails):background:\(background):dual-stack:\(options & 2 != 0)"
    )

    let context = Context()
    context.entitlements = entitlements
    context.background = background
    context.mintFails = mintFails
    var provider = EndpointSyncCalls(context)
    let words = [family, proto, options]
    let got = words.withUnsafeBufferPointer {
      provider.invoke(number: TarwinCall.endpointCreate, words: $0)
    }

    result.require(got.status == status(expectedCode), "wrong-status")
    result.require(got.detail == 0, "detail-nonzero")
    let mintShouldBeAttempted = valid && allowed
    result.require(
      context.mintAttempts == (mintShouldBeAttempted ? 1 : 0)
        && context.minted.count == (mintShouldBeAttempted && !mintFails ? 1 : 0),
      "mint-count-differs")
    for mint in context.minted {
      result.require(mint.rights == TarwinRights.defaultCreated, "mint-rights-differ")
    }

    if expectedCode == 0 {
      result.require(context.minted.count == 1, "mint-count-differs")
      if let mint = context.minted.first {
        result.require(
          got.first == mint.handle && got.second == 0, "success-value-differs")
        result.require(
          context.worker.endpointFamily(mint.koid) == UInt32(family)
            && context.worker.endpointProtocol(mint.koid) == UInt32(proto)
            && context.worker.endpointIsBackground(mint.koid) == background
            && context.worker.endpointDualStack(mint.koid)
              == (family == 1 && proto <= 1 && options & 2 != 0),
          "endpoint-state-differs")
      }
    } else {
      result.require(got.first == 0 && got.second == 0, "error-result-nonzero")
      for mint in context.minted {
        result.require(
          context.worker.endpointFamily(mint.koid) == nil, "refused-call-left-endpoint")
      }
    }
    result.require(context.memoryAccesses == 0, "unexpected-user-memory-access")
    result.require(context.pins == 0, "unexpected-pin")
    result.require(context.completions == 0, "unexpected-completion")
    return result
  }
}
