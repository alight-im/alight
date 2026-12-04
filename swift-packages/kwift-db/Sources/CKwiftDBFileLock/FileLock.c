#include "CKwiftDBFileLock.h"
#include <sys/file.h>

int kwiftdb_file_lock(int descriptor, int operation) {
    return flock(descriptor, operation);
}
