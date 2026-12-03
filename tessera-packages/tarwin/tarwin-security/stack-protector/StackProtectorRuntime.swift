// The kernel's stack-protector symbols. Compiled into the kernel together
// with the TarwinSecurity sources (see `check-stack-protector-embedded.sh`);
// never part of a hosted build, whose C library already defines them.

/// The value every protected kernel frame compares against. Zero only before
/// `installKernelStackGuard` runs in the boot entry routine.
@_silgen_name("__stack_chk_guard")
public var kernelStackGuardStorage: UInt = 0

nonisolated(unsafe) private var kernelStackGuardInstallation = StackGuardInstallation()

/// The kernel's panic entry for a corrupted stack frame. The panic package
/// implements it as a memory-corruption panic (section 30.1); it stops the
/// other CPUs, writes the panic record and never returns.
@_extern(c, "tarwin_stack_check_failed")
private func stackCheckFailed()

/// Called by compiler-generated code when a frame's guard no longer matches.
/// The frame's return address cannot be trusted, so this never returns even
/// if the panic entry does.
@_cdecl("__stack_chk_fail")
public func kernelStackCheckFail() {
  stackCheckFailed()
  while true {}
}

/// Install the boot's guard from the platform entropy source. Call once from
/// the boot entry routine, which never returns, before any other CPU starts.
public func installKernelStackGuard(drawEntropy: () -> UInt64?) -> Bool {
  kernelStackGuardInstallation.install(attempts: 8, drawEntropy: drawEntropy) { value in
    kernelStackGuardStorage = UInt(value)
  }
}
