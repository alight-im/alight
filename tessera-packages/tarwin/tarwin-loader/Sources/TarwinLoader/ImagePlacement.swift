/// Appendix A.2: the same half-open image window on all three ISAs.
public let imageWindow: Range<UInt64> = (1 << 32)..<(1 << 43)
public let minimumImagePositions: UInt64 = 1 << 28

/// An image reservation selected by `ImagePlacementSpace`.
///
/// The range is public for the process map owner. The machine, span and
/// alignment remain implementation state so a caller outside the loader cannot
/// fabricate a proof for an arbitrary base address.
public struct ImagePlacementReservation {
  public let range: Range<UInt64>
  let machine: UInt16
  let span: UInt64
  let alignment: UInt64

  init(range: Range<UInt64>, machine: UInt16, span: UInt64, alignment: UInt64) {
    self.range = range
    self.machine = machine
    self.span = span
    self.alignment = alignment
  }
}

/// Borrows the complete, sorted image reservations under the process map
/// lock. Do not mutate the snapshot between counting, selecting and commit.
public struct ImagePlacementSpace {
  private let occupied: UnsafeBufferPointer<Range<UInt64>>
  private let extra: Range<UInt64>?
  private let machine: UInt16
  private let span, alignment: UInt64
  public private(set) var positions: UInt64

  public init?(
    machine: UInt16, span: UInt64, alignment: UInt64,
    occupied: UnsafeBufferPointer<Range<UInt64>>, excluding extra: Range<UInt64>? = nil
  ) {
    let page = imagePage(machine)
    guard page != 0, alignment >= page, alignment.nonzeroBitCount == 1,
      span > 0, span % page == 0
    else { return nil }
    func valid(_ r: Range<UInt64>) -> Bool {
      !r.isEmpty && r.lowerBound >= imageWindow.lowerBound && r.upperBound <= imageWindow.upperBound
        && r.lowerBound % page == 0 && r.upperBound % page == 0
    }
    if let extra, !valid(extra) { return nil }
    var end = imageWindow.lowerBound
    for r in occupied {
      guard valid(r), r.lowerBound >= end, extra?.overlaps(r) != true else { return nil }
      end = r.upperBound
    }
    self.occupied = occupied
    self.extra = extra
    self.machine = machine
    self.span = span
    self.alignment = alignment
    positions = 0
    var count: UInt64 = 0
    _ = visit { _, n in
      count += n
      return true
    }
    positions = count
  }

  /// Returns nil only for insufficient positions or a rejected random word.
  /// In the latter case use a fresh CSPRNG draw, never increment the word.
  public func reservation(randomWord: UInt64) -> ImagePlacementReservation? {
    guard positions >= minimumImagePositions, randomWord >= (0 &- positions) % positions
    else { return nil }
    var rank = randomWord % positions
    var result: Range<UInt64>?
    _ = visit { first, n in
      if rank >= n {
        rank -= n
        return true
      }
      let base = first + rank * alignment
      result = base..<base + span
      return false
    }
    guard let result else { return nil }
    return ImagePlacementReservation(
      range: result, machine: machine, span: span, alignment: alignment)
  }

  private func visit(_ run: (UInt64, UInt64) -> Bool) -> Bool {
    func gap(_ lo: UInt64, _ hi: UInt64) -> Bool {
      // lo <= 2^43 and a valid power-of-two alignment is at most 2^63.
      let first = (lo + (alignment - 1)) & ~(alignment - 1)
      guard first <= hi, span <= hi - first else { return true }
      return run(first, (hi - first - span) / alignment + 1)
    }
    var at = imageWindow.lowerBound
    var insert = extra
    for r in occupied {
      if let e = insert, e.upperBound <= r.lowerBound {
        guard gap(at, e.lowerBound) else { return false }
        at = e.upperBound
        insert = nil
      }
      guard gap(at, r.lowerBound) else { return false }
      at = r.upperBound
    }
    if let e = insert {
      guard gap(at, e.lowerBound) else { return false }
      at = e.upperBound
    }
    return gap(at, imageWindow.upperBound)
  }
}

/// Check that a placement proof matches this exact image reservation.
///
/// The span is the caller's reservation size. The selected alignment must be
/// at least every PT_LOAD alignment; otherwise the uniformly chosen base does
/// not satisfy the ELF congruence constraints when the bias is applied.
func imagePlacementReservationMatches(
  _ reservation: ImagePlacementReservation,
  image: InspectedImage, file: UnsafeRawBufferPointer,
  machine: UInt16, reservationBytes: Int
) -> Bool {
  guard reservationBytes > 0, reservation.machine == machine,
    reservation.span == UInt64(reservationBytes),
    reservation.range.upperBound - reservation.range.lowerBound == reservation.span,
    file.count >= 64
  else { return false }
  let headers = image.programHeaders
  guard headers.lowerBound >= 64, headers.upperBound <= file.count,
    headers.count > 0, headers.count % 56 == 0
  else { return false }
  let reader = ELFReader(bytes: file)
  var order = LoadOrder(afterLastPage: 0, seen: false)
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 {
    let segment = LoadSegment(
      fileOffset: reader.u64(at + 8), fileBytes: reader.u64(at + 32),
      virtualAddress: reader.u64(at + 16), memoryBytes: reader.u64(at + 40),
      alignment: reader.u64(at + 48), flags: reader.u32(at + 4))
    guard segment.alignment <= reservation.alignment,
      order.append(segment, machine, UInt64(file.count), UInt64(reservationBytes))
    else { return false }
  }
  return order.seen
}

/// What an image's reservation has to be: its size, the page-rounded end of
/// its last loadable segment, and the alignment its base is drawn with, the
/// largest alignment of a loadable segment.
public struct ImageReservationRequirement: Equatable, Sendable {
  public let bytes: UInt64
  public let alignment: UInt64
}

/// The reservation `image` needs in a process (section 13.9), or nil for an
/// image whose loadable segments are not the profile's or do not fit the
/// image window. `ImagePlacementSpace` takes both numbers.
public func imageReservationRequirement(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16
) -> ImageReservationRequirement? {
  let page = imagePage(machine)
  let headers = image.programHeaders
  guard page != 0, file.count >= 64, headers.lowerBound >= 64, headers.upperBound <= file.count,
    headers.count > 0, headers.count % 56 == 0
  else { return nil }
  let limit = imageWindow.upperBound - imageWindow.lowerBound
  let reader = ELFReader(bytes: file)
  var order = LoadOrder(afterLastPage: 0, seen: false)
  var alignment = page
  for at in stride(from: headers.lowerBound, to: headers.upperBound, by: 56)
  where reader.u32(at) == 1 {
    let segment = LoadSegment(
      fileOffset: reader.u64(at + 8), fileBytes: reader.u64(at + 32),
      virtualAddress: reader.u64(at + 16), memoryBytes: reader.u64(at + 40),
      alignment: reader.u64(at + 48), flags: reader.u32(at + 4))
    guard order.append(segment, machine, UInt64(file.count), limit) else { return nil }
    if segment.alignment > alignment { alignment = segment.alignment }
  }
  guard order.seen, order.afterLastPage > 0 else { return nil }
  return ImageReservationRequirement(bytes: order.afterLastPage, alignment: alignment)
}
