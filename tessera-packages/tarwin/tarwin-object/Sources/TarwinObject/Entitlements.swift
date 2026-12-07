/// Kernel entitlement bits for Tarwin §9.5 and §25.4. This is kernel-internal
/// train state, not a public encoding; signed image notes are decoded by the
/// loader before this bitset reaches process or job policy.
public enum TarwinEntitlement {
  public static let tirDynamic: UInt64 = 1 << 0
  public static let networkClient: UInt64 = 1 << 1
  public static let networkServer: UInt64 = 1 << 2
  public static let networkLocal: UInt64 = 1 << 3
  public static let networkVpn: UInt64 = 1 << 4
  public static let networkRaw: UInt64 = 1 << 9
  public static let networkMask: UInt64 =
    networkClient | networkServer | networkLocal | networkVpn | networkRaw
  public static let hypervisor: UInt64 = 1 << 5
  public static let schedulingRealtime: UInt64 = 1 << 6
  public static let memoryExtendedLimit: UInt64 = 1 << 7
  public static let driver: UInt64 = 1 << 8
  /// `tessera.power.wake` and `tessera.power.wakelock` (TW-038).
  public static let powerWake: UInt64 = 1 << 10
  public static let powerWakeLock: UInt64 = 1 << 11
  public static let specifiedMask: UInt64 = 0xfff

  /// The seven exact KMetal operation entitlements of Tarwin §25.4, in the
  /// operation order fixed by GP-073. They are independent bits: the
  /// `tessera.kmetal.` prefix is not a wildcard and no reserved upper bit is
  /// a GPU grant. GPU drivers query these bits through the kernel entitlement
  /// surface rather than the kernel's own object gates interpreting them.
  public static let kmetalRender: UInt64 = 1 << 32
  public static let kmetalCompute: UInt64 = 1 << 33
  public static let kmetalVideoDecode: UInt64 = 1 << 34
  public static let kmetalVideoEncode: UInt64 = 1 << 35
  public static let kmetalProtected: UInt64 = 1 << 36
  public static let kmetalLowLatencyPresent: UInt64 = 1 << 37
  public static let kmetalPerformance: UInt64 = 1 << 38
  public static let kmetalMask: UInt64 =
    kmetalRender | kmetalCompute | kmetalVideoDecode | kmetalVideoEncode
    | kmetalProtected | kmetalLowLatencyPresent | kmetalPerformance
  public static let validMask: UInt64 = specifiedMask | kmetalMask

  /// The operation bit at `index` in the §25.4 order. Only indices 0 through
  /// 6 exist; upper-word bits outside them are reserved and never entitlement
  /// evidence.
  @_semantics("tarwin.context.any")
  public static func kmetal(_ index: UInt32) -> UInt64? {
    guard index < 7 else { return nil }
    return UInt64(1) << (32 + index)
  }

  /// A job ceiling after LibTessera's JobPolicy denial bits are applied.
  /// DENY_NETWORK is bit 1 and DENY_JIT is bit 2. The kernel represents JIT
  /// authority as tessera.tir.dynamic; the network denial covers every
  /// kernel-network endpoint entitlement, including raw and VPN access.
  @_semantics("tarwin.context.any")
  public static func jobCeiling(_ entitlements: UInt64, denials: UInt32) -> UInt64 {
    var result = entitlements
    if denials & 2 != 0 { result &= ~networkMask }
    if denials & 4 != 0 { result &= ~tirDynamic }
    return result
  }

  /// A process's effective set is the intersection required by Tarwin §9.5.
  @_semantics("tarwin.context.any")
  public static func effective(executable: UInt64, jobCeiling: UInt64) -> UInt64 {
    executable & jobCeiling & validMask
  }

  /// Every required bit must survive the executable/job intersection. A zero
  /// requirement is rejected so a caller cannot accidentally omit a check.
  @_semantics("tarwin.context.any")
  public static func permits(required: UInt64, executable: UInt64, jobCeiling: UInt64) -> Bool {
    required != 0 && (effective(executable: executable, jobCeiling: jobCeiling) & required) == required
  }
}
