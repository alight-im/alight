/// Static TLS offsets relative to equally aligned thread pointers.
///
/// The caller creates initial blocks in image load order, reserves the
/// surplus, then adds late-loaded blocks in load order. Every thread pointer
/// must be aligned to `threadPointerAlignment`, and every block alignment
/// must fit that guarantee. This computes offsets only; it does not allocate
/// thread memory, initialize templates or synchronize running threads.
/// Internal outcome used to preserve the exact reason a TLS append failed.
enum StaticTLSAppendOutcome: Equatable {
  case appended(Int64)
  case invalid
  case exhausted
}

public struct StaticTLSLayout: Sendable {
  private let above: Bool
  private let alignment: UInt64
  private var used: UInt64
  private var surplusEnd: UInt64?

  public init?(machine: UInt16, threadPointerAlignment: UInt64) {
    guard (machine == ElfMachine.aarch64 || machine == ElfMachine.x64 || machine == ElfMachine.rv64),
      threadPointerAlignment >= 64, threadPointerAlignment.nonzeroBitCount == 1
    else { return nil }
    above = machine != ElfMachine.x64
    alignment = threadPointerAlignment
    used = above ? 64 : 0
    surplusEnd = nil
  }

  /// The alignment every thread pointer of the process has.
  public var threadPointerAlignment: UInt64 { alignment }
  /// Whether blocks lie above the thread control block (aarch64, rv64) or
  /// below it (x64).
  public var blocksAboveThreadPointer: Bool { above }
  /// Whether the surplus for later images is reserved, which closes the
  /// set of initial images.
  public var hasSurplus: Bool { surplusEnd != nil }

  /// Storage required below the thread pointer, including reserved surplus.
  public var bytesBelowThreadPointer: UInt64 { above ? 0 : (surplusEnd ?? used) }
  /// Storage required above the thread pointer, including the 64-byte TCB.
  public var bytesAboveThreadPointer: UInt64 { above ? (surplusEnd ?? used) : 64 }

  /// Add an image present at process start. Failure leaves the layout unchanged.
  public mutating func appendInitial(_ template: ImageTLSTemplate) -> Int64? {
    guard surplusEnd == nil else { return nil }
    return append(template, limit: UInt64(1) << 63)
  }

  /// Reserve the 64 KiB required for later images.
  public mutating func reserveSurplus() -> Bool {
    let limit = UInt64(1) << 63
    guard surplusEnd == nil, used <= limit - 65536 else { return false }
    surplusEnd = used + 65536
    return true
  }

  /// Add a later image, including any alignment padding in the surplus.
  /// Failure leaves the layout unchanged. For a complete image load, stage
  /// this change on a copy and publish it only after all thread blocks have
  /// been initialized and the image is ready to publish.
  public mutating func appendLate(_ template: ImageTLSTemplate) -> Int64? {
    guard let limit = surplusEnd else { return nil }
    return append(template, limit: limit)
  }

  private mutating func append(_ template: ImageTLSTemplate, limit: UInt64) -> Int64? {
    guard case .appended(let offset) = appendDetailed(template, limit: limit) else { return nil }
    return offset
  }

  /// Append a late block and distinguish exhaustion of the reserved surplus
  /// from malformed template evidence or missing surplus sequencing.
  mutating func appendLateDetailed(_ template: ImageTLSTemplate) -> StaticTLSAppendOutcome {
    guard let limit = surplusEnd else { return .invalid }
    return appendDetailed(template, limit: limit)
  }

  private mutating func appendDetailed(
    _ template: ImageTLSTemplate, limit: UInt64
  ) -> StaticTLSAppendOutcome {
    let a = template.alignment
    guard a != 0, a.nonzeroBitCount == 1, a <= alignment, template.memoryBytes > 0
    else { return .invalid }
    guard used <= limit else { return .invalid }
    let offset: Int64
    let end: UInt64
    if above {
      let pad = (0 &- used) & (a - 1)
      guard pad <= limit - used else { return .exhausted }
      let aligned = used + pad
      guard template.memoryBytes <= limit - aligned else { return .exhausted }
      guard aligned <= UInt64(Int64.max) else { return .invalid }
      offset = Int64(aligned)
      end = aligned + template.memoryBytes
    } else {
      // Pad the negative-side extent so the template's start stays aligned.
      guard template.memoryBytes <= limit - used else { return .exhausted }
      let unaligned = used + template.memoryBytes
      let pad = (0 &- unaligned) & (a - 1)
      guard pad <= limit - unaligned else { return .exhausted }
      end = unaligned + pad
      offset = end == UInt64(1) << 63 ? Int64.min : -Int64(end)
    }
    used = end
    return .appended(offset)
  }
}
