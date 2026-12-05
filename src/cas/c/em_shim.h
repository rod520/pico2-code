// Host interface to the vendored Eigenmath core (eigenmath_core.c).
//
// Eigenmath keeps all state in globals and reports errors with longjmp, so it
// is single-instance and not thread-safe. Every setjmp/longjmp stays inside
// em_shim.c; callers only see return codes.
#ifndef EM_SHIM_H
#define EM_SHIM_H

#include <stddef.h>

#define EM_MAX_INPUT 255

// Initializes Eigenmath: 1D output (tty=1) and registers A..Z = 0.
// Returns 0 on success. Safe to call again; it does not reset state.
int em_init(void);

// Clears every user symbol and re-registers A..Z = 0.
int em_reset(void);

// Runs one input line (may contain several statements). The text Eigenmath
// printed is copied into out (always NUL terminated, truncated with "..." if
// it does not fit) with trailing blank lines removed. Returns the length of
// the text and sets *is_error to 1 when Eigenmath stopped with an error; in
// that case out holds just the message (the leading "Stop: " is dropped).
int em_run(const char *input, char *out, size_t out_cap, int *is_error);

// 1 if name is bound to a value, 0 if it is a free symbol, -1 on error.
int em_is_bound(const char *name);

// Writes the infix text of name's binding to out. Returns its length, or -1
// if name is unbound.
int em_binding_text(const char *name, char *out, size_t out_cap);

typedef void (*em_symbol_fn)(const char *name, void *ctx);

// Calls fn for every user symbol that is currently bound to a value.
void em_each_bound_symbol(em_symbol_fn fn, void *ctx);

// Upper bound on bytes Eigenmath's atom blocks may allocate.
size_t em_heap_limit_bytes(void);

// Sets the angle unit used by cis(x): radians (0) or degrees (1).
void em_set_angle_degrees(int degrees);

// Longest an em_run may take, in milliseconds (0 = no limit). The core checks
// the clock while evaluating, so a runaway expression ends with the error
// "stopped: took too long". Single huge integer operations are not checked.
void em_set_time_limit_ms(unsigned ms);

// Asks a running evaluation to stop. Intended for another thread (a timeout).
void em_interrupt(void);

#endif
