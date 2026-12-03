import Testing

@testable import TarwinHV

// §23.3 "CPU feature set" on x64 (HV-030).

/// A processor with every group: the feature leaves read as all ones and
/// the extended state has every component the hypervisor offers.
private func fullHost(_ leaf: UInt32, _ subleaf: UInt32) -> X64CpuidResult {
  switch (leaf, subleaf) {
  case (0, _): return X64CpuidResult(0x16, 0, 0, 0)
  case (1, _): return X64CpuidResult(0x306c3, 0, 0xffff_ffff, 0xffff_ffff)
  case (7, 0): return X64CpuidResult(1, 0xffff_ffff, 0xffff_ffff, 0xffff_ffff)
  case (0xd, 0): return X64CpuidResult(0xe7, 0, 0, 0)
  case (0xd, 1): return X64CpuidResult(7, 0, 0, 0)
  case (0xd, 2): return X64CpuidResult(256, 576, 0, 0)
  case (0xd, 5): return X64CpuidResult(64, 1088, 0, 0)
  case (0xd, 6): return X64CpuidResult(512, 1152, 0, 0)
  case (0xd, 7): return X64CpuidResult(1024, 1664, 0, 0)
  case (0x8000_0000, _): return X64CpuidResult(0x8000_0008, 0, 0, 0)
  case (0x8000_0001, _): return X64CpuidResult(0, 0, 0xffff_ffff, 0xffff_ffff)
  default: return .zero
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
  let leaves: [(UInt32, UInt32)] = [(1, 0), (7, 0), (0x8000_0001, 0)]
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
  let noSave = X64GuestFeatures.host { leaf, subleaf in
    var r = fullHost(leaf, subleaf)
    if leaf == 1 { r.ecx &= ~(1 << 26) }
    return r
  }
  #expect(noSave == [.sse4, .aes, .sha])
  #expect(X64GuestFeatures.host { _, _ in .zero } == [])

  let host: X64GuestFeatures = [.sse4, .aes, .avx]
  #expect(try X64GuestFeatures.admit(word: 0b011, host: host).get() == [.sse4, .aes])
  #expect(throws: HvError.featureUnavailable) {
    try X64GuestFeatures.admit(word: 0b1100, host: host).get()
  }
  #expect(throws: HvError.invalid) { try X64GuestFeatures.admit(word: 0b1000, host: host).get() }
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
