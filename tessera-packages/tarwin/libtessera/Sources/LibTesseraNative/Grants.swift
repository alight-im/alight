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

public enum PickerMode: UInt32, Sendable {
  case openFile, openFiles, openDirectory, saveFile, selection, saveInto
}

public enum GrantState: UInt32, Sendable { case active, expired, revoked, released, denied }

public struct PickerOptions: Sendable {
  public var rights: Rights
  public var lifetime: GrantLifetime
  public var flags: UInt32 = 0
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
    Wire.put(flags, b, 12)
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

extension LibTessera {
  /// Asks the user to grant `rights` on `target`. Completion kind `Grant`:
  /// result0 is the granted Node handle.
  public mutating func grantRequest(
    presence: Handle, target: Handle, rights: Rights, lifetime: GrantLifetime,
    forProcess: Handle = .invalid, token: InteractionToken, port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard rights != .same, !rights.isEmpty else { throw TesseraError(.invalidArgument) }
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

  /// Presents the system picker. The option buffers must stay valid until
  /// this call returns; the kernel copies them at entry.
  public mutating func pickerPresent(
    presence: Handle, mode: PickerMode, options: PickerOptions, token: InteractionToken,
    port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard options.suggestedName.length <= UInt64(Path.maximumComponentBytes) else {
      throw TesseraError(.nameTooLong)
    }
    try withRecord(PickerOptions.byteCount + InteractionToken.byteCount) {
      (bytes) throws(TesseraError) in
      options.encode(into: bytes)
      token.encode(into: bytes, at: PickerOptions.byteCount)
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

  /// Writes the encoded `Vector<GrantRecord>`; result0 = bytes written.
  public mutating func grantList(
    presence: Handle, out: UnsafeMutableRawBufferPointer, port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.grantList, presence.raw, address(out.baseAddress), UInt64(out.count), port.raw,
      key)
  }

  public mutating func grantInfo(
    grantId: GrantId, out: UnsafeMutableRawBufferPointer, port: Handle, key: UInt64
  ) throws(TesseraError) {
    _ = try call(
      TarwinCall.grantInfo, grantId.low, grantId.high, address(out.baseAddress),
      UInt64(out.count), port.raw, key)
  }

  /// Asks the user to authorise a capability (camera, location, …).
  public mutating func authorizationRequest(
    presence: Handle, capability: UnsafeRawBufferPointer, parameters: UnsafeRawBufferPointer,
    forProcess: Handle = .invalid, token: InteractionToken, port: Handle, key: UInt64
  ) throws(TesseraError) {
    guard !capability.isEmpty else { throw TesseraError(.invalidArgument) }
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
  public mutating func settingsRedirect(
    presence: Handle, setting: UnsafeRawBufferPointer, token: InteractionToken, port: Handle,
    key: UInt64
  ) throws(TesseraError) {
    guard !setting.isEmpty else { throw TesseraError(.invalidArgument) }
    try withRecord(InteractionToken.byteCount) { (bytes) throws(TesseraError) in
      token.encode(into: bytes, at: 0)
      _ = try call(
        TarwinCall.settingsRedirect, presence.raw, address(setting.baseAddress),
        UInt64(setting.count), address(bytes.baseAddress), port.raw, key)
    }
  }
}
