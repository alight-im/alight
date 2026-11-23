// What both halves of the probe agree on before the run: the values the
// kernel half publishes and the records the process half logs. Each half
// compiles its own copy; nothing but system calls passes between them.

enum Published {
  static let osCalVer: UInt32 = 202_611
  static let libTesseraAbi: UInt32 = 1
  static let buildId: UInt64 = 0x7461_7277_696e_3331
  /// How far the kernel half's clock moves on every read.
  static let tick: UInt64 = 1_000
}

enum Script {
  static let subsystem: StaticString = "tessera.libtessera"
  static let category: StaticString = "target-probe"
  static let shortMessage: StaticString = "an unprivileged process reached the kernel"
  /// Long enough that the kernel's copy of it spans many words and ends
  /// inside one.
  static let longMessage: StaticString =
    "Log.write takes seven words, so they travel in a block the kernel copies from this process"
  /// What the process names its event.
  static let objectName: StaticString = "probe event"
  /// The levels of the two records, as the numbers that cross the boundary.
  static let shortLevel: UInt32 = 3
  static let longLevel: UInt32 = 5
  static let clockReads: UInt64 = 3

  static func mix(_ part: UnsafeRawBufferPointer, into digest: inout UInt64) {
    for byte in part { digest = (digest ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
    digest = (digest ^ UInt64(part.count)) &* 0x0000_0100_0000_01b3
  }
  static func mix(level: UInt32, into digest: inout UInt64) {
    digest = (digest ^ UInt64(level)) &* 0x0000_0100_0000_01b3
  }
  static func bytes(_ text: StaticString) -> UnsafeRawBufferPointer {
    UnsafeRawBufferPointer(start: text.utf8Start, count: text.utf8CodeUnitCount)
  }
  static let digestSeed: UInt64 = 0xcbf2_9ce4_8422_2325
  /// The digest a log holds after exactly the two scripted records.
  static func expectedDigest() -> UInt64 {
    var digest = digestSeed
    mix(level: shortLevel, into: &digest)
    mix(bytes(subsystem), into: &digest)
    mix(bytes(category), into: &digest)
    mix(bytes(shortMessage), into: &digest)
    mix(level: longLevel, into: &digest)
    mix(bytes(subsystem), into: &digest)
    mix(bytes(category), into: &digest)
    mix(bytes(longMessage), into: &digest)
    return digest
  }
}
