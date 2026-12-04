#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

import KCore
import TarwinArchHostedMachine
import TarwinSchedKernel

// Kernel CPU entry composition (Tarwin.md sections 6.7 and 8.4). A CPU of a
// supported machine has entropy, pointer keys and the execution controls of
// section 5 before it runs kernel code; its per-CPU base names one fixed
// block whose layout is shared by every CPU. The hosted machine enters a
// firmware-started CPU with none of that state, so this composition is the
// exact first sequence of the kernel entry.

/// What one CPU's kernel entry established, recorded before the CPU becomes
/// the scheduler's idle context. The record is evidence boot can compare
/// with the machine's own state; it is never a substitute for the CPU's
/// rendezvous write.
public struct HostedKernelEntryRecord: Equatable, Sendable {
  public var cpu: Int
  public var perCPUBase: UInt64
  public var executionControls: HostedExecutionControls
  public var pointerKeysInstalled: Bool

  public init(
    cpu: Int, perCPUBase: UInt64, executionControls: HostedExecutionControls,
    pointerKeysInstalled: Bool
  ) {
    self.cpu = cpu
    self.perCPUBase = perCPUBase
    self.executionControls = executionControls
    self.pointerKeysInstalled = pointerKeysInstalled
  }
}

/// The fixed per-CPU block layout of the hosted kernel composition. The
/// first variable is the logical processor number, the same variable the
/// architecture probes keep in their control blocks so kernel code can
/// identify the CPU from its per-CPU base alone. Blocks are cache-line
/// aligned: one CPU's variables never share a line with another CPU's.
final class HostedKernelPerCPUBlocks: @unchecked Sendable {
  let layout: PerCPUSectionLayout
  let processorNumberOffset: PerCPUVariableOffset<UInt64>
  let cpuCount: Int
  let memory: UnsafeMutableRawBufferPointer

  init?(cpuCount: Int) {
    var layout = PerCPUSectionLayout()
    guard cpuCount > 0,
      let processorNumberOffset = layout.place(UInt64.self),
      layout.requireBlockAlignment(64),
      let blockStride = layout.blockStride,
      cpuCount <= Int.max / blockStride
    else { return nil }
    let byteCount = blockStride * cpuCount
    let memory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: byteCount, alignment: layout.alignment)

    self.layout = layout
    self.processorNumberOffset = processorNumberOffset
    self.cpuCount = cpuCount
    self.memory = memory

    for cpu in 0..<cpuCount {
      guard let base = base(forCPU: cpu),
        let slot = unsafe processorNumberOffset.slot(inBlockBase: UInt64(base), section: layout)
      else {
        memory.deallocate()
        return nil
      }
      slot.initialize(to: UInt64(cpu))
    }
  }

  deinit {
    for cpu in 0..<cpuCount {
      if let base = base(forCPU: cpu),
        let slot = unsafe processorNumberOffset.slot(inBlockBase: UInt64(base), section: layout)
      {
        slot.deinitialize(count: 1)
      }
    }
    memory.deallocate()
  }

  /// The base one CPU installs in its per-CPU base register.
  func base(forCPU cpu: Int) -> UInt? {
    guard cpu >= 0, cpu < cpuCount, let first = memory.baseAddress,
      let base = layout.blockBase(forCPU: cpu, firstBlock: UInt64(UInt(bitPattern: first))),
      base <= UInt64(UInt.max)
    else { return nil }
    return UInt(base)
  }

  /// The logical processor number in a CPU's own block.
  func processorNumber(forCPU cpu: Int) -> UInt64? {
    guard let base = base(forCPU: cpu),
      let slot = unsafe processorNumberOffset.slot(inBlockBase: UInt64(base), section: layout)
    else { return nil }
    return slot.pointee
  }
}

/// The bounded machine-entropy source behind each CPU's pointer keys. The
/// health state and the draw serialization belong to the machine's one
/// conditioner, so concurrent CPU entries cannot interleave a fill or skip
/// the repetition test. A draw that starves or fails refuses the key fill;
/// nothing falls back to predictable keys.
final class HostedKernelEntryKeySource: @unchecked Sendable {
  private let mutex: UnsafeMutablePointer<pthread_mutex_t>
  private var entropy: HostedMachineEntropy
  private var health = HostedEntropyHealth()

  init?(machine: HostedMachine) {
    guard let entropy = HostedMachineEntropy(machine: machine) else { return nil }
    self.entropy = entropy
    mutex = .allocate(capacity: 1)
    let result = pthread_mutex_init(mutex, nil)
    guard result == 0 else {
      mutex.deallocate()
      return nil
    }
  }

  deinit {
    pthread_mutex_destroy(mutex)
    mutex.deallocate()
  }

  /// Four fresh pointer keys for the calling CPU, drawn from the machine's
  /// entropy instruction in one bounded critical section.
  func keys() -> HostedPointerKeys? {
    pthread_mutex_lock(mutex)
    var words = InlineArray<8, UInt64>(repeating: 0)
    var entropy = self.entropy
    let fill = hostedFillEntropyWords(&words, from: &entropy, health: &health, draws: 64)
    self.entropy = entropy
    pthread_mutex_unlock(mutex)
    guard fill == .filled else { return nil }
    var keys = HostedPointerKeys()
    keys.instructionA = HostedPointerKeyValue(low: words[0], high: words[1])
    keys.instructionB = HostedPointerKeyValue(low: words[2], high: words[3])
    keys.dataA = HostedPointerKeyValue(low: words[4], high: words[5])
    keys.dataB = HostedPointerKeyValue(low: words[6], high: words[7])
    return keys
  }
}

/// The non-generic CPU-entry operation a firmware-entry closure can carry.
/// Keeping the operation behind this sendable object keeps the composition's
/// owner metatype out of the CPU boundary while preserving the exact fault
/// endpoint the caller passes for the entry.
final class HostedKernelEntryRunner: @unchecked Sendable {
  let blocks: HostedKernelPerCPUBlocks
  let keys: HostedKernelEntryKeySource

  init(blocks: HostedKernelPerCPUBlocks, keys: HostedKernelEntryKeySource) {
    self.blocks = blocks
    self.keys = keys
  }

  /// The kernel-entry sequence every CPU runs before it may execute any
  /// other kernel code: fresh pointer keys from the machine's entropy
  /// instruction, every execution control the hardware provides, then the
  /// CPU's fixed per-CPU base. Any failure is a broken or unsupported
  /// machine composition and is the kernel owner's fault, never a silently
  /// weakened CPU.
  func perform(
    forCPU cpu: Int, machine: HostedMachine,
    fault: (KernelSchedulerFault) -> Never
  ) -> HostedKernelEntryRecord {
    guard cpu >= 0, cpu < machine.cpuCount, machine.currentCPU == cpu,
      let pointerKeys = keys.keys(),
      machine.installPointerKeys(pointerKeys),
      machine.setExecutionControls(.all),
      let perCPUBase = blocks.base(forCPU: cpu),
      machine.installPerCPUBase(perCPUBase)
    else { fault(.machineCompositionInvalid) }
    return HostedKernelEntryRecord(
      cpu: cpu, perCPUBase: UInt64(perCPUBase), executionControls: .all,
      pointerKeysInstalled: true)
  }
}
