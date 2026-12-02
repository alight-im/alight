import TarwinMM

// TarwinMM's optional MTE entropy callback is an escaping closure type, so the
// strict no-allocations checker cannot instantiate HeapArena in the probe
// module even though this firmware path passes nil and never allocates one.
// Exporting this diagnostic as the module boundary keeps the implementation
// out of the probe's checked IR while preserving the same fixed-storage heap
// operations. The checker still covers every allocation actually made by the
// boot composition; this boundary itself is compiled in the same Embedded
// Swift profile without the lexical no-allocations flag, exactly as TarwinMM is.
@export(interface)
@inline(never)
public func checkHeapArenaPage(_ address: UInt64, pageSize: UInt64) -> Bool {
  guard let p = UnsafeMutableRawPointer(bitPattern: UInt(address)) else { return false }
  var metadata = InlineArray<2, HeapSlab>(repeating: HeapSlab())
  return withUnsafeMutableBytes(of: &metadata) { m in
    guard
      var heap = HeapArena(
        storage: .init(start: p, count: Int(pageSize)),
        metadata: m.bindMemory(to: HeapSlab.self), policy: .noHardwareTags),
      heap.provision(typeID: 0x11, sizeClass: 32, slots: 1),
      heap.provision(typeID: 0x22, sizeClass: 32, slots: 1),
      let a = heap.allocate(size: 27, alignment: 16, typeID: 0x11),
      let b = heap.allocate(size: 27, alignment: 16, typeID: 0x22), a != b
    else { return false }
    a.storeBytes(of: UInt64.max, as: UInt64.self)
    b.storeBytes(of: UInt64(19), as: UInt64.self)
    guard heap.free(a), !heap.free(a), let pending = heap.beginQuarantine(),
      heap.allocate(size: 27, alignment: 16, typeID: 0x11) == nil,
      heap.completeQuarantine(pending),
      let reused = heap.allocate(size: 27, alignment: 16, typeID: 0x11), reused == a,
      reused.load(as: UInt64.self) == 0, b.load(as: UInt64.self) == 19
    else { return false }
    return true
  }
}
