import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinProbe
import TarwinProbeKernel
import TarwinSync
import TarwinSyncCalls
import TarwinSyscall

/// The page-table, memory-pinning and entropy operations a kernel owes the
/// verified probe machine. These are composition operations, not policy:
/// implementations must make text executable-and-not-writable, make helper
/// vectors read-only-and-not-executable, reverse both only after drainage,
/// and keep pinned map memory stable until its token is returned.
public protocol ProbeVerifiedBacking: ~Copyable {
  func sealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer) -> Bool
  func unsealVerifiedProbeText(_ text: UnsafeMutableRawBufferPointer)
  func sealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer) -> Bool
  func unsealVerifiedProbeHelperVector(_ page: UnsafeMutableRawBufferPointer)
  func pinVerifiedProbeMap(_ memory: UnsafePointer<ObjectHeader>, bytes: UInt64) -> ProbeMapMemory?
  func unpinVerifiedProbeMap(_ token: UInt64)
  func verifiedProbeMapKey() -> (UInt64, UInt64)
  /// The kernel's installed stack-protector guard and the address of its
  /// nonreturning `__stack_chk_fail` entry. The vector copies both while it
  /// is writable; zero is never a valid protection state.
  func verifiedProbeStackProtection() -> (guard: UInt64, failure: UInt64)
  /// Whether every CPU in the exact population `cpus` has its kernel-mode
  /// retired-instruction meter armed. The answer is boot composition evidence
  /// and must not be derived from probe or user-controlled bytes. It is not a
  /// prefix projection: the evidence belongs to one exact composition, so a
  /// mismatched population fails closed rather than reusing its answer.
  func verifiedProbeInstructionMetersArmed(cpus: UInt64) -> Bool
}

/// A `ProbeCallMachine` composed from the kernel's existing `CallMachine`,
/// the boot-pinned signature verifier, and the platform backing above. This
/// is the reusable conformer the kernel composition links: it forwards every
/// unrelated call-machine operation unchanged and adds only the verified
/// probe-loading rules.
///
/// `sealProbeText` also installs and seals the helper vector in the canonical
/// page below the text. That ordering is part of the sandbox, not an optional
/// optimization: helper stubs in the signed text read kernel entry addresses
/// only from that kernel-controlled read-only page. The authenticated ELF
/// metadata bytes in the page are not executable input and are not needed
/// after verification, so replacing them cannot change what the signature
/// authenticated.
@safe
public struct VerifiedProbeMachine<
  Base: CallMachine,
  Trust: ProbeVerificationTrust,
  Backing: ProbeVerifiedBacking & ~Copyable
> {
  public typealias Copy = Base.Copy
  public typealias Word = Base.Word

  public var base: Base
  /// The boot-pinned backing. It is referenced rather than owned because a
  /// real backing store owns executable range reservations and must live for
  /// the kernel's life; copying it would duplicate a destructive owner.
  public let backing: UnsafePointer<Backing>
  public let verifier: UnsafeMutablePointer<ProbeSignatureVerifier<Trust>>
  /// Canonical boot-owned instruction-meter evidence when the complete boot
  /// storage composition is in use. Nil selects the backing port's legacy
  /// whole-machine answer for compositions that predate pinned meter storage.
  public let instructionMeters: UnsafePointer<ProbeInstructionMeters>?

  public init(
    base: Base,
    verifier: UnsafeMutablePointer<ProbeSignatureVerifier<Trust>>,
    backing: UnsafePointer<Backing>,
    instructionMeters: UnsafePointer<ProbeInstructionMeters>? = nil
  ) {
    self.base = base
    unsafe self.verifier = verifier
    unsafe self.backing = backing
    unsafe self.instructionMeters = instructionMeters
  }

  // MARK: ProbeCallMachine

  public func probeImageStanding(
    image: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer
  ) -> ProbeImageStanding {
    switch unsafe verifier.pointee.verify(image: image, signature: signature) {
    case .authentic: return .authentic
    case .busy: return .busy
    case .malformedInput, .foreignDevice, .signerRevoked, .imageRevoked, .signatureInvalid,
      .trainUnavailable, .trainMismatch:
      return .refused
    }
  }

  /// Authenticate and inspect the kernel-copied bytes as one admission. The
  /// returned layout/manifest are therefore the exact facts accepted by the
  /// fixed-workspace hybrid verifier, not a second parse made after a bare
  /// standing bit. Trust, signer, image-revocation, train and signature
  /// failures deliberately collapse to `.unsigned` at the system-call edge;
  /// canonical structure failures remain `.malformed` so attach reports the
  /// caller's bad object rather than a security denial.
  public func probeImageAdmission(
    image: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer,
    architecture: ProbeArchitecture, hardening: UInt64, train: ProbeTrainVersion
  ) -> ProbeImageAdmission {
    switch admitVerifiedProbeImage(
      image: image, signature: signature, verifier: unsafe verifier.pointee,
      architecture: architecture, hardening: hardening, train: train)
    {
    case .admitted(let admitted):
      return .authentic(layout: admitted.layout, manifest: admitted.manifest)
    case .busy: return .busy
    case .malformedWire, .malformedImage, .malformedManifest: return .malformed
    case .foreignDevice, .signerRevoked, .imageRevoked, .signatureInvalid,
      .trainUnavailable, .trainMismatch:
      return .unsigned
    }
  }

  public func sealProbeText(_ text: UnsafeMutableRawBufferPointer) -> Bool {
    let protection = unsafe backing.pointee.verifiedProbeStackProtection()
    guard installProbeHelperVector(
      belowText: text, stackGuard: protection.guard, stackFailure: protection.failure),
      installedProbeHelperVectorIsExact(
        belowText: text, stackGuard: protection.guard, stackFailure: protection.failure),
      let vector = probeHelperVectorPage(belowText: text)
    else { return false }
    guard unsafe backing.pointee.sealVerifiedProbeHelperVector(vector) else { return false }
    guard unsafe backing.pointee.sealVerifiedProbeText(text) else {
      unsafe backing.pointee.unsealVerifiedProbeHelperVector(vector)
      return false
    }
    return true
  }

  public func unsealProbeText(_ text: UnsafeMutableRawBufferPointer) {
    unsafe backing.pointee.unsealVerifiedProbeText(text)
    if let vector = probeHelperVectorPage(belowText: text) {
      unsafe backing.pointee.unsealVerifiedProbeHelperVector(vector)
    }
  }

  public func pinProbeMap(_ memory: UnsafePointer<ObjectHeader>, bytes: UInt64) -> ProbeMapMemory? {
    unsafe backing.pointee.pinVerifiedProbeMap(memory, bytes: bytes)
  }

  public func unpinProbeMap(_ token: UInt64) {
    unsafe backing.pointee.unpinVerifiedProbeMap(token)
  }

  public func probeMapKey() -> (UInt64, UInt64) {
    unsafe backing.pointee.verifiedProbeMapKey()
  }

  public func probeInstructionMetersArmed(cpus: UInt64) -> Bool {
    if let meters = unsafe instructionMeters {
      return unsafe meters.pointee.armed(cpus: cpus)
    }
    return unsafe backing.pointee.verifiedProbeInstructionMetersArmed(cpus: cpus)
  }

  // MARK: CallMachine forwarding

  public var copy: Copy { base.copy }
  public var userRange: Range<UInt64> { base.userRange }
  public var cpuSlot: Int { base.cpuSlot }
  public var threadSlot: Int { base.threadSlot }

  public func withWaitWord<R>(_ address: UInt64, width: UInt32, _ body: (Word) -> R) -> R? {
    base.withWaitWord(address, width: width, body)
  }
  public func critical<R>(_ body: () -> R) -> R { base.critical(body) }
  public func monotonic() -> UInt64 { base.monotonic() }
  public func liveOwner32(encodedWord: UInt32) -> UInt64 {
    base.liveOwner32(encodedWord: encodedWord)
  }
  public func schedule(_ event: AddressChange, deadline: UInt64) {
    base.schedule(event, deadline: deadline)
  }
  public func park(_ ticket: SleepTicket) -> WaitEnd { base.park(ticket) }
  public func destroy(_ header: UnsafePointer<ObjectHeader>) { unsafe base.destroy(header) }
  public func objectInfo(
    _ object: UnsafePointer<ObjectHeader>, version: UInt32, address: UInt64,
    bytesAvailable: UInt64
  ) -> ObjectInfoOutcome {
    unsafe base.objectInfo(object, version: version, address: address, bytesAvailable: bytesAvailable)
  }
  public func lastHandleClosed(koid: UInt64, kind: UInt32) {
    base.lastHandleClosed(koid: koid, kind: kind)
  }
  public func invalidated(process: UInt64, name: UInt64) {
    base.invalidated(process: process, name: name)
  }
  public func signalsChanged(_ object: UnsafePointer<ObjectHeader>) {
    unsafe base.signalsChanged(object)
  }
  public func kick(process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.kick(process: process)
  }
  public func stop(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.stop(thread: thread, of: process)
  }
  public func exitCurrentThread(code: Int64) { base.exitCurrentThread(code: code) }
  public func terminated(process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.terminated(process: process)
  }
  public func prepareThread(
    _ thread: UnsafePointer<ObjectHeader>, launch: ThreadLaunch,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadPreparation {
    unsafe base.prepareThread(thread, launch: launch, of: process)
  }
  public func discardThread(_ thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.discardThread(thread, of: process)
  }
  public func started(thread: UInt64, of process: UnsafeMutablePointer<ProcessCallState>) {
    unsafe base.started(thread: thread, of: process)
  }
  public func apply(
    _ policy: ThreadPolicy, toThread thread: UInt64,
    of process: UnsafeMutablePointer<ProcessCallState>
  ) -> ThreadApplyResult {
    unsafe base.apply(policy, toThread: thread, of: process)
  }
}

/// The machine itself is a copyable adapter: every potentially owning piece
/// is behind a pinned pointer (`verifier`, `backing` and meter evidence), so
/// copying the adapter copies no key custody, executable-range ownership or
/// probe object lifetime. The generic backing may be a noncopyable boot
/// object; that ownership fact must not leak into the per-thread machine
/// value merely because the machine names its type.
extension VerifiedProbeMachine: Copyable where Backing: ~Copyable {}

extension VerifiedProbeMachine: ProbeCallMachine where Backing: ~Copyable {}
