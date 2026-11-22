#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import KCore

/// What a call or return on a shadow stack can find wrong.
public enum HostedShadowStackFault: Error, Equatable, Sendable {
  /// The return address differs from the one the call recorded.
  case mismatch(expected: UInt64, found: UInt64)
  /// The shadow-stack pointer left shadow-stack memory: it ran into a guard
  /// page or names memory that is not a shadow stack.
  case access(address: UInt64, access: HostedFaultAccess)
  /// No valid restore token at the address a stack switch named.
  case token(address: UInt64)

  /// The exception the hardware takes for the fault (section 18.4).
  public var cause: HostedExceptionCause {
    switch self {
    case .mismatch, .token: return .shadowStack
    case .access(let address, let access): return .pageFault(address: address, access: access)
    }
  }
}

/// A kernel shadow stack with the topology of section 8.3: return
/// addresses only, beside a kernel stack, with an inaccessible guard page
/// below and above. It is written only by the calls and returns of the
/// context it is selected on (`HostedMachine.shadowCall` and
/// `shadowReturn`), and one context at a time holds it, as the busy
/// restore token of a supervisor shadow stack ensures on hardware.
///
/// Host code is not protected by it: what it holds is what the kernel code
/// under test records through the machine, so the kernel's handling of
/// shadow stacks (allocation, switching, violation, call-chain sampling)
/// runs in host tests.
public final class HostedShadowStack: @unchecked Sendable {
  /// The mapping used when the caller does not choose one: one eighth of
  /// the kernel stack, in whole pages.
  public static var defaultBytes: Int {
    let page = hostPageBytes()
    return (HostedKernelStack.kernelStackBytes / 8 + page - 1) & ~(page - 1)
  }

  private let region: UnsafeMutableRawPointer
  private let regionBytes: Int
  public let guardBytes: Int
  /// Return addresses the stack holds when full.
  public let entryCapacity: Int
  private let entries: UnsafeMutablePointer<UInt64>
  /// Entries in use. Touched only by the context that holds the stack.
  private var used = 0
  private let busy = KernelAtomicUInt32(0)

  /// Maps a shadow stack of at least `bytes`, rounded up to whole pages.
  /// Nil for a size that holds no entry or when the host has no memory.
  public init?(bytes: Int = HostedShadowStack.defaultBytes) {
    let page = hostPageBytes()
    guard bytes >= MemoryLayout<UInt64>.size, bytes <= Int.max - 3 * page else { return nil }
    let rounded = (bytes + page - 1) & ~(page - 1)
    guard let mapped = hostAllocatePages(bytes: rounded + 2 * page) else { return nil }
    guard mprotect(mapped, page, PROT_NONE) == 0,
      mprotect(mapped + page + rounded, page, PROT_NONE) == 0
    else {
      hostReleasePages(mapped, bytes: rounded + 2 * page)
      return nil
    }
    region = mapped
    regionBytes = rounded + 2 * page
    guardBytes = page
    entryCapacity = rounded / MemoryLayout<UInt64>.size
    entries = (mapped + page).bindMemory(to: UInt64.self, capacity: entryCapacity)
  }

  deinit { hostReleasePages(region, bytes: regionBytes) }

  /// Lowest address of shadow-stack memory; the guard below ends here.
  public var base: UInt { UInt(bitPattern: region) + UInt(guardBytes) }
  /// One past the highest address; the guard above begins here.
  public var top: UInt { UInt(bitPattern: region) + UInt(regionBytes - guardBytes) }
  /// The shadow-stack pointer: the address of the newest entry, or `top`
  /// when the stack is empty.
  public var pointer: UInt { top - UInt(used * MemoryLayout<UInt64>.size) }
  /// Return addresses recorded and not yet returned through.
  public var depth: Int { used }
  /// True while a context holds the stack.
  public var isBusy: Bool { busy.loadAcquire() != 0 }

  /// True when the address lies in either guard page.
  public func isGuard(_ address: UInt) -> Bool {
    let low = UInt(bitPattern: region)
    return (address >= low && address < base) || (address >= top && address < low + UInt(regionBytes))
  }

  /// True when the address lies in shadow-stack memory.
  public func contains(_ address: UInt) -> Bool { address >= base && address < top }

  /// The return address `index` calls back from the newest, or nil past
  /// the oldest: the call chain a profiler samples (section 28.3). Read by
  /// the context that holds the stack, or while none does.
  public func returnAddress(at index: Int) -> UInt64? {
    guard index >= 0, index < used else { return nil }
    // `index` is below `used`, so the slot is one of the entries in use.
    return entries[entryCapacity - used + index]
  }

  func claim() -> Bool { busy.compareExchangeAcqRel(expected: 0, desired: 1).exchanged }
  func release() { busy.storeRelease(0) }

  func push(_ value: UInt64) -> HostedShadowStackFault? {
    guard used < entryCapacity else {
      return .access(address: UInt64(base) - 8, access: .write)
    }
    used += 1
    // `used` is at most `entryCapacity`, so the slot is inside the mapping.
    entries[entryCapacity - used] = value
    return nil
  }

  func pop(expecting value: UInt64) -> HostedShadowStackFault? {
    guard used > 0 else { return .access(address: UInt64(top), access: .read) }
    // `used` is in 1...entryCapacity, so the slot is inside the mapping.
    let recorded = entries[entryCapacity - used]
    guard recorded == value else { return .mismatch(expected: recorded, found: value) }
    used -= 1
    return nil
  }
}

extension HostedMachine {
  /// Makes `stack` the shadow stack of the calling context, or leaves it
  /// with none: calls and returns are then not checked, as with the
  /// feature off. The stack keeps its contents, so a context resumes where
  /// it left a stack it gave up. False, changing nothing, when the caller
  /// executes for no CPU of this machine or another context holds `stack`.
  @discardableResult
  public func selectShadowStack(_ stack: HostedShadowStack?) -> Bool {
    let record = hostedThreadRecord()
    guard record.machine === self, record.cpu != nil else { return false }
    if stack === record.shadow { return true }
    if let stack, !stack.claim() { return false }
    record.shadow?.release()
    record.shadow = stack
    return true
  }

  /// The shadow stack of the calling context.
  public var activeShadowStack: HostedShadowStack? {
    let record = hostedThreadRecord()
    return record.machine === self ? record.shadow : nil
  }

  /// The call instruction's shadow half: records `returnAddress` on the
  /// calling context's shadow stack. A full stack is a write fault at its
  /// lower guard page and records nothing.
  public func shadowCall(_ returnAddress: UInt64) -> HostedShadowStackFault? {
    let record = hostedThreadRecord()
    guard record.machine === self, let stack = record.shadow else { return nil }
    return stack.push(returnAddress)
  }

  /// The return instruction's shadow half: `returnAddress` must be the
  /// newest recorded one. A fault leaves the stack as it was, since the
  /// faulting return did not happen.
  public func shadowReturn(to returnAddress: UInt64) -> HostedShadowStackFault? {
    let record = hostedThreadRecord()
    guard record.machine === self, let stack = record.shadow else { return nil }
    return stack.pop(expecting: returnAddress)
  }

  /// Takes the exception a shadow-stack fault raises on the calling CPU
  /// (section 18.4): a user fault from user code, a panic from the kernel.
  @discardableResult
  public func takeShadowStackFault(
    _ fault: HostedShadowStackFault, frame: inout HostedTrapFrame
  ) -> HostedExceptionDisposition? {
    takeException(&frame, cause: fault.cause)
  }
}

/// A thread's user shadow-stack pointer, the register the kernel saves and
/// restores with the thread (sections 11.3 and 12.10). The memory is user
/// pages mapped `.shadowStack` in the thread's address space.
public struct HostedUserShadowStack: Equatable, Sendable {
  /// The address of the newest entry.
  public var pointer: UInt64
  public init(pointer: UInt64) { self.pointer = pointer }

  /// The restore token that marks `address` as a place a thread may switch
  /// its shadow stack to. It can only be written into shadow-stack memory,
  /// which user stores cannot reach.
  public static func restoreToken(at address: UInt64) -> UInt64 { address | 1 }
}

extension HostedMachine {
  private func userShadowSlot(
    _ address: UInt64, _ access: HostedFaultAccess
  ) -> Result<UnsafeMutableRawPointer, HostedShadowStackFault> {
    guard address & 7 == 0,
      let slot = HostedUserCopy(machine: self).pointer(address, .shadowStack)
    else { return .failure(.access(address: address, access: access)) }
    return .success(slot)
  }

  /// A user call on the calling CPU: records `returnAddress` on the
  /// thread's shadow stack in the active address space. Running off the
  /// mapped shadow stack, or a pointer that names other memory, is a write
  /// fault and moves nothing.
  public func userShadowCall(
    _ state: inout HostedUserShadowStack, returnAddress: UInt64
  ) -> HostedShadowStackFault? {
    guard state.pointer >= 8 else { return .access(address: 0, access: .write) }
    switch userShadowSlot(state.pointer - 8, .write) {
    case .failure(let fault): return fault
    case .success(let slot):
      slot.storeBytes(of: returnAddress.littleEndian, as: UInt64.self)
      state.pointer -= 8
      return nil
    }
  }

  /// A user return on the calling CPU: `returnAddress` must be the newest
  /// recorded one. A fault moves nothing.
  public func userShadowReturn(
    _ state: inout HostedUserShadowStack, to returnAddress: UInt64
  ) -> HostedShadowStackFault? {
    switch userShadowSlot(state.pointer, .read) {
    case .failure(let fault): return fault
    case .success(let slot):
      let recorded = UInt64(littleEndian: slot.load(as: UInt64.self))
      guard recorded == returnAddress else {
        return .mismatch(expected: recorded, found: returnAddress)
      }
      state.pointer += 8
      return nil
    }
  }

  /// Leaves a restore token on the thread's shadow stack, so the thread
  /// (or one it hands the stack to) can switch back to it. Returns the
  /// token's address through `token`.
  public func userShadowSaveToken(
    _ state: inout HostedUserShadowStack, token: inout UInt64
  ) -> HostedShadowStackFault? {
    guard state.pointer >= 8 else { return .access(address: 0, access: .write) }
    let address = state.pointer - 8
    if let fault = userShadowCall(&state, returnAddress: HostedUserShadowStack.restoreToken(at: address)) {
      return fault
    }
    token = address
    return nil
  }

  /// Switches the thread to the shadow stack whose restore token is at
  /// `address`, consuming the token: of threads racing for one token,
  /// exactly one switches. Anything but an intact token there is a fault
  /// and the thread stays on its stack.
  public func userShadowRestore(
    _ state: inout HostedUserShadowStack, token address: UInt64
  ) -> HostedShadowStackFault? {
    guard let space = current()?.space else { return .access(address: address, access: .read) }
    switch userShadowSlot(address, .read) {
    case .failure(let fault): return fault
    case .success(let slot):
      space.shadowTokens.lock()
      defer { space.shadowTokens.unlock() }
      guard
        UInt64(littleEndian: slot.load(as: UInt64.self))
          == HostedUserShadowStack.restoreToken(at: address)
      else { return .token(address: address) }
      slot.storeBytes(of: 0, as: UInt64.self)
      state.pointer = address + 8
      return nil
    }
  }
}

extension HostedUserCopy {
  /// The kernel's store into user shadow-stack memory (thread creation
  /// writes the first restore token this way). False unless the aligned
  /// word lies in a `.shadowStack` page of the active address space.
  public func storeUserShadowWord(_ value: UInt64, to address: UInt64) -> Bool {
    guard address & 7 == 0, let slot = pointer(address, .shadowStack) else { return false }
    slot.storeBytes(of: value.littleEndian, as: UInt64.self)
    return true
  }

  /// The kernel's load from user shadow-stack memory, which a profiler
  /// walks for a thread's call chain. Nil unless the aligned word lies in
  /// a `.shadowStack` page of the active address space.
  public func loadUserShadowWord(from address: UInt64) -> UInt64? {
    guard address & 7 == 0, let slot = pointer(address, .shadowStack) else { return nil }
    return UInt64(littleEndian: slot.load(as: UInt64.self))
  }
}
