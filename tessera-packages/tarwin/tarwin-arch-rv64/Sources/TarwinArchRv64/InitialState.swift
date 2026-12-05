/// First user-thread state only, never a frame for resuming a trapped thread.
/// All floating-point/vector registers, fcsr and the vector CSRs are zero;
/// sstatus starts user mode with UXL=64, SPIE set (so sret enables interrupts),
/// FS=Initial and VS=Initial for the zero architectural ordinary state.
@available(macOS 26, *)
public struct RvInitialState {
  public private(set) var gpr = InlineArray<31, UInt64>(repeating: 0)
  public let fp = InlineArray<32, UInt64>(repeating: 0)
  public let sepc: UInt64, userSSP: UInt64
  public let fcsr: UInt64 = 0
  public let sstatus: UInt64 = Rv64SStatus.spie | Rv64SStatus.fsInitial
    | Rv64SStatus.vectorInitial | Rv64SStatus.uxl64

  @_semantics("tarwin.context.any")
  private static func executableLeaf(_ leaf: UInt64?) -> Bool {
    guard let leaf else { return false }
    return leaf & 1 != 0 && leaf & 2 != 0 && leaf & 4 == 0 && leaf & 8 != 0 && leaf & 16 != 0
  }

  @_semantics("tarwin.context.any")
  private static func writableDataLeaf(_ leaf: UInt64?) -> Bool {
    guard let leaf else { return false }
    return leaf & 1 != 0 && leaf & 2 != 0 && leaf & 4 != 0 && leaf & 8 == 0 && leaf & 16 != 0
  }

  /// The leaf that translates one user page whether the memory composition
  /// published it as a base page, a replicated Svnapot translation or a
  /// transparent 2 MiB/1 GiB leaf. RISC-V uses the same R/W/X/U permission
  /// positions at every leaf level, so the caller validates rights after this
  /// lookup rather than accidentally requiring base-page backing.
  @_semantics("tarwin.context.any")
  private static func userLeaf(tables: borrowing RvUserTranslation, _ va: UInt64) -> UInt64? {
    if let leaf = tables.leaf(va) { return leaf }
    if let leaf = tables.largeLeaf(va, level: .page2MiB) { return leaf }
    return tables.largeLeaf(va, level: .page1GiB)
  }

  @_semantics("tarwin.context.any")
  private static func unmappedUserPage(tables: borrowing RvUserTranslation, _ va: UInt64) -> Bool {
    userLeaf(tables: tables, va) == nil
  }

  /// Supply the verified process entry/RX, installed bootstrap channel name,
  /// initialized TCB, committed usable stack and the validated shadow-stack
  /// proof of the same process under exclusive map ownership. This checks
  /// descriptors, minimum guard shape and proof binding, not signatures,
  /// handle rights, TCB contents or shadow-memory publication.
  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing RvUserTranslation, entry: UInt64, imageRX: Range<UInt64>,
    bootstrapChannel: UInt64, stack: Range<UInt64>, tcb: UInt64,
    controlStack: RvInitialControlStack
  ) {
    let page: UInt64 = 4096, guardBytes: UInt64 = 65536
    let ordinary: UInt64 = 1 << 32
    let limit: UInt64 = UInt64(1) << (tables.sv57 ? 56 : 47)
    @_semantics("tarwin.context.any")
    func lowUser(_ address: UInt64) -> Bool { address >= ordinary && address < limit }
    guard bootstrapChannel != 0, entry & 1 == 0, lowUser(entry), imageRX.contains(entry),
      imageRX.lowerBound >= ordinary, imageRX.upperBound <= limit,
      Self.executableLeaf(Self.userLeaf(tables: tables, entry & ~(page - 1))),
      !stack.isEmpty, (stack.lowerBound | stack.upperBound) & (page - 1) == 0,
      stack.lowerBound >= ordinary + guardBytes, stack.upperBound <= limit,
      lowUser(tcb), tcb & 63 == 0, tcb <= limit - 64,
      tcb + 64 <= stack.lowerBound - guardBytes || tcb >= stack.upperBound,
      Self.writableDataLeaf(Self.userLeaf(tables: tables, tcb & ~(page - 1))),
      controlStack.root == tables.physicalRoot,
      controlStack.threadStackBytes == stack.upperBound - stack.lowerBound,
      controlStack.pointer == controlStack.shadow.upperBound
    else { return nil }
    var guardVA = stack.lowerBound - guardBytes
    while guardVA < stack.lowerBound {
      guard Self.unmappedUserPage(tables: tables, guardVA) else { return nil }
      guardVA += page
    }
    var va = stack.lowerBound
    while va < stack.upperBound {
      guard Self.writableDataLeaf(Self.userLeaf(tables: tables, va)) else { return nil }
      va += page
    }
    sepc = entry
    userSSP = controlStack.pointer
    gpr[1] = stack.upperBound  // x2/sp in the x1-based frame array.
    gpr[3] = tcb  // x4/tp.
    gpr[9] = bootstrapChannel  // x10/a0 is the native first argument.
  }

  /// Serialize this validated first-entry state in the exact trap-frame
  /// layout consumed by `tarwin_rv64_sret_frame`.  The caller owns pinned,
  /// private, 16-byte-aligned kernel storage and excludes user access, DMA
  /// and every other CPU until the SRET transition has consumed the frame.
  // Invariant: The guard proved the frame holds
  // `Rv64TrapLayout.allocationSize` bytes at a non-nil 16-byte-aligned base.
  // Every store is below that size: the zero fill, 31 registers from offset
  // 0, the fixed `Rv64TrapLayout` offsets, and 32 words from `f0` (296 + 256
  // = 552). The caller of this `@unsafe` function owns the frame exclusively.
  @_semantics("tarwin.context.any")
  @unsafe public func writeTrapFrame(into frame: UnsafeMutableRawBufferPointer) -> Bool {
    guard frame.count >= Rv64TrapLayout.allocationSize, let base = frame.baseAddress,
      UInt(bitPattern: base) & UInt(Rv64TrapLayout.alignment - 1) == 0
    else { return false }
    for index in 0..<Rv64TrapLayout.allocationSize { unsafe frame[index] = 0 }
    for index in 0..<31 {
      unsafe base.storeBytes(of: gpr[index], toByteOffset: index * 8, as: UInt64.self)
    }
    unsafe base.storeBytes(of: sepc, toByteOffset: Rv64TrapLayout.sepc, as: UInt64.self)
    unsafe base.storeBytes(of: sstatus, toByteOffset: Rv64TrapLayout.sstatus, as: UInt64.self)
    unsafe base.storeBytes(of: fcsr, toByteOffset: Rv64TrapLayout.fcsr, as: UInt64.self)
    unsafe base.storeBytes(of: 1, toByteOffset: Rv64TrapLayout.fromUser, as: UInt64.self)
    for index in 0..<32 {
      unsafe base.storeBytes(of: fp[index], toByteOffset: Rv64TrapLayout.f0 + index * 8, as: UInt64.self)
    }
    unsafe base.storeBytes(of: userSSP, toByteOffset: Rv64TrapLayout.userSSP, as: UInt64.self)
    return true
  }
}
