import TarwinFsWire
import TarwinReadOnlyFS

/// The time an entry is stamped with, as the format stores it: date and
/// time to two seconds, the rest in hundredths, and the offset from UTC.
public struct ExFatStamp: Sendable, Equatable {
  public var time: UInt32
  public var centiseconds: UInt8
  public var utcOffset: UInt8
  public init(time: UInt32, centiseconds: UInt8, utcOffset: UInt8) {
    self.time = time
    self.centiseconds = centiseconds
    self.utcOffset = utcOffset
  }
  /// The format's first instant, in UTC.
  public static var epoch: ExFatStamp {
    ExFatStamp(time: 0x0021_0000, centiseconds: 0, utcOffset: 0x80)
  }
}

func exPut(_ b: inout [UInt8], _ p: Int, _ n: Int, _ v: Int) {
  for i in 0..<n { b[p + i] = UInt8(truncatingIfNeeded: v >> (8 * i)) }
}
func exGet(_ b: [UInt8], _ p: Int, _ n: Int) -> Int { Int(truncatingIfNeeded: le(b, p, n)) }

/// Where a volume keeps its allocation table and its clusters, read from
/// the boot region and checked against its backup and the partition.
struct ExLayout {
  let sectorBytes: Int, clusterBytes: Int
  let fatOffset: UInt64, fatBytes: Int
  let heapOffset: UInt64
  let clusters: Int, rootCluster: Int
  /// The first sector, kept to rewrite the volume's flags.
  var boot: [UInt8]

  init<M: VolumeMedia>(_ media: M) throws {
    func read(_ at: UInt64, _ count: Int) throws -> [UInt8] {
      guard at <= media.byteCount, UInt64(count) <= media.byteCount - at,
        let bytes = media.read(at: at, count: count), bytes.count == count
      else { throw FsFailure(.io) }
      return bytes
    }
    let invalid = FsFailure(.invalid)
    let prefix = try read(0, 512)
    guard (9...12).contains(prefix[108]) else { throw invalid }
    let sector = 1 << Int(prefix[108])
    guard media.byteCount >= UInt64(24 * sector) else { throw invalid }
    let main = try read(0, 12 * sector)
    let backup = try read(UInt64(12 * sector), 12 * sector)
    for region in [main, backup] {
      guard region.prefix(3).elementsEqual([0xeb, 0x76, 0x90]),
        region[3..<11].elementsEqual("EXFAT   ".utf8), region[11..<64].allSatisfy({ $0 == 0 }),
        le(region, 104, 2) == 256, region[110] == 1, le(region, 510, 2) == 0xaa55
      else { throw invalid }
      var sum: UInt32 = 0
      for i in 0..<11 * sector where i != 106 && i != 107 && i != 112 {
        sum = addByte(sum, region[i])
      }
      for i in stride(from: 11 * sector, to: 12 * sector, by: 4) where le(region, i, 4) != sum {
        throw invalid
      }
    }
    // One table: the flag that selects the second is never set.
    guard main[64..<106].elementsEqual(backup[64..<106]),
      main[108..<112].elementsEqual(backup[108..<112]), le(main, 106, 2) & ~0xe == 0,
      Int(main[108]) + Int(main[109]) <= 25
    else { throw invalid }
    let spc: UInt64 = 1 << main[109]
    let volume = le(main, 72, 8)
    let fatStart = le(main, 80, 4), fatSize = le(main, 84, 4)
    let heapStart = le(main, 88, 4), count = le(main, 92, 4), root = le(main, 96, 4)
    guard volume <= media.byteCount / UInt64(sector), fatStart >= 24,
      heapStart >= fatStart + fatSize, heapStart < volume, count > 0, count <= 0xffff_fff5,
      count <= (volume - heapStart) / spc, (count + 2) * 4 <= fatSize * UInt64(sector),
      root >= 2, root <= count + 1
    else { throw invalid }
    sectorBytes = sector
    clusterBytes = Int(spc) * sector
    fatOffset = fatStart * UInt64(sector)
    fatBytes = Int(count + 2) * 4
    heapOffset = heapStart * UInt64(sector)
    clusters = Int(count)
    rootCluster = Int(root)
    boot = Array(main[..<sector])
  }

  func offset(ofCluster cluster: Int) -> UInt64 {
    heapOffset + UInt64(cluster - 2) * UInt64(clusterBytes)
  }
}

/// A run of adjacent clusters.
struct ExRun: Equatable {
  var start: Int, count: Int
}

/// The clusters of a stream in order, kept as runs of adjacent clusters:
/// a stream the format stores without a table chain is one run whatever
/// its length.
struct ExRuns {
  private(set) var starts: [Int] = []
  /// The clusters up to and including each run.
  private(set) var ends: [Int] = []

  var count: Int { ends.last ?? 0 }
  var runs: Int { starts.count }
  var first: Int? { starts.first }
  var last: Int? {
    guard let start = starts.last else { return nil }
    return start + count - (ends.count > 1 ? ends[ends.count - 2] : 0) - 1
  }
  mutating func append(_ run: ExRun) {
    guard run.count > 0 else { return }
    if let last, last + 1 == run.start {
      ends[ends.count - 1] += run.count
    } else {
      starts.append(run.start)
      ends.append(count + run.count)
    }
  }
  /// The cluster at `index` and how many clusters of its run begin there.
  func locate(_ index: Int) -> (cluster: Int, left: Int)? {
    guard index >= 0, index < count else { return nil }
    var low = 0, high = ends.count - 1
    while low < high {
      let middle = (low + high) / 2
      if ends[middle] > index { high = middle } else { low = middle + 1 }
    }
    let base = low > 0 ? ends[low - 1] : 0
    return (starts[low] + index - base, ends[low] - index)
  }
  var all: [ExRun] {
    var out: [ExRun] = []
    for index in starts.indices {
      out.append(ExRun(start: starts[index], count: ends[index] - (index > 0 ? ends[index - 1] : 0)))
    }
    return out
  }
  /// Keeps the first `keep` clusters and answers the runs that went.
  mutating func truncate(_ keep: Int) -> [ExRun] {
    var kept = ExRuns(), gone: [ExRun] = []
    var left = keep
    for run in all {
      let take = min(left, run.count)
      kept.append(ExRun(start: run.start, count: take))
      if take < run.count { gone.append(ExRun(start: run.start + take, count: run.count - take)) }
      left -= take
    }
    self = kept
    return gone
  }
}

// MARK: Names

/// UTF-16 of a name given as bytes, nil when the bytes are not UTF-8.
func exUnits(_ name: [UInt8]) -> [UInt16]? {
  guard let text = String(validating: name, as: UTF8.self) else { return nil }
  return Array(text.utf16)
}

/// UTF-8 of a stored name, nil when it is not a name the wire can carry:
/// empty, an unpaired surrogate, a control character, a separator, `.`,
/// `..`, or more than 255 bytes.
func exDisplay(_ units: [UInt16]) -> [UInt8]? {
  guard !units.isEmpty, units.count <= 255 else { return nil }
  var index = 0
  while index < units.count {
    let unit = units[index]
    if unit < 0x20 || unit == 0x2f { return nil }
    if (0xd800...0xdbff).contains(unit) {
      guard index + 1 < units.count, (0xdc00...0xdfff).contains(units[index + 1]) else {
        return nil
      }
      index += 1
    } else if (0xdc00...0xdfff).contains(unit) {
      return nil
    }
    index += 1
  }
  let bytes = Array(String(decoding: units, as: UTF16.self).utf8)
  guard bytes.count <= 255, bytes != [46], bytes != [46, 46] else { return nil }
  return bytes
}

/// A name a new entry may take: what `exDisplay` allows, without the
/// characters the format reserves and without a trailing dot or space,
/// which other systems strip.
func exNewName(_ name: [UInt8]) -> [UInt16]? {
  guard let units = exUnits(name), exDisplay(units) != nil, let last = units.last,
    last != 0x2e, last != 0x20
  else { return nil }
  for unit in units where unit < 0x80 && "\"*/:<>?\\|\u{7f}".utf8.contains(UInt8(unit)) {
    return nil
  }
  return units
}

/// The checksum of an entry set, stored in bytes 2 and 3 of its first entry.
func exSetChecksum(_ set: [UInt8]) -> Int {
  var sum: UInt16 = 0
  for index in set.indices where index != 2 && index != 3 { sum = addByte(sum, set[index]) }
  return Int(sum)
}

/// The hash of an up-cased name, stored beside its length.
func exNameHash(_ key: [UInt16]) -> Int {
  var sum: UInt16 = 0
  for unit in key {
    sum = addByte(sum, UInt8(truncatingIfNeeded: unit))
    sum = addByte(sum, UInt8(unit >> 8))
  }
  return Int(sum)
}

/// The entry set of a name: `primary` and `stream` with their type, count,
/// name length, hash and checksum filled in, the name's entries, and then
/// `extra`, secondary entries carried over from another set, where the
/// set has room for them.
func exEntrySet(primary: [UInt8], stream: [UInt8], units: [UInt16], key: [UInt16], extra: [UInt8])
  -> [UInt8]
{
  var set = primary + stream
  let names = (units.count + 14) / 15
  for part in 0..<names {
    var entry = [UInt8](repeating: 0, count: 32)
    entry[0] = 0xc1
    for index in 0..<15 where part * 15 + index < units.count {
      exPut(&entry, 2 + 2 * index, 2, Int(units[part * 15 + index]))
    }
    set += entry
  }
  if !extra.isEmpty, 1 + names + extra.count / 32 <= 18 { set += extra }
  set[0] = 0x85
  set[1] = UInt8(set.count / 32 - 1)
  set[32] = 0xc0
  set[32 + 3] = UInt8(units.count)
  exPut(&set, 32 + 4, 2, exNameHash(key))
  exPut(&set, 2, 2, exSetChecksum(set))
  return set
}
