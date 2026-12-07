import KCore

// What the hardware does for the first rows of section 25.2: user memory
// the kernel neither executes nor touches outside its copy routines,
// landing pads for indirect branches, and signed pointers. A CPU comes
// online with none of it enabled (section 6.7 has each CPU enable its own
// before it runs anything else), and with a control off the hardware lets
// the access through, which is what a test counts.

/// The execution controls of one CPU.
public struct HostedExecutionControls: OptionSet, Sendable {
  public let rawValue: UInt32
  public init(rawValue: UInt32) { self.rawValue = rawValue }
  /// The kernel cannot execute user memory (PXN, SMEP).
  public static let neverExecuteUser = HostedExecutionControls(rawValue: 1)
  /// The kernel cannot load from or store to user memory except through
  /// its copy routines, `HostedUserCopy` (PAN, SMAP, `SUM` clear).
  public static let neverAccessUser = HostedExecutionControls(rawValue: 2)
  /// A kernel indirect branch must land on a landing pad (BTI, IBT,
  /// Zicfilp).
  public static let branchTargets = HostedExecutionControls(rawValue: 4)
  /// Pointers are signed and authenticated with the CPU's keys; without
  /// it both instructions leave the pointer as it is.
  public static let pointerSigning = HostedExecutionControls(rawValue: 8)

  public static let all: HostedExecutionControls = [
    .neverExecuteUser, .neverAccessUser, .branchTargets, .pointerSigning,
  ]
}

/// The landing pad an indirect branch must reach while branch targets are
/// tracked: this instruction, at an address that is a multiple of four.
public enum HostedBranchTarget {
  public static var instruction: UInt32 { 0xd503_24df }
  public static var byteCount: Int { 4 }

  /// Writes the landing pad into code being built.
  public static func write(to code: UnsafeMutableRawPointer) {
    code.storeBytes(of: instruction.littleEndian, as: UInt32.self)
  }

  static func isAt(_ code: UnsafeRawPointer) -> Bool {
    UInt32(littleEndian: code.loadUnaligned(as: UInt32.self)) == instruction
  }
}

/// A fault of this file's checks, with the exception it raises.
public enum HostedExecutionFault: Error, Equatable, Sendable {
  /// Nothing is mapped there, or what is does not allow the access
  /// (`.execute` for an instruction fetch).
  case access(address: UInt64, access: HostedFaultAccess)
  /// The kernel reached user memory that a control keeps it from.
  case privileged(address: UInt64, access: HostedFaultAccess)
  /// An indirect branch landed somewhere that is not a landing pad.
  case branchTarget(address: UInt64)
  /// A pointer's signature did not match.
  case authentication(pointer: UInt64)

  public var cause: HostedExceptionCause {
    switch self {
    case .access(let address, let access), .privileged(let address, let access):
      return .pageFault(address: address, access: access)
    case .branchTarget, .authentication: return .controlFlow
    }
  }
}

/// One of a CPU's pointer keys.
public struct HostedPointerKeyValue: Equatable, Sendable {
  public var low: UInt64
  public var high: UInt64
  public init(low: UInt64 = 0, high: UInt64 = 0) {
    self.low = low
    self.high = high
  }
}

public enum HostedPointerKey: UInt8, CaseIterable, Sendable {
  case instructionA = 0
  case instructionB = 1
  case dataA = 2
  case dataB = 3
}

/// The pointer keys a CPU holds: the kernel's, or those of the thread it
/// runs, which the kernel loads and saves with the thread.
public struct HostedPointerKeys: Equatable, Sendable {
  public var instructionA = HostedPointerKeyValue()
  public var instructionB = HostedPointerKeyValue()
  public var dataA = HostedPointerKeyValue()
  public var dataB = HostedPointerKeyValue()
  public init() {}

  public subscript(key: HostedPointerKey) -> HostedPointerKeyValue {
    get {
      switch key {
      case .instructionA: return instructionA
      case .instructionB: return instructionB
      case .dataA: return dataA
      case .dataB: return dataB
      }
    }
    set {
      switch key {
      case .instructionA: instructionA = newValue
      case .instructionB: instructionB = newValue
      case .dataA: dataA = newValue
      case .dataB: dataB = newValue
      }
    }
  }
}

/// A signed pointer keeps its address in the low bits and its signature
/// above them.
public enum HostedSignedPointer {
  public static var addressBits: UInt64 { 48 }
  public static var addressMask: UInt64 { (1 << addressBits) - 1 }
  /// The pointer without its signature, unchecked.
  public static func strip(_ pointer: UInt64) -> UInt64 { pointer & addressMask }

  private static func mix(_ value: UInt64) -> UInt64 {
    var z = value &+ 0x9e37_79b9_7f4a_7c15
    z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
    z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
    return z ^ (z >> 31)
  }

  static func signature(_ address: UInt64, _ modifier: UInt64, _ key: HostedPointerKeyValue) -> UInt64 {
    var h = mix(address ^ key.low)
    h = mix((h ^ modifier) &+ key.high)
    h = mix(h ^ ((key.low << 32) | (key.low >> 32)) ^ key.high)
    return h >> addressBits
  }
}

/// A CPU's execution state, touched only by the thread executing for it.
struct HostedCPUExecutionState {
  var userBranchTracking = false
  var keys = HostedPointerKeys()
  /// Whether the kernel has installed this CPU's keys since the CPU came
  /// online. The initial zeroed key pattern is predictable hardware state,
  /// not pointer-authentication evidence, even though it has the same type.
  var keysInstalled = false
}

/// The machine's kernel code and what its CPUs did that a control would
/// have stopped.
final class HostedExecutionState: @unchecked Sendable {
  private let lock = HostMonitor()
  /// Declared kernel code, ascending and disjoint.
  private var code: [(start: UInt, end: UInt)] = []
  private let codeCount = KernelAtomicUInt32(0)
  let userExecutions = KernelAtomicUInt64(0)
  let userAccesses = KernelAtomicUInt64(0)
  let untrackedBranches = KernelAtomicUInt64(0)

  /// The index of the first range that ends above `address`. Under the lock.
  private func position(_ address: UInt) -> Int {
    var low = 0
    var high = code.count
    while low < high {
      let middle = (low + high) / 2
      if code[middle].end <= address { low = middle + 1 } else { high = middle }
    }
    return low
  }

  func declare(start: UInt, end: UInt) -> Bool {
    lock.withLock {
      let at = position(start)
      if at < code.count, code[at].start < end { return false }
      code.insert((start, end), at: at)
      codeCount.storeSeqCst(UInt32(truncatingIfNeeded: code.count))
      return true
    }
  }

  func remove(start: UInt, end: UInt) -> Bool {
    lock.withLock {
      let at = position(start)
      guard at < code.count, code[at].start == start, code[at].end == end else { return false }
      code.remove(at: at)
      codeCount.storeSeqCst(UInt32(truncatingIfNeeded: code.count))
      return true
    }
  }

  /// Where the declared code containing `address` ends; nil when none does.
  func codeEnd(containing address: UInt) -> UInt? {
    guard codeCount.loadAcquire() != 0 else { return nil }
    return lock.withLock {
      let at = position(address)
      guard at < code.count, code[at].start <= address else { return nil }
      return code[at].end
    }
  }
}

/// How a user address is reached through the calling CPU's translation.
typealias HostedUserLookup = (UInt64, HostedUserAccess) -> UnsafeMutableRawPointer?

extension HostedMachine {
  // MARK: Controls

  /// Replaces the calling CPU's execution controls. False when the caller
  /// executes for no CPU.
  @discardableResult
  public func setExecutionControls(_ controls: HostedExecutionControls) -> Bool {
    guard let cpu = current() else { return false }
    cpu.executionControls.storeSeqCst(controls.rawValue)
    return true
  }

  /// The calling CPU's execution controls; none when the caller executes
  /// for no CPU.
  public var executionControls: HostedExecutionControls {
    guard let cpu = current() else { return [] }
    return HostedExecutionControls(rawValue: cpu.executionControls.loadRelaxed())
  }

  /// A CPU's execution controls, from any thread: none for a CPU that is
  /// offline, nil for one the machine does not have.
  public func executionControls(ofCPU cpu: Int) -> HostedExecutionControls? {
    guard cpu >= 0, cpu < cpuCount else { return nil }
    guard isOnline(cpu) else { return [] }
    return HostedExecutionControls(rawValue: cpus[cpu].executionControls.loadSeqCst())
  }

  /// Whether user indirect branches on the calling CPU must reach a
  /// landing pad: the running thread's setting, which the kernel loads
  /// with the thread. False when the caller executes for no CPU.
  @discardableResult
  public func setUserBranchTracking(_ tracked: Bool) -> Bool {
    guard let cpu = current() else { return false }
    cpu.execution.userBranchTracking = tracked
    return true
  }

  public var userBranchTracking: Bool { current()?.execution.userBranchTracking ?? false }

  // MARK: Kernel code

  /// Declares host memory as kernel code: the only memory outside the
  /// user half a CPU executes. False for an empty range and for one that
  /// overlaps declared code. The memory must stay readable until
  /// `removeKernelCode`.
  public func declareKernelCode(_ code: UnsafeRawBufferPointer) -> Bool {
    guard let base = code.baseAddress, code.count > 0 else { return false }
    let start = UInt(bitPattern: base)
    return execution.declare(start: start, end: start + UInt(code.count))
  }

  /// Withdraws exactly one earlier declaration.
  public func removeKernelCode(_ code: UnsafeRawBufferPointer) -> Bool {
    guard let base = code.baseAddress, code.count > 0 else { return false }
    let start = UInt(bitPattern: base)
    return execution.remove(start: start, end: start + UInt(code.count))
  }

  // MARK: Execution

  /// The active address space, through the calling CPU's translation cache.
  private var spaceLookup: HostedUserLookup {
    { [self] address, need in
      guard let cpu = current(), let space = cpu.space,
        address < UInt64(HostedAddressSpace.userLimit),
        let found = cpu.translate(space, page: UInt(address) >> UInt(space.pageShift)),
        found.access.contains(need)
      else { return nil }
      return UnsafeMutableRawPointer(
        bitPattern: found.host + (UInt(address) & UInt(space.pageBytes - 1)))
    }
  }

  private func isLandingPad(_ code: UnsafeRawPointer?, _ address: UInt64) -> Bool {
    guard let code, address & 3 == 0 else { return false }
    return HostedBranchTarget.isAt(code)
  }

  func userFetch(_ address: UInt64, indirect: Bool, _ lookup: HostedUserLookup) -> HostedExecutionFault? {
    guard let cpu = current(), let code = lookup(address, .execute) else {
      return .access(address: address, access: .execute)
    }
    if indirect, cpu.execution.userBranchTracking, !isLandingPad(code, address) {
      return .branchTarget(address: address)
    }
    return nil
  }

  func kernelFetch(_ address: UInt64, indirect: Bool, _ lookup: HostedUserLookup) -> HostedExecutionFault? {
    guard let cpu = current() else { return .access(address: address, access: .execute) }
    let controls = HostedExecutionControls(rawValue: cpu.executionControls.loadRelaxed())
    var code: UnsafeRawPointer?
    var end = UInt.max
    if address <= UInt64(UInt.max), let codeEnd = execution.codeEnd(containing: UInt(address)) {
      code = UnsafeRawPointer(bitPattern: UInt(address))
      end = codeEnd
    } else if address < UInt64(HostedAddressSpace.userLimit) {
      if controls.contains(.neverExecuteUser) {
        return .privileged(address: address, access: .execute)
      }
      guard let user = lookup(address, .execute) else {
        return .access(address: address, access: .execute)
      }
      _ = execution.userExecutions.wrappingAddRelease(1)
      code = UnsafeRawPointer(user)
    } else {
      return .access(address: address, access: .execute)
    }
    guard indirect else { return nil }
    let landed =
      end - UInt(address) >= UInt(HostedBranchTarget.byteCount) && isLandingPad(code, address)
    if !landed {
      if controls.contains(.branchTargets) { return .branchTarget(address: address) }
      _ = execution.untrackedBranches.wrappingAddRelease(1)
    }
    return nil
  }

  func kernelDirect(
    _ address: UInt64, _ access: HostedFaultAccess, _ lookup: HostedUserLookup
  ) -> Result<UnsafeMutableRawPointer, HostedExecutionFault> {
    guard let cpu = current() else { return .failure(.access(address: address, access: access)) }
    if cpu.executionControls.loadRelaxed() & HostedExecutionControls.neverAccessUser.rawValue != 0 {
      return .failure(.privileged(address: address, access: access))
    }
    guard let user = lookup(address, access == .write ? .write : .read) else {
      return .failure(.access(address: address, access: access))
    }
    _ = execution.userAccesses.wrappingAddRelease(1)
    return .success(user)
  }

  /// A user instruction fetch at `address` on the calling CPU, in its
  /// active address space: a fault unless the page is mapped `.execute`.
  public func userFetch(at address: UInt64) -> HostedExecutionFault? {
    userFetch(address, indirect: false, spaceLookup)
  }

  /// A user indirect branch to `address`: a fetch there, which must find a
  /// landing pad while the CPU tracks user branches.
  public func userIndirectBranch(to address: UInt64) -> HostedExecutionFault? {
    userFetch(address, indirect: true, spaceLookup)
  }

  /// The kernel executing at `address` on the calling CPU. Declared
  /// kernel code executes. User memory faults while `.neverExecuteUser`
  /// is on; with it off an executable user page is executed and counted
  /// (`kernelUserExecutionCount`). Anything else is not executable.
  public func kernelFetch(at address: UInt64) -> HostedExecutionFault? {
    kernelFetch(address, indirect: false, spaceLookup)
  }

  /// A kernel indirect branch to `address`: a fetch there, which must
  /// find a landing pad while `.branchTargets` is on; with it off a branch
  /// that lands elsewhere is taken and counted
  /// (`untrackedKernelBranchCount`).
  public func kernelIndirectBranch(to address: UInt64) -> HostedExecutionFault? {
    kernelFetch(address, indirect: true, spaceLookup)
  }

  /// A kernel load from a user address outside the copy routines. A fault
  /// while `.neverAccessUser` is on; with it off the byte is read with
  /// the page's permissions and the access counted
  /// (`kernelUserAccessCount`).
  public func kernelDirectLoad(from address: UInt64) -> Result<UInt8, HostedExecutionFault> {
    kernelDirect(address, .read, spaceLookup).map { $0.load(as: UInt8.self) }
  }

  /// A kernel store to a user address outside the copy routines, as
  /// `kernelDirectLoad`.
  public func kernelDirectStore(_ value: UInt8, to address: UInt64) -> HostedExecutionFault? {
    switch kernelDirect(address, .write, spaceLookup) {
    case .success(let user):
      user.storeBytes(of: value, as: UInt8.self)
      return nil
    case .failure(let fault): return fault
    }
  }

  /// How many times a CPU of the machine executed user memory as the kernel.
  public var kernelUserExecutionCount: UInt64 { execution.userExecutions.loadAcquire() }
  /// How many times a CPU touched user memory outside the copy routines.
  public var kernelUserAccessCount: UInt64 { execution.userAccesses.loadAcquire() }
  /// How many kernel indirect branches landed off a landing pad unchecked.
  public var untrackedKernelBranchCount: UInt64 { execution.untrackedBranches.loadAcquire() }

  // MARK: Signed pointers

  /// Loads the calling CPU's pointer keys. False when the caller executes
  /// for no CPU.
  @discardableResult
  public func installPointerKeys(_ keys: HostedPointerKeys) -> Bool {
    guard let cpu = current() else { return false }
    cpu.execution.keys = keys
    cpu.execution.keysInstalled = true
    return true
  }

  /// The calling CPU's pointer keys; nil when the caller executes for no CPU.
  public var pointerKeys: HostedPointerKeys? { current()?.execution.keys }

  /// Whether the calling CPU's pointer keys were installed by the kernel
  /// rather than remaining the predictable online-reset state. False when
  /// the caller executes for no CPU.
  public var pointerKeysInstalled: Bool { current()?.execution.keysInstalled ?? false }

  /// Signs a pointer with one of the calling CPU's keys and a modifier
  /// (the address of the slot that holds it, for address diversity).
  /// While `.pointerSigning` is off the pointer comes back as it is. Nil
  /// when the caller executes for no CPU, or when the pointer has bits
  /// above its address, where the signature goes.
  public func signPointer(_ pointer: UInt64, modifier: UInt64, key: HostedPointerKey) -> UInt64? {
    guard let cpu = current() else { return nil }
    guard cpu.executionControls.loadRelaxed() & HostedExecutionControls.pointerSigning.rawValue != 0
    else { return pointer }
    guard pointer >> HostedSignedPointer.addressBits == 0 else { return nil }
    let signature = HostedSignedPointer.signature(pointer, modifier, cpu.execution.keys[key])
    return pointer | (signature << HostedSignedPointer.addressBits)
  }

  /// Checks a signed pointer against the key and modifier it was signed
  /// with and returns the address; any other pointer, key or modifier is
  /// a fault. While `.pointerSigning` is off the pointer comes back as it
  /// is, unchecked.
  public func authenticatePointer(
    _ pointer: UInt64, modifier: UInt64, key: HostedPointerKey
  ) -> Result<UInt64, HostedExecutionFault> {
    guard let cpu = current() else { return .failure(.authentication(pointer: pointer)) }
    guard cpu.executionControls.loadRelaxed() & HostedExecutionControls.pointerSigning.rawValue != 0
    else { return .success(pointer) }
    let address = HostedSignedPointer.strip(pointer)
    guard
      HostedSignedPointer.signature(address, modifier, cpu.execution.keys[key])
        == pointer >> HostedSignedPointer.addressBits
    else { return .failure(.authentication(pointer: pointer)) }
    return .success(address)
  }

  /// Takes the exception a fault of this file raises on the calling CPU
  /// (section 18.4): a user fault from user code, a panic from the kernel.
  @discardableResult
  public func takeExecutionFault(
    _ fault: HostedExecutionFault, frame: inout HostedTrapFrame
  ) -> HostedExceptionDisposition? {
    takeException(&frame, cause: fault.cause)
  }
}

/// The same instructions on a CPU that translates through the tables the
/// kernel maintains itself.
extension HostedTranslationUnit {
  private var lookup: HostedUserLookup { { [self] address, need in resolve(address, need) } }

  public func userFetch(at address: UInt64) -> HostedExecutionFault? {
    machine.userFetch(address, indirect: false, lookup)
  }

  public func userIndirectBranch(to address: UInt64) -> HostedExecutionFault? {
    machine.userFetch(address, indirect: true, lookup)
  }

  public func kernelFetch(at address: UInt64) -> HostedExecutionFault? {
    machine.kernelFetch(address, indirect: false, lookup)
  }

  public func kernelIndirectBranch(to address: UInt64) -> HostedExecutionFault? {
    machine.kernelFetch(address, indirect: true, lookup)
  }

  public func kernelDirectLoad(from address: UInt64) -> Result<UInt8, HostedExecutionFault> {
    machine.kernelDirect(address, .read, lookup).map { $0.load(as: UInt8.self) }
  }

  public func kernelDirectStore(_ value: UInt8, to address: UInt64) -> HostedExecutionFault? {
    switch machine.kernelDirect(address, .write, lookup) {
    case .success(let user):
      user.storeBytes(of: value, as: UInt8.self)
      return nil
    case .failure(let fault): return fault
    }
  }
}
