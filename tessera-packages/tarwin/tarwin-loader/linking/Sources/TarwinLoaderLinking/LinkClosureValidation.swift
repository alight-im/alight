import TarwinLoader

/// One admitted image of a closure to validate as a unit: the section 7.2
/// steps 1 and 2 output, the immutable file it was admitted from, the
/// machine and the reservation size its placement will occupy, and the
/// pinned module name bytes other images import it by.
public struct LinkClosureInput {
  public let image: InspectedImage
  public let file: UnsafeRawBufferPointer
  public let machine: UInt16
  public let reservationBytes: UInt64
  public let name: UnsafeRawBufferPointer
  public let alreadyLoaded: Bool

  public init(
    image: InspectedImage, file: UnsafeRawBufferPointer, machine: UInt16,
    reservationBytes: UInt64, name: UnsafeRawBufferPointer, alreadyLoaded: Bool = false
  ) {
    self.image = image
    self.file = file
    self.machine = machine
    self.reservationBytes = reservationBytes
    self.name = name
    self.alreadyLoaded = alreadyLoaded
  }
}

public enum LinkClosureValidation: Equatable {
  /// Every image validated and the closure has an eager order: `order` holds
  /// every image exactly once, dependency before dependent. `validated` is
  /// parallel to the input images.
  case planned(edgeCount: Int)
  /// Input storage, an image's bytes or records, the module table or the
  /// scratch is malformed, too small or not disjoint.
  case invalid
  /// The image at this index failed whole-image linkage validation.
  case invalidImage(UInt32)
  /// An import names no image in the dependency closure.
  case missingModule(image: UInt32)
  /// Edge storage ended before the imports of the closure were all recorded.
  case edgeStorageFull
  /// No order exists because the graph has a dependency cycle.
  case cyclic
}

/// Validate every image of a dependency closure and prove its eager load
/// order, as one operation with one scratch.
///
/// This is the whole-closure half of section 7.2 step 3's linkage validation:
/// no image of the closure is written before every image's complete write
/// set is proved inside its reservation, disjoint and file-backed writable
/// data, and the closure's dependency order — the order eager binding needs —
/// is proved to exist. `inputs` are in strictly ascending module name order
/// with at most one empty-named root first, exactly as
/// `planModuleDependencyOrder` requires. `writeScratch` is reused across the
/// images and needs the largest single image's entry count, never their sum:
/// validation cost stays linear in the closure, not quadratic in storage.
///
/// `moduleImages` is write-only planning input storage: it is fully
/// overwritten before being read and need not be initialized.
///
/// On `.planned`, `validated` is parallel to `inputs` and the other outputs
/// are as in `planModuleDependencyOrder`; on every other result the contents
/// of all output storage are unspecified.
public func validateLinkClosure(
  inputs: UnsafeBufferPointer<LinkClosureInput>,
  validated: UnsafeMutableBufferPointer<LinkValidatedImage?>,
  edgeStorage: UnsafeMutableBufferPointer<LoaderDependencyEdge>,
  nodeStorage: UnsafeMutableBufferPointer<LoaderDependencyNode>,
  order: UnsafeMutableBufferPointer<LoaderImageLoadStep>,
  indegree: UnsafeMutableBufferPointer<UInt32>,
  queue: UnsafeMutableBufferPointer<UInt32>,
  edgeStarts: UnsafeMutableBufferPointer<UInt32>,
  writeScratch: UnsafeMutableBufferPointer<LoaderWriteDestination>,
  moduleImages: UnsafeMutableBufferPointer<LinkModuleImage>
) -> LinkClosureValidation {
  let count = inputs.count
  guard count > 0, validated.count == count, moduleImages.count == count
  else { return .invalid }

  for index in 0..<count {
    let input = inputs[index]
    guard
      let image = validateLinkImage(
        input.image, file: input.file, machine: input.machine,
        reservationBytes: input.reservationBytes, writeScratch: writeScratch)
    else { return .invalidImage(UInt32(index)) }
    validated[index] = image
    moduleImages[index] = image.moduleImage(
      named: input.name, alreadyLoaded: input.alreadyLoaded)
  }

  let images = UnsafeBufferPointer(
    start: UnsafePointer(moduleImages.baseAddress), count: count)
  switch planModuleDependencyOrder(
    images: images, edgeStorage: edgeStorage, nodeStorage: nodeStorage,
    order: order, indegree: indegree, queue: queue, edgeStarts: edgeStarts)
  {
  case .planned(let edgeCount): return .planned(edgeCount: edgeCount)
  case .invalid: return .invalid
  case .missingModule(let image): return .missingModule(image: image)
  case .edgeStorageFull: return .edgeStorageFull
  case .cyclic: return .cyclic
  }
}
