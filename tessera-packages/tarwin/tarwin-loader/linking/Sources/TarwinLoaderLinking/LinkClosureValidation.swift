import TarwinLoader

private func closureValidationExtent(_ base: UnsafeRawPointer?, _ bytes: Int) -> Range<UInt>? {
  guard bytes >= 0 else { return nil }
  if bytes == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(bytes) <= UInt.max - start else { return nil }
  return start..<(start + UInt(bytes))
}

private func closureTypedExtent<T>(_ buffer: UnsafeBufferPointer<T>) -> Range<UInt>? {
  guard buffer.count <= Int.max / MemoryLayout<T>.stride else { return nil }
  return closureValidationExtent(
    UnsafeRawPointer(buffer.baseAddress), buffer.count * MemoryLayout<T>.stride)
}

private func closureMutableTypedExtent<T>(_ buffer: UnsafeMutableBufferPointer<T>) -> Range<UInt>? {
  closureTypedExtent(UnsafeBufferPointer(buffer))
}

private func closureRawExtent(_ buffer: UnsafeRawBufferPointer) -> Range<UInt>? {
  closureValidationExtent(buffer.baseAddress, buffer.count)
}

private func closureSeparate(_ left: Range<UInt>?, _ right: Range<UInt>?) -> Bool {
  guard let left, let right else { return false }
  return !left.overlaps(right)
}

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

  // Validation writes one image at a time before dependency planning writes
  // its graph outputs. Prove the whole storage contract before either phase:
  // an overlapping scratch or output must never be able to rewrite an input
  // file, a module name, a previously validated image or a graph result.
  // `planModuleDependencyOrder` reproves the graph-specific part when it runs;
  // this closure-level proof adds the inputs and validation-only storage it
  // cannot see.
  guard let inputsExtent = closureTypedExtent(inputs),
    let validatedExtent = closureMutableTypedExtent(validated),
    let edgesExtent = closureMutableTypedExtent(edgeStorage),
    let nodesExtent = closureMutableTypedExtent(nodeStorage),
    let orderExtent = closureMutableTypedExtent(order),
    let indegreeExtent = closureMutableTypedExtent(indegree),
    let queueExtent = closureMutableTypedExtent(queue),
    let startsExtent = closureMutableTypedExtent(edgeStarts),
    let writeExtent = closureMutableTypedExtent(writeScratch),
    let moduleImagesExtent = closureMutableTypedExtent(moduleImages)
  else { return .invalid }

  func apartFromOutputs(_ extent: Range<UInt>?) -> Bool {
    closureSeparate(extent, validatedExtent) && closureSeparate(extent, edgesExtent)
      && closureSeparate(extent, nodesExtent) && closureSeparate(extent, orderExtent)
      && closureSeparate(extent, indegreeExtent) && closureSeparate(extent, queueExtent)
      && closureSeparate(extent, startsExtent) && closureSeparate(extent, writeExtent)
      && closureSeparate(extent, moduleImagesExtent)
  }
  guard apartFromOutputs(inputsExtent),
    closureSeparate(validatedExtent, edgesExtent), closureSeparate(validatedExtent, nodesExtent),
    closureSeparate(validatedExtent, orderExtent), closureSeparate(validatedExtent, indegreeExtent),
    closureSeparate(validatedExtent, queueExtent), closureSeparate(validatedExtent, startsExtent),
    closureSeparate(validatedExtent, writeExtent), closureSeparate(validatedExtent, moduleImagesExtent),
    closureSeparate(edgesExtent, writeExtent), closureSeparate(nodesExtent, writeExtent),
    closureSeparate(orderExtent, writeExtent), closureSeparate(indegreeExtent, writeExtent),
    closureSeparate(queueExtent, writeExtent), closureSeparate(startsExtent, writeExtent),
    closureSeparate(moduleImagesExtent, writeExtent)
  else { return .invalid }

  for index in 0..<count {
    guard apartFromOutputs(closureRawExtent(inputs[index].file)),
      apartFromOutputs(closureRawExtent(inputs[index].name))
    else { return .invalid }
  }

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
