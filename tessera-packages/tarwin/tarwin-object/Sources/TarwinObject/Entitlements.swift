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
  public static let kmetalMask: UInt64 = 0xffff_ffff_0000_0000
  public static let validMask: UInt64 = specifiedMask | kmetalMask

  /// KMetal entitlements are queried by GPU drivers rather than interpreted by
  /// the kernel's own object gates. The upper 32 bits keep them distinct from
  /// those gates.
  @_semantics("tarwin.context.any")
  public static func kmetal(_ index: UInt32) -> UInt64? {
    guard index < 32 else { return nil }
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
