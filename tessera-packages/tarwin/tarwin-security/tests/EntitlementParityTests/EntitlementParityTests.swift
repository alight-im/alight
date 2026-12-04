import TarwinObject
import TarwinSecurity
import Testing

// Sections 9.5 and 25.4: the security package turns a signed entitlement note
// into the mask the object package intersects with a job ceiling and the
// enforcing packages test. The two packages each write the bit assignment;
// these tests hold them to one reading of every kernel-enforced name.

private func signedMask(_ names: [String], profile: SignedImageProfile) -> UInt64? {
  let note = "[" + names.sorted { Array($0.utf8).lexicographicallyPrecedes(Array($1.utf8)) }
    .map { "\"\($0)\"" }.joined(separator: ",") + "]"
  return Array(note.utf8).withUnsafeBytes { bytes -> UInt64? in
    guard
      case .granted(let granted) = kernelEntitlementTranslation(
        canonicalJSON: bytes, profile: profile)
    else { return nil }
    return granted.mask
  }
}

private let governed: [(name: String, object: UInt64)] = [
  ("tessera.tir.dynamic", TarwinEntitlement.tirDynamic),
  ("tessera.network.client", TarwinEntitlement.networkClient),
  ("tessera.network.server", TarwinEntitlement.networkServer),
  ("tessera.network.local", TarwinEntitlement.networkLocal),
  ("tessera.network.vpn", TarwinEntitlement.networkVpn),
  ("tessera.network.raw", TarwinEntitlement.networkRaw),
  ("tessera.hypervisor", TarwinEntitlement.hypervisor),
  ("tessera.scheduling.realtime", TarwinEntitlement.schedulingRealtime),
  ("tessera.thread.realtime", TarwinEntitlement.schedulingRealtime),
  ("tessera.memory.extended-limit", TarwinEntitlement.memoryExtendedLimit),
  ("tessera.driver", TarwinEntitlement.driver),
  ("tessera.power.wake", TarwinEntitlement.powerWake),
  ("tessera.power.wakelock", TarwinEntitlement.powerWakeLock),
  ("tessera.kmetal.render", TarwinEntitlement.kmetal(0)!),
  ("tessera.kmetal.compute", TarwinEntitlement.kmetal(1)!),
  ("tessera.kmetal.video-decode", TarwinEntitlement.kmetal(2)!),
  ("tessera.kmetal.video-encode", TarwinEntitlement.kmetal(3)!),
  ("tessera.kmetal.protected", TarwinEntitlement.kmetal(4)!),
  ("tessera.kmetal.low-latency-present", TarwinEntitlement.kmetal(5)!),
  ("tessera.kmetal.performance", TarwinEntitlement.kmetal(6)!),
]

@Test func signedEntitlementNamesGrantExactlyTheObjectLayerAuthority() {
  for (name, object) in governed {
    let signed = signedMask([name], profile: .system)
    #expect(signed == object, "\(name)")
    guard let signed else { continue }
    // The signed grant passes the object layer's check for its own authority
    // and for no other governed one.
    for (other, required) in governed {
      #expect(
        TarwinEntitlement.permits(required: required, executable: signed, jobCeiling: ~0)
          == (required == object), "\(name) against \(other)")
    }
    #expect(!TarwinEntitlement.permits(required: object, executable: signed, jobCeiling: 0))
  }
}

@Test func everySignedGrantSurvivesTheObjectLayerIntersection() {
  let all = signedMask(governed.map(\.name), profile: .system)
  #expect(all != nil)
  guard let all else { return }
  // Nothing the security package grants is outside the object layer's valid
  // mask, and both packages intersect with a ceiling the same way.
  #expect(TarwinEntitlement.effective(executable: all, jobCeiling: ~0) == all)
  for (_, object) in governed {
    #expect(
      TarwinEntitlement.effective(executable: all, jobCeiling: object)
        == processEntitlements(all, object))
  }
  // A job that denies the network removes every network grant, raw included.
  let denied = TarwinEntitlement.jobCeiling(~0, denials: 2)
  for creation in [NetworkEndpointCreation.client, .server, .local, .vpn, .raw] {
    #expect(networkEndpointCreationPermitted(creation, signedMask: all, jobCeiling: ~0))
    #expect(!networkEndpointCreationPermitted(creation, signedMask: all, jobCeiling: denied))
  }
  #expect(deadlineSchedulingPermitted(signedMask: all, jobCeiling: denied))
}

@Test func rawNetworkAuthorityReachesTheObjectLayerOnlyFromSystemImages() {
  for profile in [SignedImageProfile.app, .driver, .kernel] {
    #expect(signedMask(["tessera.network.client", "tessera.network.raw"], profile: profile) == nil)
  }
  let app = signedMask(["tessera.network.client"], profile: .app) ?? ~0
  #expect(
    !TarwinEntitlement.permits(
      required: TarwinEntitlement.networkRaw, executable: app, jobCeiling: ~0))
}

@Test func driverAuthorityReachesTheObjectLayerOnlyFromSystemAndDriverImages() {
  for profile in [SignedImageProfile.system, .driver] {
    let signed = signedMask(["tessera.driver"], profile: profile) ?? 0
    #expect(
      TarwinEntitlement.permits(
        required: TarwinEntitlement.driver, executable: signed, jobCeiling: ~0))
  }
  for profile in [SignedImageProfile.app, .kernel] {
    #expect(signedMask(["tessera.driver"], profile: profile) == nil)
  }
}

@Test func powerAuthorityIsHeldOnlyThroughItsOwnSignedName() {
  // TW-038: each of the two power names answers its own question at both
  // layers, and neither stands in for the other.
  let wake = signedMask(["tessera.power.wake"], profile: .app) ?? 0
  let lock = signedMask(["tessera.power.wakelock"], profile: .app) ?? 0
  #expect(wakeSourcePermitted(signedMask: wake, jobCeiling: ~0))
  #expect(!systemWakeLockPermitted(signedMask: wake, jobCeiling: ~0))
  #expect(systemWakeLockPermitted(signedMask: lock, jobCeiling: ~0))
  #expect(!wakeSourcePermitted(signedMask: lock, jobCeiling: ~0))
  // A job ceiling without the grant removes it at both layers alike.
  let ceiling = TarwinEntitlement.effective(executable: ~0, jobCeiling: ~wake)
  #expect(!wakeSourcePermitted(signedMask: wake, jobCeiling: ceiling))
  #expect(
    !TarwinEntitlement.permits(
      required: TarwinEntitlement.powerWake, executable: wake, jobCeiling: ceiling))
  #expect(systemWakeLockPermitted(signedMask: lock, jobCeiling: ceiling))
  // Every other signed name leaves both refused.
  let others = signedMask(
    governed.map(\.name).filter { !$0.hasPrefix("tessera.power.") }, profile: .system) ?? ~0
  #expect(!wakeSourcePermitted(signedMask: others, jobCeiling: ~0))
  #expect(!systemWakeLockPermitted(signedMask: others, jobCeiling: ~0))
}
