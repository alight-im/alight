// The guest's heap: what Embedded Swift's object and buffer allocation
// (`posix_memalign` and `free` in CRuntime.swift) is served from.
//
// It is a boundary-tag allocator over one contiguous range of guest RAM.
// Every block carries its size and state in a header and a footer, so a free
// coalesces with both neighbours in constant time and allocation is first-fit
// over an address-ordered implicit list starting at a roving cursor. These
// functions take no lock themselves: the guest's `posix_memalign` and `free`
// serialize them, since a case's concurrent actors allocate too. It is the
// harness's allocator, not the kernel allocator of §14, which the allocator
// suite exercises through TarwinMM on memory of its own.

private let blockAlignment: UInt = 16
private let headerSize: UInt = 16
private let footerSize: UInt = 16
private let usedBit: UInt = 1

nonisolated(unsafe) private var heapBase: UInt = 0
nonisolated(unsafe) private var heapEnd: UInt = 0
nonisolated(unsafe) private var cursor: UInt = 0
nonisolated(unsafe) private var liveBytes: UInt = 0
nonisolated(unsafe) private var liveBlocks: UInt = 0

@inline(__always) private func word(_ address: UInt) -> UnsafeMutablePointer<UInt> {
  UnsafeMutablePointer<UInt>(bitPattern: address).unsafelyUnwrapped
}

@inline(__always) private func blockSize(_ block: UInt) -> UInt { word(block).pointee & ~usedBit }
@inline(__always) private func blockUsed(_ block: UInt) -> Bool { word(block).pointee & usedBit != 0 }

private func setBlock(_ block: UInt, size: UInt, used: Bool) {
  let tag = size | (used ? usedBit : 0)
  word(block).pointee = tag
  word(block &+ size &- footerSize).pointee = tag
}

/// Gives the heap the range `[base, end)`. Called once, before any allocation.
public func guestHeapInstall(base: UInt, end: UInt) {
  let alignedBase = (base &+ blockAlignment &- 1) & ~(blockAlignment &- 1)
  let alignedEnd = end & ~(blockAlignment &- 1)
  heapBase = alignedBase
  heapEnd = alignedEnd
  cursor = alignedBase
  liveBytes = 0
  liveBlocks = 0
  setBlock(alignedBase, size: alignedEnd &- alignedBase, used: false)
}

/// Blocks and bytes currently allocated; a suite uses the difference across a
/// case to prove that the case released everything it took.
public func guestHeapLive() -> (blocks: UInt, bytes: UInt) { (liveBlocks, liveBytes) }

/// The address of `size` bytes aligned to `alignment`, or 0 when no free
/// block can hold them.
public func guestHeapAllocate(size: UInt, alignment: UInt) -> UInt {
  guard heapBase != 0 else { return 0 }
  let alignment = alignment < blockAlignment ? blockAlignment : alignment
  let payload = ((size == 0 ? 1 : size) &+ blockAlignment &- 1) & ~(blockAlignment &- 1)
  var block = cursor
  var wrapped = false
  while true {
    // One pass: from the cursor to the end, then from the base back to it.
    if block >= heapEnd {
      if wrapped || cursor == heapBase { return 0 }
      wrapped = true
      block = heapBase
    }
    if wrapped && block >= cursor { return 0 }
    let total = blockSize(block)
    if !blockUsed(block) {
      // The payload must start at an aligned address with room before it for
      // the header and, when the block is split at the front, for a whole
      // free block (header and footer) to be left behind.
      var start = (block &+ headerSize &+ alignment &- 1) & ~(alignment &- 1)
      if start &- headerSize != block {
        while start &- headerSize &- block < headerSize &+ footerSize { start &+= alignment }
      }
      let need = start &+ payload &+ footerSize
      if need <= block &+ total {
        let front = start &- headerSize &- block
        var usedStart = block
        var remaining = total
        if front != 0 {
          setBlock(block, size: front, used: false)
          usedStart = block &+ front
          remaining = total &- front
        }
        let usedSize = headerSize &+ payload &+ footerSize
        if remaining &- usedSize >= headerSize &+ footerSize &+ blockAlignment {
          setBlock(usedStart, size: usedSize, used: true)
          setBlock(usedStart &+ usedSize, size: remaining &- usedSize, used: false)
          cursor = usedStart &+ usedSize
        } else {
          setBlock(usedStart, size: remaining, used: true)
          cursor = usedStart &+ remaining
        }
        liveBlocks &+= 1
        liveBytes &+= blockSize(usedStart)
        return usedStart &+ headerSize
      }
    }
    block &+= total
  }
}

/// Returns a block obtained from `guestHeapAllocate`.
public func guestHeapRelease(_ address: UInt) {
  var block = address &- headerSize
  var size = blockSize(block)
  liveBlocks &-= 1
  liveBytes &-= size
  let next = block &+ size
  if next < heapEnd, !blockUsed(next) {
    if cursor == next { cursor = block }
    size &+= blockSize(next)
  }
  if block > heapBase {
    let previousTag = word(block &- footerSize).pointee
    if previousTag & usedBit == 0 {
      let previousSize = previousTag & ~usedBit
      if cursor == block { cursor = block &- previousSize }
      block &-= previousSize
      size &+= previousSize
    }
  }
  setBlock(block, size: size, used: false)
}

