/// Bounded view of the architectural state saved by the aarch64 vector entry.
/// The backing frame is pinned kernel memory owned by the interrupted thread
/// or stop path; callers must hold that ownership for the view's whole use.
///
/// Synchronous dispatch may update only x0...x3 as call results. The rest of
/// the interrupted state is immutable here so a dispatcher cannot accidentally
/// resume user execution with registers it did not deliberately reconstruct.
public struct ArmTrapFrame: ~Copyable {
  private let bytes: UnsafeMutableRawBufferPointer

  @unsafe public init?(bytes: UnsafeMutableRawBufferPointer) {
    guard bytes.count >= ArmTrapLayout.size, let base = bytes.baseAddress,
      UInt(bitPattern: base) & 15 == 0
    else { return nil }
    self.bytes = bytes
  }

  private func loadWord(_ offset: Int) -> UInt64 {
    bytes.baseAddress!.load(fromByteOffset: offset, as: UInt64.self)
  }

  private func storeWord(_ offset: Int, _ value: UInt64) {
    bytes.baseAddress!.storeBytes(of: value, toByteOffset: offset, as: UInt64.self)
  }

  /// Read interrupted x0...x30.
  public func integerRegister(_ index: Int) -> UInt64? {
    guard index >= 0, index < 31 else { return nil }
    return loadWord(index * 8)
  }

  /// Update one syscall result register. The architecture entry contract
  /// permits x0...x3 alone to change during synchronous dispatch.
  @discardableResult
  public mutating func setResultRegister(_ index: Int, _ value: UInt64) -> Bool {
    guard index >= 0, index < 4 else { return false }
    storeWord(index * 8, value)
    return true
  }

  public var stackPointer: UInt64 { loadWord(ArmTrapLayout.sp) }
  public var exceptionLink: UInt64 { loadWord(ArmTrapLayout.elr) }
  public var savedProgramState: UInt64 { loadWord(ArmTrapLayout.spsr) }
  public var exceptionSyndrome: ArmExceptionSyndrome {
    ArmExceptionSyndrome(rawValue: loadWord(ArmTrapLayout.esr))
  }

  /// FAR_EL2 captured at entry. It is present only when this view covers the
  /// assembly's complete 848-byte trap allocation; a caller that deliberately
  /// passes just the 832-byte architectural state cannot prove the metadata
  /// word is in bounds, so absence is explicit rather than a zero invention.
  public var faultAddress: UInt64? {
    bytes.count >= ArmTrapLayout.allocationSize ? loadWord(ArmTrapLayout.faultAddress) : nil
  }

  public var userThreadPointer: UInt64 { loadWord(ArmTrapLayout.tpidr) }
  public var floatingPointControl: UInt64 { loadWord(ArmTrapLayout.fpcr) }
  public var floatingPointStatus: UInt64 { loadWord(ArmTrapLayout.fpsr) }

  /// The interrupted user thread's GCSPR_EL0 when FEAT_GCS is active, zero
  /// when the machine-wide feature gate is absent. The entry assembly owns the
  /// hardware feature distinction; consumers must not treat zero as a valid
  /// user continuation pointer.
  public var userGCSPointer: UInt64 { loadWord(ArmTrapLayout.userGCSPointer) }

  /// One 64-bit half of an interrupted q register, in assembly save order.
  public func vectorHalf(_ index: Int) -> UInt64? {
    guard index >= 0, index < 64 else { return nil }
    return loadWord(ArmTrapLayout.vectors + index * 8)
  }

  /// The low exception-level bits of SPSR. Zero is EL0t.
  public var exceptionLevel: UInt8 { UInt8(savedProgramState & 0xf) }
  public var isUserException: Bool { exceptionLevel == 0 }

  /// Interrupt mask bits preserved from the interrupted context. Entry itself
  /// runs masked; these bits describe state to restore at eret, not live DAIF.
  public var savedInterruptMask: UInt8 { UInt8((savedProgramState >> 6) & 0xf) }

  /// Validate the fixed architectural invariants a user trap frame must have
  /// before a dispatch result may resume it. This is intentionally narrow: it
  /// proves only the frame encoding, not process memory or authority.
  public var canResumeUser: Bool {
    isUserException && exceptionLink & 3 == 0 && stackPointer & 15 == 0
      && !exceptionSyndrome.hasReservedBits
  }
}
