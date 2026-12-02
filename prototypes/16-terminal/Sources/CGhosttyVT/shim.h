// The libghostty-vt headers, found through pkg-config (libghostty-vt.pc).
#include <ghostty/vt.h>

// shm_open is variadic, so Swift cannot call it. The tests use it to offer a
// synthetic shared memory object to the Kitty graphics parsers.
#include <fcntl.h>
#include <sys/mman.h>
static inline int p16_shm_open(const char *name, int flags, mode_t mode) {
  return shm_open(name, flags, mode);
}
