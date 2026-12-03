/// The words of the state block the guest-entry assembly exchanges with the
/// hart, after the 32 integer registers x0 to x31 that open it (x0's word is
/// never read or written).
///
/// `pc`, `hstatus` and `sstatus` are read on entry and written at the exit;
/// the remaining words receive the trap's description.
public enum RvGuestRunWord: Int, Sendable {
  case pc = 32
  case hstatus, sstatus, scause, stval, htval, htinst

  /// Words in a state block.
  public static let count = RvGuestRunWord.htinst.rawValue + 1

  /// hstatus.SPV: the `sret` that ends the entry goes to the guest.
  public static let previousVirtualization: UInt64 = 1 << 7

  /// Whether a state block of this size holding this hstatus can be run:
  /// without SPV the entry's `sret` would continue in the host itself, at
  /// the guest's pc with the guest's registers.
  @_semantics("tarwin.context.any")
  public static func admits(wordCount: Int, hstatus: UInt64) -> Bool {
    wordCount == count && hstatus & previousVirtualization != 0
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_guest_run")
  @_semantics("tarwin.context.any")
  private func guestRun(_ state: UnsafeMutablePointer<UInt64>)

  /// Run the guest `state` describes until the next trap into HS-mode.
  ///
  /// The caller has interrupts disabled and has written hgatp, the VS-mode
  /// CSRs and the delegation and interrupt state; floating-point, vector and
  /// shadow-stack state are the caller's to switch around the call. `state`
  /// is laid out as `RvGuestRunWord` describes and is updated at the exit.
  /// tp holds this hart's installed control block: the entry and the exit
  /// each run the predictor overwrite its speculation word names (Tarwin
  /// section 25.8, guest to host).
  /// Returns false, running nothing, when `RvGuestRunWord.admits` refuses it.
  // Invariant: The guard proved the block holds exactly
  // `RvGuestRunWord.count` words before the hstatus word, whose index is
  // below that count, is read; the assembly routine reads and writes exactly
  // those words. The caller of this `@unsafe` function owns the block and has
  // interrupts disabled.
  @_semantics("tarwin.context.any")
  @unsafe public func rvRunGuest(state: UnsafeMutableBufferPointer<UInt64>) -> Bool {
    guard let base = state.baseAddress, state.count == RvGuestRunWord.count,
      unsafe RvGuestRunWord.admits(
        wordCount: state.count, hstatus: state[RvGuestRunWord.hstatus.rawValue])
    else { return false }
    unsafe guestRun(base)
    return true
  }
#endif
