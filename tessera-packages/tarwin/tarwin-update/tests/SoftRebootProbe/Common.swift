// What the old and the new kernel of the soft-reboot probe share: the
// machine's fixed addresses, the console, and the parts of the machine that
// survive a soft reboot because they are not the kernel's — the TPM, the
// protected slot variable and the clock. QEMU's reference machines are run
// without a TPM device here, so the TPM is a model whose registers live in a
// page neither kernel owns; the commands it answers are the ones TarwinBoot
// issues.

import KCore
import TarwinBoot
import TarwinUpdate

@_extern(c, "probe_putc") func probe_putc(_ byte: UInt8)
@_extern(c, "probe_exit") func probe_exit_now(_ status: UInt64)
func probe_exit(_ status: UInt64) -> Never {
  probe_exit_now(status)
  while true {}
}
@_extern(c, "probe_ticks") func probe_ticks() -> UInt64
@_extern(c, "probe_evidence") func probe_evidence(_ index: UInt64) -> UInt64
@_extern(c, "probe_image_start") func probe_image_start() -> UInt64
@_extern(c, "probe_data_start") func probe_data_start() -> UInt64
@_extern(c, "probe_image_end") func probe_image_end() -> UInt64

#if arch(arm64)
  var ramBase: UInt64 { 0x4000_0000 }
  var pageSize: UInt64 { 16384 }
  var isa: SoftRebootISA { .aarch64 }
#elseif arch(x86_64)
  var ramBase: UInt64 { 0 }
  var pageSize: UInt64 { 4096 }
  var isa: SoftRebootISA { .x64 }
#else
  var ramBase: UInt64 { 0x8000_0000 }
  var pageSize: UInt64 { 4096 }
  var isa: SoftRebootISA { .rv64 }
#endif

/// Memory neither kernel owns: the machine state page and the event log.
var stateAddress: UInt64 { ramBase + 0x0300_0000 }
var logAddress: UInt64 { stateAddress + 0x1000 }
var logCapacity: Int { 0xf000 }
/// The memory reserved for soft reboot (section 29.3 step 2).
var reservedRange: PhysicalExtent {
  PhysicalExtent(base: ramBase + 0x0400_0000, length: 0x0400_0000)
}
/// The probe's kernels are not relocatable; the new one is linked here.
var kernelAlignment: UInt64 { 0x0200_0000 }

func memory(_ address: UInt64, _ count: Int) -> UnsafeMutableRawBufferPointer {
  UnsafeMutableRawBufferPointer(
    start: UnsafeMutableRawPointer(bitPattern: UInt(address)), count: count)
}

/// Words of the state page.
enum StateWord: Int {
  case quiesceStarted = 8
  case clockHz = 16
  case oldEntropy = 24
  case triesBefore = 32
  case secondary = 40
  case bootProcessor = 48
  case parkRequest = 72
  case secondaryAlive = 80
  case oldKernelBase = 88
}
var slotBytesOffset: Int { 96 }
var pcrBankOffset: Int { 256 }
var tpmBufferOffset: Int { 1024 }
var oldMapOffset: Int { 2048 }

func state(_ word: StateWord) -> UInt64 {
  memory(stateAddress, 4096).load(fromByteOffset: word.rawValue, as: UInt64.self)
}
func setState(_ word: StateWord, _ value: UInt64) {
  memory(stateAddress, 4096).storeBytes(of: value, toByteOffset: word.rawValue, as: UInt64.self)
}

func put(_ text: StaticString) {
  for i in 0..<text.utf8CodeUnitCount { probe_putc(text.utf8Start[i]) }
}
func putHex(_ value: UInt64) {
  var shift: UInt64 = 60
  while true {
    let digit = UInt8(truncatingIfNeeded: value >> shift) & 15
    probe_putc(digit < 10 ? 48 + digit : 87 + digit)
    if shift == 0 { break }
    shift -= 4
  }
}
func putDecimal(_ value: UInt64) {
  var divisor: UInt64 = 10_000_000_000_000_000_000
  var started = false
  while divisor != 0 {
    let digit = UInt8(truncatingIfNeeded: value / divisor % 10)
    if digit != 0 || started || divisor == 1 {
      probe_putc(48 + digit)
      started = true
    }
    divisor /= 10
  }
}
func fail(_ step: UInt64) -> Never {
  put("SOFT-REBOOT-PROBE FAIL ")
  putDecimal(step)
  put("\n")
  probe_exit(1)
}
func expect(_ condition: Bool, _ step: UInt64) {
  if !condition { fail(step) }
}

/// Nanoseconds on the machine's clock, which runs across the soft reboot.
func nanoseconds() -> UInt64 {
  let hz = state(.clockHz)
  let ticks = probe_ticks()
  return ticks / hz * 1_000_000_000 + ticks % hz * 1_000_000_000 / hz
}

/// The machine's TPM: one SHA-256 bank, PCR_Read and PCR_Extend.
struct MachineTpm: TpmPort {
  var page: UnsafeMutableRawBufferPointer { memory(stateAddress, 4096) }

  func byteCount() -> UInt64 { 128 }
  func byteAt(_ offset: UInt64) -> UInt8 { page[tpmBufferOffset + Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) {
    page[tpmBufferOffset + Int(offset)] = value
  }

  mutating func submit(_ size: UInt64) -> UInt64 {
    let page = self.page
    var code: UInt32 = 0
    for i in 6..<10 { code = code << 8 | UInt32(page[tpmBufferOffset + i]) }
    switch code {
    case 0x17e:
      let select = page[tpmBufferOffset + 18]
      guard size == 20, select.nonzeroBitCount == 1 else { return 0 }
      let index = 8 + select.trailingZeroBitCount
      let head: InlineArray<30, UInt8> = [
        128, 1, 0, 0, 0, 62, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 11, 3, 0, select, 0,
        0, 0, 0, 1, 0, 32,
      ]
      for i in 0..<30 { page[tpmBufferOffset + i] = head[i] }
      for i in 0..<32 { page[tpmBufferOffset + 30 + i] = page[pcrBankOffset + index * 32 + i] }
      return 62
    case 0x182:
      guard size == 65 else { return 0 }
      let index = Int(page[tpmBufferOffset + 13])
      guard index < 24 else { return 0 }
      let register = UnsafeMutableRawBufferPointer(
        rebasing: page[(pcrBankOffset + index * 32)..<(pcrBankOffset + index * 32 + 32)])
      var hash = SHA256()
      hash.update(UnsafeRawBufferPointer(register))
      hash.update(
        UnsafeRawBufferPointer(rebasing: page[(tpmBufferOffset + 33)..<(tpmBufferOffset + 65)]))
      hash.finish().write(into: register, at: 0)
      let reply: InlineArray<19, UInt8> = [128, 2, 0, 0, 0, 19, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0]
      for i in 0..<19 { page[tpmBufferOffset + i] = reply[i] }
      return 19
    default:
      return 0
    }
  }
}

/// The protected slot variable (section 6.5).
struct MachineSlotVariable: ProtectedSlotByteStore {
  mutating func read(into bytes: inout InlineArray<16, UInt8>) -> Bool {
    let page = memory(stateAddress, 4096)
    for i in 0..<16 { bytes[i] = page[slotBytesOffset + i] }
    return true
  }
  mutating func write(_ bytes: InlineArray<16, UInt8>) -> Bool {
    let page = memory(stateAddress, 4096)
    for i in 0..<16 { page[slotBytesOffset + i] = bytes[i] }
    return true
  }
}

/// The probe's boot set: a header and the kernel image. A release boot set
/// is the signed archive of section 6.3, which `tarboot` and the security
/// package parse; the soft-reboot sequence only needs what `TrainAuthority`
/// reports about it.
struct ProbeBootSet {
  let entryOffset: UInt64
  let securityVersion: UInt64
  let kernelOffset: UInt64
  let kernelSize: UInt64
  let systemRoot: Digest256

  init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count >= 64, bytes.loadUnaligned(as: UInt32.self) == 0x5342_5054 else { return nil }
    entryOffset = UInt64(bytes.loadUnaligned(fromByteOffset: 4, as: UInt32.self))
    securityVersion = bytes.loadUnaligned(fromByteOffset: 8, as: UInt64.self)
    kernelOffset = bytes.loadUnaligned(fromByteOffset: 16, as: UInt64.self)
    kernelSize = bytes.loadUnaligned(fromByteOffset: 24, as: UInt64.self)
    systemRoot = Digest256(bytes, at: 32)
    guard kernelOffset >= 64, kernelSize != 0, kernelOffset <= UInt64(bytes.count),
      kernelSize <= UInt64(bytes.count) - kernelOffset, entryOffset < kernelSize
    else { return nil }
  }
}

var oldTrain: TarwinTrainVersion { TarwinTrainVersion(year: 26, month: 11, week: 1)! }
var newTrain: TarwinTrainVersion { TarwinTrainVersion(year: 26, month: 11, week: 2)! }

// What LLVM lowers aggregate copies and fills to. Compiled without
// optimization so they are not turned back into calls to themselves.
@_cdecl("memcpy")
@_optimize(none)
public func probeCopy(
  _ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer, _ count: UInt
) -> UnsafeMutableRawPointer {
  var n: UInt = 0
  while n < count {
    destination.storeBytes(
      of: source.load(fromByteOffset: Int(n), as: UInt8.self), toByteOffset: Int(n),
      as: UInt8.self)
    n += 1
  }
  return destination
}

@_cdecl("memmove")
@_optimize(none)
public func probeMove(
  _ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer, _ count: UInt
) -> UnsafeMutableRawPointer {
  let backward = UInt(bitPattern: destination) > UInt(bitPattern: source)
  var n: UInt = 0
  while n < count {
    let i = Int(backward ? count - 1 - n : n)
    destination.storeBytes(
      of: source.load(fromByteOffset: i, as: UInt8.self), toByteOffset: i, as: UInt8.self)
    n += 1
  }
  return destination
}

@_cdecl("memset")
@_optimize(none)
public func probeSet(_ destination: UnsafeMutableRawPointer, _ value: Int32, _ count: UInt)
  -> UnsafeMutableRawPointer
{
  var n: UInt = 0
  while n < count {
    destination.storeBytes(
      of: UInt8(truncatingIfNeeded: value), toByteOffset: Int(n), as: UInt8.self)
    n += 1
  }
  return destination
}

@_cdecl("posix_memalign")
public func probeAllocate(
  _ output: UnsafeMutablePointer<UnsafeMutableRawPointer?>, _ alignment: UInt, _ size: UInt
) -> Int32 { 12 }

@_cdecl("free")
public func probeFree(_ pointer: UnsafeMutableRawPointer?) {}
