import KCore
import TarwinMM

// The swap file in depth (decision RC-008). tarwin-mm's SwapLedger publishes
// compressed frames into slot-indexed backing the TRFS pager owns; what
// neither decides is the geometry of that backing on the volume — how large
// a slot is, how large the file is, and how the file grows and shrinks.
// This file fixes the geometry: fixed-stride slots sized to the largest
// compressed frame the pool can produce, the file sized as a fraction of
// RAM at boot, growth in whole-slot increments the ledger never has to
// relocate, and occupancy accounting the ladder's swap rung reads.

/// The slot stride decision (RC-008): one slot is one page-frame-plus-tags
/// worth of backing — the logical frame size of the machine's page size,
/// tagged. A compressed frame is never larger than the page it came from
/// (an incompressible page is never compressed, so nothing larger ever
/// needs a slot), and fixing the stride at the logical maximum means a slot
/// of the file never has to be resized or its neighbors moved: write-out is
/// one encryption into a fixed location, the ledger's `SwapFrameSink` is
/// pure address arithmetic, and fragmentation cannot exist because every
/// allocation is the same size. What the stride wastes — the tail bytes of
/// a well-compressed frame — is exactly the trade section 13.7 already
/// makes: swap is the coldest memory there is, and the cost of denser
/// packing would be a variable allocator over encrypted ciphertext.
public func swapSlotStride(pageBytes: UInt64, tagged: Bool) -> UInt64 {
  return frameBytes(pageBytes, tagged: tagged)
}

/// The geometry of one swap file: the machine's slot stride and the number
/// of slots the file currently holds. All arithmetic is saturating and
/// checked; the file never grows past its ceiling.
public struct SwapFileGeometry: Equatable, Sendable {
  /// Bytes per slot, identical for every slot.
  public let stride: UInt64
  /// Slots the file currently holds.
  public private(set) var slots: UInt64
  /// Slots the file may never exceed. The ceiling is the boot sizing, so
  /// swap growth is bounded even when the volume is empty otherwise.
  public let ceiling: UInt64

  public init?(stride: UInt64, slots: UInt64, ceiling: UInt64) {
    if stride == 0 || slots > ceiling { return nil }
    self.stride = stride
    self.slots = slots
    self.ceiling = ceiling
  }

  /// The byte offset of one slot in the file. Multiplication cannot
  /// overflow for any file a machine carries, but a composition that
  /// configures past that gets nil rather than a wrapped offset.
  public func offset(ofSlot slot: UInt64) -> UInt64? {
    guard slot < slots else { return nil }
    let (value, overflow) = slot.multipliedReportingOverflow(by: stride)
    return overflow ? nil : value
  }

  /// Total bytes the file occupies.
  public func byteCount() -> UInt64 {
    let (value, overflow) = slots.multipliedReportingOverflow(by: stride)
    return overflow ? UInt64.max : value
  }

  /// Adopt newly extended backing. The TRFS owner calls this only after the
  /// file already covers `target` slots durably enough for encrypted
  /// write-out; growth never relocates existing slots and never shrinks
  /// beneath them. False changes nothing.
  public mutating func adoptGrowth(to target: UInt64) -> Bool {
    guard target >= slots, target <= ceiling else { return false }
    slots = target
    return true
  }
}

/// The boot sizing of the swap file (decision RC-009): slots for one
/// compressed frame per two pages of RAM, below a ceiling of slots for one
/// per page. Compressed memory exists because RAM does not suffice, so a
/// machine under real pressure needs slot space on the order of its memory;
/// one-in-two with a one-in-one ceiling matches what the pool can ever hold
/// (compressed frames average well under half a page, so the pool of a
/// machine wholly converted to cold anonymous memory fits the initial
/// file), and the ceiling admits the compression ratios where it does not.
/// Devices too small for the arithmetic to matter — test machines of a few
/// pages — get one slot per page from the start.
public func swapFileSizing(totalPages: UInt64) -> (initialSlots: UInt64, ceilingSlots: UInt64) {
  if totalPages < 16 {
    return (totalPages, totalPages)
  }
  return (totalPages / 2, totalPages)
}

/// Growth policy in depth: the file grows when free slots fall below one
/// eighth of the total, by doubling, never past the ceiling. An eighth of
/// slack means write-out batches never stall waiting for the TRFS pager to
/// extend the file mid-pass: the growth is requested while a pass's worth
/// of slots still exists. Doubling keeps the growth logarithmic in the
/// machine's pressure history rather than proportional to it.
public func swapGrowthTarget(geometry: SwapFileGeometry, freeSlots: UInt64) -> UInt64 {
  // `freeSlots * 8 < slots` is the policy ratio, but the multiplication can
  // overflow for very large boot configurations. Comparing against
  // ceil(slots / 8) is the same strict inequality in overflow-free integer
  // arithmetic, so scale changes the input magnitude rather than correctness.
  let growthFloor = geometry.slots / 8 + (geometry.slots % 8 == 0 ? 0 : 1)
  if freeSlots >= growthFloor { return geometry.slots }
  var target = geometry.slots
  if target <= geometry.ceiling / 2 {
    target *= 2
  } else {
    target = geometry.ceiling
  }
  return target
}

/// The occupancy snapshot the pressure thread consults: slots in use, slots
/// free. The rung reads `freeSlots != 0` as the swap rung's enabler; the
/// write-out planner reads the ratio for batch sizing.
public struct SwapOccupancy: Equatable, Sendable {
  public var usedSlots: UInt64
  public var freeSlots: UInt64

  public init(usedSlots: UInt64, freeSlots: UInt64) {
    self.usedSlots = usedSlots
    self.freeSlots = freeSlots
  }
}

/// Write-out batch sizing in depth (decision RC-010): one pass writes the
/// smaller of the pages the pass owes and the free slots there are, but
/// never more than one segment's worth in a single batch. Section 13.7
/// speaks of the pool's coldest *segments*, and a segment is the unit of
/// contiguous encrypted backing the compactor can move wholesale; larger
/// batches would hold the memory lock through multiple segments' worth of
/// encryption while faults wait. Returns frames.
public func swapBatchSize(owedPages: UInt64, freeSlots: UInt64, segmentPages: UInt64) -> UInt64 {
  var batch = owedPages < freeSlots ? owedPages : freeSlots
  if batch > segmentPages { batch = segmentPages }
  return batch
}

/// True when the device may swap at all in this configuration: the class
/// permits it (section 13.7) and the machine has a swap file with at least
/// one slot. A zero-slot file is not swap; phones and the other never-swap
/// classes fail at the class gate regardless of what is configured.
public func swapConfigured(device: SwapDeviceClass, geometry: SwapFileGeometry?) -> Bool {
  if !swapAllowed(device) { return false }
  guard let geometry else { return false }
  return geometry.slots != 0
}
