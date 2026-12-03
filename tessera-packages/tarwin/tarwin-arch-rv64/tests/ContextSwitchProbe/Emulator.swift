// The instructions of the vector extension and Zicfiss that the context
// switch executes and the available emulator does not implement, performed
// against a register file in memory. Anything else is refused, so a change
// to the encodings Entry.S emits fails the probe instead of being skipped.

let vectorRegisterBytes: UInt64 = 16

// `state` layout (Boot.S, EMU_*): vstart, vcsr, ssp, vl, vtype, three unused
// words, then 32 registers of 16 bytes.
let vstartSlot = 0
let vcsrSlot = 1
let sspSlot = 2
let vlSlot = 3
let vtypeSlot = 4
let vectorFile = 8

@_cdecl("probe_emulate")
public func probeEmulate(
  _ frame: UnsafeMutablePointer<UInt64>, _ programCounter: UInt,
  _ state: UnsafeMutablePointer<UInt64>
) -> UInt {
  guard let halves = UnsafePointer<UInt16>(bitPattern: programCounter) else { return 0 }
  let instruction = UInt32(halves[0]) | UInt32(halves[1]) << 16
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
    let pointer = UInt(state[sspSlot])
    if instruction == 0xCE10_4073 {
      guard let word = UnsafeMutablePointer<UInt64>(bitPattern: pointer &- 8) else { return 0 }
      word.pointee = frame[1]
      state[sspSlot] = UInt64(pointer &- 8)
    } else if instruction == 0xCDC0_C073 {
      guard let word = UnsafeMutablePointer<UInt64>(bitPattern: pointer),
        word.pointee == frame[1]
      else { return 0 }
      state[sspSlot] = UInt64(pointer &+ 8)
    } else {
      return 0
    }
  case 0x2F:
    // ssamoswap.d rd, rs2, (rs1).
    guard function == 3, instruction >> 27 == 0x09,
      let word = UnsafeMutablePointer<UInt64>(bitPattern: UInt(frame[first]))
    else { return 0 }
    let old = word.pointee
    word.pointee = frame[second]
    if destination != 0 { frame[destination] = old }
  case 0x73:
    // csrrw (csrw) and csrrs with x0 (csrr).
    let slot: Int
    switch instruction >> 20 {
    case 0x008: slot = vstartSlot
    case 0x00F: slot = vcsrSlot
    case 0x011: slot = sspSlot
    case 0xC20: slot = vlSlot
    case 0xC21: slot = vtypeSlot
    case 0xC22: slot = -1
    default: return 0
    }
    let old = slot < 0 ? vectorRegisterBytes : state[slot]
    if function == 1 {
      // Only vstart, vcsr and ssp are writable.
      guard slot >= 0, slot <= sspSlot else { return 0 }
      state[slot] = frame[first]
    } else if function != 2 || first != 0 {
      return 0
    }
    if destination != 0 { frame[destination] = old }
  case 0x57:
    // vsetvl rd, rs1, rs2 with a nonzero rs1: vl and vtype as given (the
    // probe's values need not be a legal configuration), vstart cleared.
    guard function == 7, instruction >> 25 == 0x40, first != 0 else { return 0 }
    state[vtypeSlot] = frame[second]
    state[vlSlot] = frame[first]
    state[vstartSlot] = 0
    if destination != 0 { frame[destination] = frame[first] }
  case 0x07, 0x27:
    // vl8re8.v and vs8r.v: eight whole registers, unmasked.
    guard function == 0, instruction >> 20 == 0xE28, destination % 8 == 0,
      frame[first] % 8 == 0,
      let memory = UnsafeMutablePointer<UInt64>(bitPattern: UInt(frame[first]))
    else { return 0 }
    let registers = state + vectorFile + destination * 2
    for index in 0..<16 {
      if opcode == 0x07 { registers[index] = memory[index] } else { memory[index] = registers[index] }
    }
  default:
    return 0
  }
  return 1
}
