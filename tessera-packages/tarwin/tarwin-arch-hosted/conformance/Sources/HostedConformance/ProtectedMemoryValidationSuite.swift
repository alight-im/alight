import TarwinArchHostedMachine
import TarwinArchHostedSecurity
import TarwinSecurity
import TarwinSecurityKernel

// Supplemental protected-memory evidence. Section 25.2 names both the
// primary read-only-pages/per-CPU-alias implementation and the keyed form;
// section 34.1 has no catalog row for that host port itself. The behavioral
// object under test is tarwin-security's production `KernelProtectedData`,
// never a test-side copy of the protected records.

private struct HostedProtectedMemoryObservation {
  var aliasKernelStores = false
  var aliasDirectStoreRefused = false
  var keyedKernelStores = false
  var keyedDirectStoreFaults = false
}

private func protectedMemoryIdentity() -> CodeSigningIdentity {
  CodeSigningIdentity(1, 2, 3, 4)
}

private func protectedMemoryLayout() -> ResourceRightsDirectoryLayout? {
  ResourceRightsDirectoryLayout(slotCount: 8, kindCount: 4, maximumRights: 0xff)
}

private func aliasProtectedMemorySequence(_ machine: HostedMachine) -> (kernel: Bool, direct: Bool)? {
  guard let layout = protectedMemoryLayout(),
    let data = HostedAliasProtectedData(
      machine: machine, imageCapacity: 4, processCapacity: 4, resources: layout)
  else { return nil }
  return machine.run(cpu: 0) {
    guard case .named(let image) = data.kernel.nameImage(
      source: .verifiedImage, identity: protectedMemoryIdentity(),
      canonicalByteCount: 0x4000, train: 26)
    else { return (false, false) }
    let directBefore = data.memory.storeWord(~0, at: 0)
    let marked = data.kernel.markExecutable(image) == .written
    let permits = data.kernel.permitsExecution(image, identity: protectedMemoryIdentity())
    let wrongIdentityRefused = !data.kernel.permitsExecution(
      image, identity: CodeSigningIdentity(2, 2, 3, 4))
    let unloaded = data.kernel.unload(image) == .written
    let gone = !data.kernel.permitsExecution(image, identity: protectedMemoryIdentity())
    return (
      marked && permits && wrongIdentityRefused && unloaded && gone
        && !machine.protectedAliasOpen && data.kernel.aliasLeftOpen == false,
      !directBefore && !machine.protectedAliasOpen
    )
  }
}

private func keyedProtectedMemorySequence(_ machine: HostedMachine) -> (kernel: Bool, direct: Bool)? {
  guard machine.installProtectionKeys(count: 8), let layout = protectedMemoryLayout(),
    let data = HostedKeyedProtectedData(
      machine: machine, key: 3, imageCapacity: 4, processCapacity: 4, resources: layout)
  else { return nil }
  return machine.run(cpu: 0) {
    guard data.closeKeyOnThisCPU(),
      case .named(let image) = data.kernel.nameImage(
        source: .verifiedImage, identity: protectedMemoryIdentity(),
        canonicalByteCount: 0x4000, train: 26)
    else { return (false, false) }
    let directBefore = data.memory.storeWord(~0, at: 0)
    let faultWasWrite = machine.takeProtectionKeyFault()?.write == true
    let marked = data.kernel.markExecutable(image) == .written
    let permits = data.kernel.permitsExecution(image, identity: protectedMemoryIdentity())
    let wrongIdentityRefused = !data.kernel.permitsExecution(
      image, identity: CodeSigningIdentity(2, 2, 3, 4))
    let unloaded = data.kernel.unload(image) == .written
    let gone = !data.kernel.permitsExecution(image, identity: protectedMemoryIdentity())
    return (
      marked && permits && wrongIdentityRefused && unloaded && gone
        && !data.key.writesOpen && data.kernel.aliasLeftOpen == false,
      !directBefore && faultWasWrite && !data.key.writesOpen
    )
  }
}

private func hostedProtectedMemorySequence(
  _ machine: HostedMachine
) -> HostedProtectedMemoryObservation? {
  guard let alias = aliasProtectedMemorySequence(machine),
    let keyed = keyedProtectedMemorySequence(machine)
  else { return nil }
  return HostedProtectedMemoryObservation(
    aliasKernelStores: alias.kernel, aliasDirectStoreRefused: alias.direct,
    keyedKernelStores: keyed.kernel, keyedDirectStoreFaults: keyed.direct)
}

func makeHostedProtectedMemoryCase() -> HostedCase {
  HostedCase(
    key: "hosted.security.protected-memory", suite: HostedSuiteName.security,
    title: "production protected data over hosted aliases and protection keys",
    cpuCount: 1
  ) { context in
    guard let observed = hostedProtectedMemorySequence(context.machine) else {
      return .notVerified("the hosted protected-memory compositions could not be constructed")
    }
    let verdict = { $0 ? "completed-passed" : "completed-failed" }
    let rows = [
      "protected-memory\talias-production-kernel-stores\t" + verdict(observed.aliasKernelStores),
      "protected-memory\talias-direct-store-refusal\t" + verdict(observed.aliasDirectStoreRefused),
      "protected-memory\tkeyed-production-kernel-stores\t" + verdict(observed.keyedKernelStores),
      "protected-memory\tkeyed-direct-store-fault\t" + verdict(observed.keyedDirectStoreFaults),
    ]
    let holds = observed.aliasKernelStores && observed.aliasDirectStoreRefused
      && observed.keyedKernelStores && observed.keyedDirectStoreFaults
    let row = "security-behavior\tprotected-memory-production-chain\t" + verdict(holds)
    return holds
      ? .passed(
        "production protected data stores ran only through the hosted alias and key gates",
        rows: rows + [row])
      : .failed(
        "the hosted protected-memory boundary admitted or rejected the wrong store",
        rows: rows + [row])
  }
}
