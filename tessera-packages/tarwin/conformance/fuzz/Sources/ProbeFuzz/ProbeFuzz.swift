import FuzzCore
import TarwinProbe

/// Malformed-input harness for probes, the kernel's verified extensions
/// (Tarwin section 27, with the limits of section 32).
///
/// Byte 0 picks the surface:
///
///   0  the bytes of a signed manifest, built from fields or damaged
///   1  a native probe image, canonical and then patched, cut or extended
///   2  an attachment whose request, maps and composition callbacks disagree
///   3  array and per-CPU array helpers called with arbitrary words
///   4  hash-table helpers against a dictionary
///   5  a ring map whose consumer cursor and producer cursor are hostile
///   6  hook hits that return arbitrary verdict words and instruction counts
///   7  packet reads, image text extents and the cost algebra
///   8  instruction-meter evidence under sparse and duplicate CPU records
public enum ProbeFuzz: FuzzTarget {
  public static let name = "probe"
  public static let surface = "probe-image-attach-helpers-meters"
  public static let maximumInputBytes = 384
  public static let failureVocabulary = [
    "manifest-over-instruction-limit", "manifest-map-over-capacity", "manifest-wrong-target",
    "manifest-not-canonical", "manifest-fields-differ", "valid-manifest-refused",
    "read-outside-image", "accepted-noncanonical-image", "image-layout-differs",
    "entry-outside-text", "entry-without-landing-pad", "accepted-writable-code",
    "valid-image-refused", "image-manifest-differs", "signing-input-differs",
    "attached-without-resource", "attached-filter-without-network", "attached-observer-with-network",
    "attached-wrong-hook", "attached-over-instruction-limit",
    "attached-maps-differ", "attached-over-quota", "attached-unverified", "attached-unpinned-map",
    "sound-attach-refused", "pins-leaked", "published-unverified", "failed-attach-left-published",
    "attached-twice", "entered-wrong-hook", "over-budget-hit-completed",
    "verdict-outside-hook-effects", "detach-released-undrained", "detach-pins-differ",
    "entered-detached-probe", "map-adopted-wrong-storage", "map-not-zeroed",
    "map-wrote-outside-element", "map-load-differs", "invalid-map-access-served",
    "valid-map-access-faulted", "faulted-hit-not-failed", "filter-hook-touched-map",
    "hash-lookup-differs", "hash-update-refused", "hash-erase-differs", "hash-not-canonical",
    "hash-wrote-outside-table", "ring-wrote-outside-slot", "ring-emit-differs",
    "ring-trusted-consumer-cursor", "ring-head-differs", "consumer-step-differs",
    "consumer-record-differs", "consumer-released-unaccepted", "consumer-used-after-invalid",
    "point-with-zero-identifier", "point-state-differs", "hit-entered-unarmed",
    "hit-entered-wrong-context", "hit-result-differs", "filter-decision-differs",
    "context-exposes-extra-lanes", "packet-read-differs", "packet-read-outside-packet",
    "extent-differs", "cost-undercounts", "cost-differs",
    "meter-install-refused", "meter-record-differs", "meter-cpu-evidence-differs",
    "meter-population-admission-differs", "meter-source-admission-differs", "meter-read-gate-differs",
  ]

  public static func seeds() -> [[UInt8]] {
    manifestSeeds() + imageSeeds() + attachSeeds() + elementSeeds() + hashSeeds() + ringSeeds()
      + hitSeeds() + boundSeeds() + meterSeeds()
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 9 {
    case 0: return manifest(&bytes)
    case 1: return image(&bytes)
    case 2: return attach(&bytes)
    case 3: return elements(&bytes)
    case 4: return hash(&bytes)
    case 5: return ring(&bytes)
    case 6: return hits(&bytes)
    case 7: return bounds(&bytes)
    default: return instructionMeters(&bytes)
    }
  }

  // MARK: Shared vocabulary of the specification

  /// Section 27.2 rule 2 and section 32.
  static let instructionLimit: UInt64 = 1_000_000
  /// Section 32: probe map capacity.
  static let mapEntryLimit: UInt64 = 1 << 24

  static let hooks: [ProbeHook] = [
    .tracepoint, .entry, .exit, .scheduler, .sysEnter, .sysExit, .block, .fileEvent, .packet,
    .endpoint, .audit,
  ]
  static let architectures: [ProbeArchitecture] = [.aarch64, .x64, .rv64]
  static let train = ProbeTrainVersion(year: 26, month: 11, week: 1)

  /// Section 27.3: only the two filters return a verdict; every other hook
  /// may only write its maps and rings.
  static func writesMaps(_ hook: ProbeHook) -> Bool { hook != .packet && hook != .endpoint }

  static let boundaries: [UInt64] = [
    0, 1, 2, 3, 4, 7, 8, 9, 15, 16, 23, 24, 25, 31, 32, 63, 64, 65, 255, 256, 257, 4095, 4096,
    4097, 65_535, 65_536, 999_999, 1_000_000, 1_000_001, (1 << 24) - 1, 1 << 24, (1 << 24) + 1,
    0x7fff_ffff, 0x8000_0000, 0xffff_ffff, 0x1_0000_0000, (1 << 56) - 1, 1 << 56,
    0x7fff_ffff_ffff_ffff, 0x8000_0000_0000_0000, 0xffff_ffff_ffff_fff8, 0xffff_ffff_ffff_ffff,
  ]

  /// One arbitrary word in one to nine input bytes: a small value, a byte, a
  /// boundary or a full word, so that single-byte mutations move between
  /// in-range and far out-of-range arguments.
  static func word(_ bytes: inout FuzzBytes) -> UInt64 {
    let tag = bytes.u8()
    switch tag >> 6 {
    case 0: return UInt64(tag & 0x3f)
    case 1: return UInt64(tag & 0x3f) << 8 | UInt64(bytes.u8())
    case 2: return boundaries[Int(tag & 0x3f) % boundaries.count]
    default: return bytes.u64()
    }
  }

  static func little(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
    var value: UInt64 = 0
    for index in 0..<width where at + index < bytes.count {
      value |= UInt64(bytes[at + index]) << UInt64(8 * index)
    }
    return value
  }
}

/// Fixed storage with a guard band on each side, standing for the pinned
/// kernel memory of a map object. Anything the kernel writes outside the
/// middle shows in `snapshot()`.
final class GuardedStorage {
  static let band = 32
  static let fill: UInt8 = 0xa5
  let base: UnsafeMutableRawPointer
  let count: Int

  init(count: Int) {
    self.count = count
    base = UnsafeMutableRawPointer.allocate(byteCount: count + 2 * Self.band, alignment: 16)
    base.initializeMemory(as: UInt8.self, repeating: Self.fill, count: count + 2 * Self.band)
  }

  deinit { base.deallocate() }

  var region: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: base + Self.band, count: count)
  }

  /// A region of another size at the same address, for a wrong-size adoption.
  func region(count other: Int) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(start: base + Self.band, count: other)
  }

  func snapshot() -> [UInt8] {
    Array(UnsafeRawBufferPointer(start: base, count: count + 2 * Self.band))
  }

  /// What `snapshot()` must be when the middle holds exactly `model`.
  func expected(_ model: [UInt8]) -> [UInt8] {
    let band = [UInt8](repeating: Self.fill, count: Self.band)
    return band + model + band
  }
}
