# Hosted block device (H4)

Tessera.app storage for Tarwin running in macOS user space (TarwinHosted.md
HS-011, section 12 piece H4). Regular Swift, Darwin only.

- `HostedBlockDevice`: one sparse disk image under
  `~/Library/Application Support/Tessera/Disks/`, 4096-byte blocks.
  `create` never reuses a file (O_EXCL), `open` refuses symlinks and sizes
  that are not whole blocks, and an exclusive `flock` keeps a second tarwind
  out. `flush` is `F_FULLFSYNC`; `discard`/`zero` punch holes so the image
  stays sparse.
- `HostedBlockDriver`: serves `TarwinBlockWire` requests (read, write, FUA,
  flush, discard, zero) against the image. tarwind passes the request, its
  private vector snapshot and a `map` that returns pinned host memory for
  each granted range, including the vector list; the driver validates shape,
  directions and pairwise-disjoint vectors before DMA-copying. Vector
  boundaries may split image blocks: block-aligned requests use direct I/O,
  while split requests preserve the vector list's byte order through one-block
  staging. A refused range fails the request. Flushing read-only media is a
  successful no-op because no write can be outstanding.

The package lives one level down (`hosted/tarwin-block-hosted/`) so its
SwiftPM identity does not clash with the other `hosted/` packages.
Run `swift test` here.
