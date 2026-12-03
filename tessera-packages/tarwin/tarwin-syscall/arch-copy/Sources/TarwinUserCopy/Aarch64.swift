#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  import TarwinArchAarch64
  import TarwinSyscall

  /// The system-call layer's unprivileged accessors on this architecture
  /// (Tarwin §10.3): every access is one of `TarwinArchAarch64`'s fault-recoverable
  /// routines (`ldtr`/`sttr`), so a system call reaches user memory through no
  /// other instruction. `range` is the calling process's user range; the
  /// routines refuse a span outside it before touching memory.
  ///
  /// The composition's fault handler redirects a fault whose program counter
  /// is one of the routines' access instructions to its fixup
  /// (`ArmExpectedUserCopyFaults.fixup(for:)`); any other kernel fault stays
  /// fatal.
  public struct ArchUserCopy: UserCopyPrimitive, Sendable {
    public let range: Range<UInt64>

    @_semantics("tarwin.context.any")
    public init(range: Range<UInt64>) { self.range = range }

    // Invariant: The one-byte buffer is this frame's own variable, alive for
    // the call that fills it.
    public func loadUserByte(from address: UInt64) -> UInt8? {
      var byte: UInt8 = 0
      let loaded = withUnsafeMutableBytes(of: &byte) {
        unsafe armCopyFromUser(userSource: address, range: range, into: $0)
      }
      return loaded ? byte : nil
    }

    // Invariant: The one-byte buffer is this frame's own variable, alive for
    // the call that reads it.
    public func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool {
      withUnsafeBytes(of: value) {
        unsafe armCopyToUser(userDestination: address, range: range, from: $0)
      }
    }

    // Invariant: `word` is this frame's own variable; the aligned form
    // receives its address, the other its eight bytes, and both for the
    // call only. The targets are little-endian, so the bytes are the word.
    public func loadUserWord(from address: UInt64) -> UInt64? {
      guard armUserByteSpanValid(address: address, count: 8, in: range) else { return nil }
      var word: UInt64 = 0
      let loaded =
        address & 7 == 0
        ? unsafe armLoadUserWordUnprivileged(address: address, into: &word)
        : withUnsafeMutableBytes(of: &word) {
          unsafe armCopyFromUser(userSource: address, range: range, into: $0)
        }
      return loaded ? word : nil
    }

    // Invariant: The eight-byte buffer is this frame's own copy of the
    // value, alive for the call that reads it.
    public func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
      guard armUserByteSpanValid(address: address, count: 8, in: range) else { return false }
      if address & 7 == 0 {
        return unsafe armStoreUserWordUnprivileged(address: address, value: value)
      }
      return withUnsafeBytes(of: value) {
        unsafe armCopyToUser(userDestination: address, range: range, from: $0)
      }
    }

    // Invariant: The caller's kernel buffer is handed on unchanged under the
    // routine's own contract.
    public func loadUserBytes(
      from address: UInt64, into destination: UnsafeMutableRawBufferPointer
    ) -> Bool {
      unsafe armCopyFromUser(userSource: address, range: range, into: destination)
    }

    // Invariant: The caller's kernel buffer is handed on unchanged under the
    // routine's own contract.
    public func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
      unsafe armCopyToUser(userDestination: address, range: range, from: source)
    }
  }

  /// The access instructions of the routines `ArchUserCopy` runs, each with
  /// the address its fault resumes at. The composition makes one at boot
  /// and its kernel-mode fault handler asks it before treating a fault as
  /// the kernel's own (Tarwin §10.3): a fault at any other address is not a
  /// user-copy fault, whatever address it touched.
  public struct ArchUserCopyFaults: Sendable {
    public let expected: ArmExpectedUserCopyFaults

    /// Read the linked addresses of the routines in this image.
    // Invariant: The words are this frame's own tuple, exactly as many as
    // the architecture's table has, alive for the two calls that use them.
    @_semantics("tarwin.context.any")
    public init?() {
      var words: (
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
        UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
      ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
      let made: ArmExpectedUserCopyFaults? = withUnsafeMutableBytes(of: &words) { raw in
        let buffer = unsafe raw.bindMemory(to: UInt64.self)
        guard unsafe armPopulateExpectedUserCopyFaults(into: buffer) else { return nil }
        return unsafe ArmExpectedUserCopyFaults(populatedWords: UnsafeBufferPointer(buffer))
      }
      guard let made else { return nil }
      expected = made
    }

    /// Where a fault taken at `programCounter` resumes, or nil when that is
    /// not one of the routines' user accesses.
    @_semantics("tarwin.context.any")
    public func fixup(for programCounter: UInt64) -> UInt64? {
      expected.fixup(for: programCounter)
    }
  }
#endif
