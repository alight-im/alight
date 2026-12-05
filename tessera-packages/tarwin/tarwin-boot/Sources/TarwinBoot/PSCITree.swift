import KCore

/// The exact reason a flattened device tree cannot publish EL2-usable PSCI.
/// Every refusal is terminal firmware evidence for the aarch64 startup
/// transport: the kernel enters at EL2, so only the SMC conduit into EL3 is
/// a doorbell it can ring, and a tree that names anything else — or names
/// it ambiguously — is never a guess to retry. The whole blob is parsed
/// before anything is accepted, so structural malformation anywhere in the
/// tree is exactly that evidence rather than a partial reading.
public enum AArch64PSCITreeFailure: Error, Equatable {
  /// The flattened structure itself is malformed: bad tokens, truncation
  /// or a blob the tree cursor cannot consume to its end.
  case malformedTreeStructure
  /// No `/psci` node exists anywhere in the tree.
  case absentPSCINode
  /// More than one `/psci` node exists. Either one could be the mechanism
  /// firmware means, so the mechanism is ambiguous rather than doubled.
  case duplicatedPSCINode
  /// The compatible property exists twice on the one node.
  case duplicatedCompatibleProperty
  /// The compatible property is not a well-formed string list.
  case malformedCompatibleProperty
  /// A well-formed compatible list names neither `arm,psci-1.0` nor
  /// `arm,psci-0.2`. Only the standardized 0.2+ function identifiers are
  /// usable, so an older or unknown interface is absent-mechanism evidence.
  case unsupportedCompatibleProperty
  /// The node carries no compatible property at all.
  case absentCompatibleProperty
  /// The method property exists twice on the one node.
  case duplicatedMethodProperty
  /// The method property is not one well-formed NUL-terminated string.
  case malformedMethodProperty
  /// A well-formed method names a conduit other than `smc`. The kernel
  /// enters at EL2: an `hvc` conduit reaches only the hypervisor the
  /// kernel itself is, so the machine's PSCI is not usable here.
  case nonSMCConduit
  /// The node carries no method property at all.
  case absentMethodProperty
  /// The status property exists twice on the one node.
  case duplicatedStatusProperty
  /// The status property is not one well-formed NUL-terminated string.
  case malformedStatusProperty
  /// A well-formed status other than `okay` means firmware deliberately
  /// disabled the mechanism; absence of the property means okay, so only
  /// an explicit disabled or failed state is this evidence.
  case psciNodeNotOkay
}

/// Scan the flattened device tree's `/psci` description as EL2-usable
/// PSCI evidence, returning the exact consumed tree byte count of the
/// one-pass parse so memory-ownership binding never has to re-read mutable
/// tree memory to learn how long the blob was. This is the checked form
/// the early-boot composition uses before ownership binding.
@_semantics("tarwin.context.any")
func scanTreePSCI<S: ByteSource>(_ tree: S) -> Result<UInt64, AArch64PSCITreeFailure> {
  var c = openTree(tree)
  var node = false, found = false, compatible = false, smc = false
  var compatibleSeen = false, methodSeen = false, statusSeen = false
  while !c.ended {
    let x = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformedTreeStructure) }
    func name(_ key: StaticString) -> Bool {
      matches(tree, at: x.nameAt, length: x.nameLength, key)
    }
    if x.token == 1 && c.depth == 2 {
      node = name("psci")
      if node {
        guard !found else { return .failure(.duplicatedPSCINode) }
        found = true
      }
    }
    if x.token == 2 && c.depth == 1 { node = false }
    guard node, c.depth == 2, x.token == 3 else { continue }
    if name("compatible") {
      guard !compatibleSeen else { return .failure(.duplicatedCompatibleProperty) }
      compatibleSeen = true
      let limit = x.valueAt + x.valueLength
      var pos = x.valueAt
      while pos < limit {
        let end = nul(tree, p: pos, limit: limit)
        guard pos < end, end < limit else { return .failure(.malformedCompatibleProperty) }
        if matches(tree, at: pos, length: end - pos, "arm,psci-1.0")
          || matches(tree, at: pos, length: end - pos, "arm,psci-0.2") { compatible = true }
        pos = end + 1
      }
    } else if name("method") {
      guard !methodSeen else { return .failure(.duplicatedMethodProperty) }
      methodSeen = true
      guard x.valueLength > 0,
        nul(tree, p: x.valueAt, limit: x.valueAt + x.valueLength) == x.valueAt + x.valueLength - 1
      else { return .failure(.malformedMethodProperty) }
      if matches(tree, at: x.valueAt, length: x.valueLength, "smc", cstring: true) {
        smc = true
      }
    } else if name("status") {
      guard !statusSeen else { return .failure(.duplicatedStatusProperty) }
      statusSeen = true
      guard x.valueLength > 0,
        nul(tree, p: x.valueAt, limit: x.valueAt + x.valueLength) == x.valueAt + x.valueLength - 1
      else { return .failure(.malformedStatusProperty) }
      guard matches(tree, at: x.valueAt, length: x.valueLength, "okay", cstring: true)
      else { return .failure(.psciNodeNotOkay) }
    }
  }
  guard found else { return .failure(.absentPSCINode) }
  guard compatibleSeen else { return .failure(.absentCompatibleProperty) }
  guard compatible else { return .failure(.unsupportedCompatibleProperty) }
  guard methodSeen else { return .failure(.absentMethodProperty) }
  guard smc else { return .failure(.nonSMCConduit) }
  return .success(c.total)
}

/// Admit the flattened device tree's `/psci` description as EL2-usable
/// PSCI evidence: exactly one node, the standardized 0.2+ compatible
/// interface, the SMC conduit and no explicit disabled status.
/// `tree` is immutable pinned memory indexed by blob offset. Validation
/// is total and writes nothing: success is the artifact itself, because
/// the conduit and version floor the transaction relies on are fixed
/// properties of the interface rather than values the tree carries.
@_semantics("tarwin.context.any")
public func admitTreePSCI<S: ByteSource>(_ tree: S) -> Result<Void, AArch64PSCITreeFailure> {
  switch scanTreePSCI(tree) {
  case .success: return .success(())
  case .failure(let failure): return .failure(failure)
  }
}

/// A firmware tree for an EL2 PSCI caller must describe the SMC conduit.
/// Only the standardized 0.2+ function IDs are usable; PSCI_VERSION must
/// still meet the architecture floor before starting a CPU. Ignore nested
/// nodes, parse the entire blob before accepting anything.
///
/// This is the evidence-collapsing form for callers already on the terminal
/// bad-boot path; composition code uses `admitTreePSCI` so malformed,
/// absent, ambiguous and wrong-conduit firmware remain distinct evidence.
public func treeSupportsEL2PSCI<S: ByteSource>(_ tree: S) -> Bool {
  guard case .success = admitTreePSCI(tree) else { return false }
  return true
}
