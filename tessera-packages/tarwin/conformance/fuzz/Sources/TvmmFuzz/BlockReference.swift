/// What a virtio block device owes one request, written from Virtio 1.3
/// section 5.2.6 and from nothing in tvmm. The command is the bytes of the
/// device-readable buffers in order; `writable` is the size of the
/// device-writable buffers, whose last byte is the status.

/// The one operation on the image a request may cause.
enum ImageCall: Equatable {
  case read(offset: UInt64, length: UInt64)
  case write(offset: UInt64, bytes: [UInt8])
  case flush
  case ranges(zeroes: Bool, [ImageRange])
}

struct ImageRange: Equatable {
  var offset: UInt64
  var length: UInt64
}

/// The disk a device was made over.
struct DiskShape {
  var sectors: UInt64
  var readOnly: Bool
  var flush: Bool
  var discard: Bool
  var zeroes: Bool
  var maximumRanges: UInt64
  var maximumSectors: UInt64
  var unmapZeroes: Bool
}

/// `call` is the image operation of the request as it is written, or nil
/// when the request names none. `refusals` are the status values a device
/// may answer without performing it: empty for a request a device has to
/// serve.
struct RequestVerdict: Equatable {
  var call: ImageCall?
  var refusals: Set<UInt8>
  var kind: String
}

enum BlockStatus {
  static let ok: UInt8 = 0
  static let ioError: UInt8 = 1
  static let unsupported: UInt8 = 2
}

private func little(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<width { value |= UInt64(bytes[at + i]) << UInt64(8 * i) }
  return value
}

func judgeBlockRequest(
  command: [UInt8], writable: UInt64, disk: DiskShape, features: UInt64
) -> RequestVerdict {
  let either: Set<UInt8> = [BlockStatus.ioError, BlockStatus.unsupported]
  // A request without a whole header or without a status byte states nothing.
  guard command.count >= 16, writable >= 1 else {
    return RequestVerdict(call: nil, refusals: either, kind: "headerless")
  }
  let type = little(command, 0, 4)
  let sector = little(command, 8, 8)
  let readable = UInt64(command.count - 16)
  let space = writable - 1
  func inside(_ first: UInt64, _ count: UInt64) -> Bool {
    first <= disk.sectors && count <= disk.sectors - first
  }
  func negotiated(_ bit: UInt64) -> Bool { features & (1 << bit) != 0 }

  switch type {
  case 0:
    guard space % 512 == 0, inside(sector, space / 512) else {
      return RequestVerdict(call: nil, refusals: either, kind: "read-outside")
    }
    // Data the device may not read, or no data at all, is a shape the
    // text gives no meaning to: a device may serve what is stated or refuse.
    let odd = readable != 0 || space == 0
    return RequestVerdict(
      call: .read(offset: sector * 512, length: space), refusals: odd ? either : [],
      kind: odd ? "read-odd" : "read")
  case 1:
    // 5.2.6.2: a write to a read-only device fails with IOERR.
    guard !disk.readOnly else {
      return RequestVerdict(call: nil, refusals: [BlockStatus.ioError], kind: "write-read-only")
    }
    guard readable % 512 == 0, inside(sector, readable / 512) else {
      return RequestVerdict(call: nil, refusals: either, kind: "write-outside")
    }
    let odd = space != 0 || readable == 0
    return RequestVerdict(
      call: .write(offset: sector * 512, bytes: Array(command[16...])),
      refusals: odd ? either : [], kind: odd ? "write-odd" : "write")
  case 4:
    guard negotiated(9) else {
      return RequestVerdict(call: nil, refusals: [BlockStatus.unsupported], kind: "flush-unoffered")
    }
    let odd = readable != 0 || space != 0 || sector != 0
    return RequestVerdict(
      call: .flush, refusals: odd ? either : [], kind: odd ? "flush-odd" : "flush")
  case 11, 13:
    let zeroes = type == 13
    guard negotiated(zeroes ? 14 : 13) else {
      return RequestVerdict(
        call: nil, refusals: [BlockStatus.unsupported], kind: "range-unoffered")
    }
    var refusals: Set<UInt8> = []
    var odd = space != 0
    if disk.readOnly { refusals.formUnion(either) }
    var ranges: [ImageRange] = []
    if readable == 0 || readable % 16 != 0 {
      refusals.formUnion(either)
    } else {
      // More segments or sectors than the limits the device published is
      // the driver's error; the device is not told what to answer.
      if readable / 16 > disk.maximumRanges { odd = true }
      for index in 0..<Int(readable / 16) {
        let at = 16 + index * 16
        let first = little(command, at, 8)
        let count = little(command, at + 8, 4)
        let flags = little(command, at + 12, 4)
        // 5.2.6.2: UNSUPP for an unknown flag, and for unmap on a discard.
        if flags & ~1 != 0 || (flags & 1 != 0 && !zeroes) {
          refusals.insert(BlockStatus.unsupported)
        } else if flags & 1 != 0 && !disk.unmapZeroes {
          odd = true
        }
        if count > disk.maximumSectors { odd = true }
        if !inside(first, count) { refusals.formUnion(either) }
        ranges.append(ImageRange(offset: first &* 512, length: count * 512))
      }
    }
    if !refusals.isEmpty {
      if odd { refusals.formUnion(either) }
      return RequestVerdict(call: nil, refusals: refusals, kind: "range-refused")
    }
    return RequestVerdict(
      call: .ranges(zeroes: zeroes, ranges), refusals: odd ? either : [],
      kind: odd ? "range-odd" : (zeroes ? "zeroes" : "discard"))
  default:
    return RequestVerdict(call: nil, refusals: [BlockStatus.unsupported], kind: "unknown-type")
  }
}
