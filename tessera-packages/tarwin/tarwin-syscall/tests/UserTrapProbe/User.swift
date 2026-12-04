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

func call(
  _ number: UInt64, _ a0: UInt64 = 0, _ a1: UInt64 = 0, _ a2: UInt64 = 0xa2, _ a3: UInt64 = 0xa3,
  _ a4: UInt64 = 0xa4, _ a5: UInt64 = 0xa5, _ a6: UInt64 = 0xa6, _ a7: UInt64 = 0xa7
) -> Outcome {
  // Unused argument registers carry distinct values so a changed one shows.
  var input: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (
    a0, a1, a2, a3, a4, a5, a6, a7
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

/// How many argument registers the architecture has (Tarwin §10.2).
#if arch(arm64)
  let argumentRegisters = 8
#elseif arch(riscv64)
  let argumentRegisters = 7
#else
  let argumentRegisters = 6
#endif

typealias NineWords = (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64)

/// Issues a nine-argument call the way LibTessera does: nine do not fit, so
/// the last argument register carries the address of a block holding every
/// argument from that position on (§10.2 rule 2). `block` replaces that
/// address with one the process may not read.
func callNine(_ number: UInt64, _ words: NineWords, block: UInt64? = nil) -> Outcome {
  var words = words
  var outcome = Outcome()
  withUnsafeMutableBytes(of: &words) { bytes in
    let slots = bytes.bindMemory(to: UInt64.self)
    let inRegisters = argumentRegisters - 1
    var input: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
      (0xb0, 0xb1, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7)
    withUnsafeMutableBytes(of: &input) { registers in
      let registers = registers.bindMemory(to: UInt64.self)
      for index in 0..<inRegisters { registers[index] = slots[index] }
      registers[inRegisters] =
        block ?? UInt64(UInt(bitPattern: slots.baseAddress! + inRegisters))
    }
    outcome = call(
      number, input.0, input.1, input.2, input.3, input.4, input.5, input.6, input.7)
  }
  return outcome
}

/// The ninth argument the process gives Node.rename: a mix of the path
/// addresses, lengths and flags in which no two of them can be exchanged.
func renameChecksum(_ from: UInt64, _ fromBytes: UInt64, _ to: UInt64, _ toBytes: UInt64, _ flags: UInt64)
  -> UInt64
{
  var sum: UInt64 = 0x9e37_79b9_7f4a_7c15
  sum = (sum ^ from) &* 0x0000_0100_0000_01b3
  sum = (sum ^ fromBytes) &* 0x0000_0100_0000_01b3
  sum = (sum ^ to) &* 0x0000_0100_0000_01b3
  sum = (sum ^ toBytes) &* 0x0000_0100_0000_01b3
  sum = (sum ^ flags) &* 0x0000_0100_0000_01b3
  return sum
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

let forever = UInt64.max
/// The probe's clock stands at 1, so this deadline has already passed.
let passed: UInt64 = 1

/// Signals and waiting (Tarwin §9.6) on an Event and an EventPair. Object.wait
/// is level-triggered: it returns the signal word at once when the mask is
/// already satisfied, and a deadline that has passed is Timeout.
func events(node: UInt64, narrowed: UInt64) {
  let user0 = UInt64(TarwinSignal.user0)
  let user1 = user0 << 1
  let signaled = UInt64(TarwinSignal.signaled)
  let peerClosed = UInt64(TarwinSignal.peerClosed)

  // 10. A new event carries its initial signals.
  let event = call(TarwinCall.eventCreate, user0)
  guard event.status == 0, event.changed == 0, event.first != 0 else { stop(10) }
  let initial = call(TarwinCall.objectWait, event.first, user0, forever)
  guard initial.status == 0, initial.changed == 0, initial.first == user0 else { stop(11) }

  // 12. Object.signal sets and clears; the next wait sees the new word.
  let moved = call(TarwinCall.objectSignal, event.first, signaled, user0)
  let after = call(TarwinCall.objectWait, event.first, signaled | user0, forever)
  guard moved.status == 0, moved.changed == 0, after.status == 0, after.first == signaled
  else { stop(12) }
  let cleared = call(TarwinCall.objectWait, event.first, user0, passed)
  guard cleared.code == 25, cleared.changed == 0 else { stop(13) }

  // 14. Refusals: a signal no process may set, an empty wait mask, an object
  // that is not an event, a handle without the right, a name that is none.
  let kernelBit = call(TarwinCall.objectSignal, event.first, UInt64(TarwinSignal.readable), 0)
  let emptyMask = call(TarwinCall.objectWait, event.first, 0, forever)
  let notEvent = call(TarwinCall.objectSignal, node, user0, 0)
  guard kernelBit.code == 1, emptyMask.code == 1, notEvent.code == 3 else { stop(14) }
  let waitOnly = call(TarwinCall.handleDuplicate, event.first, TarwinRights.wait)
  guard waitOnly.status == 0 else { stop(15) }
  let noRight = call(TarwinCall.objectSignal, waitOnly.first, user1, 0)
  let stillWaits = call(TarwinCall.objectWait, waitOnly.first, signaled, forever)
  let noName = call(TarwinCall.objectWait, waitOnly.first ^ 1 << 21, signaled, forever)
  guard noRight.code == 4, stillWaits.status == 0, stillWaits.first == signaled,
    noName.code == 2, noRight.changed == 0, noName.changed == 0
  else { stop(16) }

  // 17. An EventPair end signals its peer, not itself.
  let pair = call(TarwinCall.eventPairCreate)
  guard pair.status == 0, pair.changed == 0, pair.first != 0, pair.second != 0,
    pair.first != pair.second
  else { stop(17) }
  let toPeer = call(TarwinCall.objectSignal, pair.first, user0, 0)
  let peerSees = call(TarwinCall.objectWait, pair.second, user0, forever)
  let selfDoesNot = call(TarwinCall.objectWait, pair.first, user0, passed)
  guard toPeer.status == 0, peerSees.status == 0, peerSees.first == user0, selfDoesNot.code == 25
  else { stop(18) }

  // 19. Closing one end's last handle asserts PEER_CLOSED on the other, and
  // the survivor can no longer signal anyone.
  let closedEnd = call(TarwinCall.handleClose, pair.first)
  let survivor = call(TarwinCall.objectWait, pair.second, peerClosed, forever)
  let intoNothing = call(TarwinCall.objectSignal, pair.second, user1, 0)
  guard closedEnd.status == 0, survivor.status == 0, survivor.first == peerClosed | user0,
    intoNothing.code == 27
  else { stop(19) }

  // 20. Every event handle is closed again; a closed name waits on nothing.
  let a = call(TarwinCall.handleClose, pair.second)
  let b = call(TarwinCall.handleClose, waitOnly.first)
  let c = call(TarwinCall.handleClose, event.first)
  let gone = call(TarwinCall.objectWait, event.first, signaled, forever)
  guard a.status == 0, b.status == 0, c.status == 0, gone.code == 2 else { stop(20) }
}

/// Wait on address (Tarwin §15.2, §10.4) from the one thread there is: the
/// kernel is entered, compares the word and refuses to sleep.
func addressWaits(_ kernelAddress: UInt64, _ unmappedAddress: UInt64) {
  var word: (UInt32, UInt32) = (41, 0)
  var mismatch = Outcome()
  var expired = Outcome()
  var nobody = Outcome()
  var misaligned = Outcome()
  var wide = Outcome()
  withUnsafeMutableBytes(of: &word) { bytes in
    let address = UInt64(UInt(bitPattern: bytes.baseAddress!))
    mismatch = call(TarwinCall.syncWait32, address, 42, forever)
    expired = call(TarwinCall.syncWait32, address, 41, passed)
    nobody = call(TarwinCall.syncWake, address, 1)
    misaligned = call(TarwinCall.syncWait32, address + 2, 0, passed)
    wide = call(TarwinCall.syncWait32, address, 1 << 32 | 41, passed)
  }
  // 21. The word no longer holds the expected value: BadState, at once.
  guard mismatch.code == 23, mismatch.changed == 0 else { stop(21) }
  // 22. It does, but the deadline has passed: Timeout.
  guard expired.code == 25, expired.changed == 0 else { stop(22) }
  // 23. Nobody waits there: zero woken.
  guard nobody.status == 0, nobody.first == 0, nobody.changed == 0 else { stop(23) }
  guard misaligned.code == 1, wide.code == 1 else { stop(24) }
  // 25. A word the process cannot read is InvalidArgument, whatever it holds.
  let inKernel = call(TarwinCall.syncWait32, kernelAddress, 0, passed)
  let inNothing = call(TarwinCall.syncWait32, unmappedAddress, 0, passed)
  let wakeKernel = call(TarwinCall.syncWake, kernelAddress, 1)
  guard inKernel.code == 1, inNothing.code == 1, wakeKernel.code == 1, inKernel.changed == 0,
    inNothing.changed == 0
  else { stop(25) }
}

/// Node.rename has nine arguments, more than any architecture has argument
/// registers, so the kernel copies the rest from this process's memory
/// (Tarwin §10.2 rule 2).
func rename(node: UInt64, narrowed: UInt64, _ kernelAddress: UInt64, _ unmappedAddress: UInt64) {
  var names: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) =
    (0x6f, 0x6c, 0x64, 0, 0x6e, 0x65, 0x77, 0x31)
  var good = Outcome(status: 1)
  var badFlags = Outcome()
  var badPort = Outcome()
  var noRight = Outcome()
  var fromKernel = Outcome()
  var fromNothing = Outcome()
  var longName = Outcome()
  withUnsafeMutableBytes(of: &names) { bytes in
    let from = UInt64(UInt(bitPattern: bytes.baseAddress!))
    let to = from + 4
    func words(_ source: UInt64, flags: UInt64 = 1, port: UInt64 = 0, toBytes: UInt64 = 4)
      -> NineWords
    {
      (source, from, 3, node, to, toBytes, flags, port, renameChecksum(from, 3, to, toBytes, flags))
    }
    // Refused calls first: none of them may reach the namespace service.
    badFlags = callNine(TarwinCall.nodeRename, words(node, flags: 4))
    badPort = callNine(TarwinCall.nodeRename, words(node, port: node ^ 1 << 21))
    noRight = callNine(TarwinCall.nodeRename, words(narrowed))
    longName = callNine(TarwinCall.nodeRename, words(node, toBytes: 256))
    fromKernel = callNine(TarwinCall.nodeRename, words(node), block: kernelAddress)
    fromNothing = callNine(TarwinCall.nodeRename, words(node), block: unmappedAddress)
    good = callNine(TarwinCall.nodeRename, words(node))
  }
  // 26. The block is read from memory the process may read, or not at all.
  guard fromKernel.code == 1, fromNothing.code == 1, fromKernel.changed == 0,
    fromNothing.changed == 0
  else { stop(26) }
  // 27. Arguments that arrive through the block are checked like the others.
  guard badFlags.code == 1, badPort.code == 2, noRight.code == 4, longName.code == 1 else {
    stop(27)
  }
  // 28. The complete call is accepted and no register is disturbed.
  guard good.status == 0, good.changed == 0 else { stop(28) }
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

  // 5. A number with no call behind it is InvalidArgument (decision EX-196:
  // the number itself is outside the train ABI); an assigned call this
  // kernel's composition does not serve is Unsupported. Registers intact.
  let unassigned = call(UInt64.max, first)
  let unserved = call(TarwinCall.processExit, 0)
  guard unassigned.code == 1, unserved.code == 10, unassigned.changed == 0,
    unserved.changed == 0
  else { stop(6) }

  events(node: first, narrowed: replaced.first)
  addressWaits(kernelAddress, unmappedAddress)
  rename(node: first, narrowed: replaced.first, kernelAddress, unmappedAddress)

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
