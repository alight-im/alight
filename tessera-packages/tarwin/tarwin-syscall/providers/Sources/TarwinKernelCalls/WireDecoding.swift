/// LibTessera wire structs are little-endian byte layouts, never Swift tuple
/// or struct layouts. These helpers are internal to the kernel-call providers.
func wireUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<8 { value |= UInt64(bytes[offset + i]) << UInt64(i * 8) }
  return value
}

func wireUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  var value: UInt32 = 0
  for i in 0..<4 { value |= UInt32(bytes[offset + i]) << UInt32(i * 8) }
  return value
}
