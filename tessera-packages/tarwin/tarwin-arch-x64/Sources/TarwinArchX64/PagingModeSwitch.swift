// Selecting five-level paging on the boot CPU (Tarwin section 5.1: LA57 is
// used when present; section 13: the address space is 2^56 with it).
//
// The boot loader enters the kernel in four-level long mode (section 6.6)
// and CR4.LA57 cannot change while paging is on. The CPU therefore leaves
// long mode for a few instructions: compatibility mode, paging off, LA57 on,
// the five-level root in CR3, paging on, 64-bit mode again. That runs from
// one page below 4 GiB which the composition fills from the assembly's
// template and publishes with `X64FiveLevelSwitch.encode`. Two roots map
// that page at its own address: a four-level hop root, which replaces the
// boot loader's tables first, and the five-level transition root, whose
// upper half is the kernel's. Decision AX-063.

/// The published form of the paging-mode switch page. The offsets are the
/// contract with `tarwin_x64_five_level_switch_start` in `Entry.S`.
public enum X64FiveLevelSwitch {
  public static let pageBytes = 4096
  public static let magic: UInt32 = 0x3735_5854  // "TX57" in little-endian bytes
  public static let magicOffset = 0x08
  public static let rootOffset = 0x10
  public static let continuationOffset = 0x18
  public static let stackTopOffset = 0x20
  public static let argumentOffset = 0x28
  public static let far32Offset = 0x30
  public static let far64Offset = 0x38
  public static let descriptorRegisterOffset = 0x40
  public static let descriptorsOffset = 0x50
  public static let codeOffset = 0x70
  /// Selectors of the template's own descriptor table. The continuation
  /// starts on them and loads the kernel's tables before anything else.
  public static let code32Selector: UInt16 = 0x08
  public static let dataSelector: UInt16 = 0x10
  public static let code64Selector: UInt16 = 0x18

  /// The facts the 32-bit part depends on. `physical` is where the page
  /// lies and runs; `root` is the five-level root. Both are loaded as 32-bit
  /// values. The continuation and stack are addresses in the five-level
  /// kernel half; `entry32` and `entry64` are the template's far targets,
  /// as offsets into the page.
  @_semantics("tarwin.context.any")
  public static func valid(
    physical: UInt64, root: UInt64, continuation: UInt64, stackTop: UInt64,
    entry32: UInt16, entry64: UInt16
  ) -> Bool {
    let low = UInt64(1) << 32
    return physical != 0 && physical & 4095 == 0 && physical < low
      && root != 0 && root & 4095 == 0 && root < low && root != physical
      && x64CanonicalKernelAddress(continuation, la57: true)
      && stackTop != 0 && stackTop & 15 == 0
      && x64CanonicalKernelAddress(stackTop &- 1, la57: true)
      && Int(entry32) >= codeOffset && Int(entry64) >= codeOffset
      && Int(entry32) < pageBytes && Int(entry64) < pageBytes && entry32 != entry64
  }

  /// Publish the switch in a page already holding the template's bytes.
  /// Only the fields are written; the template's code and descriptors are
  /// part of the page. false means nothing was written.
  // Invariant: The guard proved the page holds `pageBytes` bytes at a non-
  // nil base, and every offset written (the `…Offset` constants plus at
  // most 8) lies inside it. The caller owns the page and no CPU executes
  // it.
  @_semantics("tarwin.context.any")
  public static func encode(
    into page: UnsafeMutableRawBufferPointer, physical: UInt64, root: UInt64,
    continuation: UInt64, stackTop: UInt64, argument: UInt64, entry32: UInt16, entry64: UInt16
  ) -> Bool {
    guard page.count >= pageBytes, let base = page.baseAddress,
      valid(
        physical: physical, root: root, continuation: continuation, stackTop: stackTop,
        entry32: entry32, entry64: entry64),
      unsafe UInt32(littleEndian: base.loadUnaligned(fromByteOffset: magicOffset, as: UInt32.self))
        == magic
    else { return false }
    @_semantics("tarwin.context.any")
    func write64(_ value: UInt64, at offset: Int) {
      unsafe base.storeBytes(of: value.littleEndian, toByteOffset: offset, as: UInt64.self)
    }
    @_semantics("tarwin.context.any")
    func writeFar(_ target: UInt16, at offset: Int) {
      // The selector after the offset is the template's.
      let address = UInt32(truncatingIfNeeded: physical) &+ UInt32(target)
      unsafe base.storeBytes(of: address.littleEndian, toByteOffset: offset, as: UInt32.self)
    }
    write64(root, at: rootOffset)
    write64(continuation, at: continuationOffset)
    write64(stackTop, at: stackTopOffset)
    write64(argument, at: argumentOffset)
    writeFar(entry32, at: far32Offset)
    writeFar(entry64, at: far64Offset)
    // The limit word of the descriptor-table register image is the
    // template's; its base follows.
    write64(physical &+ UInt64(descriptorsOffset), at: descriptorRegisterOffset + 2)
    return true
  }

  /// Read a publication back, for tests and boot diagnostics.
  // Invariant: The guard proved the page holds `pageBytes` bytes at a non-
  // nil base before the first load, every offset read lies inside it, and
  // `loadUnaligned` makes no alignment demand.
  @_semantics("tarwin.context.any")
  public static func decode(
    _ page: UnsafeRawBufferPointer
  ) -> (
    root: UInt64, continuation: UInt64, stackTop: UInt64, argument: UInt64,
    far32: UInt32, far64: UInt32, descriptors: UInt64
  )? {
    guard page.count >= pageBytes, let base = page.baseAddress,
      unsafe UInt32(littleEndian: base.loadUnaligned(fromByteOffset: magicOffset, as: UInt32.self))
        == magic
    else { return nil }
    @_semantics("tarwin.context.any")
    func read64(_ offset: Int) -> UInt64 {
      unsafe UInt64(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
    }
    @_semantics("tarwin.context.any")
    func read32(_ offset: Int) -> UInt32 {
      unsafe UInt32(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }
    return (
      read64(rootOffset), read64(continuationOffset), read64(stackTopOffset),
      read64(argumentOffset), read32(far32Offset), read32(far64Offset),
      read64(descriptorRegisterOffset + 2)
    )
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_five_level_switch_address")
  private func fiveLevelSwitchAddress() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_five_level_switch_bytes")
  private func fiveLevelSwitchBytes() -> UInt32
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_five_level_switch_targets")
  private func fiveLevelSwitchTargets() -> UInt32
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_enter_five_level") private func enterFiveLevel(
    _ hopRoot: UInt64, _ switchPage: UInt64
  ) -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_enter_five_level_start_address")
  private func enterFiveLevelStart() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_enter_five_level_end_address")
  private func enterFiveLevelEnd() -> UInt64
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_x64_read_cr4") private func readCR4ForModeSwitch() -> UInt64

  /// Whether this CPU runs in five-level paging now. A CPU the firmware
  /// already left in that mode needs no switch; one that has five-level
  /// paging (`X64ProcessorFeatures.la57`) and is not in it is moved by
  /// `x64EnterFiveLevelTranslation`.
  @_semantics("tarwin.context.any")
  public func x64FiveLevelPagingActive() -> Bool {
    readCR4ForModeSwitch() & X64CR4.la57 != 0
  }

  /// Fill `page`, which lies at `physical` below 4 GiB, with the switch
  /// template and publish the switch to `transition`, the five-level root
  /// under construction. The root must already hold the kernel half and
  /// identity-map `physical`; it stays valid after this call and is finished
  /// by its owner as usual. false means the publication is not usable; the
  /// page's content is then unspecified.
  // Invariant: The template lies in the kernel image between the two
  // addresses the assembly reports and is read only; the guard proved the
  // page holds a whole page, so the copy of at most that many bytes stays
  // inside both. The caller of this `@unsafe` function vouches the page is
  // exclusively owned, at `physical`, and executed by no CPU.
  @_semantics("tarwin.context.any")
  @unsafe public func x64PublishFiveLevelSwitch(
    into page: UnsafeMutableRawBufferPointer, physical: UInt64,
    transition: borrowing X64TransitionTranslation, continuation: UInt64, stackTop: UInt64,
    argument: UInt64
  ) -> Bool {
    let length = Int(fiveLevelSwitchBytes())
    guard page.count >= X64FiveLevelSwitch.pageBytes, let base = page.baseAddress,
      length <= X64FiveLevelSwitch.pageBytes,
      transition.la57, transition.hasKernelHalf, transition.mapsIdentityCode(physical),
      let template = unsafe UnsafeRawPointer(bitPattern: UInt(fiveLevelSwitchAddress()))
    else { return false }
    unsafe base.copyMemory(from: template, byteCount: length)
    var offset = length
    while offset < X64FiveLevelSwitch.pageBytes {
      unsafe base.storeBytes(of: 0xf4, toByteOffset: offset, as: UInt8.self)  // HLT
      offset += 1
    }
    let targets = fiveLevelSwitchTargets()
    return unsafe X64FiveLevelSwitch.encode(
      into: page, physical: physical, root: transition.physicalRoot,
      continuation: continuation, stackTop: stackTop, argument: argument,
      entry32: UInt16(truncatingIfNeeded: targets), entry64: UInt16(truncatingIfNeeded: targets >> 16))
  }

  /// Map the pages holding the routine that starts the switch into the hop
  /// root at the addresses they run at now. Called on the boot loader's
  /// identity map, where those addresses are physical.
  @_semantics("tarwin.context.any")
  public func x64MapFiveLevelEnter(into hop: inout X64TransitionTranslation) -> Bool {
    x64MapIdentityCode(from: enterFiveLevelStart(), to: enterFiveLevelEnd(), into: &hop)
  }

  /// Move the boot CPU from four-level to five-level paging and continue at
  /// the continuation the switch page publishes, on its stack, with its
  /// argument, in the five-level kernel half. The continuation runs on the
  /// switch page's descriptor table and under the transition root; it loads
  /// the kernel's GDT and IDT, reloads every segment register from them, and
  /// then calls `x64RetireTransitionRoot`.
  /// Does not return on success. false means nothing changed: interrupts are
  /// on, PCIDs or five-level paging are already on, a supervisor shadow
  /// stack is active, or the CPU has no five-level paging.
  // Invariant: The hop root is finished, so it identity-maps the switch
  // page; the caller of this `@unsafe` function vouches that the page was
  // published by `x64PublishFiveLevelSwitch`, that `x64MapFiveLevelEnter`
  // mapped this routine into the hop root, that the published root maps the
  // continuation executable and the stack writable, and that nothing still
  // needs the boot loader's tables.
  @_semantics("tarwin.context.any")
  @unsafe public func x64EnterFiveLevelTranslation(hop: borrowing X64FinishedHopRoot) -> Bool {
    enterFiveLevel(hop.physical, hop.switchPage) != 0
  }
#endif
