// §23.3 register set 7 on aarch64: the complete scalable-vector and SME
// state of a stopped vCPU. Selector seven is architecture-specific state
// here, just as it is the rv64 vector unit on rv64. The surface exists when
// the machine offers SVE2; SME2 adds streaming mode, ZA, ZT0 and SVCR. Its
// maximum architectural vector lengths and word count are machine evidence
// fixed before admission, never per-call guest input. The guest's current
// ZCR_EL1 and SMCR_EL1 controls are architectural vCPU state inside the
// image; they select 128-bit-granular lengths bounded by those maxima.
//
// Word zero is architectural SVCR (SM bit zero, ZA bit one) and is zero on
// an SVE2-only machine. Words one and two are ZCR_EL1 and SMCR_EL1 control
// state, with word three reserved zero. The active vector lane begins at
// byte 32 as the architecture's own canonical byte image: with SVCR.SM clear it is the
// non-streaming z0...z31/p0...p15/FFR image; with SM set it is the streaming
// z0...z31/p0...p15 image, which has no FFR because Tarwin exposes SME2 with
// SMCR.FA64 disabled. The two forms are alternatives, not simultaneous
// banks: streaming execution reuses the same architectural z/p lane. Their
// vector area has one machine-fixed size; bytes after the active canonical
// image are reserved zero padding, not inactive vector state.
//
// On an SME2 machine the ZA/ZT0 area follows at a machine-fixed offset.
// With SVCR.ZA set it carries the canonical matrix and lookup-table image.
// With ZA clear there is no matrix state at all: the architecture zero-fills
// a newly enabled matrix, so the whole inactive area is reserved zero rather
// than preserved bytes. This fixed-shape surface lets one atomic restore
// change SVCR and the meaning of every section; a count that depended on the
// old stopped mode could never admit an image of a different mode.
//
// The low 128 bits of z0...z31 alias the base q registers transferred in
// set six. That aliasing is architectural rather than a second copy of the
// state: when a restore changes both units, the order of the two writes
// determines the final low lanes exactly as a sequence of architectural
// register writes would. Capture of a stopped vCPU reports one coherent
// state in both sets.

/// Machine-fixed aarch64 scalable-vector evidence. Lengths are the
/// implemented architectural maxima in bits: 128 through 2,048 in 128-bit
/// granularity. A zero streaming maximum means the machine does not offer
/// SME2; SVE2 itself has no zero length because the register surface and
/// feature are inseparable. Current guest-selected lengths are register
/// state, not machine configuration.
public struct ArmScalableVectorConfiguration: Equatable, Sendable {
  public let maximumVectorLengthBits: UInt16
  public let maximumStreamingVectorLengthBits: UInt16

  public static func validVectorLengthBits(_ bits: UInt16) -> Bool {
    bits >= 128 && bits <= 2048 && bits % 128 == 0
  }

  public init?(
    maximumVectorLengthBits: UInt16, maximumStreamingVectorLengthBits: UInt16 = 0
  ) {
    guard Self.validVectorLengthBits(maximumVectorLengthBits),
      maximumStreamingVectorLengthBits == 0
        || Self.validVectorLengthBits(maximumStreamingVectorLengthBits)
    else { return nil }
    self.maximumVectorLengthBits = maximumVectorLengthBits
    self.maximumStreamingVectorLengthBits = maximumStreamingVectorLengthBits
  }

  /// Construct the machine-fixed bounds after feature admission. The
  /// machine-wide implemented maximum constrains the guest's architectural
  /// ZCR_EL1 length; SME streaming state uses the independent machine-wide
  /// SMCR maximum and is absent when the admitted feature set does not
  /// include SME2. Smaller current lengths remain guest register state and
  /// migrate in the image control words.
  public init?(admittedFeatures features: ArmGuestFeatures, host: GuestCapabilities) {
    guard features.contains(.sve2),
      Self.validVectorLengthBits(host.arm64SVEVectorLengthBits)
    else { return nil }
    let streaming = features.contains(.sme2) ? host.arm64SMEStreamingVectorLengthBits : 0
    self.init(
      maximumVectorLengthBits: host.arm64SVEVectorLengthBits,
      maximumStreamingVectorLengthBits: streaming)
  }

  public var maximumVectorLengthBytes: Int { Int(maximumVectorLengthBits / 8) }
  public var maximumStreamingVectorLengthBytes: Int { Int(maximumStreamingVectorLengthBits / 8) }
  public var streaming: Bool { maximumStreamingVectorLengthBits != 0 }
}

public enum ArmScalableVectorState {
  public static let svcr = 0
  /// ZCR_EL1 and SMCR_EL1 length/control state. ZCR has no other defined
  /// control bits. In Tarwin's SME2 profile SMCR.FA64 is clear and SMCR.EZT0
  /// is set; both facts are validated exactly rather than normalized.
  public static let zcr = 1
  public static let smcr = 2
  public static let streamingMode: UInt64 = 1
  public static let zaEnabled: UInt64 = 2
  public static let svcrMask: UInt64 = 3
  public static let smcrEZT0: UInt64 = 1 << 30
  public static let smcrFA64: UInt64 = 1 << 31
  public static let vectorLengthFieldMask: UInt64 = 0xf

  private static let controlBytes = 32

  private static func paddedToWord(_ bytes: Int) -> Int {
    (bytes + 7) & ~7
  }

  /// Canonical non-streaming image bytes at one vector length:
  /// `64 + 32*vl + 17*(vl/8)`.
  public static func nonStreamingImageBytes(vectorLengthBytes vl: Int) -> Int {
    64 + 32 * vl + 17 * (vl / 8)
  }

  /// Canonical streaming z/p image bytes at one streaming vector length:
  /// `64 + 32*svl + 16*(svl/8)`. There is deliberately no streaming FFR in
  /// Tarwin's SME2 profile.
  public static func streamingImageBytes(vectorLengthBytes svl: Int) -> Int {
    64 + 32 * svl + 16 * (svl / 8)
  }

  /// Canonical ZA/ZT0 image bytes: `128 + svl*svl`.
  public static func zaImageBytes(vectorLengthBytes svl: Int) -> Int {
    128 + svl * svl
  }

  /// True when `svcr` is architecturally visible mode state on this machine.
  /// Without SME2 there is no SVCR state to preserve, so even zero-active
  /// combinations other than exactly zero are malformed.
  public static func validControl(
    _ svcr: UInt64, configuration: ArmScalableVectorConfiguration
  ) -> Bool {
    configuration.streaming ? svcr & ~svcrMask == 0 : svcr == 0
  }

  private static func vectorAreaBytes(configuration: ArmScalableVectorConfiguration) -> Int {
    let nonStreaming = paddedToWord(
      nonStreamingImageBytes(vectorLengthBytes: configuration.maximumVectorLengthBytes))
    guard configuration.streaming else { return nonStreaming }
    let streaming = paddedToWord(
      streamingImageBytes(vectorLengthBytes: configuration.maximumStreamingVectorLengthBytes))
    return nonStreaming < streaming ? streaming : nonStreaming
  }

  /// The machine-fixed byte range occupied by the active vector image. Its
  /// tail after the active canonical image is reserved zero padding.
  public static func activeVectorImageRange(
    configuration: ArmScalableVectorConfiguration
  ) -> Range<Int> {
    controlBytes..<(controlBytes + vectorAreaBytes(configuration: configuration))
  }

  /// The machine-fixed byte range of the ZA/ZT0 area, or nil without SME2.
  /// When SVCR.ZA is clear every byte of this range is reserved zero.
  public static func zaImageRange(
    configuration: ArmScalableVectorConfiguration
  ) -> Range<Int>? {
    guard configuration.streaming else { return nil }
    let vector = activeVectorImageRange(configuration: configuration)
    let used = paddedToWord(
      zaImageBytes(vectorLengthBytes: configuration.maximumStreamingVectorLengthBytes))
    return vector.upperBound..<(vector.upperBound + used)
  }

  /// The exact machine-fixed word count of register set seven.
  public static func wordCount(configuration: ArmScalableVectorConfiguration) -> Int {
    if let za = zaImageRange(configuration: configuration) { return za.upperBound / 8 }
    return activeVectorImageRange(configuration: configuration).upperBound / 8
  }

  /// The largest word count this machine's surface can occupy. The surface
  /// is fixed-shape, so this is the same value as `wordCount`; the separate
  /// spelling makes backing allocation intent explicit.
  public static func maximumWordCount(
    configuration: ArmScalableVectorConfiguration
  ) -> Int {
    wordCount(configuration: configuration)
  }

  private static func lengthEncoding(bits: UInt16) -> UInt64 {
    UInt64(bits / 128 - 1)
  }

  private static func lengthBytes(controlValue: UInt64) -> Int? {
    guard controlValue & ~vectorLengthFieldMask == 0 else { return nil }
    return Int((controlValue + 1) * 16)
  }

  /// Write the architectural reset image: SVCR inactive, both implemented
  /// length controls at their machine maxima, register bytes zero and the
  /// canonical length word agreeing with ZCR. The reset shape is the
  /// non-streaming image with the ZA area inactive.
  public static func reset(
    into words: UnsafeMutableBufferPointer<UInt64>,
    configuration: ArmScalableVectorConfiguration
  ) {
    precondition(words.count == wordCount(configuration: configuration))
    for index in words.indices { words[index] = 0 }
    words[zcr] = lengthEncoding(bits: configuration.maximumVectorLengthBits)
    if configuration.streaming {
      words[smcr] =
        lengthEncoding(bits: configuration.maximumStreamingVectorLengthBits) | smcrEZT0
    }
    let vector = activeVectorImageRange(configuration: configuration)
    words[vector.lowerBound / 8] = UInt64(configuration.maximumVectorLengthBytes)
  }

  private static func validImageHeader(
    _ words: UnsafeBufferPointer<UInt64>, range: Range<Int>, lengthBytes: Int
  ) -> Bool {
    let first = range.lowerBound / 8
    guard words[first] == UInt64(lengthBytes) else { return false }
    // Bytes 8...63 of every canonical image are reserved zero. Because every
    // section is eight-byte aligned in this surface they are seven words.
    for index in (first + 1)..<(first + 8) where words[index] != 0 { return false }
    return true
  }

  private static func bytesAreZero(
    _ bytes: UnsafeRawBufferPointer, range: Range<Int>
  ) -> Bool {
    for offset in range where bytes[offset] != 0 { return false }
    return true
  }

  private static func paddingIsZero(
    _ bytes: UnsafeRawBufferPointer, range: Range<Int>, usedBytes: Int
  ) -> Bool {
    let dataEnd = range.lowerBound + usedBytes
    guard dataEnd <= range.upperBound else { return false }
    return bytesAreZero(bytes, range: dataEnd..<range.upperBound)
  }

  /// True when `words` is one exact restorable stopped image for
  /// `configuration`. Vector, predicate, matrix and lookup-table bytes are
  /// architectural data and migrate bit for bit. Validation covers the SVCR
  /// mask, the current control lengths and their agreement with the active
  /// canonical images, canonical reserved header bytes, fixed-area padding and the
  /// exact machine-fixed count. Inactive ZA bytes are outside architectural
  /// state and are accepted only as zeros; they are never restored as a
  /// matrix.
  public static func valid(
    _ words: UnsafeBufferPointer<UInt64>, configuration: ArmScalableVectorConfiguration
  ) -> Bool {
    guard words.count == wordCount(configuration: configuration) else { return false }
    let control = words[svcr]
    guard validControl(control, configuration: configuration), words[3] == 0,
      let nonStreamingLengthBytes = lengthBytes(controlValue: words[zcr]),
      nonStreamingLengthBytes <= configuration.maximumVectorLengthBytes
    else { return false }

    let streamingLengthBytes: Int
    if configuration.streaming {
      let value = words[smcr]
      guard value & ~(smcrFA64 | smcrEZT0 | vectorLengthFieldMask) == 0,
        value & smcrFA64 == 0, value & smcrEZT0 != 0,
        let decoded = lengthBytes(controlValue: value & vectorLengthFieldMask),
        decoded <= configuration.maximumStreamingVectorLengthBytes
      else { return false }
      streamingLengthBytes = decoded
    } else {
      guard words[smcr] == 0 else { return false }
      streamingLengthBytes = 0
    }

    let bytes = UnsafeRawBufferPointer(words)
    let vector = activeVectorImageRange(configuration: configuration)
    if control & streamingMode == 0 {
      let used = nonStreamingImageBytes(vectorLengthBytes: nonStreamingLengthBytes)
      guard validImageHeader(words, range: vector, lengthBytes: nonStreamingLengthBytes),
        paddingIsZero(bytes, range: vector, usedBytes: used)
      else { return false }
    } else {
      let used = streamingImageBytes(vectorLengthBytes: streamingLengthBytes)
      guard validImageHeader(words, range: vector, lengthBytes: streamingLengthBytes),
        paddingIsZero(bytes, range: vector, usedBytes: used)
      else { return false }
    }

    guard let za = zaImageRange(configuration: configuration) else { return true }
    if control & zaEnabled == 0 {
      return bytesAreZero(bytes, range: za)
    }
    let zaUsed = zaImageBytes(vectorLengthBytes: streamingLengthBytes)
    return validImageHeader(words, range: za, lengthBytes: streamingLengthBytes)
      && paddingIsZero(bytes, range: za, usedBytes: zaUsed)
  }
}
