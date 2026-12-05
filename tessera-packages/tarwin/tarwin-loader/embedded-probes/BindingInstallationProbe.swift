// Concrete uses of the complete generic binding-installation compositions,
// compiled only by `check-loader-core-embedded.sh`. Embedded Swift checks a
// generic body for allocation only where it is specialized; without these
// probes the gate would not prove the plain and AArch64 install/in-place
// compositions allocation-free.

struct BindingInstallationProbeFeatureProvider: CPUFeatureByteProvider {
  mutating func value(forFeature name: UnsafeRawBufferPointer) -> UInt8? {
    name.isEmpty ? nil : 0
  }
}

struct BindingInstallationProbeSigner: StoragePointerSigner {
  mutating func sign(target: UInt64, modifier: UInt64) -> UInt64? {
    target ^ modifier
  }
}

struct BindingInstallationProbeInput {
  var image: InspectedImage
  var directory: LoaderDirectory
  var placement: ImagePlacementReservation
  var tls: ImageTLSReservation
  var file: UnsafeRawPointer?
  var fileCount: Int
  var section: UnsafeRawPointer?
  var sectionCount: Int
  var memory: UnsafeMutableRawPointer?
  var memoryCount: Int
  var machine: UInt16
  var imageRole: ImageLoadRole
  var importAddresses: UnsafePointer<UInt64>?
  var importAddressCount: Int
  var plainRuntimeBindings: UnsafePointer<ResolvedRuntimeBinding>?
  var plainRuntimeBindingCount: Int
  var armRuntimeBindings: UnsafePointer<ResolvedArmRuntimeBinding>?
  var armRuntimeBindingCount: Int
  var trustedFeatures: UnsafeRawPointer?
  var trustedFeatureCount: Int
  var initializerContext: ImageInitializerContext
  var dispatchScratch: UnsafeMutableRawPointer?
  var dispatchScratchCount: Int
  var featureScratch: UnsafeMutableRawPointer?
  var featureScratchCount: Int
  var exceptionScratch: UnsafeMutableRawPointer?
  var exceptionScratchCount: Int
  var rollback: UnsafeMutableRawPointer?
  var rollbackCount: Int
  var sharingPlan: UnsafeMutablePointer<UInt8>?
  var sharingPlanCount: Int
  var relroPlan: UnsafeMutablePointer<UInt8>?
  var relroPlanCount: Int
  var coverage: UnsafeMutablePointer<UInt16>?
  var coverageCount: Int
  var protectionOutput: UnsafeMutablePointer<UInt8>?
  var protectionOutputCount: Int
}

private func probeProtectionBuffers(
  _ input: UnsafeMutablePointer<BindingInstallationProbeInput>
) -> ImageProtectionPlanBuffers {
  ImageProtectionPlanBuffers(
    sharingPlan: UnsafeMutableBufferPointer(
      start: input.pointee.sharingPlan, count: input.pointee.sharingPlanCount),
    relroPlan: UnsafeMutableBufferPointer(
      start: input.pointee.relroPlan, count: input.pointee.relroPlanCount),
    coverage: UnsafeMutableBufferPointer(
      start: input.pointee.coverage, count: input.pointee.coverageCount),
    output: UnsafeMutableBufferPointer(
      start: input.pointee.protectionOutput, count: input.pointee.protectionOutputCount))
}

@_cdecl("tarwin_loader_probe_plain_binding_installation")
func plainBindingInstallationProbe(_ rawInput: UnsafeMutableRawPointer) -> Int {
  let input = rawInput.assumingMemoryBound(to: BindingInstallationProbeInput.self)
  var provider = BindingInstallationProbeFeatureProvider()
  let file = UnsafeRawBufferPointer(start: input.pointee.file, count: input.pointee.fileCount)
  let section = UnsafeRawBufferPointer(start: input.pointee.section, count: input.pointee.sectionCount)
  let memory = UnsafeMutableRawBufferPointer(
    start: input.pointee.memory, count: input.pointee.memoryCount)
  let imports = UnsafeBufferPointer(
    start: input.pointee.importAddresses, count: input.pointee.importAddressCount)
  let runtime = UnsafeBufferPointer(
    start: input.pointee.plainRuntimeBindings, count: input.pointee.plainRuntimeBindingCount)
  let features = UnsafeRawBufferPointer(
    start: input.pointee.trustedFeatures, count: input.pointee.trustedFeatureCount)
  let dispatchScratch = UnsafeMutableRawBufferPointer(
    start: input.pointee.dispatchScratch, count: input.pointee.dispatchScratchCount)
  let featureScratch = UnsafeMutableRawBufferPointer(
    start: input.pointee.featureScratch, count: input.pointee.featureScratchCount)
  let exceptionScratch = UnsafeMutableRawBufferPointer(
    start: input.pointee.exceptionScratch, count: input.pointee.exceptionScratchCount)
  let rollback = UnsafeMutableRawBufferPointer(
    start: input.pointee.rollback, count: input.pointee.rollbackCount)
  let protection = probeProtectionBuffers(input)
  var completed = 0
  if installPlainImageWithBindings(
    input.pointee.image, directory: input.pointee.directory,
    file: file, section: section, memory: memory,
    placement: input.pointee.placement, machine: input.pointee.machine,
    imageRole: input.pointee.imageRole,
    importAddresses: imports, runtimeBindings: runtime,
    trustedFeatures: features, tls: input.pointee.tls,
    initializerContext: input.pointee.initializerContext,
    dispatchScratch: dispatchScratch, featureScratch: featureScratch,
    exceptionScratch: exceptionScratch, rollback: rollback,
    protection: protection, provider: &provider) != nil
  {
    completed += 1
  }
  if bindPlainImageInPlace(
    input.pointee.image, directory: input.pointee.directory,
    file: file, section: section, memory: memory,
    placement: input.pointee.placement, machine: input.pointee.machine,
    imageRole: input.pointee.imageRole,
    importAddresses: imports, runtimeBindings: runtime,
    trustedFeatures: features, tls: input.pointee.tls,
    initializerContext: input.pointee.initializerContext,
    dispatchScratch: dispatchScratch, featureScratch: featureScratch,
    exceptionScratch: exceptionScratch, rollback: rollback,
    protection: protection, provider: &provider) != nil
  {
    completed += 1
  }
  return completed
}

@_cdecl("tarwin_loader_probe_arm_binding_installation")
func armBindingInstallationProbe(_ rawInput: UnsafeMutableRawPointer) -> Int {
  let input = rawInput.assumingMemoryBound(to: BindingInstallationProbeInput.self)
  var signer = BindingInstallationProbeSigner()
  var provider = BindingInstallationProbeFeatureProvider()
  let file = UnsafeRawBufferPointer(start: input.pointee.file, count: input.pointee.fileCount)
  let section = UnsafeRawBufferPointer(start: input.pointee.section, count: input.pointee.sectionCount)
  let memory = UnsafeMutableRawBufferPointer(
    start: input.pointee.memory, count: input.pointee.memoryCount)
  let imports = UnsafeBufferPointer(
    start: input.pointee.importAddresses, count: input.pointee.importAddressCount)
  let runtime = UnsafeBufferPointer(
    start: input.pointee.armRuntimeBindings, count: input.pointee.armRuntimeBindingCount)
  let features = UnsafeRawBufferPointer(
    start: input.pointee.trustedFeatures, count: input.pointee.trustedFeatureCount)
  let dispatchScratch = UnsafeMutableRawBufferPointer(
    start: input.pointee.dispatchScratch, count: input.pointee.dispatchScratchCount)
  let exceptionScratch = UnsafeMutableRawBufferPointer(
    start: input.pointee.exceptionScratch, count: input.pointee.exceptionScratchCount)
  let rollback = UnsafeMutableRawBufferPointer(
    start: input.pointee.rollback, count: input.pointee.rollbackCount)
  let protection = probeProtectionBuffers(input)
  var completed = 0
  let installed = unsafe installArmImageWithBindings(
    input.pointee.image, directory: input.pointee.directory,
    file: file, section: section, memory: memory,
    placement: input.pointee.placement, imageRole: input.pointee.imageRole,
    importAddresses: imports, runtimeBindings: runtime,
    trustedFeatures: features, tls: input.pointee.tls,
    initializerContext: input.pointee.initializerContext,
    scratch: dispatchScratch, exceptionScratch: exceptionScratch,
    rollback: rollback, protection: protection,
    signer: &signer, provider: &provider)
  if installed != nil { completed += 1 }
  let bound = unsafe bindArmImageInPlace(
    input.pointee.image, directory: input.pointee.directory,
    file: file, section: section, memory: memory,
    placement: input.pointee.placement, imageRole: input.pointee.imageRole,
    importAddresses: imports, runtimeBindings: runtime,
    trustedFeatures: features, tls: input.pointee.tls,
    initializerContext: input.pointee.initializerContext,
    scratch: dispatchScratch, exceptionScratch: exceptionScratch,
    rollback: rollback, protection: protection,
    signer: &signer, provider: &provider)
  if bound != nil { completed += 1 }
  return completed
}
