// Runs TarwinPower's memory-mapped performance port on bare-metal aarch64.
// QEMU's virt machine has no SCMI fast channel, so the probe maps ordinary
// RAM where the kernel would map the channel's register words. That is still
// machine evidence for the port itself: the embedded build performs the real
// byte, word, double-word and quad-word accesses, read-merge-write narrowing,
// refusal before a partial write and maximum-before-desired ordering. A
// nonzero return is a failure number, printed by Boot.S as two letters
// ('a' is 0): the high and low four bits of the number.
import TarwinPower

// RAM above the image in run.sh's 128 MiB machine. Nothing else uses these
// pages; translation stays off in this harness, so the integers are both the
// register descriptors' firmware addresses and the CPU's access addresses.
let registerMemory: UInt64 = 0x4700_0000
let targetMemory: UInt64 = 0x4701_0000

let desired32: UInt64 = registerMemory + 0x100
let maximum32: UInt64 = registerMemory + 0x200
let byteRegister: UInt64 = registerMemory + 0x300
let wordRegister: UInt64 = registerMemory + 0x310
let qwordRegister: UInt64 = registerMemory + 0x320
let overlapRegister: UInt64 = registerMemory + 0x340
let mismatchDesired: UInt64 = registerMemory + 0x360
let mismatchMaximum: UInt64 = registerMemory + 0x370
let reverseDesired: UInt64 = registerMemory + 0x380
let reverseMaximum: UInt64 = registerMemory + 0x390
let maximumOnlyRegister: UInt64 = registerMemory + 0x3a0
let desiredOnlyRegister: UInt64 = registerMemory + 0x3c0

func raw(_ address: UInt64) -> UnsafeMutableRawPointer? {
  unsafe UnsafeMutableRawPointer(bitPattern: UInt(address))
}

func bytes(_ address: UInt64) -> UnsafeMutablePointer<UInt8>? {
  guard let raw = raw(address) else { return nil }
  return raw.assumingMemoryBound(to: UInt8.self)
}

func words16(_ address: UInt64) -> UnsafeMutablePointer<UInt16>? {
  guard let raw = raw(address) else { return nil }
  return raw.assumingMemoryBound(to: UInt16.self)
}

func words32(_ address: UInt64) -> UnsafeMutablePointer<UInt32>? {
  guard let raw = raw(address) else { return nil }
  return raw.assumingMemoryBound(to: UInt32.self)
}

func words64(_ address: UInt64) -> UnsafeMutablePointer<UInt64>? {
  guard let raw = raw(address) else { return nil }
  return raw.assumingMemoryBound(to: UInt64.self)
}

func memoryRegister(
  _ address: UInt64, width: UInt8, offset: UInt8, access: UInt8
) -> PerformanceRegister {
  PerformanceRegister(
    space: PerformanceRegister.systemMemory, bitWidth: width, bitOffset: offset,
    accessSize: access, address: address)
}

func merged32(_ control: UInt64, into old: UInt32, field: PerformanceRegister) -> UInt32? {
  guard let merged = field.merging(control, into: UInt64(old)) else { return nil }
  return UInt32(truncatingIfNeeded: merged)
}

func merged64(_ control: UInt64, into old: UInt64, field: PerformanceRegister) -> UInt64? {
  field.merging(control, into: old)
}

@_cdecl("probe_main")
public func probeMain() -> UInt64 {
  guard
    let desiredRaw = raw(desired32), let maximumRaw = raw(maximum32),
    let misalignedRaw = raw(desired32 + 1), let byteRaw = raw(byteRegister),
    let wordRaw = raw(wordRegister), let qwordRaw = raw(qwordRegister),
    let overlapRaw = raw(overlapRegister), let mismatchDesiredRaw = raw(mismatchDesired),
    let mismatchMaximumRaw = raw(mismatchMaximum), let reverseDesiredRaw = raw(reverseDesired),
    let reverseMaximumRaw = raw(reverseMaximum), let maximumOnlyRaw = raw(maximumOnlyRegister),
    let desiredOnlyRaw = raw(desiredOnlyRegister),
    let desiredWord = words32(desired32), let maximumWord = words32(maximum32),
    let byteWord = bytes(byteRegister), let wordWord = words16(wordRegister),
    let qwordWord = words64(qwordRegister), let overlapWord = words32(overlapRegister),
    let mismatchDesiredWord = words32(mismatchDesired),
    let mismatchMaximumWord = words32(mismatchMaximum),
    let reverseDesiredWord = words32(reverseDesired),
    let reverseMaximumWord = words32(reverseMaximum),
    let maximumOnlyWord = words32(maximumOnlyRegister),
    let desiredOnlyWord = words64(desiredOnlyRegister),
    let targetStart = unsafe UnsafeMutablePointer<MappedPerformanceTarget>(
      bitPattern: UInt(targetMemory))
  else { return 1 }

  // Only system memory with a covered field and aligned access is mapped.
  let valid = memoryRegister(desired32, width: 8, offset: 0, access: 1)
  let wrongSpace = PerformanceRegister(
    space: PerformanceRegister.fixedHardware, bitWidth: valid.bitWidth,
    bitOffset: valid.bitOffset, accessSize: valid.accessSize, address: valid.address)
  let ioSpace = PerformanceRegister(
    space: PerformanceRegister.systemIO, bitWidth: valid.bitWidth,
    bitOffset: valid.bitOffset, accessSize: valid.accessSize, address: valid.address)
  guard
    MappedPerformanceRegister(address: desiredRaw, register: valid) != nil,
    MappedPerformanceRegister(address: desiredRaw, register: wrongSpace) == nil,
    MappedPerformanceRegister(address: desiredRaw, register: ioSpace) == nil,
    MappedPerformanceRegister(
      address: desiredRaw, register: memoryRegister(desired32, width: 0, offset: 0, access: 1)) == nil,
    MappedPerformanceRegister(
      address: desiredRaw, register: memoryRegister(desired32, width: 8, offset: 0, access: 5)) == nil,
    MappedPerformanceRegister(
      address: desiredRaw, register: memoryRegister(desired32, width: 17, offset: 0, access: 2)) == nil,
    MappedPerformanceRegister(
      address: misalignedRaw, register: memoryRegister(desired32, width: 8, offset: 0, access: 2)) == nil
  else { return 2 }

  // Initial register contents. The nonzero bits outside each field are the
  // evidence that a narrow write merged rather than replacing the access unit.
  let desiredField = memoryRegister(desired32, width: 12, offset: 4, access: 3)
  let maximumField = memoryRegister(maximum32, width: 12, offset: 4, access: 3)
  let byteField = memoryRegister(byteRegister, width: 4, offset: 2, access: 1)
  let wordField = memoryRegister(wordRegister, width: 10, offset: 3, access: 2)
  let qwordField = memoryRegister(qwordRegister, width: 20, offset: 12, access: 4)
  let overlapDesiredField = memoryRegister(overlapRegister, width: 8, offset: 4, access: 3)
  let overlapMaximumField = memoryRegister(overlapRegister, width: 8, offset: 0, access: 3)
  let mismatchDesiredField = memoryRegister(mismatchDesired, width: 12, offset: 4, access: 3)
  let mismatchMaximumField = memoryRegister(mismatchMaximum, width: 8, offset: 4, access: 3)
  let reverseDesiredField = memoryRegister(reverseDesired, width: 8, offset: 4, access: 3)
  let reverseMaximumField = memoryRegister(reverseMaximum, width: 12, offset: 4, access: 3)
  let maximumOnlyField = memoryRegister(maximumOnlyRegister, width: 8, offset: 4, access: 3)
  let desiredOnlyField = memoryRegister(desiredOnlyRegister, width: 64, offset: 0, access: 4)

  let desiredInitial: UInt32 = 0xa5a5_00a5
  let maximumInitial: UInt32 = 0x5a5a_005a
  let byteInitial: UInt8 = 0xa5
  let wordInitial: UInt16 = 0xa5a5
  let qwordInitial: UInt64 = 0xa5a5_a5a5_a5a5_a5a5
  let mismatchDesiredInitial: UInt32 = 0x1111_1111
  let mismatchMaximumInitial: UInt32 = 0x2222_2222
  let reverseDesiredInitial: UInt32 = 0x3333_3333
  let reverseMaximumInitial: UInt32 = 0x4444_4444
  let maximumOnlyInitial: UInt32 = 0x5555_5555

  unsafe desiredWord.initialize(to: desiredInitial)
  unsafe maximumWord.initialize(to: maximumInitial)
  unsafe byteWord.initialize(to: byteInitial)
  unsafe wordWord.initialize(to: wordInitial)
  unsafe qwordWord.initialize(to: qwordInitial)
  unsafe overlapWord.initialize(to: 0)
  unsafe mismatchDesiredWord.initialize(to: mismatchDesiredInitial)
  unsafe mismatchMaximumWord.initialize(to: mismatchMaximumInitial)
  unsafe reverseDesiredWord.initialize(to: reverseDesiredInitial)
  unsafe reverseMaximumWord.initialize(to: reverseMaximumInitial)
  unsafe maximumOnlyWord.initialize(to: maximumOnlyInitial)
  unsafe desiredOnlyWord.initialize(to: 0)

  guard
    let desired = MappedPerformanceRegister(address: desiredRaw, register: desiredField),
    let maximum = MappedPerformanceRegister(address: maximumRaw, register: maximumField),
    let byteDesired = MappedPerformanceRegister(address: byteRaw, register: byteField),
    let wordDesired = MappedPerformanceRegister(address: wordRaw, register: wordField),
    let qwordDesired = MappedPerformanceRegister(address: qwordRaw, register: qwordField),
    let overlapDesired = MappedPerformanceRegister(
      address: overlapRaw, register: overlapDesiredField),
    let overlapMaximum = MappedPerformanceRegister(
      address: overlapRaw, register: overlapMaximumField),
    let mismatchDesiredRegister = MappedPerformanceRegister(
      address: mismatchDesiredRaw, register: mismatchDesiredField),
    let mismatchMaximumRegister = MappedPerformanceRegister(
      address: mismatchMaximumRaw, register: mismatchMaximumField),
    let reverseDesiredRegister = MappedPerformanceRegister(
      address: reverseDesiredRaw, register: reverseDesiredField),
    let reverseMaximumRegister = MappedPerformanceRegister(
      address: reverseMaximumRaw, register: reverseMaximumField),
    let maximumOnly = MappedPerformanceRegister(
      address: maximumOnlyRaw, register: maximumOnlyField),
    let desiredOnly = MappedPerformanceRegister(
      address: desiredOnlyRaw, register: desiredOnlyField)
  else { return 3 }

  let targetCount = 10
  let targetBuffer = UnsafeMutableBufferPointer<MappedPerformanceTarget>(
    start: targetStart, count: targetCount)
  targetBuffer.initializeElement(
    at: 0, to: MappedPerformanceTarget(desired: desired, maximum: maximum))
  targetBuffer.initializeElement(at: 1, to: MappedPerformanceTarget(desired: byteDesired))
  targetBuffer.initializeElement(at: 2, to: MappedPerformanceTarget(desired: wordDesired))
  targetBuffer.initializeElement(at: 3, to: MappedPerformanceTarget(desired: qwordDesired))
  targetBuffer.initializeElement(
    at: 4, to: MappedPerformanceTarget(desired: overlapDesired, maximum: overlapMaximum))
  targetBuffer.initializeElement(
    at: 5,
    to: MappedPerformanceTarget(
      desired: mismatchDesiredRegister, maximum: mismatchMaximumRegister))
  targetBuffer.initializeElement(
    at: 6,
    to: MappedPerformanceTarget(
      desired: reverseDesiredRegister, maximum: reverseMaximumRegister))
  targetBuffer.initializeElement(at: 7, to: MappedPerformanceTarget(desired: nil))
  targetBuffer.initializeElement(
    at: 8, to: MappedPerformanceTarget(desired: nil, maximum: maximumOnly))
  targetBuffer.initializeElement(at: 9, to: MappedPerformanceTarget(desired: desiredOnly))

  let targets = UnsafeBufferPointer<MappedPerformanceTarget>(
    start: targetStart, count: targetCount)
  let port = MappedPerformancePort(targets: targets)
  guard port.drives(cpu: 0), port.drives(cpu: 8), port.drives(cpu: 9),
    !port.drives(cpu: 7), !port.drives(cpu: targetCount), !port.drives(cpu: -1),
    !port.request(1, cpu: 7), !port.request(1, cpu: targetCount), !port.request(1, cpu: -1)
  else { return 4 }

  // A 32-bit double-word access with a narrow field preserves the bits around
  // it in both registers.
  let control: UInt64 = 0x123
  guard port.request(control, cpu: 0) else { return 5 }
  guard
    let expectedDesired = merged32(control, into: desiredInitial, field: desiredField),
    let expectedMaximum = merged32(control, into: maximumInitial, field: maximumField),
    unsafe desiredWord.pointee == expectedDesired,
    unsafe maximumWord.pointee == expectedMaximum,
    unsafe desiredWord.pointee & 0xffff_000f == desiredInitial & 0xffff_000f,
    unsafe maximumWord.pointee & 0xffff_000f == maximumInitial & 0xffff_000f
  else { return 6 }

  // A value the field cannot hold is refused before either write.
  let afterWidthRefusalDesired = unsafe desiredWord.pointee
  let afterWidthRefusalMaximum = unsafe maximumWord.pointee
  guard !port.request(0x1000, cpu: 0),
    unsafe desiredWord.pointee == afterWidthRefusalDesired,
    unsafe maximumWord.pointee == afterWidthRefusalMaximum
  else { return 7 }

  // One access size of each width reaches memory with only its field changed.
  guard port.request(5, cpu: 1), port.request(0x251, cpu: 2),
    port.request(0x1_2345, cpu: 3)
  else { return 8 }
  let byteMask: UInt8 = 0x3c
  let byteExpected = byteInitial & ~byteMask | UInt8(truncatingIfNeeded: 5 << 2)
  guard
    let wordExpected64 = wordField.merging(0x251, into: UInt64(wordInitial)),
    let qwordExpected = merged64(0x1_2345, into: qwordInitial, field: qwordField),
    unsafe byteWord.pointee == byteExpected,
    unsafe wordWord.pointee == UInt16(truncatingIfNeeded: wordExpected64),
    unsafe qwordWord.pointee == qwordExpected
  else { return 9 }

  // Overlapping fields make write order observable even in passive memory:
  // maximum bits 0...7 first, then desired bits 4...11, leaves 0x1ff for a
  // 0x1f request. The reverse order would leave only 0x1f.
  guard port.request(0x1f, cpu: 4), unsafe overlapWord.pointee == 0x1ff else { return 10 }

  // Width validation happens before any write: either side being too narrow
  // leaves both registers untouched.
  guard !port.request(0x100, cpu: 5),
    unsafe mismatchDesiredWord.pointee == mismatchDesiredInitial,
    unsafe mismatchMaximumWord.pointee == mismatchMaximumInitial,
    !port.request(0x100, cpu: 6),
    unsafe reverseDesiredWord.pointee == reverseDesiredInitial,
    unsafe reverseMaximumWord.pointee == reverseMaximumInitial
  else { return 11 }

  // A maximum-only target is driven, and a whole-register write needs no
  // merge of surrounding bits.
  guard port.request(0x5a, cpu: 8),
    let expectedMaximumOnly = merged32(
      0x5a, into: maximumOnlyInitial, field: maximumOnlyField),
    unsafe maximumOnlyWord.pointee == expectedMaximumOnly,
    port.request(0x1234_5678_9abc_def0, cpu: 9),
    unsafe desiredOnlyWord.pointee == 0x1234_5678_9abc_def0
  else { return 12 }

  return 0
}
