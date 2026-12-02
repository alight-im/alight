// §27.3 hook contexts. A context is a fixed train-private structure of
// naturally aligned 64-bit lanes. Probe scalar context reads therefore prove an
// exact lane, never a byte range that could cross padding or a neighboring
// field. Packet bytes are not copied into these scalar lanes; they are read only
// through the bounded packet accessor below.
public enum ProbeContextLayout {
  public static let laneBytes: UInt64 = 8

  public static func lanes(for hook: ProbeHook) -> UInt64 {
    switch hook {
    case .tracepoint:
      // Record word count, then four zero-padded record words.
      return 5
    case .entry:
      // Argument count, then up to six arguments.
      return 7
    case .exit:
      // Argument count, up to six arguments, then the function result.
      return 8
    case .scheduler:
      // Event, thread, CPU, source CPU and target CPU.
      return 5
    case .sysEnter:
      // Call number and up to six argument words.
      return 7
    case .sysExit:
      // Call number, six argument words, status, detail, first and second.
      return 11
    case .block:
      // Event, device, request, first block, block count, quality and status.
      return 7
    case .fileEvent:
      // Event, volume, node, request, operation and status.
      return 6
    case .packet:
      // Interface, direction, packet byte count, transport protocol and flow.
      return 5
    case .endpoint:
      // Endpoint, packet byte count, transport protocol and flow.
      return 4
    case .audit:
      // Event, process, object, right and result.
      return 5
    }
  }

  public static func byteCount(for hook: ProbeHook) -> UInt64 {
    lanes(for: hook) * laneBytes
  }

  public static func contains(_ hook: ProbeHook, offset: UInt64, width: UInt64) -> Bool {
    width == laneBytes && offset % laneBytes == 0 && offset / laneBytes < lanes(for: hook)
  }
}

/// Read a big-endian integer of one, two, four or eight bytes from packet data.
/// The hook composition supplies the packet's byte count and byte reader; this
/// function is the only packet-payload accessor available to probes. Every
/// access is length-checked before the first byte is read and the loop bound is
/// at most eight. `nil` is a defined miss, not a trap or partial read.
public func probePacketRead(
  at index: UInt64, width: UInt64, packetBytes: UInt64, read: (UInt64) -> UInt8
) -> UInt64? {
  if (width != 1 && width != 2 && width != 4 && width != 8) || index > packetBytes
    || width > packetBytes - index
  {
    return nil
  }
  var value: UInt64 = 0
  var i: UInt64 = 0
  while i < width {
    value = (value << 8) | UInt64(read(index + i))
    i += 1
  }
  return value
}
