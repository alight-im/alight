// §24.4 migration key provisioning. The memory, stopped-state and control
// envelopes deliberately authenticate bytes under a key that exists for one
// migration attempt only. This file defines how Tessera's already
// authenticated host-to-host control channel turns its exporter secret and
// the exact attempt transcript into that key, and how a control plane proves
// that the same attempt transcript is never provisioned twice.
//
// The protocol implemented here is key provisioning, not peer discovery or
// key agreement. The host channel must already have authenticated the source
// and destination identities it names. This layer binds those identities,
// the machine identity, epoch and fresh attempt nonce to every derived byte
// so a key cannot be transplanted into another machine, host pair, epoch or
// retry of the same migration.

/// A 256-bit exporter secret supplied by the authenticated confidential
/// host-to-host channel. It is evidence for one migration attempt, not a
/// long-lived password: callers provision once, erase their copy where the
/// host key mechanism allows that, and never expose the value to the guest.
public struct MigrationChannelExporter: Sendable {
  private let bytes: [UInt8]

  /// An exporter is exactly 32 bytes. Shorter or longer values are refused
  /// rather than padded, because truncation or padding would silently make
  /// unlike channel secrets collide.
  public init?(_ bytes: [UInt8]) {
    guard bytes.count == 32 else { return nil }
    self.bytes = bytes
  }

  func withBytes<Result>(_ body: ([UInt8]) -> Result) -> Result {
    body(bytes)
  }
}

/// The 256-bit root secret from which confidential-transport direction keys
/// are expanded. It is distinct from the frame-authentication key even when
/// both are derived from the same migration attempt, keeping the two cipher
/// uses separated by HKDF labels.
public struct MigrationTransportSecret: Sendable {
  private let bytes: [UInt8]

  public init?(_ bytes: [UInt8]) {
    guard bytes.count == 32 else { return nil }
    self.bytes = bytes
  }

  func withBytes<Result>(_ body: ([UInt8]) -> Result) -> Result {
    body(bytes)
  }
}

/// The exact migration attempt a key is for. All four 32-byte values are
/// digests or random values supplied by the host control plane; none is a
/// host name, IP address, machine path or other externally interpretable
/// identity. `machineIdentity` names the machine being moved, while
/// `sourceHostIdentity` and `destinationHostIdentity` name the already
/// authenticated channel endpoints. `attemptNonce` must be fresh randomness
/// or a fresh random transcript value for this attempt.
public struct MigrationAttemptContext: Equatable, Sendable {
  public let epoch: UInt64
  public let machineIdentity: [UInt8]
  public let sourceHostIdentity: [UInt8]
  public let destinationHostIdentity: [UInt8]
  public let attemptNonce: [UInt8]

  /// Construct one validated attempt transcript. Epoch zero and `UInt64.max`
  /// are reserved by the migration streams, zero-valued digests and nonces
  /// are refused as absent evidence, and the source and destination may not
  /// be the same authenticated identity.
  public init?(
    epoch: UInt64,
    machineIdentity: [UInt8],
    sourceHostIdentity: [UInt8],
    destinationHostIdentity: [UInt8],
    attemptNonce: [UInt8]
  ) {
    func nonzero32(_ bytes: [UInt8]) -> Bool {
      bytes.count == 32 && bytes.contains { $0 != 0 }
    }
    guard epoch != 0, epoch != .max,
      nonzero32(machineIdentity), nonzero32(sourceHostIdentity),
      nonzero32(destinationHostIdentity), nonzero32(attemptNonce),
      sourceHostIdentity != destinationHostIdentity
    else { return nil }
    self.epoch = epoch
    self.machineIdentity = machineIdentity
    self.sourceHostIdentity = sourceHostIdentity
    self.destinationHostIdentity = destinationHostIdentity
    self.attemptNonce = attemptNonce
  }

  /// Canonical revision-1 transcript encoding. It has one exact spelling,
  /// fixed 144-byte length and no delimiters that implementations may
  /// interpret differently:
  ///
  /// - bytes 0...3: magic `TVMK`
  /// - bytes 4...5: transcript revision 1
  /// - bytes 6...7: reserved zero
  /// - bytes 8...15: little-endian migration epoch
  /// - then machine, source-host, destination-host and attempt-nonce
  ///   digests in that order, 32 bytes each.
  public func canonicalBytes() -> [UInt8] {
    var bytes: [UInt8] = [0x54, 0x56, 0x4d, 0x4b, 1, 0, 0, 0]
    migrationKeyAppend(&bytes, epoch, 8)
    bytes.append(contentsOf: machineIdentity)
    bytes.append(contentsOf: sourceHostIdentity)
    bytes.append(contentsOf: destinationHostIdentity)
    bytes.append(contentsOf: attemptNonce)
    return bytes
  }
}

/// The independent secrets provisioned for one migration attempt. The
/// authentication key protects the TVMA migration streams; the transport
/// secret is expanded into directional encryption and transport-authentication
/// keys for the confidential byte stream. They are never the same bytes.
public struct MigrationProvisionedKeys: Sendable {
  public let authentication: MigrationAuthenticationKey
  public let transport: MigrationTransportSecret
  /// The migration epoch bound into the canonical transcript. Keeping it
  /// with the keys prevents a control plane from accidentally using attempt
  /// keys on a stream whose envelopes name another epoch.
  public let epoch: UInt64
  /// SHA-256 of the exact canonical attempt transcript. Control-plane logs
  /// and diagnostics may carry this digest without carrying key material.
  public let transcriptDigest: [UInt8]
}

public enum MigrationKeyProvisioningError: Error, Equatable, Sendable {
  /// This exact transcript was already provisioned by this control-plane
  /// ledger. A retry after losing the migration must change its fresh
  /// attempt nonce and therefore its transcript.
  case duplicateAttempt
  /// The bounded ledger is full. Completion and erasure policy belong to
  /// the host control plane; silently dropping old attempts would weaken
  /// freshness evidence.
  case ledgerFull
  /// Internal derivation could not construct a required fixed-size key.
  /// Correct inputs make this unreachable, but key provisioning fails closed
  /// rather than emitting partial key material.
  case derivationFailed
}

private func migrationKeyAppend(_ bytes: inout [UInt8], _ value: UInt64, _ width: Int) {
  for index in 0..<width {
    bytes.append(UInt8(truncatingIfNeeded: value >> UInt64(index * 8)))
  }
}

/// RFC 5869 HKDF over tvmm's HMAC-SHA256 implementation. This is internal
/// rather than a general cryptographic service because migration provisioning
/// fixes the hash, output sizes and domain separation for its own protocol.
enum MigrationHKDF {
  static func extract(salt: [UInt8]?, inputKeyMaterial: [UInt8]) -> [UInt8] {
    let actualSalt: [UInt8]
    if let salt {
      actualSalt = salt
    } else {
      actualSalt = [UInt8](repeating: 0, count: 32)
    }
    return tvmmHmacSHA256(key: actualSalt, chunks: [inputKeyMaterial])
  }

  static func expand(pseudoRandomKey: [UInt8], info: [UInt8], length: Int) -> [UInt8]? {
    guard pseudoRandomKey.count == 32, length > 0, length <= 255 * 32 else { return nil }
    var output: [UInt8] = []
    var previous: [UInt8] = []
    var counter = 1
    while output.count < length {
      var chunks: [[UInt8]] = []
      if !previous.isEmpty { chunks.append(previous) }
      chunks.append(info)
      chunks.append([UInt8(counter)])
      previous = tvmmHmacSHA256(key: pseudoRandomKey, chunks: chunks)
      output.append(contentsOf: previous)
      counter += 1
    }
    return Array(output.prefix(length))
  }

  static func derive(
    inputKeyMaterial: [UInt8], salt: [UInt8]?, info: [UInt8], length: Int
  ) -> [UInt8]? {
    let pseudoRandomKey = extract(salt: salt, inputKeyMaterial: inputKeyMaterial)
    return expand(pseudoRandomKey: pseudoRandomKey, info: info, length: length)
  }
}

private let migrationAuthenticationInfo = Array(
  "tvmm migration v1 stream authentication".utf8)
private let migrationTransportInfo = Array(
  "tvmm migration v1 confidential transport".utf8)

/// Provision the two independent 256-bit migration secrets for one validated
/// context. HKDF-Extract uses the canonical transcript as salt and the host
/// channel exporter as input key material; HKDF-Expand labels then separate
/// frame authentication from confidential transport. The transcript therefore
/// changes every bit of both outputs, while the labels prevent the two uses
/// from sharing a key even though they belong to one attempt.
public func provisionMigrationKeys(
  exporter: MigrationChannelExporter,
  context: MigrationAttemptContext
) -> MigrationProvisionedKeys? {
  let transcript = context.canonicalBytes()
  let authenticationBytes = exporter.withBytes { secret in
    MigrationHKDF.derive(
      inputKeyMaterial: secret, salt: transcript,
      info: migrationAuthenticationInfo, length: 32)
  }
  let transportBytes = exporter.withBytes { secret in
    MigrationHKDF.derive(
      inputKeyMaterial: secret, salt: transcript,
      info: migrationTransportInfo, length: 32)
  }
  guard let authenticationBytes, let transportBytes,
    let authentication = MigrationAuthenticationKey(authenticationBytes),
    let transport = MigrationTransportSecret(transportBytes),
    authenticationBytes != transportBytes
  else { return nil }
  return MigrationProvisionedKeys(
    authentication: authentication, transport: transport, epoch: context.epoch,
    transcriptDigest: TPM2SHA256.hash(transcript))
}

/// The control plane's bounded freshness ledger. A ledger belongs to one
/// migration controller and is part of its persistent attempt discipline:
/// provisioning is successful only if the exact canonical transcript was not
/// already admitted. The transcript is recorded only after derivation
/// succeeds, so a transient key-construction failure cannot burn an attempt.
public struct MigrationKeyProvisioningLedger: Sendable {
  public let capacity: Int
  private var transcripts: Set<[UInt8]> = []

  public init?(capacity: Int) {
    guard capacity > 0, capacity <= 65_536 else { return nil }
    self.capacity = capacity
  }

  public var usedCount: Int { transcripts.count }

  public mutating func provision(
    exporter: MigrationChannelExporter,
    context: MigrationAttemptContext
  ) -> Result<MigrationProvisionedKeys, MigrationKeyProvisioningError> {
    let transcript = context.canonicalBytes()
    guard !transcripts.contains(transcript) else { return .failure(.duplicateAttempt) }
    guard transcripts.count < capacity else { return .failure(.ledgerFull) }
    guard let keys = provisionMigrationKeys(exporter: exporter, context: context)
    else { return .failure(.derivationFailed) }
    transcripts.insert(transcript)
    return .success(keys)
  }

  /// Whether this exact attempt transcript has already consumed the ledger's
  /// one provisioning edge. This is an evidence query; it does not reserve
  /// the transcript.
  public func isProvisioned(_ context: MigrationAttemptContext) -> Bool {
    transcripts.contains(context.canonicalBytes())
  }
}
