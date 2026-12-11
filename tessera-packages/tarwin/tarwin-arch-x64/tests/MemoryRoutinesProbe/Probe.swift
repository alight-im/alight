// Checks of the x64 memory routines, run on QEMU by run.sh.
//
// Nothing here copies or fills with a constant in a loop: a compiler turns
// such a loop into a call to the routine under test, which would make the
// check judge the routine by itself. Buffers are set to and read against
// values computed from the index.

@_extern(c, "memcpy")
func memcpy(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer, _ count: UInt)
  -> UnsafeMutableRawPointer

@_extern(c, "memmove")
func memmove(_ destination: UnsafeMutableRawPointer, _ source: UnsafeRawPointer, _ count: UInt)
  -> UnsafeMutableRawPointer

@_extern(c, "memset")
func memset(_ destination: UnsafeMutableRawPointer, _ value: Int32, _ count: UInt)
  -> UnsafeMutableRawPointer

@_extern(c, "memcmp")
func memcmp(_ left: UnsafeRawPointer, _ right: UnsafeRawPointer, _ count: UInt) -> Int32

@_extern(c, "bcmp")
func bcmp(_ left: UnsafeRawPointer, _ right: UnsafeRawPointer, _ count: UInt) -> Int32

let region = 1280
let margin = 24

@inline(__always)
func guardByte(_ index: Int) -> UInt8 { UInt8(truncatingIfNeeded: index &* 31 &+ 7) }

@inline(__always)
func dataByte(_ index: Int) -> UInt8 { UInt8(truncatingIfNeeded: index &* 13 &+ 101) }

@inline(never)
func setGuard(_ buffer: UnsafeMutablePointer<UInt8>) {
  for index in 0..<region { buffer[index] = guardByte(index) }
}

@inline(never)
func setData(_ buffer: UnsafeMutablePointer<UInt8>) {
  for index in 0..<region { buffer[index] = dataByte(index) }
}

func length(_ step: Int) -> Int {
  // 0...80 one by one, then sizes around the 64-byte loop and larger.
  if step <= 80 { return step }
  switch step {
  case 81: return 127
  case 82: return 128
  case 83: return 129
  case 84: return 191
  case 85: return 255
  case 86: return 256
  case 87: return 257
  default: return 1000
  }
}
let lengthSteps = 89

func checkCopy(_ left: UnsafeMutablePointer<UInt8>, _ right: UnsafeMutablePointer<UInt8>) -> Bool {
  setData(right)
  for destinationOffset in 0..<9 {
    for sourceOffset in 0..<9 {
      for step in 0..<lengthSteps {
        let count = length(step)
        setGuard(left)
        let destination = left + margin + destinationOffset
        let result = memcpy(destination, right + sourceOffset, UInt(count))
        if result != UnsafeMutableRawPointer(destination) { return false }
        let start = margin + destinationOffset
        for index in 0..<region {
          let expected =
            index >= start && index < start + count
            ? dataByte(sourceOffset + index - start) : guardByte(index)
          if left[index] != expected { return false }
        }
      }
    }
  }
  return true
}

func checkMove(_ left: UnsafeMutablePointer<UInt8>) -> Bool {
  // Every relative placement within 20 bytes, both directions, so that the
  // ranges overlap for all but the shortest lengths.
  for destinationOffset in 0..<21 {
    for sourceOffset in 0..<21 {
      for step in 0..<lengthSteps {
        let count = length(step)
        setData(left)
        let destination = left + margin + destinationOffset
        let result = memmove(destination, left + margin + sourceOffset, UInt(count))
        if result != UnsafeMutableRawPointer(destination) { return false }
        let start = margin + destinationOffset
        for index in 0..<region {
          let expected =
            index >= start && index < start + count
            ? dataByte(margin + sourceOffset + index - start) : dataByte(index)
          if left[index] != expected { return false }
        }
      }
    }
  }
  return true
}

func checkSet(_ left: UnsafeMutablePointer<UInt8>) -> Bool {
  for destinationOffset in 0..<9 {
    for step in 0..<lengthSteps {
      let count = length(step)
      // The value's upper bits must be ignored.
      let value = Int32(truncatingIfNeeded: 0x7F00 &+ step &* 3 &+ destinationOffset)
      let byte = UInt8(truncatingIfNeeded: value)
      setGuard(left)
      let destination = left + margin + destinationOffset
      let result = memset(destination, value, UInt(count))
      if result != UnsafeMutableRawPointer(destination) { return false }
      let start = margin + destinationOffset
      for index in 0..<region {
        let expected = index >= start && index < start + count ? byte : guardByte(index)
        if left[index] != expected { return false }
      }
    }
  }
  return true
}

func sign(_ value: Int32) -> Int { value < 0 ? -1 : (value > 0 ? 1 : 0) }

func checkCompare(
  _ left: UnsafeMutablePointer<UInt8>, _ right: UnsafeMutablePointer<UInt8>, ordered: Bool
) -> Bool {
  for leftOffset in 0..<9 {
    for rightOffset in 0..<9 {
      for step in 0..<lengthSteps {
        let count = length(step)
        // Equal contents at the two offsets.
        for index in 0..<region {
          left[index] = dataByte(index - leftOffset)
          right[index] = dataByte(index - rightOffset)
        }
        let a = left + margin + leftOffset
        let b = right + margin + rightOffset
        func compare() -> Int {
          ordered ? sign(memcmp(a, b, UInt(count))) : (bcmp(a, b, UInt(count)) == 0 ? 0 : 1)
        }
        if compare() != 0 { return false }
        // A difference just outside the range, on either side, is not seen.
        a[count] ^= 0x80
        if count > 0 || leftOffset > 0 { (a - 1).pointee ^= 0x80 }
        if compare() != 0 { return false }
        if count == 0 { continue }
        // One differing byte at chosen positions. Values 0x00 and 0xFF
        // make a signed byte compare give the wrong order.
        var position = 0
        while position < count {
          let saved = b[position]
          a[position] = 0x00
          b[position] = 0xFF
          // A later difference of the opposite order must not win.
          let later = position + 1 < count ? position + 1 : position
          let savedLater = (a[later], b[later])
          if later != position {
            a[later] = 0xFF
            b[later] = 0x00
          }
          let below = compare()
          a[position] = 0xFF
          b[position] = 0x00
          if later != position {
            a[later] = 0x00
            b[later] = 0xFF
          }
          let above = compare()
          a[later] = savedLater.0
          b[later] = savedLater.1
          a[position] = saved
          b[position] = saved
          if ordered {
            if below != -1 || above != 1 { return false }
          } else if below != 1 || above != 1 {
            return false
          }
          position = position < 17 ? position + 1 : position + 23
        }
      }
    }
  }
  return true
}


/// Exercise the architectural sixteen-byte publication primitive. Both
/// aligned entries are replaced twice, including through all-zero and
/// mixed nonzero pairs, while the neighbouring entry remains byte-exact.
/// SMP ownership is not part of this harness; the atomicity evidence is the
/// locked CMPXCHG16B instruction checked by run.sh and its exact single-store
/// behavior here.
func checkAtomic16(_ storage: UnsafeMutablePointer<UInt8>) -> Bool {
  for index in 0..<32 { storage[index] = UInt8(0x40 + index) }
  let words = UnsafeMutableRawPointer(storage).bindMemory(to: UInt64.self, capacity: 4)
  let address = UInt64(UInt(bitPattern: storage))

  atomicStore16(address, 0x0123_4567_89AB_CDEF, 0xFEDC_BA98_7654_3210)
  if words[0] != 0x0123_4567_89AB_CDEF || words[1] != 0xFEDC_BA98_7654_3210 { return false }
  for index in 16..<32 where storage[index] != UInt8(0x40 + index) { return false }

  atomicStore16(address, 0, 0)
  if words[0] != 0 || words[1] != 0 { return false }

  atomicStore16(address + 16, 0x1111_2222_3333_4444, 0x5555_6666_7777_8888)
  if words[2] != 0x1111_2222_3333_4444 || words[3] != 0x5555_6666_7777_8888 { return false }
  if words[0] != 0 || words[1] != 0 { return false }

  atomicStore16(address, 0xDEAD_BEEF_CAFE_F00D, 1)
  if words[0] != 0xDEAD_BEEF_CAFE_F00D || words[1] != 1 { return false }
  if words[2] != 0x1111_2222_3333_4444 || words[3] != 0x5555_6666_7777_8888 { return false }
  return true
}

/// A value large enough that the compiler copies and clears it through the
/// routines rather than inline.
struct Large {
  var words:
    (
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
    ) = (
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
      0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
    )
}

@inline(never)
func assign(_ target: UnsafeMutablePointer<Large>, _ value: Large) { target.pointee = value }

func checkCompilerCopies(_ left: UnsafeMutablePointer<UInt8>) -> Bool {
  setGuard(left)
  let slot = UnsafeMutableRawPointer(left + 256).bindMemory(to: Large.self, capacity: 1)
  var value = Large()
  value.words.0 = 0x0123_4567_89AB_CDEF
  value.words.31 = 0xFEDC_BA98_7654_3210
  assign(slot, value)
  let words = UnsafeMutableRawPointer(left + 256).bindMemory(to: UInt64.self, capacity: 32)
  if words[0] != 0x0123_4567_89AB_CDEF || words[31] != 0xFEDC_BA98_7654_3210 { return false }
  for index in 1..<31 where words[index] != 0 { return false }
  for index in 0..<region where index < 256 || index >= 512 {
    if left[index] != guardByte(index) { return false }
  }
  return true
}

@_extern(c, "tarwin_x64_atomic_store16")
func atomicStore16(_ address: UInt64, _ low: UInt64, _ high: UInt64)

@_extern(c, "probe_instructions")
func instructions() -> UInt64

@_extern(c, "probe_write")
func write(_ text: UnsafePointer<UInt8>)

/// Prints `name`, a space, `value` in decimal and a newline.
func report(_ name: StaticString, _ value: UInt64, into line: UnsafeMutablePointer<UInt8>) {
  var length = 0
  for index in 0..<name.utf8CodeUnitCount {
    line[length] = name.utf8Start[index]
    length += 1
  }
  line[length] = 0x20
  length += 1
  var digits = 1
  var scale: UInt64 = 10
  while value >= scale, digits < 19 {
    scale *= 10
    digits += 1
  }
  var rest = value
  for index in 0..<digits {
    line[length + digits - 1 - index] = 0x30 + UInt8(rest % 10)
    rest /= 10
  }
  length += digits
  line[length] = 0x0A
  line[length + 1] = 0
  write(line)
}

/// The cost of each routine at 1 MiB, in instructions, held to the bound
/// its word loop implies. A routine that fell back to bytes, or whose cost
/// grew faster than its length, exceeds it many times over.
func checkCost(_ large: UnsafeMutablePointer<UInt8>, line: UnsafeMutablePointer<UInt8>) -> Bool {
  let size = 1 << 20
  let low = large
  let high = large + size
  for index in 0..<size { low[index] = dataByte(index) }
  let slack: UInt64 = 256

  // One instruction for 8 bytes copied or filled forward (an iteration of a
  // repeated string instruction counts as one), 7 for 8 compared, 20 for 64
  // copied backward.
  var start = instructions()
  _ = memcpy(high, low, UInt(size))
  let copy = instructions() - start
  report("memcpy-1MiB-aligned-instructions", copy, into: line)
  if copy > UInt64(size) / 8 + slack { return false }
  for index in 0..<size where high[index] != dataByte(index) { return false }

  start = instructions()
  let equal = memcmp(high, low, UInt(size))
  let compare = instructions() - start
  if equal != 0 { return false }
  report("memcmp-1MiB-aligned-instructions", compare, into: line)
  if compare > UInt64(size) * 7 / 8 + slack { return false }

  // Overlapping by all but 64 bytes, destination above: the backward loop.
  start = instructions()
  _ = memmove(low + 64, low, UInt(size))
  let move = instructions() - start
  report("memmove-1MiB-overlapping-instructions", move, into: line)
  if move > UInt64(size) * 20 / 64 + slack { return false }
  for index in 0..<size where low[64 + index] != dataByte(index) { return false }

  start = instructions()
  _ = memset(low, 0x5A, UInt(size))
  let fill = instructions() - start
  report("memset-1MiB-aligned-instructions", fill, into: line)
  if fill > UInt64(size) / 8 + slack { return false }

  // x64 has no alignment requirement: source and destination that cannot
  // both be aligned cost the same as aligned ones.
  start = instructions()
  _ = memcpy(high + 1, low, UInt(size - 1))
  let bytes = instructions() - start
  report("memcpy-1MiB-misaligned-instructions", bytes, into: line)
  if bytes > UInt64(size) / 8 + slack { return false }

  // Cost follows length: a sixteenth of the bytes, a sixteenth of the work.
  start = instructions()
  _ = memcpy(high, low, UInt(size / 16))
  let small = instructions() - start
  report("memcpy-64KiB-aligned-instructions", small, into: line)
  return small * 16 <= copy + 16 * slack
}

@_cdecl("probe_main")
public func probeMain(
  _ left: UnsafeMutablePointer<UInt8>, _ right: UnsafeMutablePointer<UInt8>,
  _ large: UnsafeMutablePointer<UInt8>, _ atomic16: UnsafeMutablePointer<UInt8>
) -> UInt {
  if !checkCopy(left, right) { return 1 }
  if !checkMove(left) { return 2 }
  if !checkSet(left) { return 3 }
  if !checkCompare(left, right, ordered: true) { return 4 }
  if !checkCompare(left, right, ordered: false) { return 5 }
  if !checkCompilerCopies(left) { return 6 }
  if !checkCost(large, line: right) { return 7 }
  if !checkAtomic16(atomic16) { return 9 }
  return 0
}
