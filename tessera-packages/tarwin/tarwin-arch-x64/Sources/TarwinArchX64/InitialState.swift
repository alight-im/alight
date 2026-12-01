/// First user-thread state only, never a frame for resuming a trapped thread.
/// The XSAVE image has a zero XSTATE_BV so XRSTOR initializes the x87 state,
/// XMM registers and AVX high lanes. Standard-form XRSTOR still loads MXCSR
/// from the legacy image even when the SSE component bit is clear, so word 3
/// carries the reset MXCSR value; user entry therefore starts in the
/// architecture's reset floating-point state rather than inheriting kernel or
/// image-loader state.
@available(macOS 26, *)
public struct X64InitialState {
  public private(set) var gpr = InlineArray<16, UInt64>(repeating: 0)
  public private(set) var xsaveWords = InlineArray<128, UInt64>(repeating: 0)
  public let rip: UInt64, rsp: UInt64
  public let rflags: UInt64 = 0x202
  public let cs: UInt64 = X64SegmentLayout.userCode
  public let ss: UInt64 = X64SegmentLayout.userData

  @_semantics("tarwin.context.any")
  private static func executableLeaf(_ leaf: UInt64?) -> Bool {
    guard let leaf else { return false }
    return leaf & 1 != 0 && leaf & 4 != 0 && leaf & 2 == 0 && leaf & (1 << 63) == 0
  }

  @_semantics("tarwin.context.any")
  private static func writableDataLeaf(_ leaf: UInt64?) -> Bool {
    guard let leaf else { return false }
    return leaf & 1 != 0 && leaf & 4 != 0 && leaf & 2 != 0 && leaf & (1 << 63) != 0
  }

  @_semantics("tarwin.context.any")
  private static func unmappedUserPage(tables: borrowing X64UserTranslation, _ va: UInt64) -> Bool {
    let base2MiB = va & ~(X64LargePageLevel.page2MiB.bytes - 1)
    let base1GiB = va & ~(X64LargePageLevel.page1GiB.bytes - 1)
    return tables.leaf(va) == nil
      && tables.largeLeaf(base2MiB, level: .page2MiB) == nil
      && tables.largeLeaf(base1GiB, level: .page1GiB) == nil
  }

  /// Supply the verified process entry/RX, installed bootstrap channel name,
  /// initialized TCB and committed usable stack from the same process under
  /// exclusive map ownership.  This checks descriptors and minimum guard
  /// shape, not image signatures, handle rights, TCB contents or CET policy.
  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing X64UserTranslation, entry: UInt64, imageRX: Range<UInt64>,
    bootstrapChannel: UInt64, stack: Range<UInt64>, tcb: UInt64
  ) {
    let page: UInt64 = 4096, guardBytes: UInt64 = 65536
    let ordinary: UInt64 = 1 << 32
    let limit: UInt64 = UInt64(1) << (tables.la57 ? 56 : 47)
    guard bootstrapChannel != 0,
      x64CanonicalUserAddress(entry, la57: tables.la57), imageRX.contains(entry),
      imageRX.lowerBound >= ordinary, imageRX.upperBound <= limit,
      Self.executableLeaf(tables.leaf(entry & ~(page - 1))),
      !stack.isEmpty, (stack.lowerBound | stack.upperBound) & (page - 1) == 0,
      stack.lowerBound >= ordinary + guardBytes, stack.upperBound <= limit,
      x64CanonicalUserAddress(tcb, la57: tables.la57), tcb & 63 == 0,
      tcb <= limit - 64,
      tcb + 64 <= stack.lowerBound - guardBytes || tcb >= stack.upperBound,
      Self.writableDataLeaf(tables.leaf(tcb & ~(page - 1)))
    else { return nil }
    var guardVA = stack.lowerBound - guardBytes
    while guardVA < stack.lowerBound {
      guard Self.unmappedUserPage(tables: tables, guardVA) else { return nil }
      guardVA += page
    }
    var va = stack.lowerBound
    while va < stack.upperBound {
      guard Self.writableDataLeaf(tables.leaf(va)) else { return nil }
      va += page
    }
    rip = entry
    rsp = stack.upperBound
    gpr[5] = bootstrapChannel  // rdi is the native first-argument register.
    gpr[7] = rsp
    // MXCSR is bytes 24 through 27 of the legacy XSAVE image, in word 3 here.
    // Standard-form XRSTOR always consumes that field when SSE is requested,
    // even while the clear XSTATE_BV bit initializes the XMM registers.
    xsaveWords[3] = 0x1f80
  }

  /// Serialize this validated first-entry state in the exact trap-frame
  /// layout consumed by `tarwin_x64_iret_frame`.  The caller owns pinned,
  /// private, 64-byte-aligned kernel storage and excludes user access, DMA
  /// and every other CPU until the IRET transition has consumed the frame.
  // Invariant: The guard proved the frame holds
  // `X64TrapLayout.allocationSize` bytes at a non-nil 64-byte-aligned base.
  // Every store is below that size: the zero fill, 16 registers from offset
  // 0, the fixed `X64TrapLayout` offsets, and 128 words from `xsave` (256 +
  // 1024 = 1280). The caller of this `@unsafe` function owns the frame
  // exclusively.
  @_semantics("tarwin.context.any")
  @unsafe public func writeTrapFrame(into frame: UnsafeMutableRawBufferPointer) -> Bool {
    guard frame.count >= X64TrapLayout.allocationSize, let base = frame.baseAddress,
      UInt(bitPattern: base) & UInt(X64TrapLayout.alignment - 1) == 0
    else { return false }
    for index in 0..<X64TrapLayout.allocationSize { unsafe frame[index] = 0 }
    for index in 0..<16 {
      unsafe base.storeBytes(of: gpr[index], toByteOffset: index * 8, as: UInt64.self)
    }
    unsafe base.storeBytes(of: rip, toByteOffset: X64TrapLayout.rip, as: UInt64.self)
    unsafe base.storeBytes(of: rflags, toByteOffset: X64TrapLayout.rflags, as: UInt64.self)
    unsafe base.storeBytes(of: cs, toByteOffset: X64TrapLayout.cs, as: UInt64.self)
    unsafe base.storeBytes(of: ss, toByteOffset: X64TrapLayout.ss, as: UInt64.self)
    unsafe base.storeBytes(of: X64TrapLayout.syscallVector, toByteOffset: X64TrapLayout.vector, as: UInt64.self)
    unsafe base.storeBytes(of: 1, toByteOffset: X64TrapLayout.fromUser, as: UInt64.self)
    for index in 0..<128 {
      unsafe base.storeBytes(
        of: xsaveWords[index], toByteOffset: X64TrapLayout.xsave + index * 8, as: UInt64.self)
    }
    return true
  }
}
