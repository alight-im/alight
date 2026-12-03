import KCore
import TarwinBoot
import TarwinPower

/// Why a firmware description gave no machine form.
public enum MachineFormFailure: UInt8, Equatable, Sendable, Error {
  /// The devicetree or the table is not well formed.
  case malformed
  /// The description states a form this reader does not know. The machine
  /// is then held as `unspecified`, knowingly.
  case unknownForm
}

/// The machine's form from the root node's `chassis-type` (DTSpec v0.4
/// §3.2). A tree without the property says nothing, which is `unspecified`.
/// A value that is not one string, a property stated twice and a string
/// outside the specification's list are refused.
///
/// The root's properties precede its child nodes in a flattened tree, so the
/// read ends at the first child and does not grow with the tree.
public func deviceTreeMachineForm<Tree: ByteSource>(
  _ tree: Tree
) -> Result<MachineForm, MachineFormFailure> {
  var c = openTree(tree)
  var form: MachineForm?
  while !c.ended {
    let item = nextItem(tree, c: &c)
    guard !c.failed else { return .failure(.malformed) }
    if item.token == 1, c.depth == 2 { break }
    guard item.token == 3, c.depth == 1,
      treeBytesEqual(tree, at: item.nameAt, length: item.nameLength, "chassis-type")
    else { continue }
    guard form == nil, item.valueLength > 1,
      tree.byteAt(item.valueAt + item.valueLength - 1) == 0
    else { return .failure(.malformed) }
    var at = item.valueAt
    while at < item.valueAt + item.valueLength - 1 {
      guard tree.byteAt(at) != 0 else { return .failure(.malformed) }
      at += 1
    }
    func text(_ value: StaticString) -> Bool {
      treeBytesEqual(tree, at: item.valueAt, length: item.valueLength, value, terminated: true)
    }
    if text("desktop") {
      form = .desktop
    } else if text("laptop") {
      form = .laptop
    } else if text("convertible") {
      form = .convertible
    } else if text("server") {
      form = .server
    } else if text("tablet") {
      form = .tablet
    } else if text("handset") {
      form = .handset
    } else if text("watch") {
      form = .watch
    } else if text("embedded") {
      form = .embedded
    } else {
      return .failure(.unknownForm)
    }
  }
  return .success(form ?? .unspecified)
}

/// The machine's form from the Fixed ACPI Description Table's
/// `Preferred_PM_Profile` (ACPI 6.5 §5.2.9, byte 45). `table` is the whole
/// FADT: its signature, a length that holds the field and lies inside the
/// source, and its checksum are checked first. Profiles map as: unspecified;
/// desktop and workstation to `desktop`; mobile to `laptop`; the three
/// server profiles to `server`; appliance PC to `embedded`; tablet to
/// `tablet`. A reserved profile is refused.
public func fixedAcpiMachineForm<Table: ByteSource>(
  _ table: Table
) -> Result<MachineForm, MachineFormFailure> {
  let size = table.byteCount()
  guard size >= 46, little(table, at: 0, bytes: 4) == 0x5043_4146 else {
    return .failure(.malformed)
  }
  let length = little(table, at: 4, bytes: 4)
  guard length >= 46, length <= size else { return .failure(.malformed) }
  var sum: UInt8 = 0
  var at: UInt64 = 0
  while at < length {
    sum &+= table.byteAt(at)
    at += 1
  }
  guard sum == 0 else { return .failure(.malformed) }
  switch table.byteAt(45) {
  case 0: return .success(.unspecified)
  case 1, 3: return .success(.desktop)
  case 2: return .success(.laptop)
  case 4, 5, 7: return .success(.server)
  case 6: return .success(.embedded)
  case 8: return .success(.tablet)
  default: return .failure(.unknownForm)
  }
}
