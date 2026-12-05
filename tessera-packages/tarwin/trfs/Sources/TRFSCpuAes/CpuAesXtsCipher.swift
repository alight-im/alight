import TRFS

#if arch(x86_64) || arch(arm64) || arch(riscv64)
  @_extern(c, "trfs_aes_instructions_probe") private func probeInstructions() -> UInt64
  @_extern(c, "trfs_aes_sub_word") private func subWord(_ word: UInt32) -> UInt32
  @_extern(c, "trfs_aes256_inverse_schedule") private func inverseSchedule(
    _ encryption: UnsafeRawPointer, _ decryption: UnsafeMutableRawPointer)
  @_extern(c, "trfs_aes256_encrypt_block") private func encryptBlock(
    _ encryption: UnsafeRawPointer, _ block: UnsafeMutableRawPointer)
  @_extern(c, "trfs_aes256_xts") private func xts(
    _ schedule: UnsafeRawPointer, _ source: UnsafeRawPointer,
    _ destination: UnsafeMutableRawPointer, _ blocks: Int, _ tweak: UnsafeMutableRawPointer,
    _ decrypt: Int)

  /// The section 12.10 bracket around kernel use of vector registers. The
  /// AES instructions of x64 and aarch64 work in vector registers, so the
  /// cipher enters the bracket before each routine and leaves it after; the
  /// composition implements it over the scheduler. `enter` may refuse, and
  /// the transform then fails without touching a register.
  public protocol TrfsVectorBracket: ~Copyable {
    mutating func enter() -> Bool
    mutating func leave()
  }

  /// The bracket where vector registers already belong to the caller: a
  /// user-space host, and rv64, whose AES instructions use integer registers.
  public struct TrfsOwnedVectorState: TrfsVectorBracket {
    public init() {}
    public mutating func enter() -> Bool { true }
    public mutating func leave() {}
  }

  public enum TrfsCpuAes {
    /// Whether this processor has the AES instructions. x64 and aarch64
    /// answer from the processor. rv64 has nothing to ask at this level:
    /// the port passes whether the ISA string lists both Zkne and Zknd.
    public static func present(riscvScalarCrypto: Bool = false) -> Bool {
      #if arch(riscv64)
        return riscvScalarCrypto
      #else
        return probeInstructions() != 0
      #endif
    }
  }

  /// AES-256-XTS with the CPU's AES instructions (Tarwin section 20.3 item
  /// 2): AES-NI, FEAT_AES, or Zkne and Zknd. Same contract as
  /// `TrfsAes256XtsCipher`, which stays the cipher of a processor without
  /// them: fixed storage, no allocation, key bytes held only as the three
  /// schedules, nothing reachable by a driver. There are no tables, so no
  /// memory access depends on key or data.
  public struct TrfsCpuAesXtsCipher<Bracket: TrfsVectorBracket>: XtsCipher {
    public let keyObject: UInt64
    private var tweakSchedule = InlineArray<240, UInt8>(repeating: 0)
    private var dataSchedule = InlineArray<240, UInt8>(repeating: 0)
    private var inverseDataSchedule = InlineArray<240, UInt8>(repeating: 0)
    private var bracket: Bracket

    /// Expand the two keys of one XTS pair: 32 kernel-private bytes each,
    /// distinct. Nil when the processor lacks the instructions or the
    /// bracket refuses.
    public init?(
      keyObject: UInt64, tweakKey: UnsafeRawBufferPointer, dataKey: UnsafeRawBufferPointer,
      bracket: consuming Bracket, riscvScalarCrypto: Bool = false
    ) {
      guard keyObject != 0, tweakKey.count == 32, dataKey.count == 32,
        TrfsCpuAes.present(riscvScalarCrypto: riscvScalarCrypto)
      else { return nil }
      var difference = UInt8(0)
      // Invariant: both keys are exactly 32 bytes, as the guard above
      // requires, so every index read is inside its buffer.
      for i in 0..<32 { difference |= unsafe tweakKey[i] ^ dataKey[i] }
      guard difference != 0 else { return nil }
      self.keyObject = keyObject
      self.bracket = bracket
      guard self.bracket.enter() else { return nil }
      unsafe Self.expand(tweakKey, into: &tweakSchedule)
      unsafe Self.expand(dataKey, into: &dataSchedule)
      withUnsafePointer(to: &dataSchedule) { encryption in
        // Invariant: the encryption schedule is the 240 bytes the expansion
        // above wrote and the inverse schedule is the same size, exactly
        // what the instruction routine reads and writes.
        withUnsafeMutablePointer(to: &inverseDataSchedule) { unsafe inverseSchedule(encryption, $0) }
      }
      self.bracket.leave()
    }

    /// Erase the schedules, which are as good as the keys.
    public mutating func eraseKeyframes() {
      for i in 0..<240 {
        tweakSchedule[i] = 0
        dataSchedule[i] = 0
        inverseDataSchedule[i] = 0
      }
    }

    public mutating func encryptTweak(_ block: CipherBlock) -> CipherBlock? {
      guard bracket.enter() else { return nil }
      var pair = (block.low.littleEndian, block.high.littleEndian)
      withUnsafePointer(to: &tweakSchedule) { schedule in
        // Invariant: the schedule is the 240 bytes of one expansion and
        // the block is the 16 bytes of the pair, exactly what the
        // instruction routine reads and writes.
        withUnsafeMutablePointer(to: &pair) { unsafe encryptBlock(schedule, $0) }
      }
      bracket.leave()
      return CipherBlock(low: UInt64(littleEndian: pair.0), high: UInt64(littleEndian: pair.1))
    }

    public mutating func data(_ block: CipherBlock, decrypt: Bool) -> CipherBlock? {
      guard bracket.enter() else { return nil }
      var pair = (block.low.littleEndian, block.high.littleEndian)
      var tweak = (UInt64(0), UInt64(0))
      withUnsafeMutablePointer(to: &pair) { p in
        withUnsafeMutablePointer(to: &tweak) { unsafe blocks(p, p, 1, $0, decrypt) }
      }
      bracket.leave()
      return CipherBlock(low: UInt64(littleEndian: pair.0), high: UInt64(littleEndian: pair.1))
    }

    /// The whole unit in one call: the tweak is encrypted once and the
    /// blocks go through the instructions several at a time.
    public mutating func unit(
      from source: UnsafeRawBufferPointer, to destination: UnsafeMutableRawBufferPointer,
      tweak number: UInt64, decrypt: Bool
    ) -> Bool {
      guard let from = source.baseAddress, let to = destination.baseAddress,
        source.count == destination.count, source.count % 16 == 0,
        UInt(bitPattern: from) % 8 == 0, UInt(bitPattern: to) % 8 == 0
      else { return false }
      let a = UInt(bitPattern: from), b = UInt(bitPattern: to)
      guard a == b || (a > b ? a - b : b - a) >= UInt(source.count), bracket.enter()
      else { return false }
      var tweak = (number.littleEndian, UInt64(0))
      withUnsafeMutablePointer(to: &tweak) { tweak in
        // Invariant: as in `encryptTweak` for the schedule and block, and
        // the disjoint exact-count unit buffers the guard above proved for
        // the whole transform.
        withUnsafePointer(to: &tweakSchedule) { unsafe encryptBlock($0, tweak) }
        unsafe blocks(from, to, source.count / 16, tweak, decrypt)
      }
      tweak = (0, 0)
      bracket.leave()
      return true
    }

    private mutating func blocks(
      _ from: UnsafeRawPointer, _ to: UnsafeMutableRawPointer, _ count: Int,
      _ tweak: UnsafeMutableRawPointer, _ decrypt: Bool
    ) {
      // Invariant: the schedule is the 240 bytes of one expansion, the
      // blocks are the caller's exact-count unit buffers and the tweak is
      // its 16 bytes, exactly what the instruction routine uses.
      if decrypt {
        withUnsafePointer(to: &inverseDataSchedule) { unsafe xts($0, from, to, count, tweak, 1) }
      } else {
        withUnsafePointer(to: &dataSchedule) { unsafe xts($0, from, to, count, tweak, 0) }
      }
    }

    /// FIPS 197 key expansion of one AES-256 key, with SubWord taken from
    /// the processor. Words are little-endian, so RotWord is a rotation
    /// right by eight bits and the round constant enters the low byte.
    private static func expand(
      _ key: UnsafeRawBufferPointer, into schedule: inout InlineArray<240, UInt8>
    ) {
      var words = InlineArray<60, UInt32>(repeating: 0)
      for i in 0..<8 {
        // Invariant: the key is exactly 32 bytes, so the eight word reads
        // are inside it.
        words[i] = unsafe UInt32(
          littleEndian: key.loadUnaligned(fromByteOffset: i * 4, as: UInt32.self))
      }
      var constant = UInt32(1)
      for i in 8..<60 {
        var t = words[i - 1]
        if i % 8 == 0 {
          t = subWord((t >> 8) | (t << 24)) ^ constant
          constant <<= 1
        } else if i % 8 == 4 {
          t = subWord(t)
        }
        words[i] = words[i - 8] ^ t
      }
      for i in 0..<60 {
        let w = words[i]
        schedule[i * 4] = UInt8(truncatingIfNeeded: w)
        schedule[i * 4 + 1] = UInt8(truncatingIfNeeded: w >> 8)
        schedule[i * 4 + 2] = UInt8(truncatingIfNeeded: w >> 16)
        schedule[i * 4 + 3] = UInt8(truncatingIfNeeded: w >> 24)
        words[i] = 0
      }
    }
  }
#endif
