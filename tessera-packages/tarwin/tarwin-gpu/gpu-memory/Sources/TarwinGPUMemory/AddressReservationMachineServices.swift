import TarwinGPUKernel
import TarwinKernelRandom
import TarwinRandomCore

/// The production machine-composition boundary for the GPU address-placement
/// random word of Tarwin.md sections 13.9 and 22.1 rule 3.
///
/// The machine has exactly one kernel random generator and exactly one lock
/// ordering every read or reseed of it. `withGpuAddressReservationRandom`
/// runs its body once under that lock with preemption and same-CPU interrupt
/// re-entry disabled, passing the pinned generator and the trusted machine
/// generation read inside the same critical section. That ordering matters:
/// a generation read outside the lock can cross a reseed or restore, and a
/// stale or unavailable generation makes `KernelRandom` fail closed rather
/// than emit predictable output. The hook never sleeps or allocates once
/// entered, never inspects client memory and never reenters the random lock.
///
/// The generator pointer is pinned machine storage, not driver state and not
/// a second randomness source. GPU placement uses only the small nonblocking
/// draw below; continuous reseeding remains the machine random service's
/// sleepable work under the same lock.
public protocol GpuAddressReservationServiceMachine: AddressReservationCallMachine {
  /// Run `body` under the machine's one kernel-random lock. `random` is the
  /// pinned generator and `generation` is the trusted generation evidence
  /// current inside that lock. The body is nonescaping and does not use the
  /// generator after the hook returns.
  @_semantics("tarwin.context.any")
  func withGpuAddressReservationRandom<R>(
    _ body: (UnsafeMutablePointer<KernelRandom>, RandomEpoch?) -> R
  ) -> R
}

extension GpuAddressReservationServiceMachine {
  /// One non-sleeping word of the machine's kernel random generator. Nil is
  /// the generator's exact refusal — unavailable or stale generation
  /// evidence, or an exhausted reseed budget — and is never replaced by a
  /// caller, client, driver or weaker local source.
  // Invariant: `random` is the machine's pinned `KernelRandom`, valid for
  // the body by the hook contract above. Only its documented `fill` is used,
  // inside the machine's random lock.
  @_semantics("tarwin.context.any")
  public func addressReservationWord() -> UInt64? {
    withGpuAddressReservationRandom { random, generation in
      var word: UInt64 = 0
      let ready = withUnsafeMutableBytes(of: &word) { bytes in
        unsafe random.pointee.fill(bytes, generation: generation)
      }
      return ready ? UInt64(littleEndian: word) : nil
    }
  }
}
