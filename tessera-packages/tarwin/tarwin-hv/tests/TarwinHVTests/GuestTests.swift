import TarwinHVNested
import Testing

@testable import TarwinHV

@Test
func noVmOrDeviceWithWeakerIsolation() {
  let host = GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: true, confidential: true, attestation: true, nestedConfidential: false, addressBits: 48,
    cpuFeatures: 3)
  #expect(admitGuest(host, 48, 3, false, true, true, false, 63) == HvError.ok)
  #expect(admitGuest(host, 48, 3, true, true, true, false, 0) == HvError.featureUnavailable)
  #expect(admitGuest(host, 48, 4, false, false, true, false, 0) == HvError.featureUnavailable)
  #expect(admitGuest(host, 48, 0, false, false, false, false, 0) == HvError.accessDenied)
  #expect(admitGuest(host, 48, 0, false, false, false, true, 64) == HvError.limit)
  // Widths outside the architecture-independent stage-two contract are
  // malformed input before host width or feature evidence is consulted.
  #expect(admitGuest(host, 31, 0, false, false, true, false, 0) == HvError.invalid)
  #expect(admitGuest(host, 53, 0, false, false, true, false, 0) == HvError.invalid)
  #expect(!validGuestAddressBits(31) && validGuestAddressBits(32)
    && validGuestAddressBits(52) && !validGuestAddressBits(53))
  #expect(admitAssignment(false, true, true, false, true) == HvError.featureUnavailable)
}

@Test
func guestRangesCannotOverflowOrExceedTheMemoryGrant() {
  #expect(validMapping(16384, 0, 16384, 32768, 16384, 16384, 3, 3))
  #expect(!validMapping(16384, 0, 16384, 32768, 16384, 16384, 7, 3))
  #expect(!validGuestRange(0xffff_ffff_ffff_f000, 8192, 0xffff_ffff_ffff_ffff, 4096))
  #expect(!validGuestRange(4096, 4096, 16384, 16384))
  #expect(!overlapsGuest(0, 4096, 4096, 4096))
  #expect(overlapsGuest(8192, 8192, 4096, 8192))
  #expect(dirtyWord(64, 62, 5) == 7)
  #expect(dirtyWord(0xffff_ffff_ffff_ffff, 0xffff_ffff_ffff_ffff, 1) == 1)
}

@Test
func canceledRunAndLocalInterruptPriority() {
  var state = VirtualCpuState(creator: 11)
  #expect(state.begin(12) == RunAction.deny)
  #expect(state.begin(11) == RunAction.enter)
  #expect(state.requestExit() == true)
  #expect(state.finish(.wait) == GuestExit.canceled)
  #expect(state.requestExit() == false)
  #expect(state.begin(11) == RunAction.cancel)
  var apic = LocalApic(tpr: 32)
  #expect(apic.raise(256) == false)
  #expect(apic.raise(34) == true)
  #expect(apic.acknowledge() == 0)
  apic.tpr = 0
  #expect(apic.acknowledge() == 34)
  #expect(apic.raise(39) == true)
  #expect(apic.raise(225) == true)
  #expect(apic.acknowledge() == 225)
  #expect(apic.endOfInterrupt() == 225)
  #expect(apic.acknowledge() == 0)
  #expect(apic.endOfInterrupt() == 34)
  #expect(apic.acknowledge() == 39)
}

@Test
func virtualMachineConfigurationPairsOnlyArchitecturalInterruptControllers() {
  #expect(
    VirtualMachineConfiguration(
      architecture: .aarch64, interruptController: .vGicv3Its, addressBits: 36,
      cpuFeatures: 0, nested: false, confidential: false) != nil)
  #expect(
    VirtualMachineConfiguration(
      architecture: .x64, interruptController: .localApic, addressBits: 48,
      cpuFeatures: 0, nested: false, confidential: false) != nil)
  #expect(
    VirtualMachineConfiguration(
      architecture: .rv64, interruptController: .aiaImsic, addressBits: 50,
      cpuFeatures: 0, nested: false, confidential: false) != nil)
  for bits: UInt64 in [0, 1, 31, 53, 64, .max] {
    #expect(
      VirtualMachineConfiguration(
        architecture: .x64, interruptController: .localApic, addressBits: bits,
        cpuFeatures: 0, nested: false, confidential: false) == nil)
  }
  #expect(
    VirtualMachineConfiguration(
      architecture: .aarch64, interruptController: .localApic, addressBits: 36,
      cpuFeatures: 0, nested: false, confidential: false) == nil)
  #expect(
    VirtualMachineConfiguration(
      architecture: .x64, interruptController: .aiaImsic, addressBits: 48,
      cpuFeatures: 0, nested: false, confidential: false) == nil)
  #expect(
    VirtualMachineConfiguration(
      architecture: .rv64, interruptController: .vGicv3Its, addressBits: 50,
      cpuFeatures: 0, nested: false, confidential: false) == nil)
}

@Test
func vcpuAdmissionReachesThePerMachineLimitWhateverTheHostHas() {
  // Every index and population below the section 32 bound is admitted;
  // there is no smaller bound a host's processor count could set.
  for count in UInt64(0)..<512 {
    #expect(admitVcpu(count, false, count) == HvError.ok)
  }
  #expect(admitVcpu(512, false, 511) == HvError.limit)
  #expect(admitVcpu(0, false, 512) == HvError.limit)
  #expect(admitVcpu(2, true, 2) == HvError.busy)
}

@Test
func configurationAdmissionUsesValidatedShapeAndHostFacts() {
  let host = GuestCapabilities(
    stageTwo: true, interruptController: true, architecturalTimer: true,
    nested: false, confidential: false, attestation: false, nestedConfidential: false,
    addressBits: 40, cpuFeatures: 7)
  guard let configuration = VirtualMachineConfiguration(
    architecture: .aarch64, interruptController: .vGicv3Its, addressBits: 40,
    cpuFeatures: 3, nested: false, confidential: false)
  else {
    Issue.record("valid configuration rejected")
    return
  }
  #expect(admitGuest(host, configuration, true, false, 0) == HvError.ok)
  #expect(admitGuest(host, configuration, false, false, 0) == HvError.accessDenied)
  guard let tooWide = VirtualMachineConfiguration(
    architecture: .aarch64, interruptController: .vGicv3Its, addressBits: 41,
    cpuFeatures: 3, nested: false, confidential: false)
  else {
    Issue.record("41-bit configuration rejected")
    return
  }
  #expect(admitGuest(host, tooWide, true, false, 0) == HvError.featureUnavailable)
}

@Test
func nestedConfigurationAdmissionRequiresTheMatchingControlArchitecture() {
  func host(_ architecture: NestedArchitecture?) -> GuestCapabilities {
    GuestCapabilities(
      stageTwo: true, interruptController: true, architecturalTimer: true,
      nested: true, confidential: false, attestation: false, nestedConfidential: false,
      addressBits: 48, cpuFeatures: 0, nestedArchitecture: architecture)
  }
  guard let x64 = VirtualMachineConfiguration(
    architecture: .x64, interruptController: .localApic, addressBits: 48,
    cpuFeatures: 0, nested: true, confidential: false),
    let aarch64 = VirtualMachineConfiguration(
      architecture: .aarch64, interruptController: .vGicv3Its, addressBits: 48,
      cpuFeatures: 0, nested: true, confidential: false)
  else {
    Issue.record("valid nested configurations refused")
    return
  }

  #expect(admitGuest(host(.x64VMX), x64, true, true, 0) == .ok)
  #expect(admitGuest(host(.x64SVM), x64, true, true, 0) == .ok)
  #expect(admitGuest(host(nil), x64, true, true, 0) == .featureUnavailable)
  #expect(admitGuest(host(.x64VMX), aarch64, true, true, 0) == .featureUnavailable)
}
