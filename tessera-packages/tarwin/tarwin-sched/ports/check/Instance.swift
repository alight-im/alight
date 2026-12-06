import TarwinSched
import TarwinSchedPorts

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
import TarwinArchAarch64
#endif
#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
import TarwinArchRv64
#endif
#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
import TarwinArchX64
#endif

// `KernelFloatingPointMachine` is generic over its inner machine and
// bracket lane, so compiling TarwinSchedPorts alone proves nothing about
// the specialized code a kernel receives. This module instantiates the
// composition over fixed storage-free types and, on each target, over the
// production architecture lane. It is not linked or run.

struct CheckMachine: SchedulerMachine {
  mutating func save(thread: UInt64) {}
  mutating func restore(thread: UInt64) {}
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() {}
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

struct CheckBracket: SchedulerKernelFloatingPointBracket {
  var kernelFloatingPointFrames: Int { SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth }
  func enterKernelBracket(depth: Int) -> Bool { true }
  func leaveKernelBracket(depth: Int) -> Bool { true }
}

struct EmptyCheckBracket: SchedulerKernelFloatingPointBracket {
  var kernelFloatingPointFrames: Int { 0 }
  func enterKernelBracket(depth: Int) -> Bool { false }
  func leaveKernelBracket(depth: Int) -> Bool { false }
}

@_semantics("tarwin.context.any")
func exercise<Bracket: SchedulerKernelFloatingPointBracket>(
  _ bracket: Bracket, validDepths: Bool
) -> UInt64 {
  guard var machine = KernelFloatingPointMachine(machine: CheckMachine(), bracket: bracket)
  else { return validDepths ? 0 : 1 }
  machine.save(thread: 1)
  machine.restore(thread: 2)
  machine.saveUserFPForKernel(thread: 2, depth: 0)
  machine.restoreUserFPForKernel(thread: 2, depth: 0)
  machine.enterIdle()
  machine.enterIdle(state: 1)
  machine.endCPUAccounting(executing: 2, charging: 2)
  machine.beginCPUAccounting(executing: 2, charging: 2)
  machine.saveExtendedVectors(thread: 2, mask: 1)
  machine.restoreExtendedVectors(thread: 2, mask: 1)
  _ = machine.enableExtendedVector(.sve, thread: 2, mask: 1)
  machine.releaseExtendedVectors(thread: 2)
  machine.schedulerEvent(.wakeUp(cpu: 1, thread: 2, at: 3))
  machine.schedulerMeasure(.wakeToRunning(cpu: 1, thread: 2, qos: 3, wokenAt: 3, selectedAt: 4))
  machine.settleEnergy()
  machine.frequencyChanged()
  return machine.bracketRefused ? 0 : 2
}

/// Instantiate every forwarded scheduler-machine operation in the generic
/// adapter. The zero-frame lane must refuse composition; the full-depth
/// lane must compose and forward.
@_semantics("tarwin.context.any")
public func checkKernelFloatingPointMachineInstance() -> UInt64 {
  var seen = exercise(CheckBracket(), validDepths: true)
  if KernelFloatingPointMachine(machine: CheckMachine(), bracket: EmptyCheckBracket()) == nil {
    seen &+= 4
  }
  return seen
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Instantiate the adapter over the production aarch64 lane. The pinned
/// address is not dereferenced by compilation; the function is compile
/// evidence only and is never linked or run.
@_semantics("tarwin.context.any")
public func checkArmKernelFloatingPointProductionInstance() -> UInt64 {
  guard let bytes = ArmKernelFloatingPointLane.bytes(
    frames: SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth),
    let lane = ArmKernelFloatingPointLane(
      storage: 0x8000, count: bytes,
      frames: SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth)
  else { return 0 }
  return exercise(lane, validDepths: true)
}
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Instantiate the adapter over the production x64 lane, with the ordinary
/// XSAVE state. AVX-512 changes only lane geometry, which the lane type
/// owns; the scheduler forwarding boundary is the same.
@_semantics("tarwin.context.any")
public func checkX64KernelFloatingPointProductionInstance() -> UInt64 {
  let state = X64KernelFloatingPointState.ordinary
  guard let bytes = X64KernelFloatingPointLane.bytes(
    frames: SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth, state: state),
    let lane = X64KernelFloatingPointLane(
      storage: 0x8000, count: bytes,
      frames: SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth, state: state)
  else { return 0 }
  return exercise(lane, validDepths: true)
}
#endif

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
/// Instantiate the adapter over the production rv64 lane. rv64 vector
/// width is machine evidence, so this uses the minimum architectural
/// 128-bit register length purely as a compile-time instantiation shape.
@_semantics("tarwin.context.any")
public func checkRv64KernelFloatingPointProductionInstance() -> UInt64 {
  guard let bytes = Rv64KernelFloatingPointLane.bytes(
    frames: SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth, vlenb: 16),
    let lane = Rv64KernelFloatingPointLane(
      storage: 0x8000, count: bytes,
      frames: SchedulerHeart<CheckMachine>.maximumKernelFloatingPointDepth, vlenb: 16)
  else { return 0 }
  return exercise(lane, validDepths: true)
}
#endif
