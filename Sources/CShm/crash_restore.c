#include "CShm.h"

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>

// Everything the handler reads is set up before it is installed or kept in fixed static storage, so the handler
// itself only reads memory and makes async-signal-safe system calls: no lock, no allocation, no Swift.

enum { slot_count = 4096, name_capacity = 32 };

/// One shared memory name the terminal may not have read. `number` is the name's trailing number, 0 for an empty
/// slot; it is cleared while `name` is rewritten, so the handler never reads a name being written.
typedef struct {
  _Atomic uint64_t number;
  char name[name_capacity];
} shm_slot;

static shm_slot slots[slot_count];
static const char *leave_bytes;
static size_t leave_length;
static struct termios original_termios;
static atomic_int has_original_termios;
static atomic_int is_installed;
static atomic_int has_restored;

static const int fatal_signals[] = {SIGILL, SIGTRAP, SIGABRT, SIGSEGV, SIGBUS, SIGFPE};
enum { fatal_signal_count = sizeof(fatal_signals) / sizeof(fatal_signals[0]) };

/// The number after the name's last '-', 0 when there is none.
static uint64_t trailing_number(const char *name) {
  const char *dash = strrchr(name, '-');
  if (dash == NULL || dash[1] == '\0') return 0;
  uint64_t number = 0;
  for (const char *c = dash + 1; *c != '\0'; c++) {
    if (*c < '0' || *c > '9') return 0;
    number = number * 10 + (uint64_t)(*c - '0');
  }
  return number;
}

void rexmd_crash_note_shm(const char *name) {
  uint64_t number = trailing_number(name);
  if (number == 0 || strlen(name) >= name_capacity) return;
  shm_slot *slot = &slots[number % slot_count];
  atomic_store_explicit(&slot->number, 0, memory_order_release);
  memcpy(slot->name, name, strlen(name) + 1);
  atomic_store_explicit(&slot->number, number, memory_order_release);
}

void rexmd_crash_forget_shm(const char *name) {
  uint64_t number = trailing_number(name);
  if (number == 0) return;
  uint64_t expected = number;
  atomic_compare_exchange_strong(&slots[number % slot_count].number, &expected, 0);
}

void rexmd_crash_forget_all_shm(void) {
  for (int i = 0; i < slot_count; i++) atomic_store_explicit(&slots[i].number, 0, memory_order_release);
}

int rexmd_crash_noted_shm_count(void) {
  int count = 0;
  for (int i = 0; i < slot_count; i++) {
    if (atomic_load_explicit(&slots[i].number, memory_order_acquire) != 0) count++;
  }
  return count;
}

void rexmd_crash_set_termios(const struct termios *original) {
  original_termios = *original;
  atomic_store(&has_original_termios, 1);
}

/// Writes the leave sequence for at most about a second, without blocking on a terminal that stopped reading.
static void write_leave(void) {
  if (leave_bytes == NULL || leave_length == 0) return;
  int flags = fcntl(STDOUT_FILENO, F_GETFL);
  if (flags < 0 || fcntl(STDOUT_FILENO, F_SETFL, flags | O_NONBLOCK) != 0) return;
  size_t offset = 0;
  int waits = 0;
  while (offset < leave_length) {
    ssize_t written = write(STDOUT_FILENO, leave_bytes + offset, leave_length - offset);
    if (written > 0) {
      offset += (size_t)written;
      continue;
    }
    if (written < 0 && (errno == EINTR || errno == EAGAIN) && waits < 20) {
      struct pollfd ready = {.fd = STDOUT_FILENO, .events = POLLOUT, .revents = 0};
      poll(&ready, 1, 50);
      waits++;
      continue;
    }
    break;
  }
  fcntl(STDOUT_FILENO, F_SETFL, flags);
}

static void handle_fatal_signal(int signal_number) {
  int saved_errno = errno;
  // The default action back first. SA_RESETHAND does it for most signals, but Darwin does not honour it for SIGILL
  // and SIGTRAP, the two a Swift trap raises, which would otherwise bring the re-raised signal straight back here.
  struct sigaction default_action;
  memset(&default_action, 0, sizeof(default_action));
  default_action.sa_handler = SIG_DFL;
  sigemptyset(&default_action.sa_mask);
  sigaction(signal_number, &default_action, NULL);
  // Restored once: a second fatal signal (another thread crashing meanwhile) only ends the process.
  if (atomic_exchange(&has_restored, 1)) {
    raise(signal_number);
    return;
  }
  // Shared memory first, as on a normal exit: a terminal that never takes the leave sequence cannot keep it alive.
  for (int i = 0; i < slot_count; i++) {
    if (atomic_load_explicit(&slots[i].number, memory_order_acquire) != 0) shm_unlink(slots[i].name);
  }
  write_leave();
  if (atomic_load(&has_original_termios)) tcsetattr(STDIN_FILENO, TCSANOW, &original_termios);
  // The raised signal is blocked until this handler returns, and then ends the process with the default action, so
  // the crash is reported as it would have been.
  errno = saved_errno;
  raise(signal_number);
}

int rexmd_crash_install(const char *leave, size_t length) {
  if (atomic_exchange(&is_installed, 1)) return 0;
  char *copy = malloc(length);
  if (copy == NULL) return -1;
  memcpy(copy, leave, length);
  leave_bytes = copy;
  leave_length = length;

  // An alternate stack, so a stack overflow on this thread still runs the handler.
  stack_t stack = {.ss_size = 256 * 1024, .ss_flags = 0};
  stack.ss_sp = malloc(stack.ss_size);
  int stack_flag = 0;
  if (stack.ss_sp != NULL && sigaltstack(&stack, NULL) == 0) stack_flag = SA_ONSTACK;

  struct sigaction action;
  memset(&action, 0, sizeof(action));
  action.sa_handler = handle_fatal_signal;
  action.sa_flags = SA_RESETHAND | stack_flag;
  sigemptyset(&action.sa_mask);
  int result = 0;
  for (int i = 0; i < fatal_signal_count; i++) {
    if (sigaction(fatal_signals[i], &action, NULL) != 0) result = -1;
  }
  return result;
}
