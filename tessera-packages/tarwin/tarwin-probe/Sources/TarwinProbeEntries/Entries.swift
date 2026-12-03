import TarwinProbe

// The kernel entry points of the probe helpers (§27.2 rule 4, PR-035): the
// addresses the helper vector holds (PR-039). Each acts on the frame of the
// hit running on this CPU, which the architecture port reports through one
// function it defines, `tarwin_probe_current_frame`: the value
// `ProbeHelperFrames.current(cpu:)` gives for the CPU it is called on. A
// helper reached with no hit running does nothing and returns zero.

@_extern(c, "tarwin_probe_current_frame")
func tarwinProbeCurrentFrame() -> UnsafeMutableRawPointer?

@inline(__always)
private func frame() -> UnsafeMutablePointer<ProbeHelperFrame>? {
  tarwinProbeCurrentFrame()?.assumingMemoryBound(to: ProbeHelperFrame.self)
}

@_cdecl("tarwin_probe_map_load")
public func tarwinProbeMapLoad(_ map: UInt64, _ element: UInt64, _ offset: UInt64, _ width: UInt64)
  -> UInt64
{
  frame()?.pointee.mapLoad(map, element, offset, width) ?? 0
}

@_cdecl("tarwin_probe_map_store")
public func tarwinProbeMapStore(
  _ map: UInt64, _ element: UInt64, _ offset: UInt64, _ width: UInt64, _ value: UInt64
) {
  frame()?.pointee.mapStore(map, element, offset, width, value)
}

@_cdecl("tarwin_probe_hash_lookup")
public func tarwinProbeHashLookup(_ map: UInt64, _ key: UInt64, _ missing: UInt64) -> UInt64 {
  frame()?.pointee.hashLookup(map, key, missing) ?? 0
}

@_cdecl("tarwin_probe_hash_insert")
public func tarwinProbeHashInsert(_ map: UInt64, _ key: UInt64, _ value: UInt64) -> UInt64 {
  frame()?.pointee.hashInsert(map, key, value) ?? 0
}

@_cdecl("tarwin_probe_hash_erase")
public func tarwinProbeHashErase(_ map: UInt64, _ key: UInt64) -> UInt64 {
  frame()?.pointee.hashErase(map, key) ?? 0
}

@_cdecl("tarwin_probe_ring_emit")
public func tarwinProbeRingEmit(
  _ map: UInt64, _ words: UInt64, _ first: UInt64, _ second: UInt64, _ third: UInt64,
  _ fourth: UInt64
) -> UInt64 {
  frame()?.pointee.ringEmit(map, words, first, second, third, fourth) ?? 0
}

@_cdecl("tarwin_probe_packet_read")
public func tarwinProbePacketRead(_ index: UInt64, _ width: UInt64) -> UInt64 {
  frame()?.pointee.packetRead(index, width) ?? 0
}

/// The kernel entry address of `helper`, for `ProbeHelperVector.fill`.
public func probeHelperEntryAddress(_ helper: ProbeHelper) -> UInt64 {
  switch helper {
  case .mapLoad:
    let entry: @convention(c) (UInt64, UInt64, UInt64, UInt64) -> UInt64 = tarwinProbeMapLoad
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .mapStore:
    let entry: @convention(c) (UInt64, UInt64, UInt64, UInt64, UInt64) -> Void =
      tarwinProbeMapStore
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .hashLookup:
    let entry: @convention(c) (UInt64, UInt64, UInt64) -> UInt64 = tarwinProbeHashLookup
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .hashInsert:
    let entry: @convention(c) (UInt64, UInt64, UInt64) -> UInt64 = tarwinProbeHashInsert
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .hashErase:
    let entry: @convention(c) (UInt64, UInt64) -> UInt64 = tarwinProbeHashErase
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .ringEmit:
    let entry: @convention(c) (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64 =
      tarwinProbeRingEmit
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .packetRead:
    let entry: @convention(c) (UInt64, UInt64) -> UInt64 = tarwinProbePacketRead
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  }
}
