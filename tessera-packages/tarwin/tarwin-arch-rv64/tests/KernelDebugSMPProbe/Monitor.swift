// What the shared two-hart firmware does for a trap it keeps in machine mode
// (Monitor.S): the supervisor interrupt file of each hart, the message write
// that reaches another hart's file, and the SBI calls. Each hart's file has
// identities 1 to 63, as the smallest file the architecture allows. Anything
// not recognised is refused, so a change to what Entry.S emits fails the
// probe instead of being skipped.

@_extern(c, "monitor_load16") func load16(_ address: UInt64) -> UInt64
@_extern(c, "monitor_atomic_or") func atomicOr(_ address: UnsafeMutablePointer<UInt64>, _ bits: UInt64) -> UInt64
@_extern(c, "monitor_atomic_and") func atomicAnd(_ address: UnsafeMutablePointer<UInt64>, _ bits: UInt64) -> UInt64
@_extern(c, "monitor_atomic_load") func atomicLoad(_ address: UnsafeMutablePointer<UInt64>) -> UInt64
@_extern(c, "monitor_atomic_store") func atomicStore(_ address: UnsafeMutablePointer<UInt64>, _ value: UInt64)
@_extern(c, "monitor_external") func external(_ raise: UInt64)
@_extern(c, "monitor_software") func software(_ hart: UInt64, _ raise: UInt64)
@_extern(c, "monitor_put") func put(_ character: UInt64)
@_extern(c, "monitor_power_off") func powerOff()
@_extern(c, "monitor_park") func park()

let hartCount: UInt64 = 2
let hartWords = 32

// A hart's words (Monitor.S, monitor_harts).
let selectSlot = 0
let deliverySlot = 1
let thresholdSlot = 2
let pendingSlot = 3
let enableSlot = 4
let sspSlot = 5
let environmentSlot = 6
let stateSlot = 7
let startSlot = 8
let opaqueSlot = 9

let stateStopped: UInt64 = 1
let stateStartPending: UInt64 = 2

/// Where the machine's supervisor interrupt files are: hart `n`'s page is
/// `n` pages above the base. The probe maps the gigabyte that holds them, so
/// the low 30 bits of the address a write faulted on are the physical ones.
let filesBase: UInt64 = 0x2800_0000
let gigabyteMask: UInt64 = 0x3fff_ffff

let unhandled: Int64 = -1

/// The identity the file delivers next: the lowest pending and enabled one
/// below a nonzero threshold. Zero when there is none.
func top(_ hart: UnsafeMutablePointer<UInt64>) -> UInt64 {
  let ready = atomicLoad(hart + pendingSlot) & hart[enableSlot] & ~1
  guard ready != 0 else { return 0 }
  let identity = UInt64(ready.trailingZeroBitCount)
  let threshold = hart[thresholdSlot]
  return threshold != 0 && identity >= threshold ? 0 : identity
}

/// The supervisor external interrupt of the running hart follows its file.
func signal(_ hart: UnsafeMutablePointer<UInt64>) {
  external(hart[deliverySlot] == 1 && top(hart) != 0 ? 1 : 0)
}

/// What a CSR instruction writes: the operand (1), the old value with the
/// operand's bits set (2) or cleared (3).
struct Update {
  var kind: UInt32
  var operand: UInt64
  func apply(_ old: UInt64) -> UInt64 {
    switch kind {
    case 1: return operand
    case 2: return old | operand
    default: return old & ~operand
    }
  }
}

/// One indirect register of the file, selected by siselect. Nil for a
/// register a 64-bit supervisor does not have.
func indirect(
  _ hart: UnsafeMutablePointer<UInt64>, write: Bool, _ update: Update
) -> UInt64? {
  let select = hart[selectSlot]
  switch select {
  case 0x70:
    let old = hart[deliverySlot]
    if write { hart[deliverySlot] = update.apply(old) & 1 }
    return old
  case 0x72:
    let old = hart[thresholdSlot]
    if write { hart[thresholdSlot] = update.apply(old) & 63 }
    return old
  case 0x80:
    // Bits another hart sets while this write is made are kept.
    let old = atomicLoad(hart + pendingSlot)
    if write {
      let new = update.apply(old) & ~1
      _ = atomicAnd(hart + pendingSlot, ~(old & ~new))
      _ = atomicOr(hart + pendingSlot, new & ~old)
    }
    return old
  case 0xc0:
    let old = hart[enableSlot]
    if write { hart[enableSlot] = update.apply(old) & ~1 }
    return old
  case 0x82...0xbe where select & 1 == 0, 0xc2...0xfe where select & 1 == 0:
    // Identities above 63: not implemented, read as zero.
    return 0
  default:
    return nil
  }
}

/// A CSR instruction on a register the emulator lacks.
func emulateCSR(
  _ frame: UnsafeMutablePointer<UInt64>, _ instruction: UInt32, _ hart: UnsafeMutablePointer<UInt64>
) -> Int64 {
  let destination = Int(instruction >> 7 & 31)
  let function = instruction >> 12 & 7
  let first = Int(instruction >> 15 & 31)
  let register = instruction >> 20
  guard function & 3 != 0 else { return unhandled }
  // frame[0] is stored as zero, so x0 reads correctly.
  let operand = function >= 5 ? UInt64(first) : frame[first]
  let write = function & 3 == 1 || first != 0
  let update = Update(kind: function & 3, operand: operand)
  let old: UInt64
  switch register {
  case 0x011, 0x10A, 0x150:
    let slot = register == 0x011 ? sspSlot : register == 0x10A ? environmentSlot : selectSlot
    old = hart[slot]
    if write { hart[slot] = update.apply(old) }
  case 0x151:
    guard let value = indirect(hart, write: write, update) else { return unhandled }
    old = value
  case 0x15C:
    // stopei: any write claims the identity the same instruction reads.
    let identity = top(hart)
    old = identity << 16 | identity
    if write && identity != 0 { _ = atomicAnd(hart + pendingSlot, ~(1 << identity)) }
  default:
    return unhandled
  }
  if destination != 0 { frame[destination] = old }
  signal(hart)
  return 4
}

/// A store that faulted: only a 32-bit write of an identity to
/// `seteipnum_le`, offset zero of a hart's supervisor interrupt file.
func emulateMessage(
  _ frame: UnsafeMutablePointer<UInt64>, _ programCounter: UInt64, _ address: UInt64,
  _ harts: UnsafeMutablePointer<UInt64>, _ hartID: UInt64
) -> Int64 {
  let offset = address & gigabyteMask
  guard offset >= filesBase, offset < filesBase + hartCount * 4096, offset & 4095 == 0
  else { return unhandled }
  let target = (offset - filesBase) >> 12
  let low = UInt32(load16(programCounter))
  let source: Int
  let length: Int64
  if low & 3 == 3 {
    let instruction = low | UInt32(load16(programCounter + 2)) << 16
    // sw rs2, offset(rs1)
    guard instruction & 0x7F == 0x23, instruction >> 12 & 7 == 2 else { return unhandled }
    source = Int(instruction >> 20 & 31)
    length = 4
  } else {
    // c.sw rs2', offset(rs1')
    guard low & 3 == 0, low >> 13 == 6 else { return unhandled }
    source = Int(low >> 2 & 7) + 8
    length = 2
  }
  let identity = frame[source] & 0xffff_ffff
  guard identity >= 1, identity <= 63 else { return unhandled }
  _ = atomicOr(harts + Int(target) * hartWords + pendingSlot, 1 << identity)
  if target == hartID {
    signal(harts + Int(hartID) * hartWords)
  } else {
    // The target looks at its own file when it takes this.
    software(target, 1)
  }
  return length
}

/// An environment call from the supervisor.
func call(
  _ frame: UnsafeMutablePointer<UInt64>, _ harts: UnsafeMutablePointer<UInt64>
) -> Int64 {
  let invalidParameter = UInt64(bitPattern: -3)
  let alreadyAvailable = UInt64(bitPattern: -6)
  let notSupported = UInt64(bitPattern: -2)
  let hsm: UInt64 = 0x48534D
  switch (frame[17], frame[16]) {
  case (1, _):
    put(frame[10])
    frame[10] = 0
  case (0x5352_5354, _):
    powerOff()
  case (0x10, 3):
    frame[11] = frame[10] == hsm ? 1 : 0
    frame[10] = 0
  case (hsm, 0):
    let target = frame[10]
    guard target < hartCount else {
      frame[10] = invalidParameter
      break
    }
    let hart = harts + Int(target) * hartWords
    guard atomicLoad(hart + stateSlot) == stateStopped else {
      frame[10] = alreadyAvailable
      break
    }
    hart[startSlot] = frame[11]
    hart[opaqueSlot] = frame[12]
    atomicStore(hart + stateSlot, stateStartPending)
    software(target, 1)
    frame[10] = 0
  case (hsm, 1):
    park()
  case (hsm, 2):
    let target = frame[10]
    if target < hartCount {
      frame[11] = atomicLoad(harts + Int(target) * hartWords + stateSlot)
      frame[10] = 0
    } else {
      frame[10] = invalidParameter
    }
  default:
    frame[10] = notSupported
  }
  return 4
}

/// Returns how far the trapped program counter advances, or a negative
/// number for a trap this firmware does not perform.
@_cdecl("monitor_handle")
public func monitorHandle(
  _ frame: UnsafeMutablePointer<UInt64>, _ cause: UInt64, _ programCounter: UInt64,
  _ value: UInt64, _ harts: UnsafeMutablePointer<UInt64>, _ hartID: UInt64
) -> Int64 {
  let hart = harts + Int(hartID) * hartWords
  switch cause {
  case 1 << 63 | 3:
    // Another hart wrote a message to this hart's file.
    software(hartID, 0)
    signal(hart)
    return 0
  case 2:
    let instruction = UInt32(load16(programCounter)) | UInt32(load16(programCounter + 2)) << 16
    guard instruction & 0x7F == 0x73 else { return unhandled }
    return emulateCSR(frame, instruction, hart)
  case 7:
    return emulateMessage(frame, programCounter, value, harts, hartID)
  case 9:
    return call(frame, harts)
  default:
    return unhandled
  }
}
