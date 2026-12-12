import TarwinCallKernel
import TarwinObject

/// Construction of the exact preinstalled-handle evidence tessera.init binds
/// before its bootstrap channel is installed.
///
/// `KernelResourceSpace.createAndInstallBootSet` returns the ten child-local
/// handle names while the boot composition already owns the fixed resource
/// object slots in resource-kind order. Those two arrays are separate outputs
/// of the resource edge; this boundary joins them without trusting either
/// one. Every object must be a live Resource with the exact boot maximum
/// rights, every name and koid nonzero, and object identities unique. The
/// evidence written here is still only a claim: bootstrap installation and
/// first-frame validation prove every name against the live handle table
/// before publication or start.
public enum KernelEarlyBootResourceEvidence {
  /// Write the ten entries of init's preinstalled evidence. `objects` is the
  /// fixed boot-resource population in resource-kind ordinal order, `names`
  /// the output handles of the successful resource handoff in the same order,
  /// `directory` the sealed singleton registry that proves the object at each
  /// ordinal really is that Resource authority, and `output` exactly ten
  /// slots. False leaves `output` untouched.
  // Invariant: `objects` is pinned initialized boot-resource storage. It and
  // the directory are read only; object ownership stays with the resource
  // creation/handoff edge.
  @_semantics("tarwin.context.any")
  public static func write(
    objects: UnsafeBufferPointer<ObjectHeader>, names: UnsafeBufferPointer<UInt64>,
    directory: borrowing ResourceDirectory,
    into output: UnsafeMutableBufferPointer<KernelEarlyBootHandleEvidence>
  ) -> Bool {
    let count = TarwinResourceKind.kindCount
    guard objects.count == count, names.count == count, output.count == count,
      directory.isSealed
    else { return false }
    let base = unsafe objects.baseAddress!
    for index in 0..<count {
      let object = unsafe base.advanced(by: index)
      let name = unsafe names[index]
      guard name != 0, unsafe object.pointee.koid != 0,
        unsafe object.pointee.kind == TarwinKind.resource,
        unsafe object.pointee.maximumRights == ResourceDirectory.maximumRights,
        unsafe object.pointee.released == false,
        let kind = TarwinResourceKind(rawValue: UInt32(index)),
        directory.registers(koid: unsafe object.pointee.koid, kind: kind)
      else { return false }
      for earlier in 0..<index {
        let before = unsafe base.advanced(by: earlier)
        if unsafe before.pointee.koid == object.pointee.koid { return false }
      }
    }
    for index in 0..<count {
      let object = unsafe base.advanced(by: index)
      unsafe output[index] = KernelEarlyBootHandleEvidence(
        name: unsafe names[index], koid: unsafe object.pointee.koid, kind: TarwinKind.resource,
        rights: ResourceDirectory.maximumRights)
    }
    return true
  }
}

extension KernelEarlyBootProcessDirectory {
  /// Bind tessera.init with the exact preinstalled boot-resource population.
  /// `evidence` is caller storage of exactly ten slots used only as this
  /// call's scratch; a malformed population or process binding publishes no
  /// directory entry. The handoff names and fixed object slots must both be
  /// in resource-kind ordinal order. Ordinary early services still use the
  /// empty-evidence `bind`.
  // Invariant: `objects` and `evidence` are pinned for this call; the copied
  // evidence stored in the directory is independent of the scratch afterwards.
  @_semantics("tarwin.context.any")
  public mutating func bindInit(
    process: UInt64, state: UnsafeMutablePointer<ProcessCallState>,
    objects: UnsafeBufferPointer<ObjectHeader>, names: UnsafeBufferPointer<UInt64>,
    directory: borrowing ResourceDirectory,
    evidence scratch: UnsafeMutableBufferPointer<KernelEarlyBootHandleEvidence>
  ) -> Bool {
    guard unsafe KernelEarlyBootResourceEvidence.write(
      objects: objects, names: names, directory: directory, into: scratch)
    else { return false }
    return unsafe bind(
      process: process, state: state,
      preinstalled: UnsafeBufferPointer(start: scratch.baseAddress, count: scratch.count))
  }
}
