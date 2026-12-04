/// A boot service's name: the boot-set program name of one of the early
/// processes of Tarwin section 6.1 (`tessera.init`, `devicekit.manager`, the
/// boot-device storage drivers). Names are the same dotted lowercase ASCII
/// shape the system image uses for its programs, bounded so a kernel table
/// can carry one in fixed storage. This is the kernel's registration and
/// discovery key only while no user-space broker exists; it carries no
/// capability and is never a service's authority.
public enum BootServiceName {

  /// The longest name the table holds. Sixty-four bytes covers every program
  /// name of a boot set with room for the train's own growth, and keeps one
  /// slot small enough that the kernel pins the table in one page of storage
  /// for tens of services.
  public static var maximumLength: Int {
    @_semantics("tarwin.context.any") get { 64 }
  }

  /// Whether `byte` may appear in a service name: a lowercase letter, a
  /// digit, a dot or a hyphen. Uppercase letters, separators and every
  /// non-ASCII byte are refused rather than folded, so two names that differ
  /// on the wire can never register as one.
  @inline(__always)
  private static func nameByte(_ byte: UInt8) -> Bool {
    if byte >= 0x61, byte <= 0x7A { return true }  // a-z
    if byte >= 0x30, byte <= 0x39 { return true }  // 0-9
    return byte == 0x2E || byte == 0x2D  // . -
  }

  /// Whether `bytes` is a registerable service name: one to sixty-four bytes
  /// of the alphabet above, neither beginning nor ending with a dot and
  /// holding no two dots in a row, so a name is always one well-formed
  /// dotted program name.
  @_semantics("tarwin.context.any")
  public static func valid(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard bytes.count > 0, bytes.count <= maximumLength else { return false }
    guard unsafe bytes[0] != 0x2E && bytes[bytes.count - 1] != 0x2E else { return false }
    var previousDot = false
    for index in bytes.indices {
      let byte = unsafe bytes[index]
      guard nameByte(byte) else { return false }
      let dot = byte == 0x2E
      if dot, previousDot { return false }
      previousDot = dot
    }
    return true
  }

  /// The 64-bit FNV-1a hash of a validated name. Registration and discovery
  /// chain slots on it; equal names have equal hashes, and the lookup still
  /// compares every byte of a candidate, so a collision costs one extra
  /// comparison and nothing more.
  @_semantics("tarwin.context.any")
  public static func hash(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for index in bytes.indices {
      hash ^= UInt64(unsafe bytes[index])
      hash = hash &* 0x0000_0100_0000_01b3
    }
    return hash
  }

  /// Whether two byte sequences are the same name, compared in full rather
  /// than stopped at the first difference. Registration-time comparisons are
  /// not a secret channel, but a boot table has no reason to make the cost
  /// of a lookup depend on the name's prefix.
  @_semantics("tarwin.context.any")
  public static func same(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer) -> Bool {
    guard a.count == b.count else { return false }
    var difference: UInt8 = 0
    for index in a.indices {
      difference |= unsafe a[index] ^ b[index]
    }
    return difference == 0
  }
}
