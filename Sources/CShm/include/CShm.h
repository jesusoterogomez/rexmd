#ifndef REXMD_CSHM_H
#define REXMD_CSHM_H

/// Creates a new POSIX shared memory object (O_CREAT|O_EXCL|O_RDWR, mode 0600).
/// Returns the file descriptor, or -1 with errno set. Wraps shm_open, which is
/// variadic and so not callable from Swift.
int rexmd_shm_create(const char *name);

/// Removes the shared memory object's name. Returns 0, or -1 with errno set.
int rexmd_shm_unlink(const char *name);

#endif
