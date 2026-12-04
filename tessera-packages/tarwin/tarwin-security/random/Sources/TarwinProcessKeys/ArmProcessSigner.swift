import TarwinLoader
import TarwinObject
import TarwinRandomCore

/// The epoch answer of the kernel's generation source, in a form a
/// `@convention(c)` reader can publish without capturing Swift state.
/// Tag zero is no current epoch; one physical, two virtual machine and three
/// fixed debug QEMU. The last two carry the generation's low and high words.
public struct ArmProcessEpochWire: Equatable, Sendable {
  public var tag: UInt64
  public var low: UInt64
  public var high: UInt64

  public init(tag: UInt64, low: UInt64 = 0, high: UInt64 = 0) {
    self.tag = tag
    self.low = low
    self.high = high
  }

  public init(_ epoch: RandomEpoch?) {
    guard let epoch, epoch.available else {
      self.init(tag: 0)
      return
    }
    switch epoch {
    case .physical:
      self.init(tag: 1)
    case .virtualMachine(let low, let high):
      self.init(tag: 2, low: low, high: high)
    case .fixedDebugQEMU(let low, let high):
      self.init(tag: 3, low: low, high: high)
    }
  }

  public var epoch: RandomEpoch? {
    switch tag {
    case 1 where low == 0 && high == 0: return .physical
    case 2 where low | high != 0: return .virtualMachine(low: low, high: high)
    case 3 where low | high != 0: return .fixedDebugQEMU(low: low, high: high)
    default: return nil
    }
  }
}

/// Reads the kernel's current random epoch into three output words: tag, low
/// and high. The context is the caller's pinned generation-source state. Zero
/// means no answer; it is never a reused or approximate epoch. The words are
/// separate because a C-entry reader cannot name a Swift struct in its type.
public typealias ArmProcessEpochReader = @convention(c) (
  UnsafeRawPointer, UnsafeMutablePointer<UInt64>, UnsafeMutablePointer<UInt64>,
  UnsafeMutablePointer<UInt64>
) -> UInt8

/// Signs one validated pointer with the process IA key pair whose words are
/// at `keyPair` (low word first). The primitive is the architecture's small
/// assembly leaf: it installs that pair as IA, executes PACIA with the given
/// modifier, restores the kernel IA pair before returning, and leaves no key
/// word anywhere but the bank. Zero means the primitive refused.
/// `tarwin-security/ports` implements this leaf as
/// `tarwin_security_aarch64_sign_process_ia`.
public typealias ArmProcessSignPrimitive = @convention(c) (
  UnsafePointer<UInt64>, UInt64, UInt64
) -> UInt64

/// Pinned context of an `ArmProcessKeySigner`. The raw addresses name the
/// non-copyable process key bank, process and job tree held by the kernel
/// for the whole load. They are not ownership or lifetime by themselves:
/// process creation holds the same restore/task/tree locks it holds for
/// `ArmProcessKeys.withImportIA`, keeps all three objects pinned and
/// unmoving, and uses the context for no other process. The generation
/// reader is the live machine generation source, so a restored virtual
/// machine cannot keep signing with keys minted before the restore.
public struct ArmProcessSignerContext {
  public let keys: UnsafeRawPointer
  public let child: UnsafeRawPointer
  public let tree: UnsafeRawPointer
  public let root: UInt64
  public let epochState: UnsafeRawPointer
  public let epochReader: ArmProcessEpochReader
  public let signPrimitive: ArmProcessSignPrimitive

  public init(
    keys: UnsafeRawPointer, child: UnsafeRawPointer, tree: UnsafeRawPointer, root: UInt64,
    epochState: UnsafeRawPointer, epochReader: ArmProcessEpochReader,
    signPrimitive: ArmProcessSignPrimitive
  ) {
    self.keys = keys
    self.child = child
    self.tree = tree
    self.root = root
    self.epochState = epochState
    self.epochReader = epochReader
    self.signPrimitive = signPrimitive
  }

  fileprivate func currentEpoch() -> RandomEpoch? {
    var tag = UInt64(0)
    var low = UInt64(0)
    var high = UInt64(0)
    guard epochReader(epochState, &tag, &low, &high) != 0 else { return nil }
    return ArmProcessEpochWire(tag: tag, low: low, high: high).epoch
  }
}

/// The loader's `StoragePointerSigner` backed by a process's AArch64 key
/// bank (Tarwin.md sections 7.2 step 3 and 25.2). Every signature goes back
/// through `ArmProcessKeys.withImportIA`: wrong process, wrong root, frozen
/// job, retired bank or a stale virtual-machine epoch signs nothing. Key
/// words are lent only inside that call to the architecture primitive; they
/// are never copied into this value.
///
/// This type intentionally carries pinned addresses rather than copying the
/// non-copyable kernel objects. Construct it only for one load, from an
/// `ArmProcessSignerContext` whose lifetime and locking invariants the
/// process loader already owns. `signatures` counts signature requests made
/// of the signer; a refusal by ownership, freshness or the primitive returns
/// nil to the loader, which rejects the image without partial writes.
public struct ArmProcessKeySigner: StoragePointerSigner {
  private let context: UnsafePointer<ArmProcessSignerContext>
  public private(set) var signatures = 0

  public init(context: UnsafePointer<ArmProcessSignerContext>) {
    self.context = context
  }

  public mutating func sign(target: UInt64, modifier: UInt64) -> UInt64? {
    signatures &+= 1
    guard target != 0 else { return nil }
    let state = context.pointee
    let keys = state.keys.assumingMemoryBound(to: ArmProcessKeys.self)
    let child = state.child.assumingMemoryBound(to: ProcessExecution.self)
    let tree = state.tree.assumingMemoryBound(to: JobTree.self)
    return keys.pointee.withImportIA(
      child: child.pointee, root: state.root, tree: tree.pointee,
      current: { state.currentEpoch() }
    ) { keyPair in
      guard keyPair.count == 2, let base = keyPair.baseAddress else { return nil }
      let signed = state.signPrimitive(base, target, modifier)
      return signed == 0 ? nil : signed
    }
  }
}
