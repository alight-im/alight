// The compile-service role and the code memory objects it seals (Tarwin.md
// sections 7.4 and 25.3 rule 1, TIR.md section 28.2).
//
// Besides the loader, exactly one producer may make user memory executable:
// the process holding the compile-service role, by sealing a Code memory
// object. This file is the kernel's side of that rule: who holds the role,
// what a Code object may do in each state, and which mappings it admits.
// Nothing here trusts a caller-supplied "this came from the compile service"
// flag; authority is the role's own unforgeable holder proof.

/// Why a role assignment was accepted or refused.
public enum CompileServiceRoleAssignment: Equatable {
  case assigned
  /// A live process already holds the role. There is one compile service.
  case alreadyHeld
  /// The caller did not present `Launch` authority, or the image is not a
  /// system image signed by a signer allowed to produce code for others.
  case notAuthorized
  case invalidProcess
}

/// Proof that a process held the compile-service role in one role epoch.
/// Only `CompileServiceRole` creates it; a stale proof stops matching the
/// moment its holder exits, even if the same process identifier is reused.
public struct CompileServiceRoleProof: Equatable, Sendable {
  public let process: UInt64
  public let epoch: UInt64

  fileprivate init(process: UInt64, epoch: UInt64) {
    self.process = process
    self.epoch = epoch
  }
}

/// The kernel's single compile-service role.
///
/// Section 4.3 gives system services authority through what the kernel hands
/// them, never through identity, and section 9.4 gives the Launcher the
/// `Launch` resource to create processes with identity. The role is therefore
/// bound to a process when it is launched with `Launch` authority from a
/// system image; it ends when that process exits.
public struct CompileServiceRole {
  private var holder: UInt64 = 0
  /// Counts assignments. Zero means the role was never held.
  public private(set) var epoch: UInt64 = 0

  public init() {}

  public var isHeld: Bool { holder != 0 }

  /// Bind the role to `process`. `launchAuthority` is the kernel's own check
  /// that the caller presented a `Launch` resource handle. The image must be
  /// a system-profile image signed by the release key, or by the user's
  /// enrolled platform key on a standard installation (section 25.5). A
  /// developer certificate never confers the role: its holder could mint
  /// executable code for every other process.
  public mutating func assign(
    process: UInt64, launchAuthority: Bool, signer: SigningRole, systemProfile: Bool,
    certifiedInstallation: Bool, signerRevoked: Bool
  ) -> CompileServiceRoleAssignment {
    guard process != 0 else { return .invalidProcess }
    guard holder == 0 else { return .alreadyHeld }
    guard launchAuthority, systemProfile, signer == .release || signer == .enrolledPlatform,
      signerPermitted(signer, .system, certifiedInstallation, false, true, 0, signerRevoked),
      epoch != UInt64.max
    else { return .notAuthorized }
    holder = process
    epoch += 1
    return .assigned
  }

  /// The holder exited. Returns whether the role was released. Objects the
  /// old holder had not finished sealing can never be sealed afterwards.
  public mutating func processExited(_ process: UInt64) -> Bool {
    guard process != 0, holder == process else { return false }
    holder = 0
    return true
  }

  /// The holder proof for `process`, or nil when it does not hold the role.
  public func proof(for process: UInt64) -> CompileServiceRoleProof? {
    guard process != 0, holder == process else { return nil }
    return CompileServiceRoleProof(process: process, epoch: epoch)
  }

  /// Whether `proof` names the current holder in the current epoch.
  public func holds(_ proof: CompileServiceRoleProof) -> Bool {
    holder != 0 && proof.process == holder && proof.epoch == epoch
  }
}

/// What a sealed Code object holds. Dynamic TIR (TIR.md section 28.7) needs
/// the target's `tessera.tir.dynamic` entitlement; code generated from
/// shipped, signed TIR does not. The kind is part of the signed seal.
public enum SealedCodeKind: UInt8, Sendable {
  case shippedTIR = 1
  case dynamicTIR = 2
}

public enum SealedCodeState: Equatable {
  /// The compile service is generating code. Writable by the role holder
  /// only; never executable.
  case filling
  /// Writes are closed for everyone and the kernel is measuring the pages.
  case frozen
  /// Measured, device-signed and immutable. The only executable state.
  case sealed
  /// The seal failed or a page failed verification. Never executable again.
  case invalid
}

public enum SealedCodeSealResult: Equatable {
  /// Writes are closed; the object awaits measurement and its signature.
  case frozen
  case sealed
  /// The caller's proof is not the current role holder's.
  case notRoleHolder
  /// The object is not in the state the step requires.
  case wrongState
  /// A writable mapping still exists; sealing would leave a writable alias
  /// of executable pages.
  case writableMappingsRemain
  /// The device-key signature over the seal did not verify. The object is
  /// now `invalid`.
  case signatureInvalid
}

public enum SealedCodeMapResult: Equatable {
  case mapped
  case notSealed
  /// The rights are not exactly user read-execute without write.
  case rightsRefused
  /// The seal's device signature is valid on another device only.
  case notLocalDevice
  /// Dynamic CPU code and the target lacks `tessera.tir.dynamic`.
  case entitlementMissing
  case mappingCountExhausted
}

/// Byte count of the canonical seal the device key signs.
public let sealedCodeTranscriptByteCount = 64

/// Write the canonical seal: `TWSEAL1\0`, kind, architecture, five zero
/// bytes, the train's year, the page size (u32) and train month, week and two
/// zero bytes, the page count (u64) and the 32-byte content digest, all
/// little-endian. Returns false when `output` is not exactly
/// `sealedCodeTranscriptByteCount` bytes.
public func writeSealedCodeTranscript(
  kind: SealedCodeKind, architecture: CpuArchitecture, train: TarwinTrainVersion,
  pageBytes: UInt32, pageCount: UInt64, digest: Measurement256,
  into output: UnsafeMutableRawBufferPointer
) -> Bool {
  guard output.count == sealedCodeTranscriptByteCount else { return false }
  let magic: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
    (0x54, 0x57, 0x53, 0x45, 0x41, 0x4c, 0x31, 0)
  output[0] = magic.0
  output[1] = magic.1
  output[2] = magic.2
  output[3] = magic.3
  output[4] = magic.4
  output[5] = magic.5
  output[6] = magic.6
  output[7] = magic.7
  output[8] = kind.rawValue
  output[9] =
    switch architecture {
    case .aarch64: 1
    case .x64: 2
    case .rv64: 3
    }
  for i in 10..<15 { output[i] = 0 }
  output[15] = train.year
  for i in 0..<4 { output[16 + i] = UInt8(truncatingIfNeeded: pageBytes >> (8 * UInt32(i))) }
  output[20] = train.month
  output[21] = train.week
  output[22] = 0
  output[23] = 0
  for i in 0..<8 { output[24 + i] = UInt8(truncatingIfNeeded: pageCount >> (8 * UInt64(i))) }
  var word = digest.w0
  for w in 0..<4 {
    switch w {
    case 0: word = digest.w0
    case 1: word = digest.w1
    case 2: word = digest.w2
    default: word = digest.w3
    }
    for i in 0..<8 { output[32 + w * 8 + i] = UInt8(truncatingIfNeeded: word >> (8 * UInt64(i))) }
  }
  return true
}

/// One Code memory object produced by the compile service.
///
/// The object is non-copyable because its state is authority: a copy taken
/// while `filling` could stay writable after the original is sealed. The
/// memory system stores exactly one value per object and calls these
/// operations under the object's lock; every operation is constant work.
public struct SealedCodeObject: ~Copyable {
  public let id: UInt64
  public let kind: SealedCodeKind
  public let architecture: CpuArchitecture
  public let pageBytes: UInt32
  public let pageCount: UInt64
  public private(set) var state: SealedCodeState
  public private(set) var writableMappings: UInt32 = 0
  public private(set) var executableMappings: UInt64 = 0
  /// The content digest fixed at seal; nil before.
  public private(set) var digest: Measurement256?
  private let creator: CompileServiceRoleProof
  private var pager: CodeImagePager?

  /// Create an empty Code object. Only the current role holder can: no other
  /// process ever owns memory that may later become executable.
  public init?(
    id: UInt64, kind: SealedCodeKind, architecture: CpuArchitecture, pageCount: UInt64,
    creator: CompileServiceRoleProof, role: CompileServiceRole
  ) {
    let bytes: UInt32 = architecture == .aarch64 ? 16384 : 4096
    guard id != 0, pageCount != 0,
      pageCount.multipliedReportingOverflow(by: UInt64(bytes)).overflow == false,
      role.holds(creator)
    else { return nil }
    self.id = id
    self.kind = kind
    self.architecture = architecture
    self.pageBytes = bytes
    self.pageCount = pageCount
    self.creator = creator
    state = .filling
  }

  private func isCreator(
    _ proof: CompileServiceRoleProof, _ role: CompileServiceRole
  ) -> Bool {
    proof == creator && role.holds(proof)
  }

  /// Whether `proof` may write the object's bytes (mapped or not) now.
  public func writePermitted(
    by proof: CompileServiceRoleProof, role: CompileServiceRole
  ) -> Bool {
    state == .filling && isCreator(proof, role)
  }

  /// Admit one writable, never executable, mapping in the creator.
  public mutating func mapWritable(
    wanted: MappingRights, by proof: CompileServiceRoleProof,
    role: CompileServiceRole
  ) -> Bool {
    guard writePermitted(by: proof, role: role), wanted.user, wanted.writable,
      !wanted.executable, writableMappings != UInt32.max
    else { return false }
    writableMappings += 1
    return true
  }

  /// A writable mapping was removed (unmapped, or its process exited).
  public mutating func unmapWritable() -> Bool {
    guard writableMappings != 0 else { return false }
    writableMappings -= 1
    return true
  }

  /// First seal step: close writes for everyone, forever. After this returns
  /// `.frozen` the kernel measures the now-immutable pages.
  public mutating func freeze(
    by proof: CompileServiceRoleProof, role: CompileServiceRole
  ) -> SealedCodeSealResult {
    guard isCreator(proof, role) else { return .notRoleHolder }
    guard state == .filling else { return .wrongState }
    guard writableMappings == 0 else { return .writableMappingsRemain }
    state = .frozen
    return .frozen
  }

  /// Second seal step: bind the kernel's measurement of the frozen pages and
  /// check the device-key signature over the canonical seal. `digest` is the
  /// kernel's own BLAKE3 root of the frozen bytes, never a value the service
  /// supplies. `verifyDeviceSignature` receives the canonical seal bytes and
  /// returns whether the service's hybrid signature over them verifies under
  /// this device's key. A failed signature makes the object `invalid`.
  public mutating func seal(
    by proof: CompileServiceRoleProof, role: CompileServiceRole,
    train: TarwinTrainVersion, digest measured: Measurement256,
    verifyDeviceSignature: (UnsafeRawBufferPointer) -> Bool
  ) -> SealedCodeSealResult {
    guard isCreator(proof, role) else { return .notRoleHolder }
    guard state == .frozen else { return .wrongState }
    var transcript = InlineArray<64, UInt8>(repeating: 0)
    let signed = withUnsafeMutableBytes(of: &transcript) { bytes in
      writeSealedCodeTranscript(
        kind: kind, architecture: architecture, train: train, pageBytes: pageBytes,
        pageCount: pageCount, digest: measured, into: bytes)
        && verifyDeviceSignature(UnsafeRawBufferPointer(bytes))
    }
    guard signed,
      var codePager = CodeImagePager(
        pageCount: pageCount, loaderAuthenticationValid: true, signerPolicyValid: true),
      codePager.sealExecutable()
    else {
      state = .invalid
      return .signatureInvalid
    }
    digest = measured
    pager = codePager
    state = .sealed
    return .sealed
  }

  /// Admit one executable mapping of the sealed object into a target
  /// process. The rights must be exactly user read-execute; the device
  /// signature must be this device's; dynamic CPU code additionally needs the
  /// target's effective `tessera.tir.dynamic` entitlement.
  public mutating func mapExecutable(
    wanted: MappingRights, localDevice: Bool, targetSignedMask: UInt64,
    targetJobCeiling: UInt64
  ) -> SealedCodeMapResult {
    guard state == .sealed else { return .notSealed }
    guard
      userExecutableMappingAllowed(
        role: .sealedCompileCode, wanted: wanted, source: .compileServiceSealedObject)
    else { return .rightsRefused }
    guard signerPermitted(.device, .dynamicCode, true, false, localDevice, 0, false) else {
      return .notLocalDevice
    }
    if kind == .dynamicTIR {
      guard
        sealedDynamicCodeExecutionPermitted(
          sealedByCompileServiceRole: true, deviceSignatureValid: true,
          localDevice: localDevice, targetSignedMask: targetSignedMask,
          targetJobCeiling: targetJobCeiling)
      else { return .entitlementMissing }
    }
    guard executableMappings != UInt64.max else { return .mappingCountExhausted }
    executableMappings += 1
    return .mapped
  }

  /// A read-only, non-executable mapping (the code cache reads sealed code).
  /// Never admitted before the object is frozen, and never writable.
  public func mapReadOnlyPermitted(wanted: MappingRights) -> Bool {
    (state == .frozen || state == .sealed) && wanted.user && !wanted.writable
      && !wanted.executable
  }

  public mutating func unmapExecutable() -> Bool {
    guard executableMappings != 0 else { return false }
    executableMappings -= 1
    return true
  }

  /// Verify one page on page-in against the sealed digest (section 25.3 rule
  /// 2). `verifyPage` is the BLAKE3 tree proof for exactly that page. Nil
  /// means the object is not sealed or the index is outside it. The first
  /// failure returns `.invalidated(.codeSignatureInvalid)`; the caller
  /// terminates every process that maps the object, and no page of it is
  /// ever published again.
  public mutating func pageIn(
    _ index: UInt64, verifyPage: (UInt64, Measurement256) -> Bool
  ) -> NativeCodePageResult? {
    guard let root = digest, var codePager = pager else { return nil }
    let result = codePager.pageIn(index) { page in verifyPage(page, root) }
    pager = codePager
    if case .invalidated = result { state = .invalid }
    return result
  }
}
