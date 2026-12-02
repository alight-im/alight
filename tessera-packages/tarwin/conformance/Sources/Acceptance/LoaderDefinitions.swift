// Normative loader-relocation population used by the acceptance definitions.
// Section 7.3 has exactly two relocation tables. A conformance capture must
// exercise a nonempty table of each kind: an empty image proves nothing about
// that relocation kind. The authenticated outcome is architecture-exact:
// section 7.2 requires storage-form process-key signing on aarch64, while the
// plain x64/RV64 path rebases the validated tagged pointer without signing.
struct LoaderRelocationDefinition: Equatable {
  let kind: String
  let plainOutcome: String
  let armOutcome: String

  func outcome(arch: String) -> String {
    arch == "aarch64" ? armOutcome : plainOutcome
  }

  func row(arch: String) -> String {
    ["loader-relocation", kind, outcome(arch: arch)].joined(separator: "\t")
  }
}

let loaderRelocationDefinitions = [
  LoaderRelocationDefinition(
    kind: "relative",
    plainOutcome: "nonempty-relr-decoded-image-base-added",
    armOutcome: "nonempty-relr-decoded-image-base-added"),
  LoaderRelocationDefinition(
    kind: "authenticated-relative",
    plainOutcome: "nonempty-type-tag-validated-image-base-added",
    armOutcome: "nonempty-type-tag-validated-image-base-added-storage-signed"),
]
