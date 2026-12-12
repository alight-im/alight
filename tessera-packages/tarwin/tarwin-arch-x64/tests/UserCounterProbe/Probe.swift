// Live execution probe for the x64 user timestamp-counter grant.
//
// The measured production objects are the fixed CPUID evidence decode, the
// access admission predicate, the exact CR4.TSD publication operation and the
// architectural RDTSC primitive. Boot.S supplies only composition-owned machine
// state: long mode, segmentation, a TSS, the per-CPU block, the architectural
// IDT over the production vector entries, SYSCALL MSRs and one first-user
// frame. The user thread then proves the architectural behavior the grant
// names: a closed grant makes ring-3 RDTSC trap, the exact admitted process
// grant lets the same instruction retire, and revocation closes it again.
//
// Frequency conversion, cross-CPU synchronization and Tarwin Monotonic clock
// composition are deliberately outside this probe. They are tarwin-time
// responsibilities; this file measures only the architecture-private counter
// access control and its exact machine publication.

import TarwinArchX64

let probeAbsentResult: UInt64 = 77

/// Read one live CPUID row through the production privileged primitive. A
/// zeroed row is left in place for a leaf outside the machine's enumerated
/// range; callers gate such rows on the maximum leaves exactly as the fixed
/// snapshot format requires.
func cpuid(_ leaf: UInt32) -> InlineArray<4, UInt32> {
  var row = InlineArray<4, UInt32>(repeating: 0)
  // Invariant: the InlineArray is four contiguous aligned UInt32 words for
  // the whole call, and the assembly primitive writes exactly those words.
  _ = withUnsafeMutableBytes(of: &row) { raw in
    unsafe x64ReadCPUID(leaf: leaf, subleaf: 0, into: unsafe raw.bindMemory(to: UInt32.self))
  }
  return row
}

/// Construct the fixed x64 feature snapshot rows needed by the production
/// decoder from live evidence on the executing CPU. Rows outside this probe's
/// counter evidence remain zero, which the decoder correctly treats as absent
/// optional evidence; the counter grant consumes only CPUID.1:EDX.TSC and
/// CPUID.80000007:EDX.invariant-TSC, while the decoder's shape gates require
/// the two architectural maximum-leaf rows.
func liveCounterFeatures() -> X64TargetFeatures? {
  var words = InlineArray<32, UInt64>(repeating: 0)
  let basic = cpuid(0)
  let extended = cpuid(0x8000_0000)
  words[0] = UInt64(basic[0])
  words[1] = UInt64(basic[1])
  words[2] = UInt64(basic[2])
  words[3] = UInt64(basic[3])
  words[4] = UInt64(extended[0])
  words[5] = UInt64(extended[1])
  words[6] = UInt64(extended[2])
  words[7] = UInt64(extended[3])

  if basic[0] >= 1 {
    let leaf1 = cpuid(1)
    for index in 0..<4 {
      words[8 + index] = UInt64(leaf1[index])
    }
  }
  if extended[0] >= 0x8000_0007 {
    let leafExtended7 = cpuid(0x8000_0007)
    for index in 0..<4 {
      words[20 + index] = UInt64(leafExtended7[index])
    }
  }

  return withUnsafeBytes(of: &words) { raw in
    let snapshot = unsafe raw.bindMemory(to: UInt64.self)
    return unsafe X64TargetFeatures(snapshot)
  }
}

/// Publish the process monotonic-counter grant through the production exact
/// CR4 write/readback operation. The answer is a machine integer rather than
/// a Boolean so the assembly dispatch path has one explicit success encoding.
@_cdecl("probe_publish_grant")
func publishGrant() -> UInt64 {
  guard let features = liveCounterFeatures(),
    x64UserCounterAccessPermitted(.processMonotonicCounter, features: features),
    x64PublishUserCounterAccess(.processMonotonicCounter, features: features),
    x64UserCounterAccess() == .timestampCounter
  else { return 0 }
  return 1
}

/// Revoke user counter access through the same production operation. The
/// disabled state is a safe closure rather than an absent feature result.
@_cdecl("probe_publish_disabled")
func publishDisabled() -> UInt64 {
  guard let features = liveCounterFeatures(),
    x64UserCounterAccessPermitted(.disabled, features: features),
    x64PublishUserCounterAccess(.disabled, features: features),
    x64UserCounterAccess() == .disabled
  else { return 0 }
  return 1
}

@_cdecl("probe_main")
func probeMain() -> UInt64 {
  guard let features = liveCounterFeatures() else { return probeAbsentResult }
  // The process grant has no Tarwin meaning without both the architectural
  // counter instruction and invariant-counter evidence. Such a processor is
  // the probe's bounded absence boundary, not a failure of revocation or
  // publication code.
  guard features.timestampCounter, features.invariantCounter else {
    return probeAbsentResult
  }
  guard x64UserCounterAccessPermitted(.processMonotonicCounter, features: features)
  else { return 0x01 }

  // Start from the closed state. The production write must both preserve all
  // foreign CR4 ownership and prove its complete readback before user mode is
  // entered. Two supervisor raw samples also retire the primitive on the same
  // live processor whose user grant is under test. Their values remain raw
  // clock evidence: this architecture probe does not invent a frequency,
  // monotonicity or cross-CPU synchronization contract for them.
  guard x64PublishUserCounterAccess(.disabled, features: features),
    x64UserCounterAccess() == .disabled
  else { return 0x02 }
  _ = x64TimestampCounter()
  _ = x64TimestampCounter()
  return 0
}
