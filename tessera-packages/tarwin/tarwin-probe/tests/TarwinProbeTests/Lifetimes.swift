import TarwinSyscall
import Testing

@testable import TarwinProbe

private let attachedShape = ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)
private func declaredShape(_ index: UInt64) -> ProbeMapShape? {
  index == 0 ? attachedShape : nil
}
private func objectShape(_ index: UInt64) -> ProbeMapObject? {
  index == 0 ? ProbeMapObject(object: 7, shape: attachedShape) : nil
}
private func wrongObjectShape(_ index: UInt64) -> ProbeMapObject? {
  index == 0
    ? ProbeMapObject(
      object: 7, shape: ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 4))
    : nil
}
func pinMapObject(_ object: UInt64) -> UInt64 { return object == 7 ? 17 : 0 }
func releaseMapObject(_ token: UInt64) {}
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
  let unauthorized = attachProbe(
    TarwinCall.probeAttach, &a, false, request(), declaredShape, objectShape, pinMapObject,
    releaseMapObject, verified, published, releaseImage)
  #expect(!unauthorized)
  let unverified = attachProbe(
    TarwinCall.probeAttach, &a, true, request(), declaredShape, objectShape, pinMapObject,
    releaseMapObject, { _, _ in 0 }, published, releaseImage)
  #expect(!unverified)
  let wrongCall = attachProbe(
    TarwinCall.performanceSessionCreate, &a, true, request(), declaredShape, objectShape,
    pinMapObject, releaseMapObject, verified, published, releaseImage)
  #expect(!wrongCall)
  let attachedOnce = attachProbe(
    TarwinCall.probeAttach, &a, true, request(), declaredShape, objectShape, pinMapObject,
    releaseMapObject, verified, published, releaseImage)
  #expect(attachedOnce)
  #expect(a.hook == .audit && a.verifiedCost == 7)
  #expect(a.detach(active, releaseImage, releaseMapObject) == false)
  #expect(a.image == 12)
  #expect(a.detach(published, releaseImage, releaseMapObject) == true)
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
  let wrongHook = attachProbe(
    TarwinCall.probeAttach, &a, true, request(hook: .audit, declared: .entry),
    declaredShape, objectShape, pinMapObject, releaseMapObject, verifier, published, releaseImage)
  #expect(!wrongHook)
  let tooCostly = attachProbe(
    TarwinCall.probeAttach, &a, true, request(cost: ProbeLimit.instructions + 1),
    declaredShape, objectShape, pinMapObject, releaseMapObject, verifier, published, releaseImage)
  #expect(!tooCostly)
  let wrongMap = attachProbe(
    TarwinCall.probeAttach, &a, true, request(), declaredShape, wrongObjectShape, pinMapObject,
    releaseMapObject, verifier, published, releaseImage)
  #expect(!wrongMap)
  #expect(!probeMapsMatch(65, declaredShape, { objectShape($0)?.shape }, 2, 32))
  #expect(!probeMapsMatch(1, declaredShape, { objectShape($0)?.shape }, 2, 31))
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

@Test
func attachmentPinsEveryMapUntilDrainAndRollsBackEveryFailure() {
  let shape = ProbeMapShape(kind: .arrayMap, capacity: 2, elementSize: 8)
  func declared(_ index: UInt64) -> ProbeMapShape? { index < 2 ? shape : nil }
  func objects(_ index: UInt64) -> ProbeMapObject? {
    index < 2 ? ProbeMapObject(object: 30 + index, shape: shape) : nil
  }
  let request = ProbeAttachmentRequest(
    module: 4, hookToken: 5, hook: .audit, declaredHook: .audit,
    worstCaseCost: 7, mapCount: 2, cpus: 1, byteQuota: 32)

  var pins: [UInt64] = []
  var verifyResult: UInt64 = 12
  var publishResult = true
  var imageUnpins = 0
  func reset() {
    pins = []
    verifyResult = 12
    publishResult = true
    imageUnpins = 0
  }
  func attach(
    _ attachment: inout ProbeAttachment, mapObjects: (UInt64) -> ProbeMapObject? = objects,
    pinObjects: [UInt64] = [30, 31]
  ) -> Bool {
    attachment.attach(
      true, request, declared, mapObjects,
      { object in
        guard pinObjects.contains(object) else { return 0 }
        let token = object + 100
        pins.append(token)
        return token
      },
      { token in pins.removeAll { $0 == token } },
      { _, _ in verifyResult },
      { _, _ in publishResult },
      { _ in imageUnpins += 1 })
  }

  var wrongShape = ProbeAttachment()
  reset()
  let wrongShapeAttached = attach(
    &wrongShape,
    mapObjects: { index in
      index == 0
        ? ProbeMapObject(object: 30, shape: shape)
        : index == 1
          ? ProbeMapObject(
            object: 31, shape: ProbeMapShape(kind: .arrayMap, capacity: 2, elementSize: 4))
          : nil
    })
  #expect(!wrongShapeAttached)
  #expect(pins.isEmpty && imageUnpins == 0)

  var pinFailure = ProbeAttachment()
  reset()
  let pinFailureAttached = attach(&pinFailure, pinObjects: [30])
  #expect(!pinFailureAttached)
  #expect(pins.isEmpty && imageUnpins == 0)

  var verifyFailure = ProbeAttachment()
  reset()
  verifyResult = 0
  let verifyFailureAttached = attach(&verifyFailure)
  #expect(!verifyFailureAttached)
  #expect(pins.isEmpty && imageUnpins == 0)

  var publishFailure = ProbeAttachment()
  reset()
  publishResult = false
  let publishFailureAttached = attach(&publishFailure)
  #expect(!publishFailureAttached)
  #expect(pins.isEmpty && imageUnpins == 1)

  var attached = ProbeAttachment()
  reset()
  let attachSucceeded = attach(&attached)
  #expect(attachSucceeded)
  #expect(pins == [130, 131] && attached.mapPinCount == 2)
  #expect(attached.pinnedMap(0) == 130 && attached.pinnedMap(1) == 131)
  let drainFailed = attached.detach(active, releaseImage, releaseMapObject)
  #expect(!drainFailed)
  #expect(pins == [130, 131])
  let drained = attached.detach(
    published, releaseImage,
    { token in pins.removeAll { $0 == token } })
  #expect(drained)
  #expect(pins.isEmpty && attached.mapPinCount == 0 && attached.pinnedMap(0) == 0)
}

@Test
func duplicateMapObjectsCannotAliasTwoLogicalAttachments() {
  let shape = ProbeMapShape(kind: .arrayMap, capacity: 1, elementSize: 1)
  func declared(_ index: UInt64) -> ProbeMapShape? { index < 2 ? shape : nil }
  func duplicate(_ index: UInt64) -> ProbeMapObject? {
    index < 2 ? ProbeMapObject(object: 44, shape: shape) : nil
  }
  let request = ProbeAttachmentRequest(
    module: 4, hookToken: 5, hook: .audit, declaredHook: .audit,
    worstCaseCost: 7, mapCount: 2, cpus: 1, byteQuota: 2)
  var attachment = ProbeAttachment()
  var pins = 0
  let attached = attachment.attach(
    true, request, declared, duplicate,
    { _ in
      pins += 1
      return 1
    },
    { _ in pins -= 1 }, verified, published, releaseImage)
  #expect(!attached)
  #expect(pins == 0 && attachment.image == 0 && attachment.mapPinCount == 0)
}
