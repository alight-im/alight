/// Process scalable-vector admission outcome. `incompatibleProcessVScale`
/// carries the exact runtime report identity `TVISA-RT-0002`; malformed target
/// evidence has no assigned runtime cause and is `invalid`.
public enum LoaderSVecAdmissionResult: Equatable, Sendable {
  case admitted
  case invalid
  case incompatibleProcessVScale
}

/// Process admission for the target note's scalable-vector mode.
///
/// The wire target ends in two bytes: mode zero means vector-length agnostic;
/// mode one means fixed at the following nonzero vscale. `processVScale` is
/// the caller-established fixed process scale, or nil when the process is not
/// fixed to one. Creation of that process state belongs to TVISA section 15.2;
/// this routine only performs the image admission comparison after the target
/// note itself has passed its complete wire and architecture validation.
public func targetSVecAdmission(
  _ target: UnsafeRawBufferPointer, machine: UInt16, processVScale: UInt8?
) -> LoaderSVecAdmissionResult {
  let reader = ELFReader(bytes: target)
  guard target.count >= 2, reader.validTarget(0..<target.count, machine: machine) else {
    return .invalid
  }
  let mode = target[target.count - 2]
  let imageScale = target[target.count - 1]
  if mode == 0 { return imageScale == 0 ? .admitted : .invalid }
  guard mode == 1, imageScale != 0 else { return .invalid }
  return processVScale == imageScale ? .admitted : .incompatibleProcessVScale
}

/// Boolean compatibility wrapper over `targetSVecAdmission`.
public func targetSVecIsAdmitted(
  _ target: UnsafeRawBufferPointer, machine: UInt16, processVScale: UInt8?
) -> Bool {
  targetSVecAdmission(target, machine: machine, processVScale: processVScale) == .admitted
}

/// The fixed vector scale tarboot admits boot-set images at on `machine`
/// (decision BO-059): that of the architecture's baseline target, the one
/// scale every admitted CPU of the architecture supports. nil where the
/// baseline is vector-length agnostic or the machine is not a Tarwin one.
public func bootVectorScale(machine: UInt16) -> UInt8? {
  switch machine {
  case ElfMachine.aarch64: return 1
  case ElfMachine.x64: return 2
  default: return nil
  }
}
