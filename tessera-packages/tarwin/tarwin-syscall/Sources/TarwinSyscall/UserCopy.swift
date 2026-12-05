import TarwinABI

/// Architecture-supplied, fault-recoverable unprivileged byte accesses.
/// Implementations execute with the calling process's user address space
/// active and use the mandatory §10.3 mechanism (`ldtr`/`sttr`, SMAP/SUM
/// bracketing after range validation, or the architecture's exact equivalent).
/// A fault is reported as nil/false; it must never enter the kernel's general
/// fault path or touch memory with kernel privileges.
public protocol UserCopyPrimitive {
  /// Load one byte from user memory without entering the kernel fault path.
  ///
  /// The implementation executes with the calling process's user address
  /// space active and returns nil when the unprivileged access faults.
  func loadUserByte(from address: UInt64) -> UInt8?
  /// Store one byte to user memory without kernel privileges.
  ///
  /// The result is false when the access faults; no kernel exception state or
  /// general fault handler may be involved.
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool
  /// Load one little-endian machine word from user memory.
  ///
  /// Architectures should implement this as one unprivileged wide access.
  /// The correctness fallback composes it from byte accesses for primitive
  /// implementations that cannot yet do so.
  func loadUserWord(from address: UInt64) -> UInt64?
  /// Store one little-endian machine word to user memory.
  ///
  /// The result is false when the unprivileged access faults. A failure may
  /// occur after a partial hardware write only when the architecture itself
  /// exposes that behavior.
  func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool
  /// Fill `destination`, kernel storage, from user memory at `address` in
  /// one fault-recoverable pass. The span has already been checked against
  /// the process's user range; false means an access faulted, and the
  /// destination's contents are then unspecified (the caller zeroes them).
  /// An architecture overrides this with its copy routine, so a large copy
  /// is one bracketed loop and not one call per word (Tarwin §10.3).
  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool
  /// Write `source`, kernel storage, to user memory at `address` in one
  /// fault-recoverable pass; a prefix may have been written when it fails.
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool
}

public extension UserCopyPrimitive {
  /// Correctness fallback for a primitive that has only byte fixups. Shipping
  /// implementations override the word hooks with one unprivileged wide access,
  /// keeping large copies proportional to machine words rather than bytes.
  func loadUserWord(from address: UInt64) -> UInt64? {
    var value: UInt64 = 0
    for byteIndex in 0..<8 {
      guard let byte = loadUserByte(from: address + UInt64(byteIndex)) else { return nil }
      value |= UInt64(byte) << UInt64(byteIndex * 8)
    }
    return value
  }

  /// Correctness fallback that stores one word as eight little-endian byte
  /// accesses.
  ///
  /// Shipping implementations override this hook with one unprivileged wide
  /// access so large copies stay proportional to machine words rather than
  /// bytes. A false result means one of the byte stores faulted.
  func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
    for byteIndex in 0..<8 {
      guard storeUserByte(UInt8(truncatingIfNeeded: value >> UInt64(byteIndex * 8)), to: address + UInt64(byteIndex))
      else { return false }
    }
    return true
  }
}

// Invariant: Every index comes from the buffer's own `indices`.
private func zero(_ destination: UnsafeMutableRawBufferPointer) {
  guard unsafe destination.baseAddress != nil else { return }
  for index in destination.indices { unsafe destination[index] = 0 }
}

public extension UserCopyPrimitive {
  /// Correctness fallback for a primitive that has only single accesses:
  /// aligned words where eight bytes remain, bytes at the edges.
  // Invariant: `destination` is the caller's kernel storage; `index` stays
  // below `destination.count`, and a word is written only when eight bytes
  // remain. The user address is never turned into a pointer.
  func loadUserBytes(
    from address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    var index = 0
    while index < destination.count {
      let current = address &+ UInt64(index)
      if current & 7 == 0, destination.count - index >= 8 {
        guard let word = loadUserWord(from: current) else { return false }
        for byteIndex in 0..<8 {
          unsafe destination[index + byteIndex] = UInt8(
            truncatingIfNeeded: word >> UInt64(byteIndex * 8))
        }
        index += 8
      } else {
        guard let byte = loadUserByte(from: current) else { return false }
        unsafe destination[index] = byte
        index += 1
      }
    }
    return true
  }

  /// Correctness fallback that writes a byte buffer through aligned word
  /// stores where possible and byte stores at the edges.
  ///
  /// The source must be kernel storage. This fallback never constructs a
  /// Swift pointer from the user integer address; every access goes through
  /// the architecture's fault-recoverable primitive.
  // Invariant: `source` is the caller's kernel storage; `index` stays below
  // `source.count`, and a word is read only when eight bytes remain. The user
  // address is never turned into a pointer.
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool {
    var index = 0
    while index < source.count {
      let current = address &+ UInt64(index)
      if current & 7 == 0, source.count - index >= 8 {
        var word: UInt64 = 0
        for byteIndex in 0..<8 {
          unsafe word |= UInt64(source[index + byteIndex]) << UInt64(byteIndex * 8)
        }
        guard storeUserWord(word, to: current) else { return false }
        index += 8
      } else {
        guard unsafe storeUserByte(source[index], to: current) else { return false }
        index += 1
      }
    }
    return true
  }
}

// Invariant: `destination` is the caller's kernel storage, handed on unchanged
// to the primitive after its span was checked against the user range. The
// user address is never turned into a pointer; it goes to the
// fault-recoverable primitive.
/// Copy bytes from user memory into private kernel storage. On a fault the
/// entire destination is zeroed before failure is reported: a caller can never
/// mistake one user's partially copied argument or output structure for a
/// valid kernel object. A zero-length copy performs no user access.
public func copyBytesFromUser<P: UserCopyPrimitive>(
  from address: UInt64,
  into destination: UnsafeMutableRawBufferPointer,
  range: Range<UInt64>,
  primitive: borrowing P
) -> Bool {
  guard userBufferInRange(address, UInt64(destination.count), range.lowerBound, range.upperBound)
  else { return false }
  guard unsafe destination.baseAddress != nil || destination.count == 0 else { return false }
  guard destination.count != 0 else { return true }
  guard unsafe primitive.loadUserBytes(from: address, into: destination) else {
    unsafe zero(destination)
    return false
  }
  return true
}

// Invariant: `source` is the caller's kernel storage, handed on unchanged to
// the primitive after its span was checked against the user range. The user
// address is never turned into a pointer; it goes to the fault-recoverable
// primitive.
/// Copy bytes from private kernel storage to user memory. A fault can leave
/// earlier bytes written, just as the hardware copy itself can; the caller
/// reports InvalidArgument for the operation as a whole and never treats the
/// user-visible prefix as a successful result.
public func copyBytesToUser<P: UserCopyPrimitive>(
  to address: UInt64,
  from source: UnsafeRawBufferPointer,
  range: Range<UInt64>,
  primitive: borrowing P
) -> Bool {
  guard userBufferInRange(address, UInt64(source.count), range.lowerBound, range.upperBound)
  else { return false }
  guard unsafe source.baseAddress != nil || source.count == 0 else { return false }
  guard source.count != 0 else { return true }
  return unsafe primitive.storeUserBytes(source, to: address)
}

// Invariant: Every index into `destination`, the caller's kernel storage, comes
// from its own `indices`. The user address is never turned into a pointer; it
// goes to the fault-recoverable primitive.
/// Copy syscall argument words. Argument blocks are arrays of little-endian
/// eight-byte slots on Tarwin's little-endian targets. The address of every
/// block is eight-byte aligned by Appendix A.3 even though arbitrary user
/// buffers are byte granular. On a fault every output word is zeroed.
public func copyWordsFromUser<P: UserCopyPrimitive>(
  from address: UInt64,
  into destination: UnsafeMutableBufferPointer<UInt64>,
  range: Range<UInt64>,
  primitive: borrowing P
) -> Bool {
  guard destination.count <= Int(UInt64.max / 8) else { return false }
  let byteCount = UInt64(destination.count) * 8
  guard destination.count == 0 || address & 7 == 0,
    userBufferInRange(address, byteCount, range.lowerBound, range.upperBound)
  else { return false }
  guard unsafe destination.baseAddress != nil || destination.count == 0 else { return false }
  for wordIndex in destination.indices {
    guard let value = primitive.loadUserWord(from: address + UInt64(wordIndex) * 8) else {
      for index in destination.indices { unsafe destination[index] = 0 }
      return false
    }
    unsafe destination[wordIndex] = value
  }
  return true
}

// Invariant: Every index into `source`, the caller's kernel storage, comes from
// its own `indices`. The user address is never turned into a pointer; it goes
// to the fault-recoverable primitive.
/// Write syscall result or structure words as little-endian eight-byte slots.
/// Partial writes before a fault are not undone; the failed syscall status is
/// the only authoritative result.
public func copyWordsToUser<P: UserCopyPrimitive>(
  to address: UInt64,
  from source: UnsafeBufferPointer<UInt64>,
  range: Range<UInt64>,
  primitive: borrowing P
) -> Bool {
  guard source.count <= Int(UInt64.max / 8) else { return false }
  let byteCount = UInt64(source.count) * 8
  guard source.count == 0 || address & 7 == 0,
    userBufferInRange(address, byteCount, range.lowerBound, range.upperBound)
  else { return false }
  guard unsafe source.baseAddress != nil || source.count == 0 else { return false }
  for wordIndex in source.indices {
    guard unsafe primitive.storeUserWord(source[wordIndex], to: address + UInt64(wordIndex) * 8) else {
      return false
    }
  }
  return true
}

/// Call-provider adapter that performs the dispatcher's argument-block copy
/// through the architecture primitive. Domain providers therefore never see a
/// user pointer and never need their own tail-copy implementation when this
/// adapter is installed at composition. Invocation and call-number metadata
/// remain with the wrapped domain provider.
public struct UserCopyProvider<Domain: CallProvider, Primitive: UserCopyPrimitive>: CallProvider {
  /// The domain provider that owns call metadata and invocation behavior.
  public var domain: Domain
  /// Architecture primitive used for every unprivileged user-memory access.
  public var primitive: Primitive
  /// Inclusive-exclusive user address range accepted for argument-block
  /// copies in the current process.
  public var userRange: Range<UInt64>

  /// Install the copy adapter around one domain provider.
  ///
  /// The adapter does not take over authority decisions or invocation. It only
  /// validates and performs the dispatcher's tail-copy operation through
  /// `primitive` before forwarding invocations unchanged to `domain`.
  public init(domain: Domain, primitive: Primitive, userRange: Range<UInt64>) {
    self.domain = domain
    self.primitive = primitive
    self.userRange = userRange
  }

  /// Return the wrapped domain provider's static argument count for `number`.
  public func argumentCount(for number: UInt64) -> UInt32? {
    domain.argumentCount(for: number)
  }

  /// Copy the system-call argument tail through the configured architecture
  /// primitive after validating it against `userRange`.
  ///
  /// On failure every destination word is zeroed by `copyWordsFromUser`; the
  /// wrapped domain provider is not involved in copying.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    // Invariant: The dispatcher's kernel buffer is handed on unchanged under
    // copyWordsFromUser's contract.
    unsafe copyWordsFromUser(from: address, into: destination, range: userRange, primitive: primitive)
  }

  /// Invoke the wrapped domain provider unchanged.
  ///
  /// The adapter adds no authority and no result translation: invocation,
  /// call-specific validation and the returned status remain entirely owned by
  /// `domain`.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    // Invariant: The dispatcher's kernel buffer is handed on unchanged to the
    // wrapped provider.
    unsafe domain.invoke(number: number, words: words)
  }
}
