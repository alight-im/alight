// Section 23.7 guest-side hypervisor detection. These are the probe
// contracts a Tarwin kernel uses when it is itself the guest; they are kept
// beside the paravirtual clock and steal-time readers rather than in the
// hypervisor-hosting package above them.
//
// The formats are the same ones Tarwin exposes to its own guests, because
// those formats are already spoken by existing guests and hosts:
//   x64     CPUID leaf 1's hypervisor bit, Tarwin's signature at the
//           hypervisor base and KVM-compatible feature blocks
//   aarch64 SMCCC 1.1, Arm DEN0057A PV_TIME and Tarwin's vendor UID
//   rv64    SBI STA plus Tarwin's firmware-specific extension
//
// Every probe is bounded and allocation-free. Detection happens once at boot;
// the small fixed CPUID scan is part of boot evidence, never a per-wait or
// per-timer cost.

/// The guest-visible paravirtual ABI numbers detection reports on. The
/// architecture package supplies the privileged CPUID, HVC or ECALL itself;
/// this package interprets only the returned evidence.
public enum ParavirtualGuestABI {
  // x64 hypercall numbers and MSRs (rax; arguments rbx, rcx).
  public static let x64Kick: UInt64 = 5
  public static let x64Yield: UInt64 = 11
  public static let x64WallClockMSR: UInt32 = 0x4b56_4d00
  public static let x64SystemTimeMSR: UInt32 = 0x4b56_4d01
  public static let x64StealTimeMSR: UInt32 = 0x4b56_4d03

  /// x64 CPUID interface placement. Tarwin's signature is at `x64Base`;
  /// KVM-compatible feature blocks may be stacked every 0x100 leaves.
  public static let x64Base: UInt32 = 0x4000_0000
  public static let x64LastInterfaceBase: UInt32 = 0x4000_ff00
  public static let x64CompatibleBase: UInt32 = 0x4000_0100

  /// KVM-compatible feature bits: clock (3), steal time (5), kick (7),
  /// yield (13), stable clock (24).
  public static let x64ClockFeature: UInt32 = 1 << 3
  public static let x64StealTimeFeature: UInt32 = 1 << 5
  public static let x64KickFeature: UInt32 = 1 << 7
  public static let x64YieldFeature: UInt32 = 1 << 13
  public static let x64StableClockFeature: UInt32 = 1 << 24

  // SMCCC: architecture discovery, Arm DEN0057A PV_TIME and Tarwin's vendor
  // hypervisor service range.
  public static let smcccVersion: UInt64 = 0x8000_0000
  public static let smcccArchFeatures: UInt64 = 0x8000_0001
  public static let armTimeFeatures: UInt64 = 0xc500_0020
  public static let armStealTime: UInt64 = 0xc500_0021
  public static let armVendorUID: UInt64 = 0x8600_ff01
  public static let armKick: UInt64 = 0xc600_0010
  public static let armYield: UInt64 = 0xc600_0011

  // rv64 SBI: the standard steal-time extension and Tarwin's
  // firmware-specific extension carrying kick as function 0 and yield as 1.
  public static let sbiStealTime: UInt64 = 0x53_5441
  public static let sbiTarwin: UInt64 = 0x0a54_5752

  /// Tarwin's hypervisor identity as four little-endian words: the SMCCC
  /// vendor UID on aarch64; the first three are the x64 CPUID signature
  /// "TarwinTarwin".
  public static let tarwinIdentity: InlineArray<4, UInt32> = [
    0x7772_6154, 0x6154_6e69, 0x6e69_7772, 0x0000_5648,
  ]

  /// The KVM-compatible interface signature, in CPUID ebx/ecx/edx order.
  public static let kvmSignature: InlineArray<3, UInt32> = [
    0x4b4d_564b, 0x564b_4d56, 0x0000_004d,
  ]
}

/// One x64 CPUID leaf result in eax/ebx/ecx/edx order.
public typealias X64CpuidLeaf = (eax: UInt32, ebx: UInt32, ecx: UInt32, edx: UInt32)

/// What a Tarwin guest has proven about the hypervisor beneath it. A feature
/// bit means both the interface and its call number are present; absence is
/// evidence for using the architectural or spin fallback, never for probing
/// the paravirtual record anyway.
public struct ParavirtualHypervisor: Equatable, Sendable {
  /// Running under Tarwin's own hypervisor rather than a foreign one.
  public let tarwin: Bool
  public let clock: Bool
  public let stealTime: Bool
  public let kick: Bool
  public let yield: Bool
  /// x64: the KVM-compatible host says its clocksource will not change under
  /// the guest. Together with the record's stable-counter flag this is the
  /// evidence required before one clock sample can be used machine-wide;
  /// absence keeps use per-vCPU rather than manufacturing stability. The
  /// other architectures reserve it because their architectural counter is
  /// already the clock contract.
  public let stableClock: Bool
  /// x64: the base of the KVM-compatible feature block that was accepted, or
  /// zero when no such block exists. The other architectures reserve it.
  public let featureBase: UInt32

  @_semantics("tarwin.context.any")
  public init(
    tarwin: Bool, clock: Bool, stealTime: Bool, kick: Bool, yield: Bool,
    stableClock: Bool = false, featureBase: UInt32
  ) {
    self.tarwin = tarwin
    self.clock = clock
    self.stealTime = stealTime
    self.kick = kick
    self.yield = yield
    self.stableClock = stableClock
    self.featureBase = featureBase
  }

  /// x64 detection. `cpuid(leaf)` returns eax/ebx/ecx/edx for exactly that
  /// leaf. Nil is bare metal: CPUID leaf 1 does not have the hypervisor bit.
  /// KVM-compatible interfaces can be stacked 0x100 leaves apart, so the scan
  /// is the architecture's whole bounded interface range rather than only the
  /// first block or an unbounded probe.
  @_semantics("tarwin.context.any")
  public static func x64(cpuid: (UInt32) -> X64CpuidLeaf) -> ParavirtualHypervisor? {
    guard cpuid(1).ecx & (1 << 31) != 0 else { return nil }
    let identity = ParavirtualGuestABI.tarwinIdentity
    let first = cpuid(ParavirtualGuestABI.x64Base)
    let tarwin = first.ebx == identity[0] && first.ecx == identity[1] && first.edx == identity[2]
    let kvm = ParavirtualGuestABI.kvmSignature

    var base = ParavirtualGuestABI.x64Base
    var features: UInt32 = 0
    var featureBase: UInt32 = 0
    while base <= ParavirtualGuestABI.x64LastInterfaceBase {
      let leaf = cpuid(base)
      if leaf.ebx == kvm[0], leaf.ecx == kvm[1], leaf.edx == kvm[2], leaf.eax >= base + 1 {
        features = cpuid(base + 1).eax
        featureBase = base
        break
      }
      if base == ParavirtualGuestABI.x64LastInterfaceBase { break }
      base += 0x100
    }

    return ParavirtualHypervisor(
      tarwin: tarwin,
      clock: features & ParavirtualGuestABI.x64ClockFeature != 0,
      stealTime: features & ParavirtualGuestABI.x64StealTimeFeature != 0,
      kick: features & ParavirtualGuestABI.x64KickFeature != 0,
      yield: features & ParavirtualGuestABI.x64YieldFeature != 0,
      stableClock: features & ParavirtualGuestABI.x64StableClockFeature != 0,
      featureBase: featureBase)
  }

  /// aarch64 detection through SMCCC. `hvc(x0, x1)` performs one hypervisor
  /// call and returns x0...x3, or nil where the EL1 conduit itself is absent.
  /// SMCCC 1.1 is the floor because the architecture-features discovery call
  /// is required to prove PV_TIME rather than assuming it from a vendor UID.
  @_semantics("tarwin.context.any")
  public static func arm(
    hvc: (UInt64, UInt64) -> InlineArray<4, UInt64>?
  ) -> ParavirtualHypervisor? {
    guard let version = hvc(ParavirtualGuestABI.smcccVersion, 0),
      version[0] >> 31 == 0,
      version[0] >= 0x1_0001
    else { return nil }

    let identity = ParavirtualGuestABI.tarwinIdentity
    var tarwin = false
    if let uid = hvc(ParavirtualGuestABI.armVendorUID, 0) {
      tarwin = true
      for index in 0..<4 where uid[index] & 0xffff_ffff != UInt64(identity[index]) {
        tarwin = false
      }
    }

    let stealTime =
      hvc(ParavirtualGuestABI.smcccArchFeatures, ParavirtualGuestABI.armTimeFeatures)?[0] == 0
      && hvc(ParavirtualGuestABI.armTimeFeatures, ParavirtualGuestABI.armStealTime)?[0] == 0
    // The architectural virtual counter remains the clock. Kick and yield
    // are Tarwin vendor calls, so a foreign SMCCC hypervisor truthfully has
    // neither even when it implements PV_TIME.
    return ParavirtualHypervisor(
      tarwin: tarwin, clock: true, stealTime: stealTime, kick: tarwin, yield: tarwin,
      stableClock: false, featureBase: 0)
  }

  /// rv64 feature detection under a hypervisor. Being in VS-mode is already
  /// the architecture's virtualization evidence; `probe(extension)` is the
  /// SBI base extension-presence call and this interprets exactly the two
  /// extensions that carry the paravirtual facilities.
  @_semantics("tarwin.context.any")
  public static func rv(probe: (UInt64) -> Bool) -> ParavirtualHypervisor {
    let tarwin = probe(ParavirtualGuestABI.sbiTarwin)
    return ParavirtualHypervisor(
      tarwin: tarwin, clock: true, stealTime: probe(ParavirtualGuestABI.sbiStealTime),
      kick: tarwin, yield: tarwin, stableClock: false, featureBase: 0)
  }
}
