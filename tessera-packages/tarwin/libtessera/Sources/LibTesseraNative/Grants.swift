import LibTesseraTarwin
import TarwinABI

// LibTessera.md section 12. Presence handles never transfer or duplicate;
// every call here names the caller's own Presence.

/// A 128-bit grant identifier, as two little-endian words.
public struct GrantId: Equatable, Hashable, Sendable {
  public var low, high: UInt64
  public init(low: UInt64, high: UInt64) {
    self.low = low
    self.high = high
  }
}

/// Proof of a recent user interaction, issued by the display system.
public struct InteractionToken: Equatable, Sendable {
  public var id: GrantId
  public var surfaceId: UInt64
  public var issued: UInt64
  public static let byteCount = 32
  public init(id: GrantId, surfaceId: UInt64, issued: UInt64) {
    self.id = id
    self.surfaceId = surfaceId
    self.issued = issued
  }
  func encode(into b: UnsafeMutableRawBufferPointer, at: Int) {
    Wire.put(id.low, b, at)
    Wire.put(id.high, b, at + 8)
    Wire.put(surfaceId, b, at + 16)
    Wire.put(issued, b, at + 24)
  }
}

public enum GrantLifetime: UInt32, Sendable { case once, session, persistent }

/// The trusted-picker operation being requested. The raw values are the
/// section 14.2 wire enumerants; in particular `openDirectories` is the
/// multi-directory mode whose result is a Selection virtual directory.
public enum PickerMode: UInt32, Sendable {
  case openFile, openFiles, openDirectory, openDirectories, saveFile, saveInto
}

/// User-interface flags of one picker request. Undefined bits are not
/// forward-compatible payload: version 1 reserves them and they are refused.
public struct PickerFlags: OptionSet, Sendable {
  public var rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  /// Request Traverse rights below a chosen directory.
  public static let allowSubtree = PickerFlags(rawValue: 1 << 0)
  /// Show hidden entries in the trusted picker.
  public static let showHidden = PickerFlags(rawValue: 1 << 1)
  /// Every flag defined for wire version 1.
  static let wireMask = allowSubtree.union(.showHidden)
}

public enum GrantState: UInt32, Sendable { case active, expired, revoked, released, denied }

/// The largest text span the Presence boundary carries in one request
/// (EX-128/EX-187). This is a wire-size bound only; the meaning of a kind
/// list or title remains the trusted picker's policy.
let maximumPresenceTextBytes: UInt64 = 4096

/// The memory a nonzero picker text buffer names, or nil when its address
/// and length cannot describe readable caller memory. Empty buffers are
/// valid regardless of address, as they are everywhere else on the wire.
func pickerTextView(_ buffer: Buffer) -> UnsafeRawBufferPointer? {
  guard buffer.length <= maximumPresenceTextBytes else { return nil }
  if buffer.length == 0 { return UnsafeRawBufferPointer(start: nil, count: 0) }
  guard let word = UInt(exactly: buffer.address), word != 0,
    let base = UnsafeRawPointer(bitPattern: word)
  else { return nil }
  return UnsafeRawBufferPointer(start: base, count: Int(buffer.length))
}

/// Whether a picker text field has the wire type the portable API's String
/// already proves: bounded, present when nonempty, and well-formed UTF-8.
func validPickerText(_ buffer: Buffer) -> Bool {
  guard let view = pickerTextView(buffer) else { return false }
  return wireValidUTF8(view)
}

public struct PickerOptions: Sendable {
  public var rights: Rights
  public var lifetime: GrantLifetime
  public var flags: PickerFlags = []
  /// Process the grant is for; invalid means the caller.
  public var forProcess: Handle = .invalid
  /// Node the picker opens at; invalid lets the system choose.
  public var startLocation: Handle = .invalid
  public var suggestedName = Buffer.empty
  public var allowedKinds = Buffer.empty
  public var title = Buffer.empty
  public static let byteCount = 96
  public init(rights: Rights, lifetime: GrantLifetime) {
    self.rights = rights
    self.lifetime = lifetime
  }
  func encode(into b: UnsafeMutableRawBufferPointer) {
    Wire.put(rights.rawValue, b, 0)
    Wire.put(lifetime.rawValue, b, 8)
    Wire.put(flags.rawValue, b, 12)
    Wire.put(forProcess.raw, b, 16)
    Wire.put(startLocation.raw, b, 24)
    Wire.put(suggestedName.address, b, 32)
    Wire.put(suggestedName.length, b, 40)
    Wire.put(allowedKinds.address, b, 48)
    Wire.put(allowedKinds.length, b, 56)
    Wire.put(title.address, b, 64)
    Wire.put(title.length, b, 72)
  }
}

/// One grant returned by `Grant.info` or a `Grant.list` vector (LibTessera.md
/// section 14.2). `scopeDisplay` borrows the output buffer; it is not copied.
/// Instant fields are nanoseconds in the representation section 2.4 gives `Instant`.
public struct GrantRecord {
  public let grantId: GrantId
  public let requestId: UInt64
  public let scopeDisplay: UnsafeRawBufferPointer
  public let kind: NodeKind
  public let rights: Rights
  public let lifetime: GrantLifetime
  public let issued: UInt64
  public let expires: UInt64?
  public let state: GrantState
  public let targetProcessId: UInt64
  public let auditRef: UInt64

  /// The smallest encoding of one record: an empty scope and no expiry.
  static let minimumByteCount = 96

  init(cursor: inout WireValueCursor) throws(TesseraError) {
    let low: UInt64 = try cursor.integer()
    let high: UInt64 = try cursor.integer()
    grantId = GrantId(low: low, high: high)
    requestId = try cursor.integer()
    scopeDisplay = try cursor.fieldBytes(utf8: true)
    let kindWord: UInt32 = try cursor.integer()
    guard let kind = NodeKind(rawValue: kindWord) else { throw TesseraError(.invalidArgument) }
    self.kind = kind
    rights = Rights(rawValue: try cursor.integer())
    let lifetimeWord: UInt32 = try cursor.integer()
    guard let lifetime = GrantLifetime(rawValue: lifetimeWord) else {
      throw TesseraError(.invalidArgument)
    }
    self.lifetime = lifetime
    issued = try cursor.integer()
    expires = try cursor.presence() ? try cursor.integer() : nil
    let stateWord: UInt32 = try cursor.integer()
    guard let state = GrantState(rawValue: stateWord) else {
      throw TesseraError(.invalidArgument)
    }
    self.state = state
    targetProcessId = try cursor.integer()
    auditRef = try cursor.integer()
    try cursor.align()
  }

  /// A strict view of exactly the one record `Grant.info` wrote.
  public init(wire bytes: UnsafeRawBufferPointer) throws(TesseraError) {
    var cursor = WireValueCursor(bytes)
    try self.init(cursor: &cursor)
    guard cursor.atEnd else { throw TesseraError(.invalidArgument) }
  }
}

/// Walks the `Vector<GrantRecord>` a `Grant.list` completion wrote. Each
/// record is validated and decoded once, as it is reached; reaching the end
/// also validates exact length. The walk never allocates and never reads
/// outside the buffer.
public struct GrantRecordList {
  public let count: Int
  private var cursor: WireValueCursor
  private var returned = 0

  public init(wire bytes: UnsafeRawBufferPointer) throws(TesseraError) {
    var cursor = WireValueCursor(bytes)
    count = try cursor.beginVector(minimumElementSize: GrantRecord.minimumByteCount)
    self.cursor = cursor
  }

  public mutating func next() throws(TesseraError) -> GrantRecord? {
    guard returned < count else {
      try cursor.align()
      guard cursor.atEnd else { throw TesseraError(.invalidArgument) }
      return nil
    }
    let record = try GrantRecord(cursor: &cursor)
    returned += 1
    return record
  }
}

/// Validates the shape facts every version-1 picker request must satisfy
/// before transport, shared by the system-call and ring forms.
func validatePickerRequest(mode: PickerMode, options: PickerOptions) throws(TesseraError) {
  guard !options.rights.isEmpty, options.rights.rawValue & ~Rights.validMask.rawValue == 0,
    options.flags.rawValue & ~PickerFlags.wireMask.rawValue == 0,
    validPickerText(options.suggestedName), validPickerText(options.allowedKinds),
    validPickerText(options.title)
  else { throw TesseraError(.invalidArgument) }
  if mode == .saveFile || mode == .saveInto, options.suggestedName.length != 0,
    let suggested = pickerTextView(options.suggestedName)
  {
    try Path.validate(suggested, singleComponent: true)
  }
}

/// Encodes the option and token records in their canonical adjacent layout.
/// The two system-call operands still name the starts of the two records;
/// adjacency is a convenience of this producer, not part of their meaning.
func encodePickerRequest(
  options: PickerOptions, token: InteractionToken, into bytes: UnsafeMutableRawBufferPointer,
  zeroing: Bool = true
) {
  let byteCount = PickerOptions.byteCount + InteractionToken.byteCount
  precondition(bytes.count >= byteCount)
  if zeroing { Wire.zero(bytes, 0..<byteCount) }
  options.encode(into: bytes)
  token.encode(into: bytes, at: PickerOptions.byteCount)
}

extension LibTessera {
  /// Asks the user to grant `rights` on `target`. Completion kind `Grant`:
  /// result0 is the granted Node handle. Empty rights, reserved bits and the
  /// duplication sentinel are impossible requests and are refused before the
  /// kernel entry; whether they widen the current handle is kernel evidence.
  public mutating func grantRequest(
    presence: Handle, target: Handle, rights: Rights, lifetime: GrantLifetime,
    forProcess: Handle = .invalid, token: InteractionToken, port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !rights.isEmpty, rights.rawValue & ~Rights.validMask.rawValue == 0 else {
      throw TesseraError(.invalidArgument)
    }
    try withRecord(InteractionToken.byteCount) { (bytes) throws(TesseraError) in
      token.encode(into: bytes, at: 0)
      _ = try callWide(
        TarwinCall.grantRequest, count: 8,
        (
          presence.raw, target.raw, rights.rawValue, UInt64(lifetime.rawValue), forProcess.raw,
          address(bytes.baseAddress), port.raw, key, 0, 0, 0, 0
        ))
    }
  }

  /// Presents the system picker. `mode` is the exact section 14.2 wire mode,
  /// including `openDirectories` for a multi-directory Selection result. The
  /// option buffers must stay valid until this call returns; the kernel
  /// copies them at entry. Reserved flags and rights bits, oversized or
  /// malformed UTF-8 text, and a suggested save name that is not one path
  /// component are refused locally because no version-1 request can carry
  /// them. Kind-list grammar and title presentation remain picker policy.
  public mutating func pickerPresent(
    presence: Handle, mode: PickerMode, options: PickerOptions, token: InteractionToken,
    port: Handle, key: UInt64
  ) throws(TesseraError) {
    try validatePickerRequest(mode: mode, options: options)
    try withRecord(PickerOptions.byteCount + InteractionToken.byteCount) {
      (bytes) throws(TesseraError) in
      encodePickerRequest(options: options, token: token, into: bytes, zeroing: false)
      _ = try call(
        TarwinCall.pickerPresent, presence.raw, UInt64(mode.rawValue),
        address(bytes.baseAddress), address(bytes.baseAddress! + PickerOptions.byteCount),
        port.raw, key)
    }
  }

  /// Reopens a persistent grant from an earlier session.
  public mutating func grantRestore(presence: Handle, grantId: GrantId, port: Handle, key: UInt64)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.grantRestore, presence.raw, grantId.low, grantId.high, port.raw, key)
  }

  public mutating func grantRelease(grantId: GrantId, port: Handle, key: UInt64)
    throws(TesseraError)
  {
    _ = try call(TarwinCall.grantRelease, grantId.low, grantId.high, port.raw, key)
  }

  /// Writes the encoded `Vector<GrantRecord>`; result0 = bytes written. Decode
  /// the written prefix with `GrantRecordList`.
  public mutating func grantList(
    presence: Handle, out: UnsafeMutableRawBufferPointer, port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.grantList, presence.raw, address(out.baseAddress), UInt64(out.count), port.raw,
      key)
  }

  /// Writes one encoded `GrantRecord`; result0 = bytes written. Decode the
  /// written prefix with `GrantRecord(wire:)`.
  public mutating func grantInfo(
    grantId: GrantId, out: UnsafeMutableRawBufferPointer, port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.grantInfo, grantId.low, grantId.high, address(out.baseAddress),
      UInt64(out.count), port.raw, key)
  }

  /// Asks the user to authorise a capability (`tessera.camera`,
  /// `tessera.location.precise`, …). The name is transported as bytes and
  /// must fit the Presence boundary's 1...4,096-byte wire shape; parameters
  /// are one wire-format object of at most 64 KiB. Whether either is a known
  /// capability or a meaningful parameter object is service policy, not a
  /// client-side registry.
  public mutating func authorizationRequest(
    presence: Handle, capability: UnsafeRawBufferPointer, parameters: UnsafeRawBufferPointer,
    forProcess: Handle = .invalid, token: InteractionToken, port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !capability.isEmpty, capability.count <= Int(maximumPresenceTextBytes),
      parameters.count <= 65_536
    else { throw TesseraError(.invalidArgument) }
    try withRecord(InteractionToken.byteCount) { (bytes) throws(TesseraError) in
      token.encode(into: bytes, at: 0)
      _ = try callWide(
        TarwinCall.authorizationRequest, count: 9,
        (
          presence.raw, address(capability.baseAddress), UInt64(capability.count),
          address(parameters.baseAddress), UInt64(parameters.count), forProcess.raw,
          address(bytes.baseAddress), port.raw, key, 0, 0, 0
        ))
    }
  }

  /// Sends the user to the system setting that governs a refused request.
  /// The setting name has the same 1...4,096-byte transport shape as an
  /// authorization capability; which names exist remains Settings policy.
  public mutating func settingsRedirect(
    presence: Handle, setting: UnsafeRawBufferPointer, token: InteractionToken, port: Handle,
    key: UInt64
  ) throws(TesseraError) {
    guard !setting.isEmpty, setting.count <= Int(maximumPresenceTextBytes) else {
      throw TesseraError(.invalidArgument)
    }
    try withRecord(InteractionToken.byteCount) { (bytes) throws(TesseraError) in
      token.encode(into: bytes, at: 0)
      _ = try call(
        TarwinCall.settingsRedirect, presence.raw, address(setting.baseAddress),
        UInt64(setting.count), address(bytes.baseAddress), port.raw, key)
    }
  }
}
