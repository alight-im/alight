enum ArmEntryPage { case guardPage, code, data }

/// First thread state only, never a frame for resuming a trapped thread.
/// FPCR=0 is round-to-nearest-even, no flush-to-zero, no exception traps.
@available(macOS 26, *)
public struct ArmInitialState {
  public private(set) var gpr = InlineArray<31, UInt64>(repeating: 0)
  public let vectorHalves = InlineArray<64, UInt64>(repeating: 0)
  public let fpcr: UInt64 = 0, fpsr: UInt64 = 0, spsr: UInt64 = 0
  public let elr: UInt64, sp: UInt64, tpidr: UInt64
  public let userGCSPointer: UInt64
  /// Initial POR_EL0: overlay index zero, the index of every ordinary leaf,
  /// is unrestricted; unused indices start closed. Without FEAT_S1POE the
  /// frame field is inert, but keeping one deterministic value means first
  /// user state does not depend on the optional hardware probe.
  public let userPermissionOverlay = ArmPermissionOverlay.userInitialRegister

  /// Supply the verified process entry/RX, the installed bootstrap channel
  /// name (not its address), initialized TCB and committed stack from the
  /// same process, under exclusive map ownership. This checks descriptors,
  /// not image signatures, handle rights, TCB contents, or PAC/GCS setup.
  /// When `controlStack` is present it must belong to this same unpublished
  /// root; its pointer becomes the first user GCSPR_EL0 value. A nil control
  /// stack is meaningful only for a machine on which FEAT_GCS is absent.
  @_semantics("tarwin.context.any")
  public init?(tables: borrowing ArmUserTranslation, entry: UInt64, imageRX: Range<UInt64>,
    bootstrapChannel: UInt64, stack: Range<UInt64>, tcb: UInt64,
    controlStack: ArmInitialControlStack? = nil) {
    let page: UInt64 = 16384, guardBytes: UInt64 = 65536
    let ordinary: UInt64 = 1 << 43, limit: UInt64 = 1 << 46
    guard bootstrapChannel != 0, entry & 15 == 0, imageRX.lowerBound >= 1 << 32,
      imageRX.upperBound <= ordinary, imageRX.contains(entry), imageRX.upperBound - entry >= 4,
      entry - imageRX.lowerBound >= 4, tables.entryPage(entry - 4, is: .code),
      tables.entryPage(entry, is: .code),
      !stack.isEmpty, (stack.lowerBound | stack.upperBound) & (page - 1) == 0,
      stack.lowerBound >= ordinary + guardBytes, stack.upperBound < limit,
      tcb >= ordinary, tcb <= limit - 64, tcb & 63 == 0,
      tcb + 64 <= stack.lowerBound - guardBytes || tcb >= stack.upperBound,
      tables.entryPage(tcb, is: .data),
      controlStack == nil || controlStack?.root == tables.physicalRoot
    else { return nil }
    var va = stack.lowerBound - guardBytes
    while va < stack.upperBound {
      guard tables.entryPage(va, is: va < stack.lowerBound ? .guardPage : .data)
      else { return nil }
      va += page
    }
    self.elr = entry
    self.sp = stack.upperBound
    self.tpidr = tcb
    self.userGCSPointer = controlStack?.pointer ?? 0
    self.gpr[0] = bootstrapChannel
  }

  /// Serialize this validated first-entry state in the exact trap-frame
  /// layout consumed by `tarwin_aarch64_eret_frame`. The process PAC bank
  /// reference remains zero here because key authority is separate from
  /// memory topology: the final user-return gate binds it with
  /// `bindArmUserPACKeyBank` before publication of the frame. The caller owns
  /// pinned, private kernel storage and excludes user access, DMA and every
  /// other CPU until the eret transition has consumed the frame.
  // Invariant: `frame.count >= ArmTrapLayout.size` and 16-byte alignment of
  // `base` are checked first; every store is an 8-byte word at an
  // `ArmTrapLayout` offset, all of which lie below `ArmTrapLayout.size`, and
  // the zeroing loop visits `0..<ArmTrapLayout.size`. The caller of this
  // `@unsafe` function owns the frame exclusively.
  @_semantics("tarwin.context.any")
  @unsafe public func writeTrapFrame(into frame: UnsafeMutableRawBufferPointer) -> Bool {
    guard frame.count >= ArmTrapLayout.size, let base = frame.baseAddress,
      UInt(bitPattern: base) & 15 == 0
    else { return false }
    for index in 0..<ArmTrapLayout.size { unsafe frame[index] = 0 }
    for index in 0..<31 {
      unsafe base.storeBytes(of: gpr[index], toByteOffset: index * 8, as: UInt64.self)
    }
    unsafe base.storeBytes(of: sp, toByteOffset: ArmTrapLayout.sp, as: UInt64.self)
    unsafe base.storeBytes(of: elr, toByteOffset: ArmTrapLayout.elr, as: UInt64.self)
    unsafe base.storeBytes(of: spsr, toByteOffset: ArmTrapLayout.spsr, as: UInt64.self)
    unsafe base.storeBytes(of: tpidr, toByteOffset: ArmTrapLayout.tpidr, as: UInt64.self)
    unsafe base.storeBytes(of: fpcr, toByteOffset: ArmTrapLayout.fpcr, as: UInt64.self)
    unsafe base.storeBytes(of: fpsr, toByteOffset: ArmTrapLayout.fpsr, as: UInt64.self)
    unsafe base.storeBytes(
      of: userGCSPointer, toByteOffset: ArmTrapLayout.userGCSPointer, as: UInt64.self)
    unsafe base.storeBytes(
      of: userPermissionOverlay, toByteOffset: ArmTrapLayout.userPermissionOverlay,
      as: UInt64.self)
    for index in 0..<64 {
      unsafe base.storeBytes(
        of: vectorHalves[index], toByteOffset: ArmTrapLayout.vectors + index * 8,
        as: UInt64.self)
    }
    return true
  }
}
