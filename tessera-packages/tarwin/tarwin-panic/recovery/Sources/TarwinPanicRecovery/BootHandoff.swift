import TarwinBoot
import TarwinUpdate

// Tarwin §30.3 with §33.4: recovery begins with a boot information block
// tarboot already verified for the recovery boot set, but entry does not turn
// that fact into authority by itself. This is the recovery kernel's one
// handoff-admission surface, kept in the recovery module so the terminal
// boot-set kernels and host-side wire tests exercise exactly the same decode,
// train-window and deep-ownership behavior.

/// Admit the boot-information block tarboot left at `physical`.
///
/// `memory` is the machine composition's bounded direct map, not evidence of
/// provenance. The block must lie wholly inside it, and the memory map the
/// block names must lie wholly inside it too; an address outside the declared
/// readable extent is refused before admission. `compatibilityWindow` is the
/// receiving kernel's exact approved train window, normally this build's
/// generated `runningTrainWindow`.
///
/// The first byte decode is necessary because the memory map's location is
/// inside the block. It is not trust: the admitted result is the second,
/// canonical decode performed by tarboot's `admitHandoffOwnership`, after the
/// producer train has been found in `compatibilityWindow` and the boot-set,
/// kernel, handoff, event-log, framebuffer, firmware-table and panic-record
/// extents have been proven disjoint and owned as the boot protocol requires.
/// Nil collapses every structural refusal into the recovery kernel's terminal
/// bad-boot path; compositions that need failure evidence belong in tarboot,
/// not in a recovery kernel whose only answer is not to serve.
// Invariant: the direct map's declared physical extent is contiguously mapped and readable for the duration of the call, as `DirectMapDiagnosticMemory` requires.
public func admitRecoveryBootHandoff(
  physical: UInt64, memory direct: DirectMapDiagnosticMemory,
  compatibilityWindow window: TrainWindow
) -> BootInfo? {
  guard physical != 0,
    let block = direct.view(physical: physical, byteCount: 4096)
  else { return nil }

  var decoder = beginBootInfo(physical, capacity: 4096)
  for offset in 0..<4096 {
    // Invariant: `block` is a bounded view returned for exactly 4096 bytes, so every offset in this range is inside valid readable memory.
    guard acceptBootByte(&decoder, byte: unsafe block.load(fromByteOffset: offset, as: UInt8.self))
    else { return nil }
  }
  guard let decoded = decoder.decoded, decoded.mapCount <= UInt64(Int.max / 32) else { return nil }
  let mapBytes = Int(decoded.mapCount) * 32
  guard let map = direct.view(physical: decoded.mapAddress, byteCount: mapBytes) else { return nil }

  return window.withHistory { history in
    // Invariant: `block` and `map` are stable bounded views of the declared direct map for the whole admission call, and `history` is valid for the closure as `TrainWindow.withHistory` guarantees.
    let admission = unsafe admitHandoffOwnership(
      block: block, at: physical, map: map, at: decoded.mapAddress,
      currentTrain: window.current, trainHistory: history)
    guard case .success(let admitted) = admission else { return nil }
    return admitted
  }
}
