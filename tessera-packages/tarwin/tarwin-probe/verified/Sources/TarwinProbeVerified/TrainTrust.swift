import Synchronization
import TarwinProbe
import TarwinSecurity

// Live train revocation for verified probe loading (Tarwin §25.3 with
// §27.4). PR-059's immutable adapter is the boot-time form; this directory is
// the update form. A train update is copied once into one of two pinned wire
// slots, validated in that exact copy, checked as a monotone superset of the
// current member, and then published atomically. Load-path lookups stay
// binary searches in canonical wire bytes. No heap representation and no
// scan of probe or update history is involved.
//
// A slot word is open/reader-count in one atomic (`1` is the open bit and
// each reader adds two). Readers acquire by compare-and-swap only while the
// open bit is set. The single writer clears the open bit first, so no new
// reader can enter after close even if it had already loaded the slot number;
// once the count drains the writer alone may replace the bytes and validated
// view. This is the race a pair of atomic open/count words would leave.

private let probeTrainSlotOpen: UInt64 = 1
private let probeTrainReader: UInt64 = 2
private let probeTrainNoCurrent: UInt64 = 2
private let probeTrainDrainAttempts: UInt64 = 1 << 16
private let probeTrainAcquireAttempts: UInt64 = 1024

@inline(__always)
private func probeTrainAcquireSlot(_ state: borrowing Atomic<UInt64>) -> Bool {
  while true {
    let seen = state.load(ordering: .acquiring)
    guard seen & probeTrainSlotOpen != 0, seen <= UInt64.max - probeTrainReader
    else { return false }
    if state.compareExchange(
      expected: seen, desired: seen + probeTrainReader,
      ordering: .sequentiallyConsistent
    ).exchanged {
      return true
    }
  }
}

@inline(__always)
private func probeTrainReleaseSlot(_ state: borrowing Atomic<UInt64>) {
  state.wrappingSubtract(probeTrainReader, ordering: .releasing)
}

@inline(__always)
private func probeTrainCloseSlot(_ state: borrowing Atomic<UInt64>) {
  while true {
    let seen = state.load(ordering: .acquiring)
    if seen & probeTrainSlotOpen == 0 { return }
    if state.compareExchange(
      expected: seen, desired: seen & ~probeTrainSlotOpen,
      ordering: .sequentiallyConsistent
    ).exchanged {
      return
    }
  }
}

@inline(__always)
private func probeTrainOpenSlot(_ state: borrowing Atomic<UInt64>) {
  while true {
    let seen = state.load(ordering: .acquiring)
    if seen & probeTrainSlotOpen != 0 { return }
    if state.compareExchange(
      expected: seen, desired: seen | probeTrainSlotOpen,
      ordering: .sequentiallyConsistent
    ).exchanged {
      return
    }
  }
}

@inline(__always)
private func probeTrainReaders(_ state: borrowing Atomic<UInt64>) -> UInt64 {
  state.load(ordering: .acquiring) / probeTrainReader
}

@inline(__always)
func probeTrainRangesOverlap(
  _ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer
) -> Bool {
  guard let firstBase = first.baseAddress, let secondBase = second.baseAddress,
    first.count != 0, second.count != 0
  else { return false }
  let firstStart = UInt(bitPattern: firstBase)
  let secondStart = UInt(bitPattern: secondBase)
  guard firstStart <= UInt.max - UInt(first.count),
    secondStart <= UInt.max - UInt(second.count)
  else { return true }
  return firstStart < secondStart + UInt(second.count)
    && secondStart < firstStart + UInt(first.count)
}

/// The result of installing one authenticated canonical train revocation
/// member. The train's own signature validation happens before this directory
/// is asked to install the member; these outcomes cover shape, capacity,
/// monotonicity and transient publication occupancy.
public enum ProbeTrainRevocationInstall: Equatable, Sendable {
  case installed(TarwinTrainVersion)
  case malformed
  case tooLarge
  case nonMonotone
  /// An initial-trust installation found a train already published. The
  /// existing publication is left untouched because revocation state is
  /// monotone and must never be replaced by a second boot identity.
  case alreadyInstalled
  /// The copied canonical member is well formed but is not the exact train
  /// the boot composition authenticates as its initial probe train.
  case unexpectedTrain
  case busy
}

/// One typed slot for the validated view belonging to one wire-memory slot.
/// Storage handed to the directory is owned by it for the kernel's life;
/// callers allocate it but do not read or write it themselves.
public struct ProbeTrainRevocationListSlot {
  public var list: RevocationWireList?

  public init() {}
}

/// The kernel's live two-slot train revocation directory. `first` and
/// `second` are pinned disjoint wire-copy memories of equal nonzero capacity,
/// and `listStorage` is two initialized slots pinned beside them. A directory
/// starts empty; until the first train installs, every trust lookup fails
/// closed rather than treating absence of evidence as absence of revocation.
@safe
public struct ProbeTrainRevocationDirectory: ~Copyable, @unchecked Sendable {
  public let capacity: Int
  private let firstBytes: UnsafeMutableRawBufferPointer
  private let secondBytes: UnsafeMutableRawBufferPointer
  private let listSlots: UnsafeMutablePointer<ProbeTrainRevocationListSlot>
  private let writer = Atomic<UInt64>(0)
  private let current = Atomic<UInt64>(probeTrainNoCurrent)
  private let firstState = Atomic<UInt64>(probeTrainSlotOpen)
  private let secondState = Atomic<UInt64>(probeTrainSlotOpen)

  @_semantics("tarwin.context.any")
  public init?(
    first: UnsafeMutableRawBufferPointer,
    second: UnsafeMutableRawBufferPointer,
    listStorage: UnsafeMutableBufferPointer<ProbeTrainRevocationListSlot>
  ) {
    guard first.count != 0, first.count == second.count,
      let firstBase = first.baseAddress, let secondBase = second.baseAddress,
      listStorage.count == 2, let listBase = listStorage.baseAddress
    else { return nil }
    let listBytes = MemoryLayout<ProbeTrainRevocationListSlot>.stride * 2
    let listsAsBytes = unsafe UnsafeRawBufferPointer(
      start: UnsafeRawPointer(listBase), count: listBytes)
    guard unsafe !probeTrainRangesOverlap(
        UnsafeRawBufferPointer(first), UnsafeRawBufferPointer(second)),
      unsafe !probeTrainRangesOverlap(UnsafeRawBufferPointer(first), listsAsBytes),
      unsafe !probeTrainRangesOverlap(UnsafeRawBufferPointer(second), listsAsBytes)
    else { return nil }
    capacity = first.count
    unsafe firstBytes = UnsafeMutableRawBufferPointer(start: firstBase, count: first.count)
    unsafe secondBytes = UnsafeMutableRawBufferPointer(start: secondBase, count: second.count)
    unsafe listSlots = listBase
    unsafe (listBase + 0).pointee.list = nil
    unsafe (listBase + 1).pointee.list = nil
  }

  private func acquire(_ index: UInt64) -> Bool {
    index == 0
      ? probeTrainAcquireSlot(firstState)
      : probeTrainAcquireSlot(secondState)
  }

  private func release(_ index: UInt64) {
    if index == 0 {
      probeTrainReleaseSlot(firstState)
    } else {
      probeTrainReleaseSlot(secondState)
    }
  }

  private func close(_ index: UInt64) {
    if index == 0 {
      probeTrainCloseSlot(firstState)
    } else {
      probeTrainCloseSlot(secondState)
    }
  }

  private func open(_ index: UInt64) {
    if index == 0 {
      probeTrainOpenSlot(firstState)
    } else {
      probeTrainOpenSlot(secondState)
    }
  }

  private func readers(_ index: UInt64) -> UInt64 {
    index == 0 ? probeTrainReaders(firstState) : probeTrainReaders(secondState)
  }

  private func bytes(_ index: UInt64) -> UnsafeMutableRawBufferPointer {
    unsafe index == 0 ? firstBytes : secondBytes
  }

  private func listSlot(_ index: UInt64) -> UnsafeMutablePointer<ProbeTrainRevocationListSlot> {
    unsafe listSlots + Int(index)
  }

  /// Run `body` with the currently published validated revocation list. Nil
  /// means no train is installed or acquisition did not settle inside the
  /// bounded retry window. Readers hold the slot only for one bounded binary
  /// search or version read; the retry window is for crossing an update's
  /// publication boundary, never for waiting behind another reader.
  public func withCurrentRevocationList<R>(
    _ body: (borrowing RevocationWireList) -> R
  ) -> R? {
    var attempt: UInt64 = 0
    while attempt < probeTrainAcquireAttempts {
      let index = current.load(ordering: .acquiring)
      guard index < probeTrainNoCurrent else { return nil }
      guard acquire(index) else {
        attempt += 1
        continue
      }
      if current.load(ordering: .acquiring) == index,
        let list = unsafe listSlot(index).pointee.list
      {
        let result = body(list)
        release(index)
        return result
      }
      release(index)
      attempt += 1
    }
    return nil
  }

  /// The train of the currently published revocation member.
  public func currentTrain() -> TarwinTrainVersion? {
    withCurrentRevocationList { $0.train }
  }

  /// Install one authenticated canonical revocation member. The input bytes
  /// are copied before validation so the view the kernel later searches is
  /// exactly the bytes that passed validation. Updates must be same-or-later
  /// train monotone supersets, enforced by `revocationWireUpdatePermitted`.
  /// `busy` means another update holds the writer or readers have not drained
  /// the inactive slot; no publication state was changed.
  @discardableResult
  public func install(_ update: UnsafeRawBufferPointer) -> ProbeTrainRevocationInstall {
    unsafe install(update, initialTrain: nil)
  }

  /// Install the first authenticated train only when its copied canonical
  /// member is exactly `expectedTrain`. The check happens after the input has
  /// been copied into the inactive slot and validated there, so a mutable or
  /// racing input cannot pass with one train and publish another. If any
  /// train is already current the existing publication is authoritative and
  /// the input is not copied.
  @discardableResult
  public func installInitial(
    _ update: UnsafeRawBufferPointer, expectedTrain: TarwinTrainVersion
  ) -> ProbeTrainRevocationInstall {
    unsafe install(update, initialTrain: expectedTrain)
  }

  private func install(
    _ update: UnsafeRawBufferPointer, initialTrain: TarwinTrainVersion?
  ) -> ProbeTrainRevocationInstall {
    guard writer.compareExchange(
      expected: 0, desired: 1, ordering: .sequentiallyConsistent
    ).exchanged else { return .busy }
    defer { writer.store(0, ordering: .releasing) }

    guard update.count <= capacity else { return .tooLarge }
    guard update.count != 0, let updateBase = update.baseAddress else { return .malformed }
    let nowCurrent = current.load(ordering: .acquiring)
    if initialTrain != nil, nowCurrent != probeTrainNoCurrent { return .alreadyInstalled }
    let target: UInt64 = nowCurrent == 0 ? 1 : 0
    let targetBytes = unsafe bytes(target)
    guard unsafe !probeTrainRangesOverlap(update, UnsafeRawBufferPointer(targetBytes))
    else { return .malformed }

    close(target)
    var drained = readers(target) == 0
    var drainAttempt: UInt64 = 0
    while !drained, drainAttempt < probeTrainDrainAttempts {
      drained = readers(target) == 0
      drainAttempt += 1
    }
    guard drained else {
      open(target)
      return .busy
    }

    unsafe UnsafeMutableRawBufferPointer(
      start: targetBytes.baseAddress, count: update.count
    ).copyMemory(from: UnsafeRawBufferPointer(start: updateBase, count: update.count))
    let copied = unsafe UnsafeRawBufferPointer(
      start: targetBytes.baseAddress, count: update.count)
    guard let updateList = unsafe RevocationWireList(copied) else {
      open(target)
      return .malformed
    }
    if let initialTrain, updateList.train != initialTrain {
      open(target)
      return .unexpectedTrain
    }

    if nowCurrent < probeTrainNoCurrent,
      let currentList = unsafe listSlot(nowCurrent).pointee.list,
      !revocationWireUpdatePermitted(current: currentList, update: updateList)
    {
      open(target)
      return .nonMonotone
    }

    unsafe listSlot(target).pointee.list = updateList
    open(target)
    current.store(target, ordering: .releasing)
    return .installed(updateList.train)
  }
}

/// Production-shaped live trust for the probe verifier: pinned device public
/// key halves and certificate serial, external secure-element/TPM provenance,
/// and the kernel's live train revocation directory. Admission consumes one
/// snapshot taken while a revocation slot is held, so a train update cannot
/// pair the newer train with the older list; the separate accessors below
/// are diagnostics, not admission evidence.
@safe
public struct ProbeTrainVerificationTrust: ProbeVerificationTrust {
  public let ed25519Key: UnsafeRawBufferPointer
  public let mldsa65Key: UnsafeRawBufferPointer
  public let deviceKeySerial: UnsafeRawBufferPointer
  public let thisDevice: Bool
  public let directory: UnsafePointer<ProbeTrainRevocationDirectory>

  public init?(
    ed25519Key: UnsafeRawBufferPointer,
    mldsa65Key: UnsafeRawBufferPointer,
    deviceKeySerial: UnsafeRawBufferPointer,
    thisDevice: Bool,
    directory: UnsafePointer<ProbeTrainRevocationDirectory>
  ) {
    guard ed25519Key.count == 32, mldsa65Key.count == 1952,
      (1...20).contains(deviceKeySerial.count)
    else { return nil }
    unsafe self.ed25519Key = ed25519Key
    unsafe self.mldsa65Key = mldsa65Key
    unsafe self.deviceKeySerial = deviceKeySerial
    self.thisDevice = thisDevice
    unsafe self.directory = directory
  }

  public func probeEd25519PublicKey() -> UnsafeRawBufferPointer { unsafe ed25519Key }
  public func probeMLDSA65PublicKey() -> UnsafeRawBufferPointer { unsafe mldsa65Key }
  public func probeDeviceKeyIsLocal() -> Bool { thisDevice }

  public func probeDeviceKeyRevoked() -> Bool {
    unsafe directory.pointee.withCurrentRevocationList {
      unsafe $0.serialRevoked(role: .device, serial: deviceKeySerial)
    } ?? true
  }

  public func probeImageRevoked(_ identifier: ProbeBuildIdentifier) -> Bool {
    var encoded = InlineArray<32, UInt8>(repeating: 0)
    var index = 0
    while index < 32 {
      encoded[index] = identifier.byte(UInt64(index))
      index += 1
    }
    return withUnsafeBytes(of: &encoded) { bytes in
      unsafe directory.pointee.withCurrentRevocationList {
        unsafe $0.buildIdentifierRevoked(bytes)
      } ?? true
    }
  }

  /// The probe-manifest train corresponding to the live revocation train.
  /// Nil before the first train installs; a loader must not admit probes in
  /// that state because it has no running train fact to authenticate against.
  public func probeAdmissionTrain() -> ProbeTrainVersion? {
    guard let train = unsafe directory.pointee.currentTrain() else { return nil }
    return ProbeTrainVersion(year: train.year, month: train.month, week: train.week)
  }

  /// Read train, signer revocation and build revocation while holding the
  /// same validated wire slot. The writer cannot replace those bytes until
  /// the reader count drops, so the three facts cannot span a publication
  /// boundary even when a train update is copying the inactive slot.
  public func probeAdmissionFacts(image identifier: ProbeBuildIdentifier) -> ProbeAdmissionFacts? {
    var encoded = InlineArray<32, UInt8>(repeating: 0)
    var index = 0
    while index < 32 {
      encoded[index] = identifier.byte(UInt64(index))
      index += 1
    }
    return withUnsafeBytes(of: &encoded) { bytes in
      unsafe directory.pointee.withCurrentRevocationList { list in
        let train = list.train
        return ProbeAdmissionFacts(
          train: ProbeTrainVersion(year: train.year, month: train.month, week: train.week),
          deviceKeyRevoked: unsafe list.serialRevoked(role: .device, serial: deviceKeySerial),
          imageRevoked: unsafe list.buildIdentifierRevoked(bytes))
      }
    }
  }
}

/// Copy the two public halves of the probe-role device key out of the kernel
/// keyring into immutable trust memory. False leaves neither half partially
/// installed: both outputs are zeroed, so boot cannot accidentally trust a
/// half-written identity. `work` is the keyring's pinned ML-DSA key-generation
/// workspace; the copied values are public keys, not secret material.
@safe
public func copyProbeDeviceVerificationKeys(
  keyring: borrowing KernelKeyring,
  classical: UInt64,
  postQuantum: UInt64,
  intoEd25519 ed25519: UnsafeMutableRawBufferPointer,
  intoMLDSA65 mldsa65: UnsafeMutableRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  guard ed25519.count == 32, mldsa65.count == 1952 else { return false }
  let classicalCopied = unsafe keyring.copyPublicKey(of: classical, into: ed25519)
  let postQuantumCopied = unsafe keyring.copyPostQuantumPublicKey(
    of: postQuantum, into: mldsa65, work: work)
  let copied = classicalCopied && postQuantumCopied
  guard copied else {
    for index in ed25519.indices { unsafe ed25519[index] = 0 }
    for index in mldsa65.indices { unsafe mldsa65[index] = 0 }
    return false
  }
  return true
}
