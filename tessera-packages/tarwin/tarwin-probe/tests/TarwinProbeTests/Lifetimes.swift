import TarwinSyscall
import Testing

@testable import TarwinProbe

private let attachedShape = ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)
private func declaredShape(_ index: UInt64) -> ProbeMapShape? {
  index == 0 ? attachedShape : nil
}
private func objectShape(_ index: UInt64) -> ProbeMapShape? {
  index == 0 ? attachedShape : nil
}
private func wrongObjectShape(_ index: UInt64) -> ProbeMapShape? {
  index == 0 ? ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 4) : nil
}
private func request(
  hook: ProbeHook = .audit, declared: ProbeHook = .audit, cost: UInt64 = 7,
  mapCount: UInt64 = 1
) -> ProbeAttachmentRequest {
  ProbeAttachmentRequest(
    module: 4, hookToken: 5, hook: hook, declaredHook: declared,
    worstCaseCost: cost, mapCount: mapCount, cpus: 2, byteQuota: 32)
}
func verified(_ module: UInt64, _ hook: UInt64) -> UInt64 {
  return module == 4 && hook == 5 ? 12 : 0
}
func published(_ hook: UInt64, _ token: UInt64) -> Bool { return hook == 5 && token == 12 }
func active(_ hook: UInt64, _ token: UInt64) -> Bool { return false }
func releaseImage(_ token: UInt64) {}

@Test
func onlyVerifiedAuthorizedProbeSurvivesUntilHooksDrain() {
  var a = ProbeAttachment()
  #expect(
    !attachProbe(
      TarwinCall.probeAttach, &a, false, request(), declaredShape, objectShape, verified,
      published, releaseImage))
  #expect(
    !attachProbe(
      TarwinCall.probeAttach, &a, true, request(), declaredShape, objectShape,
      { _, _ in 0 }, published, releaseImage))
  #expect(
    !attachProbe(
      TarwinCall.performanceSessionCreate, &a, true, request(), declaredShape, objectShape,
      verified, published, releaseImage))
  #expect(attachProbe(
    TarwinCall.probeAttach, &a, true, request(), declaredShape, objectShape, verified,
    published, releaseImage))
  #expect(a.hook == .audit && a.verifiedCost == 7)
  #expect(a.detach(active, releaseImage) == false)
  #expect(a.image == 12)
  #expect(a.detach(published, releaseImage) == true)
  #expect(a.image == 0 && a.verifiedCost == 0)
}

@Test
func mismatchedSignedHookMapsOrBudgetNeverReachVerification() {
  var verifies = 0
  func verifier(_ module: UInt64, _ hook: UInt64) -> UInt64 {
    verifies += 1
    return verified(module, hook)
  }
  var a = ProbeAttachment()
  #expect(
    !attachProbe(
      TarwinCall.probeAttach, &a, true, request(hook: .audit, declared: .entry),
      declaredShape, objectShape, verifier, published, releaseImage))
  #expect(
    !attachProbe(
      TarwinCall.probeAttach, &a, true, request(cost: ProbeLimit.instructions + 1),
      declaredShape, objectShape, verifier, published, releaseImage))
  #expect(
    !attachProbe(
      TarwinCall.probeAttach, &a, true, request(), declaredShape, wrongObjectShape,
      verifier, published, releaseImage))
  #expect(!probeMapsMatch(65, declaredShape, objectShape, 2, 32))
  #expect(!probeMapsMatch(1, declaredShape, objectShape, 2, 31))
  #expect(verifies == 0)
}

nonisolated(unsafe) private var mapCells: [HashEntry] = []
func loadCell(_ i: UInt64) -> HashEntry { return mapCells[Int(i)] }
func putCell(_ i: UInt64, _ entry: HashEntry) { mapCells[Int(i)] = entry }
@Test
func collisionTombstoneDoesNotHideOrDuplicateKey() {
  for _ in 0..<2 { mapCells.append(HashEntry(state: .empty, key: 0, value: 0)) }
  #expect(hashOperation(2, 7, 17, 1, .insert, loadCell, putCell).status == HashStatus.inserted)
  #expect(hashOperation(2, 8, 18, 1, .insert, loadCell, putCell).status == HashStatus.inserted)
  #expect(hashOperation(2, 9, 19, 1, .insert, loadCell, putCell).status == HashStatus.full)
  #expect(hashOperation(2, 7, 0, 1, .erase, loadCell, putCell).status == HashStatus.removed)
  #expect(hashOperation(2, 8, 88, 1, .insert, loadCell, putCell).status == HashStatus.found)
  #expect(hashOperation(2, 8, 0, 1, .lookup, loadCell, putCell).value == 88)
  #expect(hashOperation(2, 9, 19, 1, .insert, loadCell, putCell).status == HashStatus.inserted)
}
