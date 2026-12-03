/// The stage the composed kernel (`tessera/build/tarwin-kernel`) publishes in
/// its boot record for an observer of physical memory: one 64-bit word,
/// `TARWIN` in its upper six bytes and the stage in its low byte, at a fixed
/// offset of the record page.
public enum KernelStage: Equatable, Sendable {
  /// Running at the physical placement: handoff admitted, tables built.
  case physical
  /// Running at the virtual base on the first thread's stack.
  case virtual
  /// Transition window dropped, direct map live, traps installed.
  case established
  /// Physical memory handed to the page allocator, kernel regions recorded,
  /// the boot processor on its placed stack and control block.
  case memory
  /// The boot processor has its clock, local timer and run queue; the
  /// bootstrap continues on a kernel thread the run queue chose.
  case scheduled
  /// Preemption-probe composition only: two kernel threads that never yield
  /// have each been preempted by the timer, repeatedly.
  case preempted
  /// A stage number this harness does not know.
  case other(UInt8)

  /// The upper six bytes of a published stage word.
  public static let mark: UInt64 = 0x5441_5257_494e_0000
  /// Where in its page the kernel keeps the word.
  public static let wordOffsetInPage = 4088
  /// The granule the record page is aligned to on every architecture.
  public static let pageGranule = 4096

  /// The stage a published word names; nil when the word is not a stage word.
  public init?(word: UInt64) {
    guard word & ~0xffff == Self.mark, word & 0xff00 == 0, word & 0xff != 0 else { return nil }
    switch UInt8(word & 0xff) {
    case 1: self = .physical
    case 2: self = .virtual
    case 3: self = .established
    case 4: self = .memory
    case 5: self = .scheduled
    case 6: self = .preempted
    case let number: self = .other(number)
    }
  }

  /// The published stage word in a span of physical memory that starts on a
  /// page boundary, and its offset. One read per page: the cost is the span's
  /// page count, whatever the pages hold. A span holding more than one word
  /// (two kernels, or stale memory) is ambiguous and yields nothing.
  public static func find(inPages memory: UnsafeRawBufferPointer) -> (stage: KernelStage, offset: Int)? {
    var found: (stage: KernelStage, offset: Int)?
    var offset = wordOffsetInPage
    while offset + 8 <= memory.count {
      let word = UInt64(littleEndian: memory.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
      if let stage = KernelStage(word: word) {
        if found != nil { return nil }
        found = (stage, offset)
      }
      offset += pageGranule
    }
    return found
  }

  /// Where a kernel that stopped at this stage leaves the chain, given the
  /// stage the boot had reached when the kernel was entered.
  func result(exceptions: Int, partial: Bool) -> ChainResult {
    var reasons: [BoundaryReason] = exceptions > 0 ? [.kernelException] : []
    if partial { reasons.append(.kernelCompositionPartial) }
    switch self {
    case .physical:
      return ChainResult(
        reached: .kernelEntry, boundary: .kernelBootstrap,
        reasons: reasons + [.kernelStoppedAtPhysicalStage])
    case .virtual:
      return ChainResult(
        reached: .kernelEntry, boundary: .kernelBootstrap,
        reasons: reasons + [.kernelStoppedAtVirtualStage])
    case .other:
      return ChainResult(
        reached: .kernelEntry, boundary: .kernelBootstrap, reasons: reasons + [.kernelStageUnknown])
    case .established:
      return ChainResult(
        reached: .kernelBootstrap, boundary: .kernelCore,
        reasons: reasons + [.kernelStoppedAtEstablishedStage])
    case .memory:
      return ChainResult(
        reached: .kernelBootstrap, boundary: .kernelCore,
        reasons: reasons + [.kernelStoppedAtMemoryStage])
    case .scheduled, .preempted:
      // After its scheduler stage the bootstrap thread sleeps: the
      // composition starts no boot-critical driver, kernel heap, secondary
      // processor or early process, so section 6.1's kernel step is not
      // complete and nothing continues the chain.
      return ChainResult(
        reached: .kernelBootstrap, boundary: .kernelCore,
        reasons: reasons + [.chainEnds])
    }
  }
}

/// A conformance variant of the composed kernel
/// (`tessera/build/tarwin-kernel/build-kernel.sh`), entered the way the
/// composition itself is.
public enum KernelProbe: String, CaseIterable, Sendable {
  /// Two kernel threads that never yield, each waiting to see the other make
  /// progress (sections 12.9 and 17): the kernel publishes the `preempted`
  /// stage once the timer has taken the processor from each, repeatedly.
  case preempt
  /// One kernel-mode fault after the bootstrap (sections 30.1 and 28.4): the
  /// kernel panics, writes the panic record and resets through firmware, and
  /// the boot after the reset publishes the cause it found in the record.
  case panic
}

/// The first eight bytes of a section 35 panic code, `TARWIN-P`, as the
/// little-endian word the kernel publishes beside its stage after a boot
/// that found a panic record.
public let panicCodePrefix: UInt64 = 0x502d_4e49_5752_4154

/// A probe variant of the composed kernel, staged and entered directly.
/// `previousPanic` is the word the kernel published for the panic record it
/// found at boot (zero when it found none, nil when it could not be read).
/// A probe that did what it is built to do stops where the composition does:
/// it shows more of the kernel working, not more of the chain.
public func kernelProbeResult(
  build: BuildOutcome, probe: KernelProbe, stage: KernelStage?, previousPanic: UInt64?,
  exceptions: Int
) -> ChainResult {
  if let refusal = build.refusal { return refusal }
  // The panic probe's fault is an exception it is built to take.
  let counted = probe == .panic ? 0 : exceptions
  guard let stage else {
    return stagedKernelResult(build: build, stage: nil, exceptions: counted)
  }
  var result = stage.result(exceptions: counted, partial: build.partial)
  guard result.reached == .kernelBootstrap, result.reasons.contains(.chainEnds) else {
    return result
  }
  let missing: BoundaryReason?
  switch probe {
  case .preempt:
    missing = stage == .preempted ? nil : .preemptionUnobserved
  case .panic:
    if exceptions == 0 {
      missing = .probeFaultNotTaken
    } else if previousPanic != panicCodePrefix {
      missing = .panicRecordUnrecovered
    } else {
      missing = nil
    }
  }
  if let missing {
    result = ChainResult(
      reached: result.reached, boundary: result.boundary,
      reasons: result.reasons.filter { $0 != .chainEnds } + [missing])
  }
  return result
}

/// How building the pieces of a boot ended, before anything ran.
public enum BuildOutcome: String, CaseIterable, Sendable {
  /// Everything built.
  case complete
  /// The composed kernel links only without some kernel packages.
  case partialKernel = "partial-kernel"
  /// The composed kernel does not build.
  case kernelUnbuildable = "kernel-unbuildable"
  /// The kernel built; the boot set around it could not be made.
  case bootSetUnbuildable = "boot-set-unbuildable"
  /// The boot image (tarboot) does not build.
  case bootImageUnbuildable = "boot-image-unbuildable"
  /// The tree has no boot image for this architecture.
  case noBootImage = "no-boot-image"
  /// The boot image exists; no firmware that enforces Secure Boot was given
  /// for this architecture's machine, so the chain cannot be started.
  case noSecureFirmware = "no-secure-firmware"

  /// The boundary when nothing could be booted; nil when something was.
  public var refusal: ChainResult? {
    let reason: BoundaryReason
    switch self {
    case .complete, .partialKernel: return nil
    case .kernelUnbuildable: reason = .kernelCompositionUnbuildable
    case .bootSetUnbuildable: reason = .bootSetUnbuildable
    case .bootImageUnbuildable: reason = .bootImageUnbuildable
    case .noBootImage: reason = .noKernelEntryPath
    case .noSecureFirmware: reason = .secureFirmwareUnavailable
    }
    return ChainResult(reached: nil, boundary: .firmwareStart, reasons: [reason])
  }

  var partial: Bool { self == .partialKernel }
}

/// A composed kernel staged and entered directly (`tarwin-image-stage`
/// places it as tarboot would): the chain starts at kernel entry, so the
/// stages before it are not exercised and not claimed beyond the ladder's
/// order.
public func stagedKernelResult(build: BuildOutcome, stage: KernelStage?, exceptions: Int)
  -> ChainResult
{
  if let refusal = build.refusal { return refusal }
  guard let stage else {
    var reasons: [BoundaryReason] = [.kernelStageUnpublished]
    if exceptions > 0 { reasons.append(.kernelException) }
    if build.partial { reasons.append(.kernelCompositionPartial) }
    return ChainResult(reached: nil, boundary: .kernelEntry, reasons: reasons)
  }
  return stage.result(exceptions: exceptions, partial: build.partial)
}
