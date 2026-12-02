// §§28.4/30.1 panic sequencing. The composition supplies a stop operation
// that does not complete until every other CPU is frozen, the frozen-machine
// snapshots, the reserved RAM accessors, the optional firmware persistent
// error-store mirror, and the platform reset operation. Reset is the last
// operation and is attempted exactly once even when capture cannot proceed.
public func panicKernel(
  _ cause: TarwinDiagnostic,
  stopOtherCPUs: () -> Bool,
  snapshots: some PanicSnapshots,
  capacity: UInt64,
  put: (UInt64, UInt8) -> Void,
  persist: () -> Void,
  mirrorCommitted: (UInt64) -> Bool,
  reset: () -> Void
) -> PanicCaptureResult {
  // This entry point cannot return an error to its caller: it is already the
  // kernel's terminal error path. A nonsensical cause is itself an unexpected
  // kernel fault, while a panic-area cause is preserved exactly for diagnosis.
  let panicCause = cause.area == .panic && cause.response == .panicKernel
    ? cause : .unexpectedKernelFault
  var result = PanicCaptureResult.unavailable
  if stopOtherCPUs() {
    result = capturePanic(
      panicCause, snapshots, capacity: capacity, put: put, persist: persist,
      mirrorCommitted: mirrorCommitted)
  }
  reset()
  return result
}
