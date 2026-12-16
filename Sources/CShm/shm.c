#include "CShm.h"

#include <fcntl.h>
#include <sys/mman.h>

int rexmd_shm_create(const char *name) {
  return shm_open(name, O_CREAT | O_EXCL | O_RDWR, 0600);
}

int rexmd_shm_unlink(const char *name) {
  return shm_unlink(name);
}
