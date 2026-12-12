// Virtio 1.3 §2.7: little-endian split descriptor table snapshotted from a single VM.
// The caller pins each returned span in that VM's memory objects before submitting I/O.
public struct GuestAperture: Sendable, Equatable {
  public let base: UInt64
  public let length: UInt64
  /// A window inside the aperture that is not part of it: guest RAM that
  /// passes over a machine's device window (x64's, below 4 GiB) is one
  /// aperture with that window left out. A length of zero is no gap.
  public let gapBase: UInt64
  public let gapLength: UInt64

  public init(base: UInt64, length: UInt64) {
    self.base = base
    self.length = length
    gapBase = 0
    gapLength = 0
  }

  /// An aperture without `gap`, which lies wholly inside it with part of
  /// the aperture on each side. Nil for any other gap.
  public init?(base: UInt64, length: UInt64, gap: GuestAperture) {
    guard gap.gapLength == 0, gap.length != 0, gap.base > base,
      length <= UInt64.max - base, gap.length <= UInt64.max - gap.base,
      gap.base + gap.length < base + length
    else { return nil }
    self.base = base
    self.length = length
    gapBase = gap.base
    gapLength = gap.length
  }

  /// The bytes of the aperture, without its gap.
  public var size: UInt64 { length - gapLength }

  /// The aperture's parts in ascending order, each without a gap: itself,
  /// or what lies below and above its gap.
  public var extents: [GuestAperture] {
    guard gapLength != 0 else { return [self] }
    let above = gapBase + gapLength
    return [
      GuestAperture(base: base, length: gapBase - base),
      GuestAperture(base: above, length: base + length - above),
    ]
  }
}
public struct Segment: Equatable {
  public let address: UInt64
  public let length: UInt64
  public let writable: Bool

  public init(address: UInt64, length: UInt64, writable: Bool) {
    self.address = address
    self.length = length
    self.writable = writable
  }
}
public enum QueueError: Error {
  case invalidQueue, invalidDescriptor, invalidAddress, direction, invalidChain
}

func vword(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<width { value = value | (UInt64(bytes[at + i]) << UInt64(i * 8)) }
  return value
}

func containsSpan(_ ram: GuestAperture, _ address: UInt64, _ size: UInt64) -> Bool {
  if address < ram.base { return false }
  let offset = address - ram.base
  guard offset <= ram.length && size <= ram.length - offset
    && (size == 0 || size - 1 <= 0xffff_ffff_ffff_ffff - address)
  else { return false }
  // No part of the span is in the gap, and it does not pass over it.
  if ram.gapLength != 0, address < ram.gapBase + ram.gapLength {
    return address <= ram.gapBase && size <= ram.gapBase - address
  }
  return true
}

public func descriptorChain(
  _ table: [UInt8], _ slots: Int, _ head: Int,
  _ ram: GuestAperture
) -> Result<[Segment], QueueError> {
  if slots < 1 || slots > 32768 || (Int(slots) & (Int(slots) - 1)) != 0
    || table.count != slots * 16
  {
    return .failure(.invalidQueue)
  }
  return descriptorChain(slots, head, ram) { index in
    Array(table[(index * 16)..<(index * 16 + 16)])
  }
}

func descriptorChain(
  _ slots: Int, _ head: Int, _ ram: GuestAperture,
  indirectAllowed: Bool = false,
  readIndirect: ((UInt64, Int) -> [UInt8])? = nil,
  read: (Int) -> [UInt8]
) -> Result<[Segment], QueueError> {
  var chain: [Segment] = []
  var writableSeen = false
  var totalBytes: UInt64 = 0
  // The queue-size budget is spent by every descriptor the driver links,
  // including the descriptor that carries INDIRECT. Payload bytes have the
  // architecture's 2^32-byte chain ceiling. This is the same accounting as
  // the transport-independent split-ring model in tvmm/devices.
  var remainingDescriptors = slots

  // The descriptor carrying the INDIRECT bit is a reference to that table,
  // not payload; its WRITE bit is reserved and ignored (§2.7.5.3.2).
  func appendPayload(address: UInt64, size: UInt64, writable: Bool) -> QueueError? {
    if !containsSpan(ram, address, size) { return .invalidAddress }
    totalBytes += size
    if totalBytes > UInt64(1) << 32 { return .invalidChain }
    if writableSeen && !writable { return .direction }
    writableSeen = writable
    chain.append(Segment(address: address, length: size, writable: writable))
    return nil
  }

  func appendIndirectTable(base: UInt64, bytes: UInt64) -> QueueError? {
    guard bytes != 0, bytes % 16 == 0 else { return .invalidDescriptor }
    guard containsSpan(ram, base, bytes) else { return .invalidAddress }
    guard let readIndirect else { return .invalidDescriptor }
    let entries = bytes / 16
    var index: UInt64 = 0
    var visited = Set<UInt64>()
    while true {
      guard remainingDescriptors > 0 else { return .invalidChain }
      guard index < entries else { return .invalidChain }
      guard visited.insert(index).inserted else { return .invalidChain }
      let table = readIndirect(base + index * 16, 16)
      guard table.count == 16 else { return .invalidDescriptor }
      let address = vword(table, 0, 8)
      let size = vword(table, 8, 4)
      let flags = vword(table, 12, 2)
      // Inside the table only NEXT and WRITE are meaningful. In particular
      // a second INDIRECT bit is malformed rather than a nested table.
      guard flags & ~3 == 0 else { return .invalidDescriptor }
      remainingDescriptors -= 1
      if let error = appendPayload(
        address: address, size: size, writable: flags & 2 != 0)
      { return error }
      if flags & 1 == 0 { return nil }
      index = vword(table, 14, 2)
    }
  }

  var index = head
  var visited = Set<Int>()
  while true {
    guard remainingDescriptors > 0 else { return .failure(.invalidChain) }
    guard index >= 0 && index < slots else { return .failure(.invalidDescriptor) }
    guard visited.insert(index).inserted else { return .failure(.invalidChain) }
    let table = read(index)
    guard table.count == 16 else { return .failure(.invalidDescriptor) }
    let address = vword(table, 0, 8)
    let size = vword(table, 8, 4)
    let flags = vword(table, 12, 2)
    // VIRTQ_DESC_F_NEXT, WRITE and INDIRECT are the only split-ring flag
    // bits. An indirect reference terminates this table's chain: the driver
    // may not carry NEXT with it, and indirect tables never nest.
    guard flags & ~7 == 0 else { return .failure(.invalidDescriptor) }
    remainingDescriptors -= 1
    if flags & 4 != 0 {
      guard indirectAllowed, flags & 1 == 0 else { return .failure(.invalidDescriptor) }
      if let error = appendIndirectTable(base: address, bytes: size) {
        return .failure(error)
      }
      return .success(chain)
    }
    if let error = appendPayload(
      address: address, size: size, writable: flags & 2 != 0)
    { return .failure(error) }
    if flags & 1 == 0 { return .success(chain) }
    index = Int(vword(table, 14, 2))
  }
}

// Queue event suppression across wrapping 16-bit available/used indices (§2.7.7).
public func needEvent(_ event: UInt64, _ next: UInt64, _ previous: UInt64) -> Bool {
  let distance = (65536 + (next & 65535) - (previous & 65535)) & 65535
  let past = (131071 + (next & 65535) - (event & 65535)) & 65535
  return past < distance
}
