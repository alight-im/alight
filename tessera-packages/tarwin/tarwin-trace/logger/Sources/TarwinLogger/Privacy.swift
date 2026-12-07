// LibTessera 20.1 privacy boundary for user log messages. A user message is
// private by default: a release-image logger never turns it into persisted
// cleartext, while a debug-image logger may persist it once and still must
// redact it for a viewer outside the process that wrote it. Kernel entries
// are produced by the kernel's controlled diagnostic sites and are not user
// private payload.

/// The canonical replacement used where a private user message is redacted.
/// Keeping the marker byte-for-byte fixed makes redaction visible in output;
/// silently emptying the field would make a redacted message and an empty
/// message indistinguishable.
public enum LoggerPrivacyMarker {
  public static let text = "<private>"
  public static let bytes = [UInt8]("<private>".utf8)
}

/// Whether the running image is one on which debugger-grade user evidence may
/// exist. Release images never gain it retroactively.
public enum LoggerImageKind: Sendable {
  case debug
  case release

  /// Whether a user message may be persisted as cleartext at all on this
  /// image. This is the first privacy boundary: release images redact before
  /// persistence rather than keeping a secret and promising to hide it later.
  public var mayPersistUserCleartext: Bool {
    switch self {
    case .debug: return true
    case .release: return false
    }
  }
}

/// Copy the persisted form of a user message into `write`. On a release image
/// the persisted form is the redaction marker; on a debug image it is the
/// original bytes. The result is false if output is refused, and callers must
/// treat the whole event as unwritten in that case.
@discardableResult
public func writeLoggerPersistedUserMessage(
  image: LoggerImageKind,
  messageCount: Int,
  messageByte: (Int) -> UInt8,
  write: (UInt8) -> Bool
) -> Bool {
  guard image.mayPersistUserCleartext else {
    for byte in LoggerPrivacyMarker.bytes {
      if !write(byte) { return false }
    }
    return true
  }
  var index = 0
  while index < messageCount {
    if !write(messageByte(index)) { return false }
    index += 1
  }
  return true
}

/// Copy the viewer-visible form of a persisted user message into `write`.
/// Cleartext persisted on a debug image remains visible only to the process
/// that owned it; every other viewer receives the redaction marker. A message
/// already redacted at persistence can never become cleartext later, even for
/// its owner or on a later debug boot.
@discardableResult
public func writeLoggerVisibleUserMessage(
  persistedCleartext: Bool,
  viewerIsOwner: Bool,
  messageCount: Int,
  messageByte: (Int) -> UInt8,
  write: (UInt8) -> Bool
) -> Bool {
  guard persistedCleartext, viewerIsOwner else {
    for byte in LoggerPrivacyMarker.bytes {
      if !write(byte) { return false }
    }
    return true
  }
  var index = 0
  while index < messageCount {
    if !write(messageByte(index)) { return false }
    index += 1
  }
  return true
}

/// Convenience answer form of `writeLoggerVisibleUserMessage` for service
/// clients that already materialize their output. The persisted bytes are
/// read through the supplied accessor and are never retained by this helper.
public func loggerVisibleUserMessage(
  persistedCleartext: Bool,
  viewerIsOwner: Bool,
  messageCount: Int,
  messageByte: (Int) -> UInt8
) -> [UInt8] {
  var output: [UInt8] = []
  output.reserveCapacity(
    persistedCleartext && viewerIsOwner ? messageCount : LoggerPrivacyMarker.bytes.count)
  _ = writeLoggerVisibleUserMessage(
    persistedCleartext: persistedCleartext, viewerIsOwner: viewerIsOwner,
    messageCount: messageCount, messageByte: messageByte,
    write: { byte in
      output.append(byte)
      return true
    })
  return output
}
