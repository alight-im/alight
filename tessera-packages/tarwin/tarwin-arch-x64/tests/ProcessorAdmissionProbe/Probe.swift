// Live x64 processor admission on QEMU (Tarwin section 5.1).
//
// Both the aarch64 and rv64 architecture packages execute their production
// admission decoders over evidence captured live on the boot processor; the
// x64 port had host-modeled tests only.  This probe closes that parity gap.
// Everything it measures is production code running on the real machine:
//
// 1. the package's privileged CPUID reader (`x64ReadCPUID`) captures the
//    fixed discovery snapshot on the executing CPU.  Every row for a leaf
//    the CPU-reported maximum covers is compared word for word against the
//    harness's own independently written CPUID reader, and every row for a
//    leaf outside the maximum must be exactly zero, because the production
//    decoder reads those rows as evidence;
// 2. the production admission decoder (`X64TargetFeatures`) decodes the
//    live snapshot.  Every decoded field is compared against an independent
//    model written here directly from the architectural bit definitions,
//    with the maximum-leaf gating the architecture requires;
// 3. where the CPU enumerates VMX, the four capability MSRs are read with
//    the production `x64MSR` and the harness's own independent MSR reader
//    and must agree exactly; the production virtualization evidence
//    (`X64HypervisorEvidence`) is compared against the independent model;
// 4. the production machine-wide accumulators fold live evidence:
//    `X64ProcessorSetFeatures` proves empty, repeated, deficient and
//    intersecting baseline evidence exactly, while
//    `X64OptionalMachineFeatureSet` publishes exactly the optional evidence
//    the direct live CPUID reader proves on the executing CPU;
// 5. the production identity reader (`x64ReadProcessorIdentity`) agrees
//    with an independent decode of the same leaves;
// 6. fail-closed behavior: truncated evidence, a maximum leaf below the
//    mandatory floor, and tampered mandatory bits are refused or decode as
//    incomplete exactly, never admitted.
//
// The live machine's own admission verdict is informational: an emulated
// processor without virtualization evidence is a correct incomplete
// closure, not a probe failure, and the probe says which it saw.
//
// A nonzero result of `probe_main`, or the argument of `probe_fail`, is a
// failure number, printed by Boot.S as two letters ('a' is 0): the high and
// low four bits of the number.
import TarwinArchX64

@_extern(c, "probe_fail") func reportFailure(_ code: UInt64)
func fail(_ code: UInt64) -> Never {
  reportFailure(code)
  while true {}
}
@_extern(c, "probe_cpuid_independent") func independentCPUID(
  _ leaf: UInt64, _ subleaf: UInt64, _ out: UInt64)
@_extern(c, "probe_rdmsr_independent") func independentRDMSR(_ number: UInt64) -> UInt64
@_extern(c, "probe_note_complete") func noteComplete()
@_extern(c, "probe_note_incomplete") func noteIncomplete()
@_extern(c, "probe_note_vmx") func noteVMX()
@_extern(c, "probe_note_svm") func noteSVM()
@_extern(c, "probe_note_no_hypervisor") func noteNoHypervisor()

let msrVMXPinBased: UInt32 = 0x481
let msrVMXPrimary: UInt32 = 0x482
let msrVMXSecondary: UInt32 = 0x48b
let msrVMXEPTVPID: UInt32 = 0x48c

/// One group of the capture: the leaf, the row index its eax word starts
/// at and whether the leaf is in the extended range.  Rows zero and four
/// (the two maximum leaves themselves) are always read.
struct CaptureGroup {
  let leaf: UInt32
  let firstWord: Int
  let extended: Bool
}

// Invariant: `rows` is one InlineArray of 36 UInt32 words bound to UInt32
// for its whole lifetime; `x64ReadCPUID` writes exactly four words at a
// four-aligned slice start, and every slice handed to it begins at a
// multiple of four words inside the array.
func captureRow(
  _ group: CaptureGroup, _ maxStandard: UInt32, _ maxExtended: UInt32,
  into rows: UnsafeMutableBufferPointer<UInt32>
) {
  let covered = group.extended ? maxExtended >= group.leaf : maxStandard >= group.leaf
  guard covered else { return }
  var word = InlineArray<4, UInt32>(repeating: 0)
  _ = withUnsafeMutableBytes(of: &word) { raw in
    let slice = unsafe raw.bindMemory(to: UInt32.self)
    guard unsafe x64ReadCPUID(leaf: group.leaf, subleaf: 0, into: slice) else { return false }
    for i in 0..<4 {
      unsafe rows[group.firstWord + i] = slice[i]
    }
    return true
  }
}

// Invariant: same storage rules as `captureRow`; the independent reader is
// harness assembly that writes exactly the four words of its slice.
func independentRow(
  _ leaf: UInt32, into out: UnsafeMutableBufferPointer<UInt32>
) {
  guard let base = out.baseAddress else { return }
  independentCPUID(UInt64(leaf), 0, UInt64(UInt(bitPattern: base)))
}

/// Independently capture one CPUID row at a four-word-aligned position in
/// one contiguous InlineArray. Rows the caller does not capture remain zero,
/// matching the production optional-evidence decoder's absent-leaf contract.
func independentRowAt(
  _ leaf: UInt32, _ subleaf: UInt32, firstWord: Int,
  into words: UnsafeMutableBufferPointer<UInt32>
) {
  guard let base = words.baseAddress else { return }
  independentCPUID(
    UInt64(leaf), UInt64(subleaf), UInt64(UInt(bitPattern: base + firstWord)))
}

/// The probe installs no interrupt descriptor table entries and takes no
/// exceptions on its measured path; these composition entry points exist
/// only because the entry assembly names them.  Control reaching either is
/// a probe failure.
@_cdecl("tarwin_x64_exception_dispatch")
func dispatch(_ frame: UInt64, _ vector: UInt64) { fail(0x60) }

@_cdecl("tarwin_x64_thread_work")
func threadWork(_ frame: UInt64, _ vector: UInt64) { fail(0x61) }

@_cdecl("probe_main")
func main() -> UInt64 {
  // Capture the live snapshot with the production privileged reader.  Rows
  // 0...31 are the eight mandatory groups in the fixed snapshot order; rows
  // 32...35 hold leaf 0x80000008, which the extended snapshot carries as
  // its words 36...39.
  var rows = InlineArray<36, UInt32>(repeating: 0)
  var snapshot = InlineArray<40, UInt64>(repeating: 0)
  // The eight mandatory snapshot groups in the fixed snapshot order.
  let captureGroups: InlineArray<8, CaptureGroup> = [
    CaptureGroup(leaf: 0, firstWord: 0, extended: false),
    CaptureGroup(leaf: 0x8000_0000, firstWord: 4, extended: true),
    CaptureGroup(leaf: 1, firstWord: 8, extended: false),
    CaptureGroup(leaf: 7, firstWord: 12, extended: false),
    CaptureGroup(leaf: 0x8000_0001, firstWord: 16, extended: true),
    CaptureGroup(leaf: 0x8000_0007, firstWord: 20, extended: true),
    CaptureGroup(leaf: 0xd, firstWord: 24, extended: false),
    CaptureGroup(leaf: 0x8000_000a, firstWord: 28, extended: true),
  ]
  let vmxMSRValues: InlineArray<4, UInt64> = withUnsafeMutableBytes(of: &rows) { rowsRaw in
    let rowWords = unsafe rowsRaw.bindMemory(to: UInt32.self)
    // The two maximum leaves are always implemented; everything else is
    // gated on them so an out-of-range row never manufactures evidence.
    var maximums = InlineArray<8, UInt32>(repeating: 0)
    let ok: Bool = withUnsafeMutableBytes(of: &maximums) { maxRaw in
      let maxWords = unsafe maxRaw.bindMemory(to: UInt32.self)
      guard unsafe x64ReadCPUID(leaf: 0, subleaf: 0, into: maxWords) else { return false }
      let maxStandard = unsafe maxWords[0]
      guard unsafe x64ReadCPUID(leaf: 0x8000_0000, subleaf: 0, into: maxWords) else { return false }
      let maxExtended = unsafe maxWords[0]
      for i in 0..<8 {
        let group = captureGroups[i]
        // The maximum rows themselves are read unconditionally above; the
        // gating a second time through the production reader is the exact
        // capture contract, so copy them through the same path.
        captureRow(group, maxStandard, maxExtended, into: rowWords)
      }
      // Leaf 0x80000008, the extended snapshot's address-size/IBPB row.
      captureRow(
        CaptureGroup(leaf: 0x8000_0008, firstWord: 32, extended: true),
        maxStandard, maxExtended, into: rowWords)
      return true
    }
    guard ok else { fail(0x01) }

    // Cross-check every covered row against the harness's own independent
    // CPUID reader, and require rows outside the CPU-reported maximum to be
    // exactly zero in the production capture.
    var witness = InlineArray<4, UInt32>(repeating: 0)
    var failure: UInt64 = 0
    withUnsafeMutableBytes(of: &witness) { witnessRaw in
      let witnessWords = unsafe witnessRaw.bindMemory(to: UInt32.self)
      let maxStandard = unsafe rowWords[0]
      let maxExtended = unsafe rowWords[4]
      for i in 0..<8 {
        let group = captureGroups[i]
        let covered = group.extended ? maxExtended >= group.leaf : maxStandard >= group.leaf
        if covered {
          independentRow(group.leaf, into: witnessWords)
          for w in 0..<4 {
            if unsafe rowWords[group.firstWord + w] != witnessWords[w] {
              failure = 0x02
            }
          }
        } else {
          for w in 0..<4 {
            if unsafe rowWords[group.firstWord + w] != 0 { failure = 0x03 }
          }
        }
      }
      let haveAddressRow = maxExtended >= 0x8000_0008
      if haveAddressRow {
        independentRow(0x8000_0008, into: witnessWords)
        for w in 0..<4 {
          if unsafe rowWords[32 + w] != witnessWords[w] { failure = 0x04 }
        }
      } else {
        for w in 0..<4 {
          if unsafe rowWords[32 + w] != 0 { failure = 0x05 }
        }
      }
    }
    if failure != 0 { fail(failure) }

    // VMX capability MSRs through the production MSR reader, cross-checked
    // against the independent reader.  The MSRs are architectural wherever
    // the CPUID bit enumerates VMX and are never touched otherwise.
    var msrs = InlineArray<4, UInt64>(repeating: 0)
    let vmxEnumerated = unsafe rowWords[10] & (UInt32(1) << 5) != 0
    if vmxEnumerated {
      let numbers: InlineArray<4, UInt32> = [msrVMXPinBased, msrVMXPrimary, msrVMXSecondary, msrVMXEPTVPID]
      for i in 0..<4 {
        let production = x64MSR(numbers[i])
        let witnessValue = independentRDMSR(UInt64(numbers[i]))
        if production != witnessValue { fail(UInt64(0x06 + i)) }
        msrs[i] = production
      }
    }

    return msrs
  }

  // Assemble the fixed snapshot words: zero-extended rows in order, the
  // two stage-0 VMX capability words, and the extended address-size row at
  // words 36...39.  Both arrays are fixed inline storage, so the copy is
  // direct element access rather than aliased memory binding.
  let vmxEnumerated = rows[10] & (UInt32(1) << 5) != 0
  for w in 0..<32 {
    snapshot[w] = UInt64(rows[w])
  }
  snapshot[32] = vmxEnumerated ? vmxMSRValues[0] : 0
  snapshot[33] = vmxEnumerated ? vmxMSRValues[2] : 0
  snapshot[34] = 0
  snapshot[35] = 0
  for w in 0..<4 {
    snapshot[36 + w] = UInt64(rows[32 + w])
  }

  // Decode with the production admission decoder and compare every field
  // against the independent architectural model.  All snapshot reads happen
  // inside one bounded buffer scope: nothing captures the snapshot storage.
  return withUnsafeBytes(of: &snapshot) { snapRaw -> UInt64 in
  let snapWords = unsafe snapRaw.bindMemory(to: UInt64.self)
  guard let target = unsafe X64TargetFeatures(snapWords) else { fail(0x10) }

  func word(_ index: Int) -> UInt64 { unsafe snapWords[index] }
  let standardMaximum = word(0)
  let extendedMaximum = word(4)
  let haveLeaf7 = standardMaximum >= 7
  let haveLeafD = standardMaximum >= 0xd
  let haveExtended1 = extendedMaximum >= 0x8000_0001
  let haveExtended7 = extendedMaximum >= 0x8000_0007
  let haveExtendedA = extendedMaximum >= 0x8000_000a
  func modelHas(_ index: Int, _ mask: UInt64) -> Bool { word(index) & mask == mask }

  let mShadowStack = haveLeaf7 && modelHas(14, 1 << 7)
  let mIBT = haveLeaf7 && modelHas(15, 1 << 20)
  let mVPCLMUL = haveLeaf7 && modelHas(14, 1 << 10)
  let mSMEP = haveLeaf7 && modelHas(13, 1 << 7)
  let mSMAP = haveLeaf7 && modelHas(13, 1 << 20)
  let mUMIP = haveLeaf7 && modelHas(14, 1 << 2)
  let mVMX = standardMaximum >= 1 && modelHas(10, 1 << 5)
  let mSVM = haveExtended1 && modelHas(18, 1 << 2)
  let mInvariantTSC = haveExtended7 && modelHas(23, 1 << 8)
  let mDeadline = standardMaximum >= 1 && modelHas(10, 1 << 24)
  let mX2APICTSC = standardMaximum >= 1 && modelHas(10, 1 << 21)
    && modelHas(11, (1 << 4) | (1 << 5) | (1 << 9))
  let mIBPB = (haveLeaf7 && modelHas(15, 1 << 26))
    || (extendedMaximum >= 0x8000_0008 && word(37) & (UInt64(1) << 12) != 0)
  let mPKS = haveLeaf7 && modelHas(14, UInt64(1) << 31)
  let mLA57 = haveLeaf7 && modelHas(14, UInt64(1) << 16)
  let mBaseline = standardMaximum >= 1 && haveLeaf7 && haveLeafD && haveExtended1
    && modelHas(10, 0x76d8_3203) && modelHas(13, 0x0004_0328)
    && modelHas(14, 1 << 9)
    && mVPCLMUL && mShadowStack && mIBT && mSMEP && mSMAP && mUMIP
    && modelHas(18, 0x21) && modelHas(24, 7)

  if target.shadowStack != mShadowStack { fail(0x11) }
  if target.indirectBranchTracking != mIBT { fail(0x12) }
  if target.vectorCarrylessMultiply != mVPCLMUL { fail(0x13) }
  if target.smep != mSMEP { fail(0x14) }
  if target.smap != mSMAP { fail(0x15) }
  if target.umip != mUMIP { fail(0x16) }
  if target.vmx != mVMX { fail(0x17) }
  if target.svm != mSVM { fail(0x18) }
  if target.invariantCounter != mInvariantTSC { fail(0x19) }
  if target.deadlineTimer != mDeadline { fail(0x1a) }
  if target.hasX2APICAndTSC != mX2APICTSC { fail(0x1b) }
  if target.indirectBranchPredictionBarrier != mIBPB { fail(0x1c) }
  if target.supervisorProtectionKeys != mPKS { fail(0x1d) }
  if target.la57 != mLA57 { fail(0x1e) }
  if target.namedBaseline != mBaseline { fail(0x1f) }
  if target.optionalFeatures.contains(.la57) != mLA57 { fail(0x20) }
  if target.optionalFeatures.contains(.supervisorProtectionKeys) != mPKS { fail(0x21) }
  if target.optionalFeatures.contains(.indirectBranchPredictionBarrier) != mIBPB { fail(0x22) }
  let mNonVirtMandatory = mBaseline && mInvariantTSC && mDeadline && mX2APICTSC
  if target.nonVirtualizationMandatoryComplete != mNonVirtMandatory { fail(0x23) }

  // The production virtualization evidence over the live capability MSRs,
  // against the independent model of the architectural control format.
  func allowedOne(_ msr: UInt64, _ bit: UInt64) -> Bool {
    msr & (UInt64(1) << (32 + bit)) != 0
  }
  let svmEDX = haveExtendedA ? word(31) : 0
  let svmASIDCount = haveExtendedA ? UInt32(truncatingIfNeeded: word(29)) : 0
  let hypervisor = X64HypervisorEvidence(
    vmxCPUID: mVMX,
    pinBasedControls: vmxMSRValues[0], primaryControls: vmxMSRValues[1],
    secondaryControls: vmxMSRValues[2], eptVpidCapability: vmxMSRValues[3],
    svmCPUID: mSVM, svmFeaturesEDX: svmEDX, svmASIDCount: svmASIDCount)
  let mVMXMandatory = mVMX
    && allowedOne(vmxMSRValues[0], 7)
    && allowedOne(vmxMSRValues[1], 31)
    && allowedOne(vmxMSRValues[2], 1)
    && allowedOne(vmxMSRValues[2], 7)
    && vmxMSRValues[3] & (UInt64(1) << 6) != 0
    && vmxMSRValues[3] & (UInt64(1) << 14) != 0
  let mSVMMandatory = mSVM
    && svmASIDCount >= 2
    && svmEDX & 1 != 0
    && svmEDX & (UInt64(1) << 13) != 0
  if hypervisor.vmxMandatory != mVMXMandatory { fail(0x24) }
  if hypervisor.svmMandatory != mSVMMandatory { fail(0x25) }
  if hypervisor.mandatoryComplete != (mVMXMandatory || mSVMMandatory) { fail(0x26) }

  // CPUID.80000008's width row is part of machine admission: without it the
  // composition cannot prove which physical frames or linear canonical forms
  // any CPU represents. The independent model applies the same validation
  // rather than trusting the production decoder's zero-for-no-evidence form.
  let mPhysicalWidth = UInt8(word(36) & 0xff)
  let mLinearWidth = UInt8((word(36) >> 8) & 0xff)
  let mWidthsValid = extendedMaximum >= 0x8000_0008
    && word(36) & 0xffff_0000 == 0
    && mPhysicalWidth >= 32 && mPhysicalWidth <= 52
    && (mLinearWidth == 48 || mLinearWidth == 57)
  if target.physicalAddressBits != (mWidthsValid ? mPhysicalWidth : 0) { fail(0x29) }
  if target.linearAddressBits != (mWidthsValid ? mLinearWidth : 0) { fail(0x2a) }
  guard let liveWidthEvidence = x64ReadProcessorAddressWidthEvidence() else { fail(0x2b) }
  if liveWidthEvidence != target.addressWidthEvidence { fail(0x2c) }

  let evidence = X64CPUFeatureEvidence(target: target, hypervisor: hypervisor)
  let machineComplete = mNonVirtMandatory && (mVMXMandatory || mSVMMandatory) && mWidthsValid
  if evidence.mandatoryComplete != machineComplete { fail(0x27) }
  if target.mandatoryComplete(hypervisor: hypervisor) != machineComplete { fail(0x28) }

  // The live machine's own verdict is informational evidence, not a pass
  // condition: an emulator without virtualization is a correct incomplete
  // closure.
  if machineComplete { noteComplete() } else { noteIncomplete() }
  if mVMXMandatory { noteVMX() } else if mSVMMandatory { noteSVM() } else { noteNoHypervisor() }

  // Fail-closed decode behavior.  None of these may produce an admission.
  // Truncated evidence has no decode at all.
  let truncated: X64TargetFeatures? = {
    guard let base = snapWords.baseAddress else { return nil }
    return unsafe X64TargetFeatures(UnsafeBufferPointer(start: base, count: 31))
  }()
  if truncated != nil { fail(0x30) }

  // Mutating one copy of the live snapshot at a time: a maximum leaf below
  // the decoder's floor is no decode, and a tampered mandatory bit is
  // incomplete evidence rather than admission.
  func mutatedDecode(_ mutate: (UnsafeMutableBufferPointer<UInt64>) -> Void) -> X64TargetFeatures? {
    var copy = InlineArray<40, UInt64>(repeating: 0)
    return withUnsafeMutableBytes(of: &copy) { copyRaw in
      let copyWords = unsafe copyRaw.bindMemory(to: UInt64.self)
      for w in 0..<40 { unsafe copyWords[w] = snapWords[w] }
      mutate(copyWords)
      return unsafe X64TargetFeatures(UnsafeBufferPointer(copyWords))
    }
  }
  if mutatedDecode({ unsafe $0[0] = 12 }) != nil { fail(0x31) }
  if mutatedDecode({ unsafe $0[4] = 0x8000_0006 }) != nil { fail(0x32) }
  guard let noTSC = mutatedDecode({ unsafe $0[23] &= ~(UInt64(1) << 8) }) else { fail(0x33) }
  if noTSC.invariantCounter { fail(0x34) }
  if noTSC.nonVirtualizationMandatoryComplete { fail(0x35) }
  guard let noBaseline = mutatedDecode({ unsafe $0[10] &= ~UInt64(1) }) else { fail(0x36) }
  if noBaseline.namedBaseline { fail(0x37) }
  // A VMX-enumerating CPU whose capability MSRs permit nothing has no
  // virtualization evidence.
  let emptyHypervisor = X64HypervisorEvidence(
    vmxCPUID: true, pinBasedControls: 0, primaryControls: 0,
    secondaryControls: 0, eptVpidCapability: 0, svmCPUID: false, svmFeaturesEDX: 0,
    svmASIDCount: 0)
  if emptyHypervisor.mandatoryComplete { fail(0x38) }

  // The live identity through the production reader, against an independent
  // decode of the same leaves.
  guard let identity = x64ReadProcessorIdentity() else { fail(0x40) }
  let leaf1EAX = UInt32(word(8) & 0xffff_ffff)
  let baseFamily = (leaf1EAX >> 8) & 0xf
  let baseModel = (leaf1EAX >> 4) & 0xf
  let mFamily = baseFamily == 0xf ? baseFamily + ((leaf1EAX >> 20) & 0xff) : baseFamily
  let mModel = baseFamily == 0x6 || baseFamily == 0xf
    ? baseModel + (((leaf1EAX >> 16) & 0xf) << 4)
    : baseModel
  if identity.stepping != leaf1EAX & 0xf { fail(0x41) }
  if identity.family != mFamily { fail(0x42) }
  if identity.model != mModel { fail(0x43) }
  if identity.vendorEBX != UInt32(word(1) & 0xffff_ffff) { fail(0x44) }
  if identity.vendorECX != UInt32(word(2) & 0xffff_ffff) { fail(0x45) }
  if identity.vendorEDX != UInt32(word(3) & 0xffff_ffff) { fail(0x46) }

  // The machine-wide accumulator over live evidence.
  let empty = X64ProcessorSetFeatures()
  if empty.supportsTarwin { fail(0x50) }
  var machine = X64ProcessorSetFeatures()
  machine.insert(evidence)
  machine.insert(evidence)
  if machine.cpuCount != 2 { fail(0x51) }
  if machine.supportsTarwin != machineComplete { fail(0x52) }
  if machine.machineWideHypervisorInterface != (machineComplete && (mVMXMandatory || mSVMMandatory)) {
    fail(0x53)
  }
  // One deficient CPU breaks machine-wide admission even beside a complete
  // one.
  guard let deficientTarget = mutatedDecode({ unsafe $0[23] &= ~(UInt64(1) << 8) }) else {
    fail(0x54)
  }
  var mixed = X64ProcessorSetFeatures()
  mixed.insert(evidence)
  mixed.insert(X64CPUFeatureEvidence(target: deficientTarget, hypervisor: hypervisor))
  if mixed.supportsTarwin { fail(0x55) }
  // Optional features intersect across CPUs rather than union: synthetic
  // evidence with LA57 forced on folded with evidence missing it never
  // reports the feature machine-wide, in either order.
  guard let la57On = mutatedDecode({ unsafe $0[14] |= (UInt64(1) << 16) }) else { fail(0x56) }
  guard let la57Off = mutatedDecode({ unsafe $0[14] &= ~(UInt64(1) << 16) }) else { fail(0x57) }
  if !la57On.optionalFeatures.contains(.la57) { fail(0x58) }
  if la57Off.optionalFeatures.contains(.la57) { fail(0x59) }
  let onEvidence = X64CPUFeatureEvidence(target: la57On, hypervisor: hypervisor)
  let offEvidence = X64CPUFeatureEvidence(target: la57Off, hypervisor: hypervisor)
  var firstOn = X64ProcessorSetFeatures()
  firstOn.insert(onEvidence)
  firstOn.insert(offEvidence)
  var firstOff = X64ProcessorSetFeatures()
  firstOff.insert(offEvidence)
  firstOff.insert(onEvidence)
  if firstOn.commonOptionalFeatures.contains(.la57) { fail(0x5a) }
  if firstOff.commonOptionalFeatures.contains(.la57) { fail(0x5b) }
  var onlyOn = X64ProcessorSetFeatures()
  onlyOn.insert(onEvidence)
  if !onlyOn.commonOptionalFeatures.contains(.la57) { fail(0x5c) }

  // The direct optional-feature reader runs on the executing CPU. Recreate
  // its architectural inputs with the harness's independent CPUID assembly:
  // leaf 7 subleafs 0/1, leaf 0xd subleafs 0/1, and leaf 0x24 only when both
  // the maximum standard leaf and the AVX10 foundation bit cover it. Every
  // absent row remains zero evidence, so this comparison is exact rather
  // than a spot check of one feature bit.
  guard let liveOptional = x64ReadOptionalMachineFeatureEvidence() else { fail(0x70) }
  // Rows 0/4/8/12/16 of this fixed storage are leaf 7:0, leaf 7:1, leaf
  // 0xd:0, leaf 0xd:1 and leaf 0x24:0 respectively. The row bounds are the
  // harness invariant established by the five possible four-word write positions below.
  var optionalRows = InlineArray<20, UInt32>(repeating: 0)
  let maximumStandardLeaf = rows[0]
  withUnsafeMutableBytes(of: &optionalRows) { raw in
    let words = unsafe raw.bindMemory(to: UInt32.self)
    independentRowAt(7, 0, firstWord: 0, into: words)
    if unsafe words[0] >= 1 {
      independentRowAt(7, 1, firstWord: 4, into: words)
    }
    independentRowAt(0xd, 0, firstWord: 8, into: words)
    independentRowAt(0xd, 1, firstWord: 12, into: words)
    let leaf71EDX = unsafe words[7]
    if maximumStandardLeaf >= 0x24 && (leaf71EDX & (UInt32(1) << 19)) != 0 {
      independentRowAt(0x24, 0, firstWord: 16, into: words)
    }
  }
  let witnessOptional = X64OptionalMachineFeatureEvidence(
    cpuid7EBX: UInt64(optionalRows[1]),
    cpuid7EDX: UInt64(optionalRows[3]),
    cpuid7Subleaf1EAX: UInt64(optionalRows[4]),
    cpuid7Subleaf1EDX: UInt64(optionalRows[7]),
    xsaveSubleaf0EAX: UInt64(optionalRows[8]),
    xsaveSubleaf1EAX: UInt64(optionalRows[12]),
    avx10Subleaf0EBX: UInt64(optionalRows[17]),
    cpuid7ECX: UInt64(optionalRows[2]))
  if liveOptional != witnessOptional { fail(0x71) }

  // Live optional evidence is machine-wide only after the enumerator folds
  // it. An empty machine publishes nothing; the same CPU folded twice keeps
  // exactly the live evidence and every machine-wide predicate agrees with
  // that evidence rather than inventing or dropping an independent control.
  var optionalMachine = X64OptionalMachineFeatureSet()
  if optionalMachine.machineWideEvidence != nil { fail(0x72) }
  optionalMachine.insert(liveOptional)
  optionalMachine.insert(liveOptional)
  if optionalMachine.cpuCount != 2 { fail(0x73) }
  if optionalMachine.machineWideEvidence != liveOptional { fail(0x74) }
  if optionalMachine.usableEagerZMMStateOnEveryCPU != liveOptional.usableEagerZMMState {
    fail(0x75)
  }
  if optionalMachine.tesseraV4PublicationClosureOnEveryCPU
    != liveOptional.avx512.tesseraV4PublicationClosure
  {
    fail(0x76)
  }
  if optionalMachine.tesseraAVX102PublicationClosureOnEveryCPU
    != liveOptional.tesseraAVX102PublicationClosure
  {
    fail(0x77)
  }
  if optionalMachine.usableLazyAMXOnEveryCPU != liveOptional.amx.usableLazyAMX { fail(0x78) }
  if optionalMachine.usableAPXEagerStateOnEveryCPU != liveOptional.apx.usableEagerState {
    fail(0x79)
  }
  if optionalMachine.lassOnEveryCPU != liveOptional.lass { fail(0x7a) }
  if optionalMachine.fredOnEveryCPU != liveOptional.fred { fail(0x7b) }
  if optionalMachine.userProtectionKeyStateOnEveryCPU != liveOptional.userProtectionKeyState {
    fail(0x7c)
  }

  return 0
  }
}
