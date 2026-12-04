// The guest's mapping tool of the folder window test
// (tests/TVMMTests/LinuxFolders.swift), which busybox has no applet for:
//   map-file <file> <offset> <text>
// maps the whole file shared, writes <text> at <offset> through the mapping
// and prints the sum of the file's bytes as the mapping then has them. On a
// file system mounted with DAX the mapping is of the device's window, with
// no page cache between.
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <unistd.h>

int main(int argc, char **argv) {
  if (argc != 4) return 2;
  int fd = open(argv[1], O_RDWR);
  struct stat status;
  if (fd < 0 || fstat(fd, &status) != 0 || status.st_size == 0) return 1;
  size_t length = (size_t)status.st_size;
  size_t offset = (size_t)strtoull(argv[2], 0, 0);
  size_t count = strlen(argv[3]);
  if (offset > length || count > length - offset) return 2;
  unsigned char *bytes = mmap(0, length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
  if (bytes == MAP_FAILED) return 1;
  memcpy(bytes + offset, argv[3], count);
  unsigned long long sum = 0;
  for (size_t at = 0; at < length; at++) sum += bytes[at];
  if (msync(bytes, length, MS_SYNC) != 0) return 1;
  printf("%llu\n", sum);
  return 0;
}
