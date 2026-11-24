import Foundation
import Tarboot
import TarwinBoot
import TarwinImage

// tarwin-image-stage <aarch64|x64|rv64> <kernel-image> <memory-image>
//     --load <address> --ram <start>:<bytes> [--seed <hex>] [--firmware-table <address>]
//     [--device-tree <file>]
//     [--panic-record <bytes>] [--machine-entry] [--machine-reset <address>]
//
// Stages a kernel image the way tarboot hands it off (Tarwin §6.6, §7.6) and
// writes the result as one flat memory image to be placed at `--load`:
//
//   +0          entry code: establishes the entry-state register that carries
//               the boot information block and jumps to the kernel entry
//   +1 page     the boot information block (TBIB)
//   +2 pages    the memory map: staging code and the kernel's placement
//               reserved, the block and the map boot information, the boot
//               set as itself, everything else in --ram usable
//   +3 pages    an empty boot set
//   +4 pages    with --device-tree: the device tree, as boot information
//   +4 pages    x64 only: six pages of identity tables for the low 4 GiB
//   ...         the kernel, installed by tarboot's own loader at a physical
//               position and a virtual base both drawn from the seed
//
// On x64 the image starts with a Multiboot header and the entry code first
// takes the processor from 32-bit protected mode to long mode over those
// identity tables, which is the state §6.6 hands the kernel in.
//
// --device-tree (aarch64, rv64) hands the kernel that flattened device tree
// the way tarboot hands over the firmware's: copied into the staged image,
// named by the block and listed in the memory map as boot information.
// Without it, and without --firmware-table, the block names the empty boot
// set's page, which holds no table.
//
// --panic-record reserves that many bytes at the end of --ram as the memory
// map's panic-record extent (§28.4). The staged image does not cover it, so
// an emulator that reloads the image on reset leaves it as the kernel wrote it.
//
// --machine-entry (rv64) enters in M-mode with no supervisor firmware. With
// --machine-reset the staging code also answers the SBI system-reset call
// by writing a SiFive test finisher's reset command at that address; every
// other SBI call is answered "not supported".
//
// It exists so that a linked kernel can be booted under an emulator without
// firmware. Everything the kernel validates is produced by the code tarboot
// uses: the image is inspected and relocated by Tarboot, the block is encoded
// by TarwinBoot.

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data("tarwin-image-stage: \(message)\n".utf8))
  exit(1)
}

func number(_ text: String) -> UInt64? {
  text.hasPrefix("0x") ? UInt64(text.dropFirst(2), radix: 16) : UInt64(text)
}

var positional: [String] = []
var options: [String: String] = [:]
var arguments = CommandLine.arguments.dropFirst().makeIterator()
while let argument = arguments.next() {
  if argument.hasPrefix("--") {
    if argument == "--machine-entry" {
      options["machine-entry"] = ""
      continue
    }
    guard let value = arguments.next() else { fail("\(argument) needs a value") }
    options[String(argument.dropFirst(2))] = value
  } else {
    positional.append(argument)
  }
}
guard positional.count == 3 else {
  fail(
    "usage: tarwin-image-stage <aarch64|x64|rv64> <kernel-image> <memory-image> --load <address> --ram <start>:<bytes> [--seed <hex>] [--firmware-table <address>] [--device-tree <file>] [--panic-record <bytes>] [--machine-entry] [--machine-reset <address>]"
  )
}
let architecture: KernelImageArchitecture
switch positional[0] {
case "aarch64": architecture = .aarch64
case "x64": architecture = .x64
case "rv64": architecture = .rv64
default: fail("unknown architecture \(positional[0])")
}
for key in options.keys where !["load", "ram", "seed", "firmware-table", "device-tree", "machine-entry", "panic-record", "machine-reset"]
  .contains(key) {
  fail("unknown option --\(key)")
}
let page = architecture.pageBytes
guard let load = options["load"].flatMap(number), load % page == 0, load != 0 else {
  fail("--load needs a page-aligned address")
}
let ramParts = (options["ram"] ?? "").split(separator: ":").map(String.init)
guard ramParts.count == 2, let ramStart = number(ramParts[0]), let ramBytes = number(ramParts[1]),
  ramBytes != 0, ramStart <= load, ramStart <= UInt64.max - ramBytes
else { fail("--ram needs <start>:<bytes> containing --load") }
var panicBytes: UInt64 = 0
if let text = options["panic-record"] {
  guard let bytes = number(text), bytes != 0, bytes % page == 0, bytes < ramBytes else {
    fail("--panic-record needs a whole number of pages inside --ram")
  }
  panicBytes = bytes
}
// The end of what the kernel and usable memory may occupy.
let ramEnd = ramStart + ramBytes - panicBytes
var machineReset: UInt64?
if let text = options["machine-reset"] {
  guard architecture == .rv64, options["machine-entry"] != nil, let address = number(text),
    address != 0, address % 4096 == 0, address < 1 << 31
  else { fail("--machine-reset needs rv64 --machine-entry and a page-aligned address below 2 GiB") }
  machineReset = address
}

// The 64-byte seed: given, or fresh from the host.
var seed = [UInt8](repeating: 0, count: 64)
if let text = options["seed"] {
  let digits = Array(text.utf8)
  guard digits.count == 128 else { fail("--seed needs 64 bytes of hexadecimal") }
  for index in 0..<64 {
    guard let byte = UInt8(String(decoding: digits[index * 2..<index * 2 + 2], as: UTF8.self), radix: 16)
    else { fail("--seed needs 64 bytes of hexadecimal") }
    seed[index] = byte
  }
} else {
  var generator = SystemRandomNumberGenerator()
  for index in 0..<64 { seed[index] = UInt8.random(in: 0...255, using: &generator) }
}
@MainActor func seedWord(_ index: Int) -> UInt64 {
  (0..<8).reduce(0) { $0 | UInt64(seed[index * 8 + $1]) << ($1 * 8) }
}

guard let file = FileManager.default.contents(atPath: positional[1]) else {
  fail("cannot read \(positional[1])")
}
let fileBytes = [UInt8](file)

// Placement (§7.6). The draws come from a host generator, not from the seed
// handed to the kernel, exactly as tarboot's own draws are not derivable
// from the TBIB seed.
var placement = SystemRandomNumberGenerator()
let virtualWord = options["seed"] == nil ? placement.next() : seedWord(0) ^ seedWord(1)
let physicalWord = options["seed"] == nil ? placement.next() : seedWord(2) ^ seedWord(3)

var deviceTree: [UInt8] = []
if let path = options["device-tree"] {
  guard architecture != .x64, options["firmware-table"] == nil else {
    fail("--device-tree is for aarch64 and rv64, without --firmware-table")
  }
  guard let contents = FileManager.default.contents(atPath: path), contents.count >= 40,
    contents.prefix(4).elementsEqual([0xd0, 0x0d, 0xfe, 0xed])
  else { fail("\(path) is not a flattened device tree") }
  // The tree's own size (its second header word); a file may be padded.
  let stated = contents.dropFirst(4).prefix(4).reduce(0) { $0 << 8 | Int($1) }
  guard stated >= 40, stated <= contents.count else {
    fail("\(path) is not a flattened device tree")
  }
  deviceTree = [UInt8](contents.prefix(stated))
}
let deviceTreePages = (UInt64(deviceTree.count) + page - 1) / page
let handoffPages: UInt64 = (architecture == .x64 ? 10 : 4) + deviceTreePages
var scratch = BootBlake3Scratch()
let staged: (memory: [UInt8], entry: UInt64, virtualBase: UInt64, physicalBase: UInt64) =
  fileBytes.withUnsafeBytes { raw in
    guard
      let inspected = Tarboot.inspectUnsignedELF(
        raw, target: architecture.machine, addressLimit: kernelImageByteLimit, finalized: false,
        requiresEntry: true, requiresLoaderRecords: true, scratch: &scratch)
    else { fail("tarboot refuses \(positional[1])") }
    // The image's extent in memory: the end of its last loadable segment.
    var imageBytes: UInt64 = 0
    for at in stride(from: inspected.programHeaders.lowerBound, to: inspected.programHeaders.upperBound, by: 56)
    where raw.loadUnaligned(fromByteOffset: at, as: UInt32.self) == 1 {
      let end =
        raw.loadUnaligned(fromByteOffset: at + 16, as: UInt64.self)
        + raw.loadUnaligned(fromByteOffset: at + 40, as: UInt64.self)
      imageBytes = max(imageBytes, (end + page - 1) & ~(page - 1))
    }
    guard imageBytes != 0, imageBytes <= kernelImageByteLimit else { fail("image has no extent") }
    guard
      let virtualBase = kernelImagePosition(architecture, index: virtualWord & ((1 << 18) - 1))
    else { fail("no virtual position") }
    // Suitable memory: page-aligned positions after the handoff pages that
    // leave the whole image inside the RAM extent.
    let first = load + handoffPages * page
    guard ramEnd >= first + imageBytes else { fail("--ram is too small") }
    let positions = (ramEnd - first - imageBytes) / page + 1
    let physicalBase = first + (physicalWord % positions) * page
    var memory = [UInt8](repeating: 0, count: Int(imageBytes))
    let entry = memory.withUnsafeMutableBytes { target in
      Tarboot.installKernelImage(
        inspected, file: raw, memory: target, virtualBase: virtualBase,
        physicalBase: physicalBase)
    }
    guard let entry else { fail("tarboot refuses the placement") }
    return (memory, entry, virtualBase, physicalBase)
  }

var info = emptyBootInfo()
let train = TarwinTrainVersion.current
info.year = train.year
info.month = train.month
info.week = train.week
info.mapAddress = load + 2 * page
// The memory map tarboot publishes (Appendix A.1): ascending, disjoint, with
// the kernel's placement and the staging code reserved, never usable, the
// block and the map as boot information and the boot set as itself.
var map: [(base: UInt64, bytes: UInt64, kind: UInt32)] = []
let handoffEnd = load + handoffPages * page
let kernelEnd = staged.physicalBase + UInt64(staged.memory.count)
for (base, end, kind) in [
  (ramStart, load, UInt32(0)), (load, load + page, 1), (load + page, load + 3 * page, 8),
  (load + 3 * page, load + 4 * page, 7),
  (load + 4 * page, load + (4 + deviceTreePages) * page, 8),
  (load + (4 + deviceTreePages) * page, handoffEnd, 1),
  (handoffEnd, staged.physicalBase, 0), (staged.physicalBase, kernelEnd, 1),
  (kernelEnd, ramEnd, 0), (ramEnd, ramEnd + panicBytes, 9),
] where base < end {
  map.append((base, end - base, kind))
}
guard UInt64(map.count) * 32 <= page else { fail("the memory map does not fit its page") }
info.mapCount = UInt64(map.count)
info.bootSet = load + 3 * page
info.bootSetSize = page
if architecture == .x64 {
  info.rsdp = options["firmware-table"].flatMap(number) ?? load + 3 * page
} else {
  info.deviceTree =
    deviceTree.isEmpty
    ? options["firmware-table"].flatMap(number) ?? load + 3 * page : load + 4 * page
}
info.entropy0 = seedWord(0)
info.entropy1 = seedWord(1)
info.entropy2 = seedWord(2)
info.entropy3 = seedWord(3)
info.entropy4 = seedWord(4)
info.entropy5 = seedWord(5)
info.entropy6 = seedWord(6)
info.entropy7 = seedWord(7)
info.kernelVirtual = staged.virtualBase
info.kernelPhysical = staged.physicalBase
guard validBootInfo(info) else { fail("the boot information block is not valid") }

var image = [UInt8](repeating: 0, count: Int(staged.physicalBase - load))
@MainActor func put64(_ value: UInt64, at offset: Int) {

  for byte in 0..<8 { image[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
}
@MainActor func put32(_ value: UInt32, at offset: Int) {
  for byte in 0..<4 { image[offset + byte] = UInt8(truncatingIfNeeded: value >> (byte * 8)) }
}
for offset in 0..<4096 { image[Int(page) + offset] = bootInfoByte(info, offset: UInt64(offset)) }
for (index, entry) in map.enumerated() {
  put64(entry.base, at: Int(2 * page) + index * 32)
  put64(entry.bytes, at: Int(2 * page) + index * 32 + 8)
  put32(entry.kind, at: Int(2 * page) + index * 32 + 16)
}
for (index, byte) in deviceTree.enumerated() { image[Int(4 * page) + index] = byte }
image.append(contentsOf: staged.memory)

// Entry code. Data, not source: the handoff register and one jump.
let block = load + page
switch architecture {
case .rv64:
  var words: [UInt32] = []
  let t0: UInt32 = 5
  func addi(_ rd: UInt32, _ rs: UInt32, _ value: Int32) -> UInt32 {
    (UInt32(bitPattern: value) & 0xfff) << 20 | rs << 15 | rd << 7 | 0x13
  }
  func csr(_ number: UInt32, _ operation: UInt32) -> UInt32 {
    number << 20 | t0 << 15 | operation << 12 | 0x73
  }
  if options["machine-entry"] != nil {
    // Entered in M-mode with no supervisor firmware (a0 = hart): open
    // physical memory protection, delegate traps, enable the supervisor's
    // landing pads, shadow stacks, cache-block operations and timer
    // comparator (menvcfg),
    // then drop to S-mode with floating point and vectors on.
    // A reset leaves satp as it was; the kernel is entered untranslated.
    words.append(0x1800_1073)  // csrw satp, zero
    words += [addi(t0, 0, -1), csr(0x3b0, 1)]  // pmpaddr0
    words += [addi(t0, 0, 0x1f), csr(0x3a0, 1)]  // pmpcfg0
    words += [0x4b << 12 | t0 << 7 | 0x37, addi(t0, t0, 0x1ff), csr(0x302, 1)]  // medeleg
    words += [addi(t0, 0, 0x222), csr(0x303, 1)]  // mideleg
    words += [addi(t0, 0, 0xfc), csr(0x30a, 2)]  // menvcfg: LPE, SSE, CBIE, CBCFE, CBZE
    // menvcfg.STCE: the supervisor owns its timer comparator (Sstc).
    words += [addi(t0, 0, 1), 63 << 20 | t0 << 15 | 1 << 12 | t0 << 7 | 0x13, csr(0x30a, 2)]
    words += [0x2 << 12 | t0 << 7 | 0x37, addi(t0, t0, -0x800), csr(0x300, 3)]  // mstatus.MPP = 0
    words += [0x7 << 12 | t0 << 7 | 0x37, addi(t0, t0, -0x200), csr(0x300, 2)]  // MPP = S, FS, VS
    words += [addi(t0, 0, -1), csr(0x306, 1)]  // mcounteren
    words += [addi(t0, 0, -1), csr(0x30c, 1)]  // mstateen0: supervisor state CSRs
    if let machineReset {
      // mtvec = the handler below, at a fixed place in this page.
      let handlerAt = 0x800
      words += [t0 << 7 | 0x17, addi(t0, t0, Int32(handlerAt - words.count * 4))]
      words.append(csr(0x305, 1))
      // An ecall from S-mode whose extension (a7) is SRST writes the reset
      // command to the finisher; any other is answered SBI_ERR_NOT_SUPPORTED.
      // t0 is kept in mscratch.
      let handler: [UInt32] = [
        0x3402_92f3,  // csrrw t0, mscratch, t0
        0x3420_22f3,  // csrr t0, mcause
        0xff72_8293,  // addi t0, t0, -9
        0x0202_9063,  // bnez t0, park
        0x5352_52b7,  // lui t0, 0x53525
        0x3542_8293,  // addi t0, t0, 0x354
        0x0058_9e63,  // bne a7, t0, refuse
        UInt32(machineReset >> 12) << 12 | t0 << 7 | 0x37,  // lui t0, finisher
        0x0000_7537,  // lui a0, 0x7
        0x7775_0513,  // addi a0, a0, 0x777
        0x00a2_a023,  // sw a0, 0(t0)
        0x1050_0073,  // park: wfi
        0xffdf_f06f,  // j park
        0x3410_22f3,  // refuse: csrr t0, mepc
        0x0042_8293,  // addi t0, t0, 4
        0x3412_9073,  // csrw mepc, t0
        0xffe0_0513,  // li a0, -2
        0x3402_92f3,  // csrrw t0, mscratch, t0
        0x3020_0073,  // mret
      ]
      for (index, word) in handler.enumerated() { put32(word, at: handlerAt + index * 4) }
    }
    words += [t0 << 7 | 0x17, addi(t0, t0, 16), csr(0x341, 1), 0x3020_0073]  // mepc; mret
  }
  // auipc a1, <page>; addi a1, a1, -here; auipc t0, hi; jalr x0, lo(t0)
  let here = UInt64(words.count * 4)
  let displacement = Int64(bitPattern: staged.entry &- (load + here + 8))
  let high = UInt32(truncatingIfNeeded: (displacement + 0x800) >> 12) & 0xfffff
  let low = UInt32(truncatingIfNeeded: displacement) & 0xfff
  words.append(UInt32(page >> 12) << 12 | 11 << 7 | 0x17)
  words.append(addi(11, 11, -Int32(here)))
  words.append(high << 12 | t0 << 7 | 0x17)
  words.append(low << 20 | t0 << 15 | 0x67)
  for (index, word) in words.enumerated() { put32(word, at: index * 4) }
case .aarch64:
  // ldr x0, block; ldr x1, entry; br x1
  put32(0x5800_0080, at: 0)
  put32(0x5800_00a1, at: 4)
  put32(0xd61f_0020, at: 8)
  put64(block, at: 16)
  put64(staged.entry, at: 24)
case .x64:
  guard load + UInt64(image.count) <= 1 << 32 else { fail("x64 staging needs --ram below 4 GiB") }
  let base = UInt32(load)
  // Multiboot header with explicit load addresses; the entry is 32-bit.
  put32(0x1bad_b002, at: 0)
  put32(0x0001_0000, at: 4)
  put32(0 &- 0x1bad_b002 &- 0x0001_0000, at: 8)
  put32(base, at: 12)
  put32(base, at: 16)
  put32(base + UInt32(image.count), at: 20)
  put32(0, at: 24)
  put32(base + 0x40, at: 28)
  // Identity tables: one PML4, one PDPT, four directories of 2 MiB pages.
  let tables = Int(4 * page)
  put64(load + 5 * page | 3, at: tables)
  for directory in 0..<4 {
    put64(load + UInt64(6 + directory) * page | 3, at: tables + 4096 + directory * 8)
    for entry in 0..<512 {
      put64(
        UInt64(directory * 512 + entry) << 21 | 0x83,
        at: tables + (2 + directory) * 4096 + entry * 8)
    }
  }
  // Flat 64-bit code and data descriptors and their pseudo-descriptor.
  put64(0x0020_9a00_0000_0000, at: 0x108)
  put64(0x0000_9200_0000_0000, at: 0x110)
  image[0x118] = 0x17
  put32(base + 0x100, at: 0x11a)
  // 32-bit: cli; cr3 = tables; cr4 |= PAE and SSE; EFER |= LME; cr0 |= PG with
  // write protection and the coprocessor enabled, as firmware leaves it; lgdt; far jump.
  var code: [UInt8] = [0xfa, 0xb8]
  func append32(_ value: UInt32) { for byte in 0..<4 { code.append(UInt8(truncatingIfNeeded: value >> (byte * 8))) } }
  append32(base + UInt32(tables))
  code += [0x0f, 0x22, 0xd8]
  code += [0x0f, 0x20, 0xe0, 0x0d, 0x20, 0x06, 0x00, 0x00, 0x0f, 0x22, 0xe0]
  code += [0xb9, 0x80, 0x00, 0x00, 0xc0, 0x0f, 0x32, 0x0d, 0x00, 0x01, 0x00, 0x00, 0x0f, 0x30]
  code += [0x0f, 0x20, 0xc0, 0x83, 0xe0, 0xfb, 0x0d, 0x22, 0x00, 0x01, 0x80, 0x0f, 0x22, 0xc0]
  code += [0x0f, 0x01, 0x15]
  append32(base + 0x118)
  code.append(0xea)
  append32(base + 0x200)
  code += [0x08, 0x00]
  for (index, byte) in code.enumerated() { image[0x40 + index] = byte }
  // 64-bit: movabs rdi, block; movabs rax, entry; jmp rax
  image[0x200] = 0x48
  image[0x201] = 0xbf
  put64(block, at: 0x202)
  image[0x20a] = 0x48
  image[0x20b] = 0xb8
  put64(staged.entry, at: 0x20c)
  image[0x214] = 0xff
  image[0x215] = 0xe0
}

guard FileManager.default.createFile(atPath: positional[2], contents: Data(image)) else {
  fail("cannot write \(positional[2])")
}
func hex(_ value: UInt64) -> String { String(value, radix: 16) }
print("staged \(positional[0]): \(image.count) bytes at \(hex(load))")
print("  block \(hex(block)) entry \(hex(staged.entry))")
if panicBytes != 0 { print("  panic-record \(hex(ramEnd)) bytes \(hex(panicBytes))") }
print("  physical \(hex(staged.physicalBase)) virtual \(hex(staged.virtualBase)) bytes \(hex(UInt64(staged.memory.count)))")
