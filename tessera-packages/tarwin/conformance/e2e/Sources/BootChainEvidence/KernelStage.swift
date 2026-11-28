/// The stage the composed kernel (`tessera/build/tarwin-kernel`) publishes in
/// its boot record for an observer of physical memory: one 64-bit word,
/// `TARWIN` in its upper six bytes and the stage in its low byte, at a fixed
/// offset of the record page. Which number is which stage is the kernel's to
/// say and changes as it gains stages: it is read from the kernel's own
/// declaration (`KernelStageTable`), and this harness knows stages by name.
/// The kernel's stage numbers and their names, read from the declaration the
/// composed kernel is built from (`enum BootStage` in
/// `tessera/build/tarwin-kernel/Sources/TarwinKernel/BootRecord.swift`).
public struct KernelStageTable: Equatable, Sendable {
  private var names: [UInt8: String] = [:]

  /// The table `enum BootStage` declares in `source`: one `case <name> =
  /// <number>` a line. Nil when the source has no such enumeration, or it
  /// declares no stage or one number twice.
  public init?(declaration source: String) {
    var inside = false
    for line in source.split(separator: "\n", omittingEmptySubsequences: false) {
      let words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
      if !inside {
        for index in words.indices.dropLast() where words[index] == "enum" {
          inside = words[index + 1] == "BootStage" || words[index + 1] == "BootStage:"
          break
        }
        continue
      }
      if words.first == "}" { break }
      guard words.count >= 4, words[0] == "case", words[2] == "=",
        let number = UInt8(words[3].prefix(while: \.isNumber))
      else { continue }
      guard names.updateValue(String(words[1]), forKey: number) == nil else { return nil }
    }
    guard !names.isEmpty else { return nil }
  }

  /// The name the kernel gives stage `number`; nil when it declares none.
  public func name(of number: UInt8) -> String? { names[number] }
}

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
  /// The kernel heap serves the section 14 entry points and answered the
  /// kernel's startup check.
  case heap
  /// Every processor firmware describes has been started, runs on its own
  /// stacks and control block and reported itself online.
  case processors
  /// Preemption-probe composition only: two kernel threads that never yield
  /// have each been preempted by the timer, repeatedly.
  case preempted
  /// Shootdown-probe composition only: memory of the heap's large range has
  /// been read on every processor, each reached by a remote call.
  case crossProcessor
  /// A stage this harness does not know: the number the kernel published,
  /// and the name the kernel declares for it, if any.
  case other(UInt8, name: String?)

  /// The upper six bytes of a published stage word.
  public static let mark: UInt64 = 0x5441_5257_494e_0000
  /// Where in its page the kernel keeps the word.
  public static let wordOffsetInPage = 4088
  /// The granule the record page is aligned to on every architecture.
  public static let pageGranule = 4096

  /// The stages this harness knows, by the kernel's name for each.
  private static let known: [(name: String, stage: KernelStage)] = [
    ("physical", .physical), ("virtual", .virtual), ("established", .established),
    ("memory", .memory), ("scheduled", .scheduled), ("heap", .heap), ("processors", .processors),
    ("preempted", .preempted), ("crossProcessor", .crossProcessor),
  ]

  /// The stage the kernel calls `name`; nil when this harness knows none.
  public init?(name: String) {
    guard let entry = Self.known.first(where: { $0.name == name }) else { return nil }
    self = entry.stage
  }

  /// The kernel's name for the stage; for one this harness does not know,
  /// the kernel's name with the number, or the number alone.
  public var name: String {
    if case .other(let number, let name) = self {
      return (name.map { $0 + "=" } ?? "") + String(number)
    }
    return Self.known.first(where: { $0.stage == self })!.name
  }

  /// The stage a published word names under the kernel's `table`; nil when
  /// the word is not a stage word.
  public init?(word: UInt64, table: KernelStageTable) {
    guard word & ~0xffff == Self.mark, word & 0xff00 == 0, word & 0xff != 0 else { return nil }
    let number = UInt8(word & 0xff)
    let name = table.name(of: number)
    self = name.flatMap(KernelStage.init(name:)) ?? .other(number, name: name)
  }

  /// Whether a kernel at this stage has done everything its composition is
  /// built to do, so that it will publish nothing further.
  public var settled: Bool { self == .processors || self == .preempted || self == .crossProcessor }

  /// The published stage word in a span of physical memory that starts on a
  /// page boundary, and its offset. One read per page: the cost is the span's
  /// page count, whatever the pages hold. A span holding more than one word
  /// (two kernels, or stale memory) is ambiguous and yields nothing.
  public static func find(inPages memory: UnsafeRawBufferPointer, table: KernelStageTable)
    -> (stage: KernelStage, offset: Int)?
  {
    var found: (stage: KernelStage, offset: Int)?
    var offset = wordOffsetInPage
    while offset + 8 <= memory.count {
      let word = UInt64(littleEndian: memory.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
      if let stage = KernelStage(word: word, table: table) {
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
    case .scheduled:
      return ChainResult(
        reached: .kernelBootstrap, boundary: .kernelCore,
        reasons: reasons + [.kernelStoppedAtScheduledStage])
    case .heap:
      return ChainResult(
        reached: .kernelBootstrap, boundary: .kernelCore,
        reasons: reasons + [.kernelStoppedAtHeapStage])
    case .processors, .preempted, .crossProcessor:
      // After its processors stage the bootstrap thread sleeps: the
      // composition starts no boot-critical driver or early process, so
      // section 6.1's kernel step is not complete and nothing continues the
      // chain.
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
  /// The preemption probe with the context-switch and interrupt trace
  /// classes on, then one kernel-mode fault (sections 28.1, 28.2 and 28.4):
  /// the boot after the reset finishes the probe again and publishes what it
  /// read in the previous record's log and trace tails.
  case observe
  /// One write to the byte after an allocation above 64 KiB, which lies in
  /// the allocation's guard page (section 14.4): only a fault at that write
  /// leaves the panic record the boot after the reset finds.
  case `guard`
  /// Memory of the heap's large range read on every processor, each reached
  /// by a remote call, then freed and read again (section 18.3): only the
  /// withdrawal reaching every processor's cached translations makes the
  /// second read the fault whose record the boot after the reset finds.
  case shootdown
  /// One processor wedged with its interrupts masked once the machine is up
  /// (section 30.2 item 2): a healthy neighbour's timer interrupt has to find
  /// the hard lockup, panic the kernel and reset it, and the boot after the
  /// reset has to publish the hard-lockup record it found.
  case lockup
}

/// The first eight bytes of a section 35 panic code, `TARWIN-P`, as the
/// little-endian word the kernel publishes beside its stage after a boot
/// that found a panic record.
public let panicCodePrefix: UInt64 = 0x502d_4e49_5752_4154

/// Bytes 8 through 11 of the section 35 hard-lockup panic code
/// (`TARWIN-P0006`) as the little-endian 32-bit word QEMU's memory monitor
/// prints. The first eight bytes are `panicCodePrefix`; these digits are what
/// distinguishes the lockup detector's panic from any other.
public let hardLockupPanicDigits: UInt64 = 0x3630_3030

/// What the observation probe's kernel published about the log and trace
/// tails of the panic record it found: four 16-bit fields, high to low.
public struct PanicTails: Equatable, Sendable {
  /// The newest log entry is the diagnostic the record names as its cause.
  public var causeIsNewestEntry: Bool
  public var interruptRecords: Int
  public var contextSwitchRecords: Int
  public var logEntries: Int

  public init(word: UInt64) {
    causeIsNewestEntry = word >> 48 == 1
    interruptRecords = Int(word >> 32 & 0xffff)
    contextSwitchRecords = Int(word >> 16 & 0xffff)
    logEntries = Int(word & 0xffff)
  }

  /// The tails were written from the live rings, kept across the reset and
  /// parsed back: log entries ending in the cause, and records of both
  /// trace classes.
  public var recovered: Bool {
    causeIsNewestEntry && interruptRecords > 0 && contextSwitchRecords > 0 && logEntries > 0
  }
}

/// A probe variant of the composed kernel, staged and entered directly.
/// `previousPanic` is the word the kernel published for the panic record it
/// found at boot (zero when it found none, nil when it could not be read),
/// `tails` the word it published for that record's tails (observation probe).
/// A probe that did what it is built to do stops where the composition does:
/// it shows more of the kernel working, not more of the chain.
public func kernelProbeResult(
  build: BuildOutcome, probe: KernelProbe, stage: KernelStage?, previousPanic: UInt64?,
  tails: UInt64? = nil, panicDigits: UInt64? = nil, exceptions: Int
) -> ChainResult {
  if let refusal = build.refusal { return refusal }
  // A probe's fault is an exception it is built to take.
  let counted = probe == .preempt ? exceptions : 0
  guard let stage else {
    return stagedKernelResult(build: build, stage: nil, exceptions: counted)
  }
  var result = stage.result(exceptions: counted, partial: build.partial)
  guard result.reached == .kernelBootstrap, result.reasons.contains(.chainEnds) else {
    return result
  }
  let missing: BoundaryReason?
  let preempts = probe == .preempt || probe == .observe
  if preempts, stage != .preempted {
    missing = .preemptionUnobserved
  } else if probe == .shootdown, stage != .crossProcessor {
    missing = .crossProcessorUnobserved
  } else if probe == .preempt {
    missing = nil
  } else if probe == .lockup {
    // The lockup detector's panic is not a fault the probe provokes directly:
    // its evidence is the healthy boot after the reset reaching the end of
    // the composition and publishing a recovered TARWIN-P0006 record.
    if stage != .processors {
      missing = .hardLockupUnobserved
    } else if previousPanic != panicCodePrefix {
      missing = .panicRecordUnrecovered
    } else if panicDigits != hardLockupPanicDigits {
      missing = .hardLockupUnobserved
    } else {
      missing = nil
    }
  } else if exceptions == 0 {
    missing = .probeFaultNotTaken
  } else if previousPanic != panicCodePrefix {
    missing = .panicRecordUnrecovered
  } else if probe == .observe, tails.map({ PanicTails(word: $0).recovered }) != true {
    missing = .panicTailsUnrecovered
  } else {
    missing = nil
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
