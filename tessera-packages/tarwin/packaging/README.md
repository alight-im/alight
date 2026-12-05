# packaging

Release packaging validation for Tarwin trains.

`tarwin-train-publish` writes the objects a device downloads, but publication
and installation are separate trust boundaries. This package is the independent
check release automation runs before a directory is served or copied to carried
media. It validates the complete layout rather than sampling it:

- `BOOT-A.TIR`, `BOOT-A.SIG`, `BOOT-B.TIR` and `BOOT-B.SIG` authenticate as a
  device authenticates them, against caller-supplied enrolled roots and the
  caller's boot-driver inventory.
- Each kernel image carries its own signature by the boot set's signer.
- Every `TRAIN-A.MAN`/`TRAIN-B.MAN` is exactly one signed manifest, its
  signature fits the update transport's capacity, and the manifest names the
  boot-set archive and detached signature beside it by size and SHA-256.
- The manifests, authenticated boot-set claims, kernel digest, security
  version and target system root agree across both slots and every edition.
- Each `IMAGE-A.TDL` and `IMAGE-B.TDL` pair is byte-identical, has exactly the
  size and SHA-256 its manifests name, is a well-formed system delta stream,
  and carries the target head record whose SHA-256 is the target root.
- Every `FROM-<base root>` edition directory names the base root of the
  manifests it contains. Root editions are whole images from the empty volume.
- Incomplete `*.partial` publication objects are rejected.

Validation reads each image object in one streaming pass and rereads only small
metadata sectors; it does not hold a system image in memory.
`LargePublicationBenchmarkTests` validates a multi-megabyte pair and prints
throughput, so release CI has an operation-level performance signal.

## Command

```
tarwin-package-check --publication <directory> \
  --release-root <root certificate DER> \
  --boot-driver <archive member path> [--boot-driver <path>...] \
  [--platform-root <root certificate DER>] [--trust certified|standard] \
  [--revocations <revocation member>] [--now <unix seconds>] \
  [--security-floor <version>]
```

At least one enrolled root and one boot-driver member are required. The boot
drivers are installation policy in load order, exactly as `tarboot` requires.
When `--revocations` is absent the check uses an empty revocation list of the
train being validated; supplying the train's signed revocation member is the
production configuration. `standard` admits user-platform train signers in
addition to Tessera release signers; `certified` admits only release signers.

The command exits nonzero and names the first contract violation. On success it
prints the train, target system root, security version and validated edition
count.

## Library

`TarwinPackaging` exposes `validateTrainPublication` for release CI and the
`TrainPublicationValidationError` cases a caller can present. The packaging
rules are implemented in the package rather than shell so the same validation
runs on macOS, Linux and Windows-hosted release tooling.
