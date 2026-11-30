/// Checks the complete TVISA §30 named feature closure and vector mode of
/// the unmodified W0 baseline. Hardware support is a separate guest check.
public func matchesW0Baseline(_ descriptor: UnsafeRawBufferPointer, machine: UInt16) -> Bool {
  guard relocationExtent(descriptor.baseAddress, descriptor.count) != nil else { return false }
  guard let definition = baselineCPUDefinition(machine) else { return false }
  let target = definition.target
  let features = definition.features
  let scale = definition.scale
  let reader = ELFReader(bytes: descriptor)
  var cursor = WireCursor(reader: reader, pos: 0, end: descriptor.count)
  guard let name = cursor.text(), reader.nameEquals(name, target), let start = cursor.take(2) else {
    return false
  }
  var from = 0
  var parsed = 0
  for end in 0...features.utf8CodeUnitCount
  where end == features.utf8CodeUnitCount || features.utf8Start[end] == 32 {
    guard let field = cursor.text(), field.count == end - from else { return false }
    for i in 0..<field.count where descriptor[field.lowerBound + i] != features.utf8Start[from + i]
    { return false }
    from = end + 1
    parsed += 1
  }
  guard parsed == Int(reader.u16(start)), let s = cursor.take(2), cursor.pos == cursor.end else {
    return false
  }
  return descriptor[s] == (scale == 0 ? 0 : 1) && descriptor[s + 1] == scale
}
