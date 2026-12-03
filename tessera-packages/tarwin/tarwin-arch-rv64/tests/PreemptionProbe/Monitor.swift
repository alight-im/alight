// The instructions of Zicfiss, the vector extension and Sstc that the trap
// path and the context switch execute and the available emulator does not
// implement, performed against a register file in memory. Anything else is
// refused, so a change to the encodings Entry.S emits fails the probe
// instead of being skipped.

@_extern(c, "monitor_load16") func load16(_ address: UInt64) -> UInt64
@_extern(c, "monitor_load64") func load64(_ address: UInt64) -> UInt64
@_extern(c, "monitor_store64") func store64(_ address: UInt64, _ value: UInt64)
@_extern(c, "monitor_set_timer") func setTimer(_ value: UInt64)
@_extern(c, "monitor_time") func time() -> UInt64

let vectorRegisterBytes: UInt64 = 16

// `state` layout (Monitor.S, monitor_state): vstart, vcsr, ssp, vl, vtype,
// three unused words, then 32 registers of 16 bytes.
let vstartSlot = 0
let vcsrSlot = 1
let sspSlot = 2
let vlSlot = 3
let vtypeSlot = 4
let vectorFile = 8

@_cdecl("monitor_emulate")
public func monitorEmulate(
  _ frame: UnsafeMutablePointer<UInt64>, _ programCounter: UInt64,
  _ state: UnsafeMutablePointer<UInt64>
) -> UInt64 {
  let instruction = UInt32(load16(programCounter)) | UInt32(load16(programCounter + 2)) << 16
  let opcode = instruction & 0x7F
  let destination = Int(instruction >> 7 & 31)
  let function = instruction >> 12 & 7
  let first = Int(instruction >> 15 & 31)
  let second = Int(instruction >> 20 & 31)
  // frame[0] is stored as zero, so x0 reads correctly.
  switch opcode {
  case 0x73 where function == 4:
    // sspush ra and sspopchk ra, the two forms the context switch uses. A
    // popped word that is not the return address is the software-check
    // exception of the real instruction: refused here.
    let pointer = state[sspSlot]
    if instruction == 0xCE10_4073 {
      store64(pointer &- 8, frame[1])
      state[sspSlot] = pointer &- 8
    } else if instruction == 0xCDC0_C073 {
      guard load64(pointer) == frame[1] else { return 0 }
      state[sspSlot] = pointer &+ 8
    } else {
      return 0
    }
  case 0x2F:
    // ssamoswap.d rd, rs2, (rs1).
    guard function == 3, instruction >> 27 == 0x09 else { return 0 }
    let old = load64(frame[first])
    store64(frame[first], frame[second])
    if destination != 0 { frame[destination] = old }
  case 0x73:
    // csrrw (csrw) and csrrs with x0 (csrr).
    let register = instruction >> 20
    let write = function == 1
    guard write || (function == 2 && first == 0) else { return 0 }
    let old: UInt64
    switch register {
    case 0x008, 0x00F, 0x011:
      let slot = register == 0x008 ? vstartSlot : register == 0x00F ? vcsrSlot : sspSlot
      old = state[slot]
      if write { state[slot] = frame[first] }
    case 0xC20 where !write: old = state[vlSlot]
    case 0xC21 where !write: old = state[vtypeSlot]
    case 0xC22 where !write: old = vectorRegisterBytes
    case 0xC01 where !write: old = time()
    case 0x14D where write && destination == 0:
      // stimecmp.
      old = 0
      setTimer(frame[first])
    default: return 0
    }
    if destination != 0 { frame[destination] = old }
  case 0x57:
    if function == 7 {
      // vsetvl rd, rs1, rs2 with a nonzero rs1: vl and vtype as given,
      // vstart cleared.
      guard instruction >> 25 == 0x40, first != 0 else { return 0 }
      state[vtypeSlot] = frame[second]
      state[vlSlot] = frame[first]
      state[vstartSlot] = 0
      if destination != 0 { frame[destination] = frame[first] }
    } else {
      // vmv.v.i vd, 0 over a group of eight registers of bytes.
      guard function == 3, instruction >> 25 == 0x2F, second == 0, first == 0,
        destination % 8 == 0, state[vtypeSlot] == 0xC3
      else { return 0 }
      let registers = state + vectorFile + destination * 2
      for index in 0..<16 { registers[index] = 0 }
    }
  case 0x07, 0x27:
    // vl8re8.v and vs8r.v: eight whole registers, unmasked.
    guard function == 0, instruction >> 20 == 0xE28, destination % 8 == 0,
      frame[first] % 8 == 0
    else { return 0 }
    let memory = frame[first]
    let registers = state + vectorFile + destination * 2
    for index in 0..<16 {
      let address = memory + UInt64(index) * 8
      if opcode == 0x07 { registers[index] = load64(address) } else { store64(address, registers[index]) }
    }
  default:
    return 0
  }
  return 1
}
