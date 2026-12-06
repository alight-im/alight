import GuestCases
import GuestPlatform
import GuestRuntime
import GuestSuite

// Entry of the conformance guest: give Swift a heap, then run the plan.

@_silgen_name("__heap_start") nonisolated(unsafe) private var heapStart: UInt8

@_cdecl("guest_main")
public func guestMain(_ first: UInt, _ second: UInt) {
  let base = withUnsafeMutablePointer(to: &heapStart) { UInt(bitPattern: $0) }
  #if arch(riscv64)
    let bootArgument = second
  #else
    let bootArgument = first
  #endif
  if let end = guestMemoryEnd(bootArgument: bootArgument), end > base {
    guestHeapInstall(base: base, end: end)
  }
  #if arch(riscv64)
    let bootProcessor = first
  #else
    let bootProcessor: UInt = 0
  #endif
  let machineProcessors = guestProcessorCount()
  let actors = guestStartProcessors(bootProcessor: bootProcessor)
  guestSuiteRun(
    build: guestBuild, machineProcessors: machineProcessors, actors: actors, cases: guestCases())
}

@_cdecl("guest_secondary")
public func guestSecondaryEntry(_ index: UInt) {
  guestSecondary(index)
}

@_cdecl("guest_debug_stop_interrupt")
public func guestDebugStopInterruptEntry(_ frame: UnsafeMutablePointer<UInt8>, _ identity: UInt64) {
  guestDebugStopInterrupt(frame, identity)
}

@_cdecl("guest_debug_break_trap")
public func guestDebugBreakTrapEntry(
  _ frame: UnsafeMutablePointer<UInt8>, _ identity: UInt64, _ cause: UInt64
) -> UInt64 {
  guestDebugBreakTrap(frame, identity, cause)
}

#if arch(x86_64)
  @_cdecl("guest_trap_x64")
  public func guestTrapX64(
    _ vector: UInt64, _ error: UInt64, _ addressWithError: UInt64, _ addressWithout: UInt64,
    _ faultAddress: UInt64
  ) {
    let pushesError =
      vector == 8 || (vector >= 10 && vector <= 14) || vector == 17 || vector == 21
      || vector == 29 || vector == 30
    guestSuiteTrap(
      vector, pushesError ? error : 0, pushesError ? addressWithError : addressWithout,
      faultAddress)
  }
#else
  @_cdecl("guest_trap")
  public func guestTrap(_ kind: UInt64, _ cause: UInt64, _ address: UInt64, _ detail: UInt64) {
    guestSuiteTrap(kind, cause, address, detail)
  }
#endif
