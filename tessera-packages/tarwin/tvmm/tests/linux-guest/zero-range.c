// The guest's zeroing tool of the disk test (tests/TVMMTests/LinuxBlock.swift),
// which busybox has no applet for:
//   zero-range <device> unmap|keep <offset> <length>
// asks the block layer to make a range read as zero, giving its storage up
// (`unmap`) or keeping it (`keep`). The kernel sends a write-zeroes request
// when the device takes them and fails the call otherwise: it is told not
// to fall back on writing zeroes itself.
#define _GNU_SOURCE
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

int main(int argc, char **argv) {
  if (argc != 5) return 2;
  int keep = strcmp(argv[2], "keep") == 0;
  if (!keep && strcmp(argv[2], "unmap") != 0) return 2;
  int fd = open(argv[1], O_RDWR);
  if (fd < 0) return 1;
  // FALLOC_FL_KEEP_SIZE with FALLOC_FL_PUNCH_HOLE or FALLOC_FL_ZERO_RANGE.
  int mode = keep ? 0x11 : 0x03;
  if (fallocate(fd, mode, strtoll(argv[3], 0, 0), strtoll(argv[4], 0, 0)) != 0) return 1;
  return fsync(fd) == 0 ? 0 : 1;
}
