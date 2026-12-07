// The source every probe is compiled with (§27.1, decision PR-035). A probe
// is one Embedded Swift module made of this file and the author's file, which
// defines
//
//     func probe(_ context: ProbeContext) -> ProbeVerdict
//
// Nothing here is trusted: the verifier judges the compiled module, this file
// included. It only gives the helper calls and the entry point the shapes the
// verifier and the kernel agree on.

@_extern(c, "tarwin_probe_map_load")
func tarwinProbeMapLoad(_ map: UInt64, _ element: UInt64, _ offset: UInt64, _ width: UInt64)
  -> UInt64

@_extern(c, "tarwin_probe_map_store")
func tarwinProbeMapStore(
  _ map: UInt64, _ element: UInt64, _ offset: UInt64, _ width: UInt64, _ value: UInt64)

@_extern(c, "tarwin_probe_hash_lookup")
func tarwinProbeHashLookup(_ map: UInt64, _ key: UInt64, _ missing: UInt64) -> UInt64

@_extern(c, "tarwin_probe_hash_insert")
func tarwinProbeHashInsert(_ map: UInt64, _ key: UInt64, _ value: UInt64) -> UInt64

@_extern(c, "tarwin_probe_hash_erase")
func tarwinProbeHashErase(_ map: UInt64, _ key: UInt64) -> UInt64

@_extern(c, "tarwin_probe_ring_emit")
func tarwinProbeRingEmit(
  _ map: UInt64, _ words: UInt64, _ first: UInt64, _ second: UInt64, _ third: UInt64,
  _ fourth: UInt64
) -> UInt64


@_extern(c, "tarwin_probe_ring_emit_wide")
func tarwinProbeRingEmitWide(
  _ map: UInt64, _ words: UInt64, _ word0: UInt64, _ word1: UInt64, _ word2: UInt64, _ word3: UInt64, _ word4: UInt64, _ word5: UInt64, _ word6: UInt64, _ word7: UInt64, _ word8: UInt64, _ word9: UInt64, _ word10: UInt64, _ word11: UInt64, _ word12: UInt64, _ word13: UInt64, _ word14: UInt64, _ word15: UInt64, _ word16: UInt64, _ word17: UInt64, _ word18: UInt64, _ word19: UInt64, _ word20: UInt64, _ word21: UInt64, _ word22: UInt64, _ word23: UInt64, _ word24: UInt64, _ word25: UInt64, _ word26: UInt64, _ word27: UInt64, _ word28: UInt64, _ word29: UInt64, _ word30: UInt64, _ word31: UInt64
) -> UInt64

@_extern(c, "tarwin_probe_packet_read")
func tarwinProbePacketRead(_ index: UInt64, _ width: UInt64) -> UInt64

/// The hook's read-only context: one 64-bit lane per field, in the order the
/// hook family documents.
public struct ProbeContext {
  let lanes: UnsafePointer<UInt64>

  /// Lane `lane`. The verifier needs the lane to be a constant or to have a
  /// proven range inside the hook's context.
  @inline(__always)
  public subscript(lane: Int) -> UInt64 { lanes[lane] }

  /// `width` bytes (1, 2, 4 or 8) of the packet at `index`, big-endian; zero
  /// when the packet is shorter. Packet and endpoint hooks only.
  @inline(__always)
  public func packet(at index: UInt64, width: UInt64) -> UInt64 {
    tarwinProbePacketRead(index, width)
  }
}

/// What a probe returns. Tracing hooks return `none`; a packet filter returns
/// `pass`, `drop`, `redirect` or `mark`, an endpoint filter `pass` or `drop`.
public struct ProbeVerdict {
  let word: UInt64

  public static var none: ProbeVerdict { ProbeVerdict(word: 0) }
  public static var pass: ProbeVerdict { ProbeVerdict(word: 1) }
  public static var drop: ProbeVerdict { ProbeVerdict(word: 2) }

  @inline(__always)
  public static func redirect(_ endpoint: UInt64) -> ProbeVerdict {
    ProbeVerdict(word: endpoint << 8 | 3)
  }

  @inline(__always)
  public static func mark(_ mark: UInt64) -> ProbeVerdict { ProbeVerdict(word: mark << 8 | 4) }
}

/// Map `index` of the probe's declared maps, an array or per-CPU array of
/// fixed-size elements.
public struct ProbeArrayMap {
  let index: UInt64

  public init(_ index: UInt64) { self.index = index }

  /// The 64-bit word at `offset` in element `element`. The element needs a
  /// proven range inside the map.
  @inline(__always)
  public func load(_ element: UInt64, offset: UInt64 = 0) -> UInt64 {
    tarwinProbeMapLoad(index, element, offset, 8)
  }

  @inline(__always)
  public func store(_ element: UInt64, offset: UInt64 = 0, _ value: UInt64) {
    tarwinProbeMapStore(index, element, offset, 8, value)
  }
}

/// Map `index` of the probe's declared maps, a hash table from one word to
/// one word.
public struct ProbeHashMap {
  let index: UInt64

  public init(_ index: UInt64) { self.index = index }

  @inline(__always)
  public func lookup(_ key: UInt64, missing: UInt64 = 0) -> UInt64 {
    tarwinProbeHashLookup(index, key, missing)
  }

  /// False when the table is full.
  @inline(__always)
  public func insert(_ key: UInt64, _ value: UInt64) -> Bool {
    tarwinProbeHashInsert(index, key, value) != 0
  }

  @inline(__always)
  public func erase(_ key: UInt64) -> Bool { tarwinProbeHashErase(index, key) != 0 }
}

/// Map `index` of the probe's declared maps, a ring of fixed-size records
/// read by the tracing session. A record is the ring's whole byte-exact
/// element: the narrow overloads carry one to four words, while `emitWide`
/// carries up to thirty-two whole or partial words for records through the
/// 256-byte ring maximum.
public struct ProbeRing {
  let index: UInt64

  public init(_ index: UInt64) { self.index = index }

  /// False when the ring is full and the record was dropped.
  @inline(__always)
  public func emit(_ first: UInt64) -> Bool {
    tarwinProbeRingEmit(index, 1, first, 0, 0, 0) != 0
  }

  @inline(__always)
  public func emit(_ first: UInt64, _ second: UInt64) -> Bool {
    tarwinProbeRingEmit(index, 2, first, second, 0, 0) != 0
  }

  @inline(__always)
  public func emit(_ first: UInt64, _ second: UInt64, _ third: UInt64) -> Bool {
    tarwinProbeRingEmit(index, 3, first, second, third, 0) != 0
  }

  @inline(__always)
  public func emit(_ first: UInt64, _ second: UInt64, _ third: UInt64, _ fourth: UInt64) -> Bool {
    tarwinProbeRingEmit(index, 4, first, second, third, fourth) != 0
  }

  /// Emit one byte-exact ring record whose size needs `words` whole or
  /// partial little-endian words, up to the format's thirty-two-word maximum.
  /// Arguments after the record's last byte are ignored. The wide helper is
  /// deliberately explicit: records of at most four words should use the
  /// narrow overloads above, which carry fewer arguments at every hit.
  @inline(__always)
  public func emitWide(
    words: UInt64, _ word0: UInt64, _ word1: UInt64, _ word2: UInt64, _ word3: UInt64, _ word4: UInt64, _ word5: UInt64, _ word6: UInt64, _ word7: UInt64, _ word8: UInt64, _ word9: UInt64, _ word10: UInt64, _ word11: UInt64, _ word12: UInt64, _ word13: UInt64, _ word14: UInt64, _ word15: UInt64, _ word16: UInt64, _ word17: UInt64, _ word18: UInt64, _ word19: UInt64, _ word20: UInt64, _ word21: UInt64, _ word22: UInt64, _ word23: UInt64, _ word24: UInt64, _ word25: UInt64, _ word26: UInt64, _ word27: UInt64, _ word28: UInt64, _ word29: UInt64, _ word30: UInt64, _ word31: UInt64
  ) -> Bool {
    tarwinProbeRingEmitWide(index, words, word0, word1, word2, word3, word4, word5, word6, word7, word8, word9, word10, word11, word12, word13, word14, word15, word16, word17, word18, word19, word20, word21, word22, word23, word24, word25, word26, word27, word28, word29, word30, word31) != 0
  }
}

@_cdecl("tarwin_probe_entry")
public func tarwinProbeEntry(_ lanes: UnsafePointer<UInt64>) -> UInt64 {
  probe(ProbeContext(lanes: lanes)).word
}
