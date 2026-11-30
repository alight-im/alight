func withChainWork<R>(_ body: (UnsafeMutableRawBufferPointer) -> R) -> R {
  var bytes = [UInt8](repeating: 0, count: 65536)
  return bytes.withUnsafeMutableBytes(body)
}
