import KCore
import TarwinBoot

/// Evaluate the `opp-supported-hw` subgroup rule for immutable bitfield
/// cells at `offset` in `tree`.
///
/// `masks` has one bitmask per hierarchy level. The property is a sequence
/// of same-length subgroups; a subgroup matches when its bitwise AND with
/// the machine mask is nonzero at every level, and the point matches when
/// any subgroup does. The binding gives a subgroup at most four hierarchy
/// levels and the property at most 32 subgroups. Nil means the platform
/// supplied no positive hierarchy depth, more than four levels, too few
/// masks, a depth that does not divide the cell count or a grouping with too
/// many subgroups. The helper is module-internal because the
/// platform-defined hierarchy depth is meaningful only as input to the two
/// operating-point evidence types.
func operatingPointSupportsHardware<Tree: ByteSource>(
  _ tree: Tree, offset: UInt64, cellCount: UInt32,
  masks: UnsafeBufferPointer<UInt32>, levels: Int
) -> Bool? {
  guard levels > 0, levels <= 4, masks.count >= levels, Int(cellCount) % levels == 0,
    Int(cellCount) / levels <= 32
  else { return nil }
  var subgroup = 0
  let subgroupCount = Int(cellCount) / levels
  while subgroup < subgroupCount {
    var level = 0
    var matches = true
    while level < levels {
      let cellIndex = UInt32(subgroup * levels + level)
      let cell = treeCell(tree, at: offset + UInt64(cellIndex) * 4)
      guard cell & masks[level] != 0 else {
        matches = false
        break
      }
      level += 1
    }
    if matches { return true }
    subgroup += 1
  }
  return false
}
