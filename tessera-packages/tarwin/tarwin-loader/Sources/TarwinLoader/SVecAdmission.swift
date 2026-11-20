/// Process admission for the target note's scalable-vector mode.
///
/// The wire target ends in two bytes: mode zero means vector-length agnostic;
/// mode one means fixed at the following nonzero vscale. `processVScale` is
/// the caller-established fixed process scale, or nil when the process is not
/// fixed to one. Creation of that process state belongs to TVISA section 15.2;
/// this routine only performs the image admission comparison after the target
/// note itself has passed its complete wire and architecture validation.
public func targetSVecIsAdmitted(
  _ target: UnsafeRawBufferPointer, machine: UInt16, processVScale: UInt8?
) -> Bool {
  let reader = ELFReader(bytes: target)
  guard target.count >= 2, reader.validTarget(0..<target.count, machine: machine) else {
    return false
  }
  let mode = target[target.count - 2]
  let imageScale = target[target.count - 1]
  if mode == 0 { return imageScale == 0 }
  return mode == 1 && imageScale != 0 && processVScale == imageScale
}
