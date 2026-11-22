// Process half of the user-trap probe: unprivileged code that makes real
// system calls through LibTessera's stub and checks what comes back. It
// records a verdict in its own image and ends by issuing the system-call
// instruction from outside LibTessera, which must not return.
import TarwinABI
import TarwinObject
import TarwinSyscall

/// Issues `number` with `input` in the argument registers; fills `output`
/// with status, detail and the two values; returns how many registers that
/// carry no result came back changed.
@_extern(c, "library_call") func libraryCall(
  _ number: UInt64, _ input: UnsafePointer<UInt64>, _ output: UnsafeMutablePointer<UInt64>
) -> UInt64
@_extern(c, "outside_call") func outsideCallStub(_ number: UInt64, _ argument: UInt64)
func outsideCall(_ number: UInt64, _ argument: UInt64) -> Never {
  outsideCallStub(number, argument)
  while true {}
}
@_extern(c, "user_report") func report(_ verdict: UInt64)

struct Outcome {
  var status: UInt64 = 0
  var detail: UInt64 = 0
  var first: UInt64 = 0
  var second: UInt64 = 0
  var changed: UInt64 = 0
  var code: UInt32 { UInt32(truncatingIfNeeded: status) }
}

func call(_ number: UInt64, _ a0: UInt64 = 0, _ a1: UInt64 = 0) -> Outcome {
  // Unused argument registers carry distinct values so a changed one shows.
  var input: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (
    a0, a1, 0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7
  )
  var output: (UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0)
  var outcome = Outcome()
  withUnsafeMutableBytes(of: &input) { inBytes in
    withUnsafeMutableBytes(of: &output) { outBytes in
      outcome.changed = libraryCall(
        number, inBytes.baseAddress!.assumingMemoryBound(to: UInt64.self),
        outBytes.baseAddress!.assumingMemoryBound(to: UInt64.self))
    }
  }
  (outcome.status, outcome.detail, outcome.first, outcome.second) = output
  return outcome
}

/// A failed check leaves its number as the verdict and ends the process the
/// same way a pass does, so the kernel reports which check it was.
func stop(_ check: UInt64) -> Never {
  report(check)
  outsideCall(TarwinCall.handleClose, 0)
}

struct HandleInfoRecord {
  var kind: UInt64 = 0
  var rights: UInt64 = 0
  var koid: UInt64 = 0
  var reserved: UInt64 = 0
}

@_cdecl("user_main")
public func userMain(_ first: UInt64, _ kernelAddress: UInt64, _ unmappedAddress: UInt64) -> Never {
  // 1. Duplicate with the same rights: a second name for the same object.
  let duplicate = call(TarwinCall.handleDuplicate, first, TarwinRights.same)
  guard duplicate.status == 0, duplicate.changed == 0, duplicate.first != first else { stop(1) }

  // 2. Handle.info writes its record into this process's memory, at an
  // address that is not word aligned.
  var storage: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (0, 0, 0, 0, 0, 0)
  var original = HandleInfoRecord()
  var copy = HandleInfoRecord()
  var infoStatus: (UInt64, UInt64) = (1, 1)
  var infoChanged: UInt64 = 1
  withUnsafeMutableBytes(of: &storage) { bytes in
    let address = UInt64(UInt(bitPattern: bytes.baseAddress!)) + 3
    let a = call(TarwinCall.handleInfo, first, address)
    original = bytes.loadUnaligned(fromByteOffset: 3, as: HandleInfoRecord.self)
    let b = call(TarwinCall.handleInfo, duplicate.first, address)
    copy = bytes.loadUnaligned(fromByteOffset: 3, as: HandleInfoRecord.self)
    infoStatus = (a.status, b.status)
    infoChanged = a.changed + b.changed
  }
  guard infoStatus == (0, 0), infoChanged == 0, original.koid != 0, original.koid == copy.koid,
    original.kind == copy.kind, original.rights == copy.rights,
    original.rights & TarwinRights.duplicate != 0
  else { stop(2) }

  // 3. An output address the process cannot write: the kernel's own memory
  // and an address with nothing mapped. Both are InvalidArgument, and the
  // kernel page is untouched (the kernel keeps running on it).
  let toKernel = call(TarwinCall.handleInfo, first, kernelAddress)
  let toNothing = call(TarwinCall.handleInfo, first, unmappedAddress)
  guard toKernel.code == 1, toNothing.code == 1, toKernel.changed == 0, toNothing.changed == 0
  else { stop(3) }

  // 4. Replace narrows the duplicate to WAIT; the old name is dead and the
  // new one cannot be duplicated.
  let replaced = call(TarwinCall.handleReplace, duplicate.first, TarwinRights.wait)
  guard replaced.status == 0, replaced.changed == 0, replaced.first != duplicate.first else {
    stop(4)
  }
  let dead = call(TarwinCall.handleClose, duplicate.first)
  let denied = call(TarwinCall.handleDuplicate, replaced.first, TarwinRights.same)
  guard dead.code == 2, denied.code == 4, dead.changed == 0, denied.changed == 0 else { stop(5) }

  // 5. A number with no call behind it, and an assigned call this kernel's
  // composition does not serve: both NotSupported, registers intact.
  let unassigned = call(UInt64.max, first)
  let unserved = call(TarwinCall.processExit, 0)
  guard unassigned.code == 10, unserved.code == 10, unassigned.changed == 0,
    unserved.changed == 0
  else { stop(6) }

  // 6. Handle.closeMany reads its array from user memory: from an address
  // the process cannot read it is InvalidArgument and closes nothing; from
  // this stack it closes both names.
  let fromKernel = call(TarwinCall.handleCloseMany, kernelAddress, 2)
  let fromNothing = call(TarwinCall.handleCloseMany, unmappedAddress, 2)
  guard fromKernel.code == 1, fromNothing.code == 1 else { stop(7) }
  var names: (UInt64, UInt64) = (replaced.first, first)
  var closed = Outcome(status: 1)
  withUnsafeMutableBytes(of: &names) { bytes in
    closed = call(TarwinCall.handleCloseMany, UInt64(UInt(bitPattern: bytes.baseAddress!)), 2)
  }
  guard closed.status == 0, closed.changed == 0 else { stop(8) }
  let gone = call(TarwinCall.handleClose, first)
  guard gone.code == 2, gone.changed == 0 else { stop(9) }

  // 7. The same instruction outside LibTessera's code ends the process.
  report(0x5441_5257_494e_4f4b)
  outsideCall(TarwinCall.handleClose, 0)
}
