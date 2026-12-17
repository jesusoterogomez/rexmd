#ifndef REXMD_CSHM_H
#define REXMD_CSHM_H

#include <stddef.h>
#include <termios.h>

/// Creates a new POSIX shared memory object (O_CREAT|O_EXCL|O_RDWR, mode 0600).
/// Returns the file descriptor, or -1 with errno set. Wraps shm_open, which is
/// variadic and so not callable from Swift.
int rexmd_shm_create(const char *name);

/// Removes the shared memory object's name. Returns 0, or -1 with errno set.
int rexmd_shm_unlink(const char *name);

// Restoring the terminal when the viewer crashes.
//
// Handlers for SIGILL, SIGTRAP, SIGABRT, SIGSEGV, SIGBUS and SIGFPE (what a Swift
// trap or a crash raises) that do only async-signal-safe work: unlink the shared
// memory names noted here, write the leave sequence given at install with
// write(2), restore the terminal's input mode, then re-raise the signal under its
// default action, so the process still ends as a crash and is reported as one.
// Names live in a fixed table of 4096 slots indexed by their trailing number
// (`/rexmd-<pid>-<n>`), so noting one takes no lock and no allocation.

/// Installs the handlers, with an alternate signal stack for the calling thread,
/// and keeps a copy of `leave`. Only the first call does anything. Returns 0, or
/// -1 when a handler could not be installed.
int rexmd_crash_install(const char *leave, size_t length);

/// The input mode to restore on a crash.
void rexmd_crash_set_termios(const struct termios *original);

/// Notes a shared memory name the terminal may not have read; names of 32 bytes
/// or more, or without a trailing number, are ignored.
void rexmd_crash_note_shm(const char *name);

/// Forgets a noted name (unlinked, or too old to matter).
void rexmd_crash_forget_shm(const char *name);

/// Forgets every noted name.
void rexmd_crash_forget_all_shm(void);

/// How many names are noted, for tests.
int rexmd_crash_noted_shm_count(void);

#endif
