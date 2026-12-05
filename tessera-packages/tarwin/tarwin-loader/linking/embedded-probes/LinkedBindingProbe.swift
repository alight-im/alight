// Concrete uses of the validated-linkage generic binding wrappers, compiled
// only by `linking/check-embedded.sh`. Embedded Swift checks a generic body
// for allocation only where it is specialized; without these probes the gate
// would not prove the plain and AArch64 validated install/in-place wrappers
// allocation-free. The probes are part of no product.

import TarwinLoader

struct LinkedBindingProbeFeatureProvider: CPUFeatureByteProvider {
  mutating func value(forFeature name: UnsafeRawBufferPointer) -> UInt8? {
    name.isEmpty ? nil : 0
  }
}

struct LinkedBindingProbeSigner: StoragePointerSigner {
  mutating func sign(target: UInt64, modifier: UInt64) -> UInt64? {
    target ^ modifier
  }
}

struct LinkedBindingProbeInput {
  var image: InspectedImage
  var directory: LoaderDirectory
  var machine: UInt16
  var reservationBytes: UInt64
  var placement: ImagePlacementReservation
  var tls: ImageTLSReservation
  var imageRole: ImageLoadRole
  var initializerContext: ImageInitializerContext
  var file: UnsafeRawPointer?
  var fileCount: Int
  var section: UnsafeRawPointer?
  var sectionCount: Int
  var memory: UnsafeMutableRawPointer?
  var memoryCount: Int
  var importAddresses: UnsafePointer<UInt64>?
  var importAddressCount: Int
  var plainRuntimeBindings: UnsafePointer<ResolvedRuntimeBinding>?
  var plainRuntimeBindingCount: Int
  var armRuntimeBindings: UnsafePointer<ResolvedArmRuntimeBinding>?
  var armRuntimeBindingCount: Int
  var trustedFeatures: UnsafeRawPointer?
  var trustedFeatureCount: Int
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

private func linkedProbeProtectionBuffers(
  _ input: UnsafeMutablePointer<LinkedBindingProbeInput>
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

private func linkedProbeValidated(
  _ input: UnsafeMutablePointer<LinkedBindingProbeInput>
) -> LinkValidatedImage {
  LinkValidatedImage(
    image: input.pointee.image,
    file: UnsafeRawBufferPointer(start: input.pointee.file, count: input.pointee.fileCount),
    directory: input.pointee.directory,
    section: UnsafeRawBufferPointer(start: input.pointee.section, count: input.pointee.sectionCount),
    machine: input.pointee.machine,
    reservationBytes: input.pointee.reservationBytes)
}

@_cdecl("tarwin_linking_probe_plain_validated_binding")
func plainValidatedBindingProbe(_ rawInput: UnsafeMutableRawPointer) -> Int {
  let input = rawInput.assumingMemoryBound(to: LinkedBindingProbeInput.self)
  var provider = LinkedBindingProbeFeatureProvider()
  let validated = linkedProbeValidated(input)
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
  let protection = linkedProbeProtectionBuffers(input)
  var completed = 0
  if installPlainLinkedImageWithBindings(
    validated,
    memory: memory, placement: input.pointee.placement, imageRole: input.pointee.imageRole,
    importAddresses: imports, runtimeBindings: runtime,
    trustedFeatures: features, tls: input.pointee.tls,
    initializerContext: input.pointee.initializerContext,
    dispatchScratch: dispatchScratch, featureScratch: featureScratch,
    exceptionScratch: exceptionScratch, rollback: rollback,
    protection: protection, provider: &provider) != nil
  {
    completed += 1
  }
  if bindPlainLinkedImageInPlace(
    validated,
    memory: memory, placement: input.pointee.placement, imageRole: input.pointee.imageRole,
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

@_cdecl("tarwin_linking_probe_arm_validated_binding")
func armValidatedBindingProbe(_ rawInput: UnsafeMutableRawPointer) -> Int {
  let input = rawInput.assumingMemoryBound(to: LinkedBindingProbeInput.self)
  var signer = LinkedBindingProbeSigner()
  var provider = LinkedBindingProbeFeatureProvider()
  let validated = linkedProbeValidated(input)
  let memory = UnsafeMutableRawBufferPointer(
    start: input.pointee.memory, count: input.pointee.memoryCount)
  let imports = UnsafeBufferPointer(
    start: input.pointee.importAddresses, count: input.pointee.importAddressCount)
  let runtime = UnsafeBufferPointer(
    start: input.pointee.armRuntimeBindings, count: input.pointee.armRuntimeBindingCount)
  let features = UnsafeRawBufferPointer(
    start: input.pointee.trustedFeatures, count: input.pointee.trustedFeatureCount)
  let scratch = UnsafeMutableRawBufferPointer(
    start: input.pointee.dispatchScratch, count: input.pointee.dispatchScratchCount)
  let exceptionScratch = UnsafeMutableRawBufferPointer(
    start: input.pointee.exceptionScratch, count: input.pointee.exceptionScratchCount)
  let rollback = UnsafeMutableRawBufferPointer(
    start: input.pointee.rollback, count: input.pointee.rollbackCount)
  let protection = linkedProbeProtectionBuffers(input)
  var completed = 0
  let installed = unsafe installArmLinkedImageWithBindings(
    validated,
    memory: memory, placement: input.pointee.placement, imageRole: input.pointee.imageRole,
    importAddresses: imports, runtimeBindings: runtime,
    trustedFeatures: features, tls: input.pointee.tls,
    initializerContext: input.pointee.initializerContext,
    scratch: scratch, exceptionScratch: exceptionScratch,
    rollback: rollback, protection: protection,
    signer: &signer, provider: &provider)
  if installed != nil { completed += 1 }
  let bound = unsafe bindArmLinkedImageInPlace(
    validated,
    memory: memory, placement: input.pointee.placement, imageRole: input.pointee.imageRole,
    importAddresses: imports, runtimeBindings: runtime,
    trustedFeatures: features, tls: input.pointee.tls,
    initializerContext: input.pointee.initializerContext,
    scratch: scratch, exceptionScratch: exceptionScratch,
    rollback: rollback, protection: protection,
    signer: &signer, provider: &provider)
  if bound != nil { completed += 1 }
  return completed
}
