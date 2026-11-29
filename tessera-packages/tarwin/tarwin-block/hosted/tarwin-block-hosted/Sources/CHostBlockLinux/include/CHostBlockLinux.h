#ifndef CHOST_BLOCK_LINUX_H
#define CHOST_BLOCK_LINUX_H

#include <sys/types.h>

int tarwin_punch_hole(int fd, off_t offset, off_t length);

#endif
