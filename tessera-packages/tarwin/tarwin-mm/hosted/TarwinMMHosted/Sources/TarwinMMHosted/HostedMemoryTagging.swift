import TarwinArchHostedMachine
import TarwinMM

/// The composition boundary between tarwin-mm's memory-tag rules and the
/// hosted machine's tagged memory (sections 13.11 and 14.3). The heap owns
/// allocation policy; the machine owns the tags and the check. This value
/// joins the two without giving either knowledge of the other's storage.
public final class HostedMemoryTagging: @unchecked Sendable {
  public let machine: HostedMachine
  public let memory: HostedTaggedMemory

  /// `pageCount` pages of tagged memory owned by `machine`. Nil when the
  /// machine or the host pages cannot be provided.
  public init?(machine: HostedMachine, pageCount: Int) {
    guard let memory = HostedTaggedMemory(machine: machine, pageCount: pageCount) else { return nil }
    self.machine = machine
    self.memory = memory
  }

  /// Wrap existing tagged memory. It must belong to `machine` and outlive
  /// every use of the platform returned by `kernelHeapPlatform`.
  public init(machine: HostedMachine, memory: HostedTaggedMemory) {
    self.machine = machine
    self.memory = memory
  }

  private func memoryOffset(of address: UInt, byteCount count: UInt) -> Int? {
    let base = UInt(bitPattern: memory.base)
    guard address >= base, count <= UInt(memory.byteCount), address - base <= UInt(memory.byteCount) - count
    else { return nil }
    return Int(address - base)
  }

  /// The `MemoryTagPlatform` a tagged kernel heap over `memory` is built
  /// with. Draws come from the executing CPU's generator. A heap allocation
  /// made away from a CPU is a composition error, as it would be on hardware:
  /// silently substituting a fixed tag would weaken the heap's random tags.
  /// Stores are checked against the memory's extent: a heap that hands the
  /// platform memory outside it is already violating its own contract.
  public func kernelHeapPlatform() -> MemoryTagPlatform {
    let machine = self.machine
    let memory = self.memory
    return MemoryTagPlatform(
      draw: {
        guard let tag = machine.randomTag() else {
          preconditionFailure("tagged heap allocation away from a hosted CPU")
        }
        return tag
      },
      store: { address, length, tag in
        let base = UInt(bitPattern: memory.base)
        precondition(address >= base && length <= UInt(memory.byteCount))
        let magnitude = address - base
        precondition(magnitude <= UInt(memory.byteCount))
        let offset = Int(magnitude)
        precondition(Int(length) <= memory.byteCount - offset)
        precondition(memory.setTags(tag, at: offset, byteCount: Int(length)))
      })
  }

  /// Validate the memory tags of a kernel copy to or from user memory. The
  /// logical tag is the one in `pointer`; `length` bytes are checked granule
  /// by granule before the copy, as section 13.11 requires. False when any
  /// granule is outside this memory or carries another tag.
  public func userCopyTagsValid(pointer: UInt, length: Int) -> Bool {
    TarwinMM.userCopyTagsValid(pointer: pointer, length: length) { granule in
      guard let offset = memoryOffset(of: UInt(granule), byteCount: 1) else { return nil }
      return memory.tag(at: offset)
    }
  }

  /// Apply tarwin-mm's process-class policy to the calling hosted CPU.
  /// `mte` is whether the composition admitted memory tagging machine-wide;
  /// when it did not, user checking is disabled. False when the caller is
  /// not executing for a CPU.
  @discardableResult
  public func applyUserTagPolicy(
    mte: Bool, systemProcess: Bool, driver: Bool, developmentBuild: Bool
  ) -> Bool {
    let mode = TarwinMM.userTagCheckMode(
      mte: mte, systemProcess: systemProcess, driver: driver, developmentBuild: developmentBuild)
    switch mode {
    case .synchronous: return machine.setUserTagChecking(.synchronous)
    case .asymmetric: return machine.setUserTagChecking(.asymmetric)
    case nil: return machine.setUserTagChecking(.disabled)
    }
  }

  /// The hosted machine's check for one kernel access. The returned host
  /// pointer is valid only while `memory` is; nil is the tag-check fault (or
  /// a caller executing for no CPU), never a silently unchecked access.
  public func checkedKernelAccess(
    _ pointer: UInt64, byteCount: Int, access: HostedFaultAccess
  ) -> UnsafeMutableRawPointer? {
    machine.kernelAccess(pointer, byteCount: byteCount, access)
  }
}
