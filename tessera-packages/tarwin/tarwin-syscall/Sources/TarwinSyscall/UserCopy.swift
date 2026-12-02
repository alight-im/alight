import TarwinABI

/// Architecture-supplied, fault-recoverable unprivileged byte accesses.
/// Implementations execute with the calling process's user address space
/// active and use the mandatory §10.3 mechanism (`ldtr`/`sttr`, SMAP/SUM
/// bracketing after range validation, or the architecture's exact equivalent).
/// A fault is reported as nil/false; it must never enter the kernel's general
/// fault path or touch memory with kernel privileges.
public protocol UserCopyPrimitive {
  func loadUserByte(from address: UInt64) -> UInt8?
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool
  func loadUserWord(from address: UInt64) -> UInt64?
  func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool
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

  func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool {
    for byteIndex in 0..<8 {
      guard storeUserByte(UInt8(truncatingIfNeeded: value >> UInt64(byteIndex * 8)), to: address + UInt64(byteIndex))
      else { return false }
    }
    return true
  }
}

private func zero(_ destination: UnsafeMutableRawBufferPointer) {
  guard destination.baseAddress != nil else { return }
  for index in destination.indices { destination[index] = 0 }
}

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
  guard destination.baseAddress != nil || destination.count == 0 else { return false }
  var index = 0
  while index < destination.count {
    let current = address + UInt64(index)
    let remaining = destination.count - index
    if current & 7 == 0, remaining >= 8 {
      guard let word = primitive.loadUserWord(from: current) else {
        zero(destination)
        return false
      }
      for byteIndex in 0..<8 {
        destination[index + byteIndex] = UInt8(truncatingIfNeeded: word >> UInt64(byteIndex * 8))
      }
      index += 8
    } else {
      guard let byte = primitive.loadUserByte(from: current) else {
        zero(destination)
        return false
      }
      destination[index] = byte
      index += 1
    }
  }
  return true
}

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
  guard source.baseAddress != nil || source.count == 0 else { return false }
  var index = 0
  while index < source.count {
    let current = address + UInt64(index)
    let remaining = source.count - index
    if current & 7 == 0, remaining >= 8 {
      var word: UInt64 = 0
      for byteIndex in 0..<8 {
        word |= UInt64(source[index + byteIndex]) << UInt64(byteIndex * 8)
      }
      guard primitive.storeUserWord(word, to: current) else { return false }
      index += 8
    } else {
      guard primitive.storeUserByte(source[index], to: current) else { return false }
      index += 1
    }
  }
  return true
}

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
  guard destination.baseAddress != nil || destination.count == 0 else { return false }
  for wordIndex in destination.indices {
    guard let value = primitive.loadUserWord(from: address + UInt64(wordIndex) * 8) else {
      for index in destination.indices { destination[index] = 0 }
      return false
    }
    destination[wordIndex] = value
  }
  return true
}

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
  guard source.baseAddress != nil || source.count == 0 else { return false }
  for wordIndex in source.indices {
    guard primitive.storeUserWord(source[wordIndex], to: address + UInt64(wordIndex) * 8) else {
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
  public var domain: Domain
  public var primitive: Primitive
  public var userRange: Range<UInt64>

  public init(domain: Domain, primitive: Primitive, userRange: Range<UInt64>) {
    self.domain = domain
    self.primitive = primitive
    self.userRange = userRange
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    domain.argumentCount(for: number)
  }

  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    copyWordsFromUser(from: address, into: destination, range: userRange, primitive: primitive)
  }

  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    domain.invoke(number: number, words: words)
  }
}
