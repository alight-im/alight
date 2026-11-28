#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The instruction set the hosted kernel code was compiled for.
public enum HostedInstructionSet: Sendable {
  case aarch64, x64, rv64
}

/// The machine facts of section 5 as a hosted run can truthfully state them.
/// A feature the host cannot provide with the hardware's guarantees is
/// reported as not offered (rule 5 of section 1.4), never emulated weakly.
public struct HostedProcessorFeatures: Sendable, Equatable {
  /// Nil when the host's instruction set is not one Tarwin targets.
  public let instructionSet: HostedInstructionSet?
  /// The host's translation granule in bytes.
  public let pageBytes: Int
  /// Logical CPUs the host lets this process run on.
  public let logicalCPUCount: Int
  /// Memory tagging is not offered hosted (TarwinHosted section 7): host
  /// code is not tag-checked. `HostedTaggedMemory` models the hardware
  /// for the kernel code under test.
  public let memoryTagging: Bool
  /// Host threads have no shadow stack the port can own, so host code is
  /// not protected by one. `HostedShadowStack` models the kernel's and the
  /// user's shadow stacks for the kernel code under test.
  public let shadowStacks: Bool
  /// Hosted kernel code is ordinary host code: no pointer authentication
  /// keys or control-flow enforcement are managed by the port.
  public let controlFlowIntegrity: Bool
  /// The host's entropy source answers (section 5.2).
  public let hardwareEntropy: Bool

  /// Reads the facts from the host.
  public static func detect() -> HostedProcessorFeatures {
    #if arch(arm64)
      let instructionSet: HostedInstructionSet? = .aarch64
    #elseif arch(x86_64)
      let instructionSet: HostedInstructionSet? = .x64
    #elseif arch(riscv64)
      let instructionSet: HostedInstructionSet? = .rv64
    #else
      let instructionSet: HostedInstructionSet? = nil
    #endif
    let online = sysconf(Int32(_SC_NPROCESSORS_ONLN))
    var probe: UInt64 = 0
    return HostedProcessorFeatures(
      instructionSet: instructionSet,
      pageBytes: hostPageBytes(),
      logicalCPUCount: online > 0 ? online : 1,
      memoryTagging: false,
      shadowStacks: false,
      controlFlowIntegrity: false,
      hardwareEntropy: withUnsafeMutableBytes(of: &probe) { hostedFillEntropy($0) })
  }
}

/// Fills the buffer from the host's cryptographic entropy source, the
/// hosted stand-in for the hardware entropy of section 5.2. False when the
/// host could not fill all of it; the buffer is then zeroed, so no caller
/// can mistake a partial fill for entropy.
public func hostedFillEntropy(_ buffer: UnsafeMutableRawBufferPointer) -> Bool {
  guard var cursor = buffer.baseAddress else { return true }
  var remaining = buffer.count
  while remaining > 0 {
    #if canImport(Darwin)
      // arc4random_buf is the same kernel entropy source and cannot fail;
      // getentropy is not part of the Darwin Swift module.
      arc4random_buf(cursor, remaining)
      remaining = 0
    #else
      // The host call takes at most 256 bytes at a time.
      let chunk = min(remaining, 256)
      guard getentropy(cursor, chunk) == 0 else {
        buffer.initializeMemory(as: UInt8.self, repeating: 0)
        return false
      }
      cursor += chunk
      remaining -= chunk
    #endif
  }
  return true
}

/// The spin-wait hint for the host's instruction set.
@inline(__always)
public func hostedSpinPause() {
  // The host scheduler may have preempted the lock holder, which hardware
  // never does to a kernel CPU; yielding keeps a spinner from burning the
  // holder's time slice.
  sched_yield()
}

// MARK: Calling-thread forms, mirroring the hardware ports' free functions.

/// The machine the calling host thread executes for.
public func hostedCurrentMachine() -> HostedMachine? { hostedThreadRecord().machine }

/// The index of the virtual CPU the calling host thread executes for.
public func hostedCurrentCPU() -> Int? { hostedThreadRecord().cpu?.index }

/// The calling CPU's per-CPU base (section 8.4), or zero.
public func hostedPerCPUBase() -> UInt { hostedThreadRecord().cpu?.perCPUBase ?? 0 }

/// Installs the calling CPU's per-CPU base. False for a null or misaligned
/// base or a thread that executes for no CPU.
public func hostedInstallPerCPUBase(_ base: UInt) -> Bool {
  hostedThreadRecord().machine?.installPerCPUBase(base) ?? false
}

/// Waits for an interrupt on the calling CPU; returns at once on a thread
/// that executes for no CPU.
public func hostedWaitForInterrupt() { hostedThreadRecord().machine?.waitForInterrupt() }

/// A delivery point on the calling CPU.
public func hostedPollInterrupts() { hostedThreadRecord().machine?.pollInterrupts() }
