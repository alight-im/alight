import KCore
import TarwinBoot
import TarwinMM

// Firmware memory-node discovery for the memory manager (Tarwin sections
// 5.2 and 32). The machine states up to 64 nodes in a flattened device
// tree (`numa-node-id` properties and `/distance-map`) or in ACPI SRAT and
// SLIT tables. These parsers turn exactly one of those statements into the
// validated topology `MemoryObjectSpace` placement consumes. They copy no
// firmware bytes, allocate nothing and write only the caller-owned tables
// whose lifetime the topology then borrows.
//
// The logical processor order is evidence the caller already proved when it
// inventoried processors: device-tree statements match `hardwareID`, ACPI
// processor affinity matches either `hardwareID` or `acpiUID` according to
// the affinity record's wire form. A node statement that does not cover
// exactly that enabled-processor inventory is refused whole, because first
// touch by a partial processor model would silently manufacture remote or
// local memory.

/// Exact failure evidence of firmware memory-node discovery. The parsers do
/// not distinguish absence from corruption by returning nil alone: absence is
/// a successful empty optional where the input can represent it exactly (a
/// device tree, or the complete ACPI root-chain admission below); malformed
/// node evidence is one of these terminal cases.
public enum MemoryNodeFirmwareFailure: Error, Equatable {
  case malformedTree
  case malformedACPI
  case malformedCPUAffinity
  case unknownCPUAffinity
  case duplicateCPUAffinity
  case missingCPUAffinity
  case malformedMemoryAffinity
  case missingMemoryAffinity
  case duplicateDistanceMatrix
  case malformedDistanceMatrix
  case missingDistanceMatrix
  case scratchTooSmall
  case invalidTopology
}

@_semantics("tarwin.context.any")
private func firmwareTreeName<S: ByteSource>(
  _ tree: S, at: UInt64, length: UInt64, _ name: StaticString, cstring: Bool = false
) -> Bool {
  let count = name.utf8CodeUnitCount
  guard length == UInt64(count + (cstring ? 1 : 0)) else { return false }
  for index in 0..<count {
    let expected = unsafe name.utf8Start[index]
    if tree.byteAt(at + UInt64(index)) != expected { return false }
  }
  return !cstring || tree.byteAt(at + UInt64(count)) == 0
}

@_semantics("tarwin.context.any")
private func firmwareTreeCPUName<S: ByteSource>(
  _ tree: S, at: UInt64, length: UInt64
) -> Bool {
  // As in processor discovery: a CPU node is `cpu@...`, never the bare or
  // unrelated use of the letters. The first four bytes are `cpu@`.
  length > 4 && big(tree, at: at, bytes: 4) == 0x6370_7540
}

@_semantics("tarwin.context.any")
private func firmwareTreeStatusEnabled<S: ByteSource>(
  _ tree: S, at: UInt64, length: UInt64
) -> Bool? {
  // As in processor inventory: a status string is one NUL-terminated string;
  // bytes after an interior NUL are malformed rather than ignored.
  guard length >= 2 else { return nil }
  var firstNul = length
  for index in 0..<length where tree.byteAt(at + index) == 0 {
    firstNul = index
    break
  }
  guard firstNul == length - 1 else { return nil }
  if firmwareTreeName(tree, at: at, length: length, "okay", cstring: true) { return true }
  if firmwareTreeName(tree, at: at, length: length, "disabled", cstring: true)
    || firmwareTreeName(tree, at: at, length: length, "reserved", cstring: true)
    || firmwareTreeName(tree, at: at, length: length, "fail", cstring: true)
    || (length >= 7 && big(tree, at: at, bytes: 5) == 0x66_6169_6c2d)
  {
    return false
  }
  return nil
}

@_semantics("tarwin.context.any")
private func firmwareLogicalCPUByHardwareID(
  _ logicalCPUs: UnsafeBufferPointer<FirmwareProcessor>, _ hardwareID: UInt64
) -> Int? {
  for index in logicalCPUs.indices where unsafe logicalCPUs[index].hardwareID == hardwareID {
    return index
  }
  return nil
}

@_semantics("tarwin.context.any")
private func firmwareLogicalCPUByACPIUID(
  _ logicalCPUs: UnsafeBufferPointer<FirmwareProcessor>, _ uid: UInt32
) -> Int? {
  for index in logicalCPUs.indices where unsafe logicalCPUs[index].acpiUID == uid {
    return index
  }
  return nil
}

@_semantics("tarwin.context.any")
private func firmwareTopologyScratchValid(
  logicalCPUs: UnsafeBufferPointer<FirmwareProcessor>,
  cpuNode: UnsafeMutableBufferPointer<UInt8>,
  distances: UnsafeMutableBufferPointer<UInt8>,
  rankings: UnsafeMutableBufferPointer<UInt8>,
  nodeCPUs: UnsafeMutableBufferPointer<UInt16>,
  nodeCPUStart: UnsafeMutableBufferPointer<UInt16>
) -> Bool {
  let cpuCount = logicalCPUs.count
  let maximumNodes = MemoryNodeTopology.maximumNodeCount
  return cpuCount >= 1 && cpuCount <= FirmwareProcessor.maximumCount
    && cpuNode.count == cpuCount && nodeCPUs.count == cpuCount
    && distances.count >= maximumNodes * maximumNodes
    && rankings.count >= maximumNodes * maximumNodes
    && nodeCPUStart.count >= maximumNodes + 1
}

// Invariant: `ranges` is initialized caller storage of at least `count`
// entries and remains valid for the duration of this boot-time ordering pass.
@_semantics("tarwin.context.any")
@unsafe private func firmwareSortRanges(_ ranges: UnsafeMutableBufferPointer<MemoryNodeRange>, count: Int) {
  guard count > 1 else { return }
  for index in 1..<count {
    let value = unsafe ranges[index]
    var position = index
    while position > 0 {
      let standing = unsafe ranges[position - 1]
      guard standing.base > value.base else { break }
      unsafe ranges[position] = standing
      position -= 1
    }
    unsafe ranges[position] = value
  }
}

// Invariant: every output buffer is initialized caller storage of at least
// the prefix length named here, kept alive and reached through nothing else
// for as long as any copy of the returned topology is used.
@_semantics("tarwin.context.any")
@unsafe private func firmwareMakeTopology(
  nodeCount: Int,
  cpuCount: Int,
  cpuNode: UnsafeMutableBufferPointer<UInt8>,
  distances: UnsafeMutableBufferPointer<UInt8>,
  ranges: UnsafeMutableBufferPointer<MemoryNodeRange>,
  rangeCount: Int,
  rankings: UnsafeMutableBufferPointer<UInt8>,
  nodeCPUs: UnsafeMutableBufferPointer<UInt16>,
  nodeCPUStart: UnsafeMutableBufferPointer<UInt16>
) -> MemoryNodeTopology? {
  let matrixCount = nodeCount * nodeCount
  let cpuNodes = unsafe UnsafeMutableBufferPointer(rebasing: cpuNode[..<cpuCount])
  let matrix = unsafe UnsafeMutableBufferPointer(rebasing: distances[..<matrixCount])
  let rangeTable = unsafe UnsafeMutableBufferPointer(rebasing: ranges[..<rangeCount])
  let rankingTable = unsafe UnsafeMutableBufferPointer(rebasing: rankings[..<matrixCount])
  let grouped = unsafe UnsafeMutableBufferPointer(rebasing: nodeCPUs[..<cpuCount])
  let starts = unsafe UnsafeMutableBufferPointer(rebasing: nodeCPUStart[..<(nodeCount + 1)])
  return unsafe MemoryNodeTopology(
    nodeCount: nodeCount, cpuCount: cpuCount,
    cpuNode: cpuNodes, distances: matrix, ranges: rangeTable,
    rankings: rankingTable, nodeCPUs: grouped, nodeCPUStart: starts)
}

/// Admit the memory-node statement of one complete flattened device tree.
/// `.success(nil)` is exact negative evidence: no CPU or memory node carries
/// `numa-node-id` and no `/distance-map` exists. Once any part of the
/// statement is present it is total: every enabled processor of the caller's
/// inventory has a node, every enabled memory bank has one, exactly one
/// distance map exists and its matrix is complete. Firmware deviations fail
/// the whole topology rather than narrowing it.
///
/// The output tables are maximum-size caller scratch: `distances` and
/// `rankings` have at least 64² entries and `nodeCPUStart` at least 65. Only
/// the prefix the returned topology names is meaningful, and it must remain
/// pinned for the topology's life exactly as when calling
/// `MemoryNodeTopology` directly. `ranges` bounds the memory-range inventory.
// Invariant: the mutable output tables are initialized caller storage,
// pinned and reached through nothing else for as long as any copy of a
// topology returned here is used; `logicalCPUs` is the already admitted
// enabled-processor inventory in logical CPU order.
@_semantics("tarwin.context.any")
@unsafe public func admitDeviceTreeMemoryNodeTopology<S: ByteSource>(
  deviceTree tree: S,
  logicalCPUs: UnsafeBufferPointer<FirmwareProcessor>,
  cpuNode: UnsafeMutableBufferPointer<UInt8>,
  distances: UnsafeMutableBufferPointer<UInt8>,
  ranges: UnsafeMutableBufferPointer<MemoryNodeRange>,
  rankings: UnsafeMutableBufferPointer<UInt8>,
  nodeCPUs: UnsafeMutableBufferPointer<UInt16>,
  nodeCPUStart: UnsafeMutableBufferPointer<UInt16>
) -> Result<MemoryNodeTopology?, MemoryNodeFirmwareFailure> {
  guard unsafe firmwareTopologyScratchValid(
    logicalCPUs: logicalCPUs, cpuNode: cpuNode, distances: distances,
    rankings: rankings, nodeCPUs: nodeCPUs, nodeCPUStart: nodeCPUStart)
  else { return .failure(.scratchTooSmall) }

  let cpuCount = logicalCPUs.count
  for index in 0..<cpuCount { unsafe cpuNode[index] = UInt8.max }
  for index in 0..<(MemoryNodeTopology.maximumNodeCount * MemoryNodeTopology.maximumNodeCount) {
    unsafe distances[index] = 0
  }

  var cursor = openTree(tree)
  guard !cursor.failed else { return .failure(.malformedTree) }

  var rootAddressCells: UInt64 = 2
  var rootSizeCells: UInt64 = 1
  var rootCellFields: UInt8 = 0

  var cpusParent = false
  var cpusSeen = false
  var cpusAddressCells: UInt64 = 0
  var cpusSizeCells = false
  var cpusCellFields: UInt8 = 0
  var cpusStatusSeen = false

  var cpuOpen = false
  var cpuID: UInt64?
  var cpuDeviceType = false
  var cpuStatusSeen = false
  var cpuEnabled = true
  var cpuNodeSeen = false
  var cpuNodeID: UInt32?

  var nodeCandidate = false
  var memoryDeviceType = false
  var memoryEnabled = true
  var memoryRegAt: UInt64 = 0
  var memoryRegLength: UInt64 = 0
  var memoryRegSeen = false
  var memoryNodeSeen = false
  var memoryNodeID: UInt32?
  var memoryFields: UInt8 = 0

  var distanceOpen = false
  var distanceSeen = false
  var distanceCompatibleSeen = false
  var distanceCompatible = false
  var distanceMatrixSeen = false
  var maximumNodeIndex = -1

  var sawNodeStatement = false
  var missingCPUStatements = 0
  var missingMemoryStatements = 0
  var rangeCount = 0

  while !cursor.ended {
    let item = nextItem(tree, c: &cursor)
    guard !cursor.failed else { return .failure(.malformedTree) }

    if item.token == 1 {
      if cursor.depth == 2 {
        cpusParent = firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "cpus")
        if cpusParent {
          guard !cpusSeen else { return .failure(.malformedCPUAffinity) }
          cpusSeen = true
          cpusAddressCells = 0
          cpusSizeCells = false
          cpusCellFields = 0
          cpusStatusSeen = false
        }
        nodeCandidate = !cpusParent
        memoryDeviceType = false
        memoryEnabled = true
        memoryRegAt = 0
        memoryRegLength = 0
        memoryRegSeen = false
        memoryNodeSeen = false
        memoryNodeID = nil
        memoryFields = 0
        distanceOpen = firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "distance-map")
        if distanceOpen {
          guard !distanceSeen else { return .failure(.duplicateDistanceMatrix) }
          distanceSeen = true
          sawNodeStatement = true
          distanceCompatibleSeen = false
          distanceCompatible = false
          distanceMatrixSeen = false
        }
      } else if cursor.depth == 3 && cpusParent {
        cpuOpen = firmwareTreeCPUName(tree, at: item.nameAt, length: item.nameLength)
        cpuID = nil
        cpuDeviceType = false
        cpuStatusSeen = false
        cpuEnabled = true
        cpuNodeSeen = false
        cpuNodeID = nil
      }
    }

    if item.token == 3 {
      if cursor.depth == 1 {
        if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "#address-cells") {
          guard rootCellFields & 1 == 0, item.valueLength == 4 else {
            return .failure(.malformedTree)
          }
          rootAddressCells = big(tree, at: item.valueAt, bytes: 4)
          guard rootAddressCells == 1 || rootAddressCells == 2 else {
            return .failure(.malformedTree)
          }
          rootCellFields |= 1
        } else if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "#size-cells") {
          guard rootCellFields & 2 == 0, item.valueLength == 4 else {
            return .failure(.malformedTree)
          }
          rootSizeCells = big(tree, at: item.valueAt, bytes: 4)
          guard rootSizeCells == 1 || rootSizeCells == 2 else {
            return .failure(.malformedTree)
          }
          rootCellFields |= 2
        }
      } else if cursor.depth == 2 && cpusParent {
        if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "#address-cells") {
          guard cpusCellFields & 1 == 0, item.valueLength == 4 else {
            return .failure(.malformedCPUAffinity)
          }
          cpusAddressCells = big(tree, at: item.valueAt, bytes: 4)
          guard cpusAddressCells == 1 || cpusAddressCells == 2 else {
            return .failure(.malformedCPUAffinity)
          }
          cpusCellFields |= 1
        } else if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "#size-cells") {
          guard cpusCellFields & 2 == 0, item.valueLength == 4,
            big(tree, at: item.valueAt, bytes: 4) == 0
          else { return .failure(.malformedCPUAffinity) }
          cpusSizeCells = true
          cpusCellFields |= 2
        } else if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "status") {
          guard !cpusStatusSeen,
            firmwareTreeName(tree, at: item.valueAt, length: item.valueLength, "okay", cstring: true)
          else { return .failure(.malformedCPUAffinity) }
          cpusStatusSeen = true
        }
      } else if cursor.depth == 3 && cpusParent && cpuOpen {
        if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "reg") {
          guard cpuID == nil, cpusAddressCells != 0,
            item.valueLength == cpusAddressCells * 4
          else { return .failure(.malformedCPUAffinity) }
          cpuID = big(tree, at: item.valueAt, bytes: item.valueLength)
        } else if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "device_type") {
          guard !cpuDeviceType,
            firmwareTreeName(tree, at: item.valueAt, length: item.valueLength, "cpu", cstring: true)
          else { return .failure(.malformedCPUAffinity) }
          cpuDeviceType = true
        } else if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "status") {
          guard !cpuStatusSeen,
            let enabled = firmwareTreeStatusEnabled(tree, at: item.valueAt, length: item.valueLength)
          else { return .failure(.malformedCPUAffinity) }
          cpuStatusSeen = true
          cpuEnabled = enabled
        } else if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "numa-node-id") {
          guard !cpuNodeSeen, item.valueLength == 4 else {
            return .failure(.malformedCPUAffinity)
          }
          cpuNodeSeen = true
          cpuNodeID = UInt32(big(tree, at: item.valueAt, bytes: 4))
        }
      } else if cursor.depth == 3 && cpusParent && !cpuOpen,
        firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "device_type"),
        firmwareTreeName(tree, at: item.valueAt, length: item.valueLength, "cpu", cstring: true)
      {
        return .failure(.malformedCPUAffinity)
      }

      if cursor.depth == 2 && nodeCandidate && !cpusParent && !distanceOpen {
        if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "device_type") {
          guard memoryFields & 1 == 0 else { return .failure(.malformedMemoryAffinity) }
          memoryFields |= 1
          memoryDeviceType = firmwareTreeName(
            tree, at: item.valueAt, length: item.valueLength, "memory", cstring: true)
        } else if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "reg") {
          guard memoryFields & 2 == 0 else { return .failure(.malformedMemoryAffinity) }
          memoryFields |= 2
          memoryRegSeen = true
          memoryRegAt = item.valueAt
          memoryRegLength = item.valueLength
        } else if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "status") {
          guard memoryFields & 4 == 0,
            let enabled = firmwareTreeStatusEnabled(tree, at: item.valueAt, length: item.valueLength)
          else { return .failure(.malformedMemoryAffinity) }
          memoryFields |= 4
          memoryEnabled = enabled
        } else if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "numa-node-id") {
          guard !memoryNodeSeen, item.valueLength == 4 else {
            return .failure(.malformedMemoryAffinity)
          }
          memoryNodeSeen = true
          memoryNodeID = UInt32(big(tree, at: item.valueAt, bytes: 4))
        }
      }

      if cursor.depth == 2 && distanceOpen {
        if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "compatible") {
          guard !distanceCompatibleSeen else { return .failure(.malformedDistanceMatrix) }
          distanceCompatibleSeen = true
          distanceCompatible = firmwareTreeName(
            tree, at: item.valueAt, length: item.valueLength,
            "numa-distance-map-v1", cstring: true)
        } else if firmwareTreeName(tree, at: item.nameAt, length: item.nameLength, "distance-matrix") {
          guard !distanceMatrixSeen, item.valueLength != 0, item.valueLength % 12 == 0
          else { return .failure(.malformedDistanceMatrix) }
          distanceMatrixSeen = true
          var at = item.valueAt
          let end = item.valueAt + item.valueLength
          while at < end {
            let from = big(tree, at: at, bytes: 4)
            let to = big(tree, at: at + 4, bytes: 4)
            let distance = big(tree, at: at + 8, bytes: 4)
            guard from < UInt64(MemoryNodeTopology.maximumNodeCount),
              to < UInt64(MemoryNodeTopology.maximumNodeCount),
              distance <= UInt64(MemoryNodeTopology.unreachable)
            else { return .failure(.malformedDistanceMatrix) }
            if from == to {
              guard distance == UInt64(MemoryNodeTopology.localDistance)
              else { return .failure(.malformedDistanceMatrix) }
            } else {
              guard distance > UInt64(MemoryNodeTopology.localDistance)
              else { return .failure(.malformedDistanceMatrix) }
            }
            let slot = Int(from) * MemoryNodeTopology.maximumNodeCount + Int(to)
            guard unsafe distances[slot] == 0 else { return .failure(.duplicateDistanceMatrix) }
            unsafe distances[slot] = UInt8(distance)
            maximumNodeIndex = max(maximumNodeIndex, max(Int(from), Int(to)))
            at += 12
          }
        }
      }
    }

    if item.token == 2 {
      if cursor.depth == 2 && cpuOpen {
        guard cpusAddressCells != 0, cpusSizeCells, cpuID != nil, cpuDeviceType
        else { return .failure(.malformedCPUAffinity) }
        if cpuEnabled {
          if let nodeID = cpuNodeID {
            sawNodeStatement = true
            guard nodeID < UInt32(MemoryNodeTopology.maximumNodeCount)
            else { return .failure(.malformedCPUAffinity) }
            guard let hardwareID = cpuID,
              let logical = unsafe firmwareLogicalCPUByHardwareID(logicalCPUs, hardwareID)
            else { return .failure(.unknownCPUAffinity) }
            guard unsafe cpuNode[logical] == UInt8.max else {
              return .failure(.duplicateCPUAffinity)
            }
            unsafe cpuNode[logical] = UInt8(nodeID)
          } else {
            missingCPUStatements += 1
          }
        }
        cpuOpen = false
      } else if cursor.depth == 1 {
        if nodeCandidate && memoryDeviceType && memoryEnabled {
          guard memoryRegSeen else { return .failure(.malformedMemoryAffinity) }
          if let nodeID = memoryNodeID {
            sawNodeStatement = true
            guard nodeID < UInt32(MemoryNodeTopology.maximumNodeCount)
            else { return .failure(.malformedMemoryAffinity) }
            let stride = 4 * (rootAddressCells + rootSizeCells)
            guard memoryRegLength != 0, memoryRegLength % stride == 0 else {
              return .failure(.malformedMemoryAffinity)
            }
            var at = memoryRegAt
            let end = memoryRegAt + memoryRegLength
            while at < end {
              let base = big(tree, at: at, bytes: 4 * rootAddressCells)
              let length = big(tree, at: at + 4 * rootAddressCells, bytes: 4 * rootSizeCells)
              guard validExtent(base, length: length) else {
                return .failure(.malformedMemoryAffinity)
              }
              guard rangeCount < ranges.count else { return .failure(.scratchTooSmall) }
              unsafe ranges[rangeCount] = MemoryNodeRange(
                base: base, length: length, node: UInt8(nodeID))
              rangeCount += 1
              at += stride
            }
          } else {
            missingMemoryStatements += 1
          }
        }
        if distanceOpen {
          guard distanceCompatibleSeen, distanceCompatible, distanceMatrixSeen
          else { return .failure(.malformedDistanceMatrix) }
          distanceOpen = false
        }
        if cpusParent {
          guard cpusAddressCells != 0, cpusSizeCells else {
            return .failure(.malformedCPUAffinity)
          }
          cpusParent = false
        }
        nodeCandidate = false
      }
    }
  }

  guard sawNodeStatement else { return .success(nil) }
  guard distanceSeen else { return .failure(.missingDistanceMatrix) }
  guard missingCPUStatements == 0 else { return .failure(.missingCPUAffinity) }
  guard missingMemoryStatements == 0 else { return .failure(.missingMemoryAffinity) }
  for index in 0..<cpuCount where unsafe cpuNode[index] == UInt8.max {
    return .failure(.missingCPUAffinity)
  }
  guard maximumNodeIndex >= 0 else { return .failure(.malformedDistanceMatrix) }
  let nodeCount = maximumNodeIndex + 1
  guard nodeCount <= MemoryNodeTopology.maximumNodeCount else {
    return .failure(.malformedDistanceMatrix)
  }
  for index in 0..<cpuCount where Int(unsafe cpuNode[index]) >= nodeCount {
    return .failure(.malformedCPUAffinity)
  }
  for index in 0..<rangeCount where Int(unsafe ranges[index].node) >= nodeCount {
    return .failure(.malformedMemoryAffinity)
  }

  // Compact the fixed-stride matrix scratch into the row-major table the
  // topology borrows. Every pair must have been stated; zero is never a
  // valid NUMA distance, so it is exact missing-entry evidence.
  for row in 0..<nodeCount {
    for column in 0..<nodeCount {
      let value = unsafe distances[row * MemoryNodeTopology.maximumNodeCount + column]
      guard value != 0 else { return .failure(.malformedDistanceMatrix) }
      unsafe distances[row * nodeCount + column] = value
    }
  }
  guard rangeCount != 0 else { return .failure(.missingMemoryAffinity) }
  unsafe firmwareSortRanges(ranges, count: rangeCount)
  guard let topology = unsafe firmwareMakeTopology(
    nodeCount: nodeCount, cpuCount: cpuCount,
    cpuNode: cpuNode, distances: distances, ranges: ranges, rangeCount: rangeCount,
    rankings: rankings, nodeCPUs: nodeCPUs, nodeCPUStart: nodeCPUStart)
  else { return .failure(.invalidTopology) }
  return .success(topology)
}

@_semantics("tarwin.context.any")
private func acpiTableChecksumValid<S: ByteSource>(_ table: S, bytes: UInt64) -> Bool {
  var sum: UInt8 = 0
  for index in 0..<bytes { sum &+= table.byteAt(index) }
  return sum == 0
}

@_semantics("tarwin.context.any")
private func acpiTableWindow<S: ByteSource>(
  _ table: S, signature: UInt32, minimumBytes: UInt64
) -> UInt64? {
  guard table.byteCount() >= minimumBytes,
    UInt32(truncatingIfNeeded: little(table, at: 0, bytes: 4)) == signature
  else { return nil }
  let length = little(table, at: 4, bytes: 4)
  guard length >= minimumBytes, length <= table.byteCount(),
    acpiTableChecksumValid(table, bytes: length)
  else { return nil }
  return length
}

/// Admit the memory-node statement of checksum-valid ACPI SRAT and SLIT
/// tables. The two tables are one statement: the SLIT's locality count is
/// the node population, every enabled affinity's proximity domain must lie
/// inside it, every enabled processor affinity must cover the caller's
/// enabled-processor inventory exactly once, and every enabled memory
/// affinity contributes one or more ordered ranges. A clear enabled bit
/// makes the record's affinity contents inert exactly as ACPI states, while
/// its length, reserved bytes and flags remain structure that must be
/// well-formed. Defined device affinity records are validated and skipped
/// because they are neither processor nor memory ownership; ACPI-reserved
/// record types, malformed known affinity records, reserved bytes,
/// duplicate or unknown processor affinities and a malformed matrix refuse
/// the entire topology.
///
/// Processor Local APIC/SAPIC and Local x2APIC affinities match
/// `FirmwareProcessor.hardwareID`; GICC and RINTC affinity match `acpiUID`,
/// the processor identity their wire records carry. The output storage
/// contract is the same maximum-sized fixed scratch as the device-tree entry.
// Invariant: the mutable output tables are initialized caller storage,
// pinned and reached through nothing else for as long as any copy of the
// topology returned here is used; `logicalCPUs` is the already admitted
// enabled-processor inventory in logical CPU order.
@_semantics("tarwin.context.any")
@unsafe public func admitACPIMemoryNodeTopology<SRAT: ByteSource, SLIT: ByteSource>(
  srat: SRAT,
  slit: SLIT,
  logicalCPUs: UnsafeBufferPointer<FirmwareProcessor>,
  cpuNode: UnsafeMutableBufferPointer<UInt8>,
  distances: UnsafeMutableBufferPointer<UInt8>,
  ranges: UnsafeMutableBufferPointer<MemoryNodeRange>,
  rankings: UnsafeMutableBufferPointer<UInt8>,
  nodeCPUs: UnsafeMutableBufferPointer<UInt16>,
  nodeCPUStart: UnsafeMutableBufferPointer<UInt16>
) -> Result<MemoryNodeTopology, MemoryNodeFirmwareFailure> {
  guard unsafe firmwareTopologyScratchValid(
    logicalCPUs: logicalCPUs, cpuNode: cpuNode, distances: distances,
    rankings: rankings, nodeCPUs: nodeCPUs, nodeCPUStart: nodeCPUStart)
  else { return .failure(.scratchTooSmall) }

  // SLIT: standard description-table header, a 64-bit locality count and a
  // byte matrix of exactly count² entries. Its checksum covers the whole
  // declared length.
  let slitSignature: UInt32 = 0x5449_4c53
  guard let slitLength = acpiTableWindow(slit, signature: slitSignature, minimumBytes: 44)
  else { return .failure(.malformedACPI) }
  let localityCount = little(slit, at: 36, bytes: 8)
  guard localityCount >= 1, localityCount <= UInt64(MemoryNodeTopology.maximumNodeCount),
    localityCount * localityCount <= UInt64(UInt32.max),
    slitLength == 44 + localityCount * localityCount
  else { return .failure(.malformedDistanceMatrix) }
  let nodeCount = Int(localityCount)
  for row in 0..<nodeCount {
    for column in 0..<nodeCount {
      let distance = slit.byteAt(UInt64(44 + row * nodeCount + column))
      if row == column {
        guard distance == MemoryNodeTopology.localDistance
        else { return .failure(.malformedDistanceMatrix) }
      } else {
        guard distance > MemoryNodeTopology.localDistance
        else { return .failure(.malformedDistanceMatrix) }
      }
      unsafe distances[row * nodeCount + column] = distance
    }
  }

  // SRAT: header, the architecturally constant table-revision word 1 and
  // eight reserved zero bytes, then type/length records.
  let sratSignature: UInt32 = 0x5441_5253
  guard let sratLength = acpiTableWindow(srat, signature: sratSignature, minimumBytes: 48)
  else { return .failure(.malformedACPI) }
  guard little(srat, at: 36, bytes: 4) == 1, little(srat, at: 40, bytes: 8) == 0
  else { return .failure(.malformedACPI) }

  let cpuCount = logicalCPUs.count
  for index in 0..<cpuCount { unsafe cpuNode[index] = UInt8.max }
  var rangeCount = 0
  var position: UInt64 = 48
  while position < sratLength {
    guard sratLength - position >= 2 else { return .failure(.malformedACPI) }
    let type = srat.byteAt(position)
    let length = UInt64(srat.byteAt(position + 1))
    guard length >= 2, length <= sratLength - position else {
      return .failure(.malformedACPI)
    }
    switch type {
    case 0:
      // Processor Local APIC/SAPIC affinity. The proximity domain is the
      // one-byte low field at offset 2 plus the three-byte high field at
      // offset 9; the hardware identity is the APIC identifier.
      guard length == 16 else { return .failure(.malformedCPUAffinity) }
      let domain = UInt64(srat.byteAt(position + 2))
        | (little(srat, at: position + 9, bytes: 3) << 8)
      let flags = little(srat, at: position + 4, bytes: 4)
      guard flags & ~UInt64(1) == 0 else { return .failure(.malformedCPUAffinity) }
      if flags & 1 != 0 {
        guard domain < UInt64(nodeCount) else { return .failure(.malformedCPUAffinity) }
        let hardwareID = UInt64(srat.byteAt(position + 3))
        guard let logical = unsafe firmwareLogicalCPUByHardwareID(logicalCPUs, hardwareID)
        else { return .failure(.unknownCPUAffinity) }
        guard unsafe cpuNode[logical] == UInt8.max else { return .failure(.duplicateCPUAffinity) }
        unsafe cpuNode[logical] = UInt8(domain)
      }
    case 1:
      // Memory affinity. Enabled memory of every defined memory kind keeps
      // its node affiliation; bits 1 through 3 are lifecycle, volatility and
      // specific-purpose facts, not permission to drop the range from the
      // machine's topology.
      guard length == 40,
        little(srat, at: position + 6, bytes: 2) == 0,
        little(srat, at: position + 24, bytes: 4) == 0,
        little(srat, at: position + 32, bytes: 8) == 0
      else { return .failure(.malformedMemoryAffinity) }
      let domain = little(srat, at: position + 2, bytes: 4)
      let base = little(srat, at: position + 8, bytes: 8)
      let lengthBytes = little(srat, at: position + 16, bytes: 8)
      let flags = little(srat, at: position + 28, bytes: 4)
      guard flags & ~UInt64(15) == 0 else { return .failure(.malformedMemoryAffinity) }
      if flags & 1 != 0 {
        guard domain < UInt64(nodeCount), validExtent(base, length: lengthBytes)
        else { return .failure(.malformedMemoryAffinity) }
        guard rangeCount < ranges.count else { return .failure(.scratchTooSmall) }
        unsafe ranges[rangeCount] = MemoryNodeRange(
          base: base, length: lengthBytes, node: UInt8(domain))
        rangeCount += 1
      }
    case 2:
      // Processor Local x2APIC affinity.
      guard length == 24,
        little(srat, at: position + 2, bytes: 2) == 0,
        little(srat, at: position + 20, bytes: 4) == 0
      else { return .failure(.malformedCPUAffinity) }
      let domain = little(srat, at: position + 4, bytes: 4)
      let hardwareID = little(srat, at: position + 8, bytes: 4)
      let flags = little(srat, at: position + 12, bytes: 4)
      guard flags & ~UInt64(1) == 0 else { return .failure(.malformedCPUAffinity) }
      if flags & 1 != 0 {
        guard domain < UInt64(nodeCount) else { return .failure(.malformedCPUAffinity) }
        guard let logical = unsafe firmwareLogicalCPUByHardwareID(logicalCPUs, hardwareID)
        else { return .failure(.unknownCPUAffinity) }
        guard unsafe cpuNode[logical] == UInt8.max else { return .failure(.duplicateCPUAffinity) }
        unsafe cpuNode[logical] = UInt8(domain)
      }
    case 3:
      // GICC affinity. Its only processor identity is the ACPI processor
      // UID; the MPIDR correspondence is the already admitted inventory's.
      guard length == 18 else { return .failure(.malformedCPUAffinity) }
      let domain = little(srat, at: position + 2, bytes: 4)
      let uid = UInt32(little(srat, at: position + 6, bytes: 4))
      let flags = little(srat, at: position + 10, bytes: 4)
      guard flags & ~UInt64(1) == 0 else { return .failure(.malformedCPUAffinity) }
      if flags & 1 != 0 {
        guard domain < UInt64(nodeCount) else { return .failure(.malformedCPUAffinity) }
        guard let logical = unsafe firmwareLogicalCPUByACPIUID(logicalCPUs, uid)
        else { return .failure(.unknownCPUAffinity) }
        guard unsafe cpuNode[logical] == UInt8.max else { return .failure(.duplicateCPUAffinity) }
        unsafe cpuNode[logical] = UInt8(domain)
      }
    case 4:
      // GIC ITS affinity names no processor or memory range, but its
      // envelope is still part of the firmware node statement: validate the
      // exact ACPI 6.2 length, reserved bytes and domain before skipping it.
      guard length == 12,
        little(srat, at: position + 6, bytes: 2) == 0,
        little(srat, at: position + 2, bytes: 4) < UInt64(nodeCount)
      else { return .failure(.malformedACPI) }
    case 5, 6:
      // Generic initiator/port affinity (ACPI 6.3/6.4) is not processor or
      // memory ownership. Validate the record envelope and the reserved half
      // of its discriminated device handle exactly; the architectural-
      // transactions bit is device evidence this topology does not consume.
      let handleType = srat.byteAt(position + 3)
      let flags = little(srat, at: position + 24, bytes: 4)
      guard length == 32,
        srat.byteAt(position + 2) == 0,
        handleType <= 1,
        little(srat, at: position + 28, bytes: 4) == 0,
        flags & ~UInt64(3) == 0
      else { return .failure(.malformedACPI) }
      if flags & 1 != 0 {
        guard little(srat, at: position + 4, bytes: 4) < UInt64(nodeCount)
        else { return .failure(.malformedACPI) }
      }
      if handleType == 0 {
        // ACPI device handle: eight bytes of HID and four of UID, then four
        // reserved bytes at record offset 20.
        guard little(srat, at: position + 20, bytes: 4) == 0
        else { return .failure(.malformedACPI) }
      } else {
        // PCI device handle: segment and BDF, then twelve reserved bytes at
        // record offset 12.
        guard little(srat, at: position + 12, bytes: 8) == 0,
          little(srat, at: position + 20, bytes: 4) == 0
        else { return .failure(.malformedACPI) }
      }
    case 7:
      // RINTC affinity (ACPI 6.6) is RISC-V's processor affinity record.
      // Like GICC it carries the ACPI processor UID rather than the hart ID;
      // the already admitted inventory owns the correspondence.
      guard length == 20,
        little(srat, at: position + 2, bytes: 2) == 0
      else { return .failure(.malformedCPUAffinity) }
      let domain = little(srat, at: position + 4, bytes: 4)
      let uid = UInt32(little(srat, at: position + 8, bytes: 4))
      let flags = little(srat, at: position + 12, bytes: 4)
      guard flags & ~UInt64(1) == 0 else { return .failure(.malformedCPUAffinity) }
      if flags & 1 != 0 {
        guard domain < UInt64(nodeCount) else { return .failure(.malformedCPUAffinity) }
        guard let logical = unsafe firmwareLogicalCPUByACPIUID(logicalCPUs, uid)
        else { return .failure(.unknownCPUAffinity) }
        guard unsafe cpuNode[logical] == UInt8.max else { return .failure(.duplicateCPUAffinity) }
        unsafe cpuNode[logical] = UInt8(domain)
      }
    default:
      // ACPI 6.6 reserves type 8 and above. They are not extension space a
      // current kernel may skip: accepting them would let contradictory
      // firmware change the record stream's meaning under a fixed parser.
      return .failure(.malformedACPI)
    }
    position += length
  }

  for index in 0..<cpuCount where unsafe cpuNode[index] == UInt8.max {
    return .failure(.missingCPUAffinity)
  }
  guard rangeCount != 0 else { return .failure(.missingMemoryAffinity) }
  unsafe firmwareSortRanges(ranges, count: rangeCount)
  guard let topology = unsafe firmwareMakeTopology(
    nodeCount: nodeCount, cpuCount: cpuCount,
    cpuNode: cpuNode, distances: distances, ranges: ranges, rangeCount: rangeCount,
    rankings: rankings, nodeCPUs: nodeCPUs, nodeCPUStart: nodeCPUStart)
  else { return .failure(.invalidTopology) }
  return .success(topology)
}

/// The exact reason the checksum-valid ACPI root chain cannot produce a
/// memory-node topology. `firmware` is the already exact RSDP/XSDT/MADT
/// chain failure; the other cases are evidence in the portion of the XSDT
/// scan this admission itself owns. `memoryNodeTopology` carries the exact
/// table-parser failure after the SRAT and SLIT table bytes have been found.
public enum ACPIMemoryNodeAdmissionFailure: Error, Equatable {
  case firmware(ACPIFirmwareDiscoveryFailure)
  case missingSRAT
  case missingSLIT
  case duplicateSRAT(entryIndex: Int)
  case duplicateSLIT(entryIndex: Int)
  case memoryNodeTopology(MemoryNodeFirmwareFailure)
}

/// A physical-memory byte source re-based at one ACPI child table. It owns
/// nothing: the outer source remains the pinned physical window and every
/// read stays bounded by it.
private struct ACPIMemoryNodeWindow<S: ByteSource>: ByteSource {
  let source: S
  let base: UInt64

  @_semantics("tarwin.context.any")
  func byteCount() -> UInt64 {
    let count = source.byteCount()
    return base <= count ? count - base : 0
  }

  @_semantics("tarwin.context.any")
  func byteAt(_ index: UInt64) -> UInt8 {
    source.byteAt(base + index)
  }
}

/// Find the machine's SRAT and SLIT through the checksum-valid ACPI root
/// chain and admit their memory-node statement in one operation. The root
/// walk is exactly `locateACPIMADT`: the machine cannot have a trustworthy
/// ACPI processor inventory without that chain and table, so its validation
/// is not repeated or weakened here. Once the chain is proven, the XSDT is
/// scanned completely for SRAT and SLIT entries.
///
/// `.success(nil)` means neither table exists, ACPI's exact negative NUMA
/// evidence. If only one exists, or either is duplicated, the machine has
/// made a partial or contradictory node statement and admission fails. The
/// child tables are re-based windows over the same pinned physical source;
/// no bytes are copied and no firmware memory is retained by the returned
/// topology. The output storage contract is the same maximum-sized fixed
/// scratch as the table-local entry above.
// Invariant: `source` is pinned physical memory indexed by physical address
// for the duration of admission; the mutable output tables are initialized
// caller storage, pinned and reached through nothing else for as long as any
// copy of the topology returned here is used.
@_semantics("tarwin.context.any")
@unsafe public func admitACPIMemoryNodeTopology<S: ByteSource>(
  physicalMemory source: S,
  rsdp: UInt64,
  logicalCPUs: UnsafeBufferPointer<FirmwareProcessor>,
  cpuNode: UnsafeMutableBufferPointer<UInt8>,
  distances: UnsafeMutableBufferPointer<UInt8>,
  ranges: UnsafeMutableBufferPointer<MemoryNodeRange>,
  rankings: UnsafeMutableBufferPointer<UInt8>,
  nodeCPUs: UnsafeMutableBufferPointer<UInt16>,
  nodeCPUStart: UnsafeMutableBufferPointer<UInt16>
) -> Result<MemoryNodeTopology?, ACPIMemoryNodeAdmissionFailure> {
  let chainLocation: ACPIMADTLocation
  switch locateACPIMADT(source, rsdp: rsdp) {
  case .success(let location):
    chainLocation = location
  case .failure(let failure):
    return .failure(.firmware(failure))
  }

  let sratSignature: UInt64 = 0x5441_5253
  let slitSignature: UInt64 = 0x5449_4c53
  var sratAddress: UInt64?
  var slitAddress: UInt64?
  var position = ACPIFirmwareTableLayout.sdtHeaderBytes
  var entryIndex = 0
  while position < chainLocation.xsdtBytes {
    let entry = little(
      source, at: chainLocation.xsdtAddress + position, bytes: 8)
    let signature = little(source, at: entry, bytes: 4)
    if signature == sratSignature {
      guard sratAddress == nil else {
        return .failure(.duplicateSRAT(entryIndex: entryIndex))
      }
      sratAddress = entry
    } else if signature == slitSignature {
      guard slitAddress == nil else {
        return .failure(.duplicateSLIT(entryIndex: entryIndex))
      }
      slitAddress = entry
    }
    position += 8
    entryIndex += 1
  }

  switch (sratAddress, slitAddress) {
  case (nil, nil):
    return .success(nil)
  case (nil, .some):
    return .failure(.missingSRAT)
  case (.some, nil):
    return .failure(.missingSLIT)
  case (.some(let sratAddress), .some(let slitAddress)):
    let srat = ACPIMemoryNodeWindow(source: source, base: sratAddress)
    let slit = ACPIMemoryNodeWindow(source: source, base: slitAddress)
    let topology = unsafe admitACPIMemoryNodeTopology(
      srat: srat, slit: slit,
      logicalCPUs: logicalCPUs, cpuNode: cpuNode, distances: distances,
      ranges: ranges, rankings: rankings, nodeCPUs: nodeCPUs,
      nodeCPUStart: nodeCPUStart)
    switch topology {
    case .success(let topology):
      return .success(topology)
    case .failure(let failure):
      return .failure(.memoryNodeTopology(failure))
    }
  }
}
