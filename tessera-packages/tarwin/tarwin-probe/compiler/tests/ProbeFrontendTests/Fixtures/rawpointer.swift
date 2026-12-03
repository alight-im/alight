// Turns a context word into an address and reads through it.
func probe(_ context: ProbeContext) -> ProbeVerdict {
  guard let address = UnsafePointer<UInt64>(bitPattern: UInt(context[0])) else { return .none }
  _ = ProbeRing(1).emit(address.pointee, 0)
  return .none
}
