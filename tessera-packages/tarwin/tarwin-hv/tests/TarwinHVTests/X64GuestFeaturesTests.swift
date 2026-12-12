import Testing

@testable import TarwinHV

// §23.3 "CPU feature set" on x64 (HV-030).

/// A processor with every group: the feature leaves read as all ones and
/// the extended state has every component the hypervisor offers.
private func fullHost(_ leaf: UInt32, _ subleaf: UInt32) -> X64CpuidResult {
  switch (leaf, subleaf) {
  case (0, _): return X64CpuidResult(0x24, 0, 0, 0)
  case (1, _): return X64CpuidResult(0x306c3, 0, 0xffff_ffff, 0xffff_ffff)
  case (7, 0): return X64CpuidResult(1, 0xffff_ffff, 0xffff_ffff, 0xffff_ffff)
  case (7, 1): return X64CpuidResult(0xffff_ffff, 0xffff_ffff, 0xffff_ffff, 0xffff_ffff)
  case (0xd, 0): return X64CpuidResult(0xe7, 0, 0, 0)
  case (0xd, 1): return X64CpuidResult(7, 0, 0, 0)
  case (0xd, 2): return X64CpuidResult(256, 576, 0, 0)
  case (0xd, 5): return X64CpuidResult(64, 1088, 0, 0)
  case (0xd, 6): return X64CpuidResult(512, 1152, 0, 0)
  case (0xd, 7): return X64CpuidResult(1024, 1664, 0, 0)
  case (0x24, 0): return X64CpuidResult(1, 2 | 7 << 16, 0xffff_ffff, 0xffff_ffff)
  case (0x8000_0000, _): return X64CpuidResult(0x8000_0008, 0, 0, 0)
  case (0x8000_0001, _): return X64CpuidResult(0, 0, 0xffff_ffff, 0xffff_ffff)
  default: return .zero
  }
}

/// A processor whose wide-vector instructions are enumerable only through
/// AVX10: there is no legacy AVX512F foundation bit, while every other host
/// fact needed by the feature groups remains the full fixture's fact.
private func avx10Host(
  _ leaf: UInt32, _ subleaf: UInt32,
  maximumBasicLeaf: UInt32 = 0x24,
  leaf7SubleafLimit: UInt32 = 1,
  foundation: Bool = true,
  version: UInt32 = 2,
  widths: UInt32 = 7 << 16
) -> X64CpuidResult {
  switch (leaf, subleaf) {
  case (0, _): return X64CpuidResult(maximumBasicLeaf, 0, 0, 0)
  case (7, 0):
    var r = fullHost(leaf, subleaf)
    r.eax = leaf7SubleafLimit
    r.ebx &= ~(1 << 16)
    return r
  case (7, 1):
    return X64CpuidResult(0, 0, 0, foundation ? 1 << 19 : 0)
  case (0x24, 0):
    return X64CpuidResult(1, version | widths, 0, 0)
  default:
    return fullHost(leaf, subleaf)
  }
}

private func guest(_ features: X64GuestFeatures) -> X64GuestCpuid {
  X64GuestCpuid(
    cpuCount: 1, apicIdentifier: 0, physicalBits: 40, cr4Allowed: 0x0037_07ff, rdtscp: true,
    invpcid: true, features: features)
}

private func answer(_ cpuid: X64GuestCpuid, _ leaf: UInt32, _ subleaf: UInt32 = 0)
  -> X64CpuidResult
{
  cpuid.answer(leaf: leaf, subleaf: subleaf, cr4: 1 << 18, xcr0: 3, host: fullHost)
}

/// A guest sees a group's CPUID bits exactly when its machine was created
/// with the group, and a group that is withheld takes nothing from the
/// others: every bit some group withholds is seen by the guest that has
/// every group, and each guest sees what the full guest sees less what its
/// missing groups withhold.
@Test func aGuestSeesTheCpuidBitsOfExactlyTheGroupsItWasCreatedWith() throws {
  let full = guest(.all)
  let leaves: [(UInt32, UInt32)] = [(1, 0), (7, 0), (7, 1), (0x24, 0), (0x8000_0001, 0)]
  for word in UInt64(0)..<64 {
    guard let features = X64GuestFeatures(word: word) else { continue }
    let cpuid = guest(features)
    for (leaf, subleaf) in leaves {
      let withheld = features.withheld(leaf: leaf, subleaf: subleaf)
      let all = answer(full, leaf, subleaf), seen = answer(cpuid, leaf, subleaf)
      #expect(seen.eax == all.eax & ~withheld.eax && seen.ebx == all.ebx & ~withheld.ebx)
      #expect(seen.ecx == all.ecx & ~withheld.ecx && seen.edx == all.edx & ~withheld.edx)
    }
  }
  // Each group withholds something the full guest sees, and no two groups
  // withhold the same bit unless one needs the other.
  for group in [X64GuestFeatures.sse4, .aes, .avx, .avx2, .avx512, .sha] {
    var hidden = false
    for (leaf, subleaf) in leaves {
      let withheld = X64GuestFeatures.all.subtracting(group).withheld(leaf: leaf, subleaf: subleaf)
      let all = answer(full, leaf, subleaf)
      hidden = hidden || all.ebx & withheld.ebx != 0 || all.ecx & withheld.ecx != 0
    }
    #expect(hidden)
  }
  #expect(X64GuestFeatures.all.withheld(leaf: 1, subleaf: 0) == .zero)
  #expect(X64GuestFeatures.all.withheld(leaf: 7, subleaf: 0) == .zero)
}

/// The state a withheld group needs cannot be enabled: XCR0 values with
/// its components are refused and the extended-state leaf does not list
/// them, so the save area the guest is told of holds only what it has.
@Test func aGuestCannotEnableTheStateOfAGroupItLacks() {
  let full = guest(.all)
  let noAvx512 = guest([.sse4, .aes, .avx, .avx2, .sha])
  let noAvx = guest([.sse4, .aes, .sha])
  #expect(full.validExtendedControl(0xe7, host: fullHost))
  #expect(!noAvx512.validExtendedControl(0xe7, host: fullHost))
  #expect(noAvx512.validExtendedControl(7, host: fullHost))
  #expect(!noAvx.validExtendedControl(7, host: fullHost))
  #expect(noAvx.validExtendedControl(3, host: fullHost))

  #expect(answer(full, 0xd).eax == 0xe7)
  #expect(answer(noAvx512, 0xd).eax == 7)
  #expect(answer(noAvx, 0xd).eax == 3)
  #expect(answer(noAvx512, 0xd).ecx < answer(full, 0xd).ecx)
  #expect(answer(noAvx, 0xd).ecx < answer(noAvx512, 0xd).ecx)
  #expect(answer(noAvx512, 0xd, 5) == .zero && answer(full, 0xd, 5) != .zero)
  #expect(answer(noAvx, 0xd, 2) == .zero && answer(noAvx512, 0xd, 2) != .zero)
}

/// A create word is a feature set only when each group has the group it
/// needs; a host has a group only with its instructions and, where the
/// group has state, the state; and a word is admitted only inside the
/// host's set.
@Test func aCreateWordIsAdmittedOnlyAsAConsistentSubsetOfTheHosts() throws {
  #expect(X64GuestFeatures(word: 0) == [])
  #expect(X64GuestFeatures(word: X64GuestFeatures.all.rawValue) == .all)
  #expect(X64GuestFeatures(word: X64GuestFeatures.avx2.rawValue) == nil)
  #expect(X64GuestFeatures(word: X64GuestFeatures([.avx, .avx512]).rawValue) == nil)
  #expect(X64GuestFeatures(word: X64GuestFeatures.all.rawValue << 1) == nil)

  #expect(X64GuestFeatures.host(fullHost) == .all)
  // Without the AVX-512 state the host has no AVX-512, whatever its
  // feature flags say; without XSAVE it has no AVX either.
  let noState = X64GuestFeatures.host { leaf, subleaf in
    leaf == 0xd && subleaf == 0 ? X64CpuidResult(7, 0, 0, 0) : fullHost(leaf, subleaf)
  }
  #expect(noState == X64GuestFeatures.all.subtracting(.avx512))
  // YMM state without its architectural SSE state sibling is not usable AVX
  // evidence, so every dependent vector generation disappears with it.
  let ymmWithoutSSEState = X64GuestFeatures.host { leaf, subleaf in
    leaf == 0xd && subleaf == 0 ? X64CpuidResult(5, 0, 0, 0) : fullHost(leaf, subleaf)
  }
  #expect(ymmWithoutSSEState == [.sse4, .aes, .sha])
  let noSave = X64GuestFeatures.host { leaf, subleaf in
    var r = fullHost(leaf, subleaf)
    if leaf == 1 { r.ecx &= ~(1 << 26) }
    return r
  }
  #expect(noSave == [.sse4, .aes, .sha])
  #expect(X64GuestFeatures.host { _, _ in .zero } == [])

  // The scalar generation's LAHF bit, AVX's FMA/F16C members and AVX2's
  // MOVBE/LZCNT members are independently enumerable instructions inside
  // their groups. Dropping any one must drop exactly the group it belongs
  // to; admission must never infer it from neighboring generation bits.
  let noLahf = X64GuestFeatures.host { leaf, subleaf in
    var r = fullHost(leaf, subleaf)
    if leaf == 0x8000_0001 { r.ecx &= ~1 }
    return r
  }
  #expect(noLahf == X64GuestFeatures.all.subtracting(.sse4))
  let noMovbe = X64GuestFeatures.host { leaf, subleaf in
    var r = fullHost(leaf, subleaf)
    if leaf == 1 { r.ecx &= ~(1 << 22) }
    return r
  }
  #expect(noMovbe == [.sse4, .aes, .avx, .sha])
  let noLzcnt = X64GuestFeatures.host { leaf, subleaf in
    var r = fullHost(leaf, subleaf)
    if leaf == 0x8000_0001 { r.ecx &= ~(1 << 5) }
    return r
  }
  #expect(noLzcnt == [.sse4, .aes, .avx, .sha])
  for bit: UInt32 in [12, 29] {
    let missingAvxMember = X64GuestFeatures.host { leaf, subleaf in
      var r = fullHost(leaf, subleaf)
      if leaf == 1 { r.ecx &= ~(1 << bit) }
      return r
    }
    #expect(missingAvxMember == [.sse4, .aes, .sha])
  }
  let lowExtendedLimit = X64GuestFeatures.host { leaf, subleaf in
    leaf == 0x8000_0000 ? X64CpuidResult(0x8000_0000, 0, 0, 0) : fullHost(leaf, subleaf)
  }
  #expect(lowExtendedLimit == [.aes, .avx, .sha])

  let host: X64GuestFeatures = [.sse4, .aes, .avx]
  #expect(try X64GuestFeatures.admit(word: 0b011, host: host).get() == [.sse4, .aes])
  #expect(throws: HvError.featureUnavailable) {
    try X64GuestFeatures.admit(word: 0b1100, host: host).get()
  }
  #expect(throws: HvError.invalid) { try X64GuestFeatures.admit(word: 0b1000, host: host).get() }
}

/// AVX10 is an alternative wide-vector instruction enumeration, not a
/// scalar-only host merely because legacy AVX512F is absent. A guest created
/// with the wide-vector group receives exactly the coherent architecture bit
/// and the version/vector-length row, while APX and unimplemented leaf-24
/// subleaves remain absent.
@Test func avx10OnlyEvidenceAdmitsAndPublishesTheWideVectorGroup() {
  let hostFeatures = X64GuestFeatures.host { leaf, subleaf in
    avx10Host(leaf, subleaf)
  }
  #expect(hostFeatures.contains(.avx2))
  #expect(hostFeatures.contains(.avx512))

  let cpuid = guest(hostFeatures)
  let leaf0 = cpuid.answer(leaf: 0, subleaf: 0, cr4: 1 << 18, xcr0: 0xe7, host: { leaf, subleaf in avx10Host(leaf, subleaf) })
  let leaf70 = cpuid.answer(leaf: 7, subleaf: 0, cr4: 1 << 18, xcr0: 0xe7, host: { leaf, subleaf in avx10Host(leaf, subleaf) })
  let leaf71 = cpuid.answer(leaf: 7, subleaf: 1, cr4: 1 << 18, xcr0: 0xe7, host: { leaf, subleaf in avx10Host(leaf, subleaf) })
  let leaf24 = cpuid.answer(leaf: 0x24, subleaf: 0, cr4: 1 << 18, xcr0: 0xe7, host: { leaf, subleaf in avx10Host(leaf, subleaf) })
  #expect(leaf0.eax == 0x24)
  #expect(leaf70.eax == 1)
  #expect(leaf71.edx & (1 << 19) != 0)
  #expect(leaf71.edx & (1 << 21) == 0)
  #expect(leaf24 == X64CpuidResult(0, 2 | 7 << 16, 0, 0))
  #expect(cpuid.answer(leaf: 0x24, subleaf: 1, cr4: 1 << 18, xcr0: 0xe7, host: { leaf, subleaf in avx10Host(leaf, subleaf) }) == .zero)
}

/// The architecture bit alone is not AVX10 evidence. A missing leaf-24
/// reachability condition, a zero version or zero vector-length mask is not
/// admitted as host support, and even a machine created with the wide-vector
/// group cannot publish an incoherent bit/detail pair on such a host.
@Test func malformedAVX10EvidenceIsNeitherAdmittedNorPublished() {
  let malformedHosts: [(String, (UInt32, UInt32) -> X64CpuidResult)] = [
    ("low maximum leaf", { leaf, subleaf in avx10Host(leaf, subleaf, maximumBasicLeaf: 0x16) }),
    ("missing subleaf", { leaf, subleaf in avx10Host(leaf, subleaf, leaf7SubleafLimit: 0) }),
    ("missing foundation", { leaf, subleaf in avx10Host(leaf, subleaf, foundation: false) }),
    ("zero version", { leaf, subleaf in avx10Host(leaf, subleaf, version: 0) }),
    ("zero widths", { leaf, subleaf in avx10Host(leaf, subleaf, widths: 0) }),
  ]
  for (_, host) in malformedHosts {
    #expect(!X64GuestFeatures.host(host).contains(.avx512))
    let cpuid = guest(.all)
    let leaf71 = cpuid.answer(leaf: 7, subleaf: 1, cr4: 1 << 18, xcr0: 0xe7, host: host)
    #expect(leaf71.edx & (1 << 19) == 0)
    #expect(cpuid.answer(leaf: 0x24, subleaf: 0, cr4: 1 << 18, xcr0: 0xe7, host: host) == .zero)
  }
}

/// Wide-vector publication follows the same extended-state control rule as
/// the rest of the AVX closure: a machine whose CR4 policy does not offer
/// XSAVE cannot advertise AVX10 instructions whose execution needs that
/// state.
@Test func avx10PublicationRequiresTheExtendedStateControl() {
  let cpuid = X64GuestCpuid(
    cpuCount: 1, apicIdentifier: 0, physicalBits: 40, cr4Allowed: 0, rdtscp: true,
    invpcid: true, features: .all)
  let leaf71 = cpuid.answer(leaf: 7, subleaf: 1, cr4: 0, xcr0: 1, host: { leaf, subleaf in avx10Host(leaf, subleaf) })
  #expect(leaf71.edx & (1 << 19) == 0)
  #expect(cpuid.answer(leaf: 0x24, subleaf: 0, cr4: 0, xcr0: 1, host: { leaf, subleaf in avx10Host(leaf, subleaf) }) == .zero)
}

/// Raising the implemented basic-leaf boundary for AVX10 does not strand
/// topology software on the zeroed intervening leaves: the V2 topology leaf
/// carries the same exact one-thread-per-vCPU machine shape as leaf 0xb.
@Test func v2TopologyMatchesTheHypervisorsTopologyShape() {
  let cpuid = X64GuestCpuid(
    cpuCount: 5, apicIdentifier: 3, physicalBits: 40, cr4Allowed: 0x0037_07ff,
    rdtscp: true, invpcid: true, features: .all)
  #expect(cpuid.answer(leaf: 0x1f, subleaf: 0, cr4: 1 << 18, xcr0: 3, host: fullHost)
    == X64CpuidResult(0, 1, 0x100, 3))
  #expect(cpuid.answer(leaf: 0x1f, subleaf: 1, cr4: 1 << 18, xcr0: 3, host: fullHost)
    == X64CpuidResult(3, 5, 0x201, 3))
  for subleaf in UInt32(0)..<4 {
    #expect(
      cpuid.answer(leaf: 0x1f, subleaf: subleaf, cr4: 1 << 18, xcr0: 3, host: fullHost)
        == cpuid.answer(leaf: 0xb, subleaf: subleaf, cr4: 1 << 18, xcr0: 3, host: fullHost))
  }
}

/// What the guest sees costs the same whatever was withheld: the answer is
/// a mask, not a search.
@Test func guestCpuidAnswerBenchmark() {
  let clock = ContinuousClock()
  var costs: [Duration] = []
  for features in [X64GuestFeatures.all, []] {
    let cpuid = guest(features)
    var sum: UInt32 = 0
    let cost = clock.measure {
      for round in 0..<200_000 {
        let leaf: UInt32 = [1, 7, 0xd, 0x8000_0001][round & 3]
        sum &+= answer(cpuid, leaf).ecx
      }
    }
    #expect(sum != 0)
    costs.append(cost)
  }
  print("guestCpuidAnswerBenchmark: 200000 answers, every group \(costs[0]), none \(costs[1])")
  #expect(costs[1] < costs[0] * 4 + .milliseconds(20))
}
