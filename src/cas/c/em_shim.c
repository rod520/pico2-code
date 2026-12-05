// Host glue for the vendored Eigenmath core. The core is included directly so
// the shim can reach its globals; this is the only translation unit built.
#include "eigenmath_core.c"
#include "em_shim.h"

static char *cap_out;
static size_t cap_cap;
static size_t cap_len;
static int cap_error;
static int cap_truncated;

static void
cap_begin(char *out, size_t cap)
{
	cap_out = out;
	cap_cap = cap;
	cap_len = 0;
	cap_error = 0;
	cap_truncated = 0;
	if (cap > 0)
		out[0] = '\0';
}

static void
cap_end(void)
{
	size_t n;
	if (cap_cap == 0)
		return;
	if (cap_truncated && cap_cap > 4) {
		// "..." replaces the tail so the cut is visible
		n = cap_len < cap_cap - 4 ? cap_len : cap_cap - 4;
		strcpy(cap_out + n, "...");
		cap_len = n + 3;
	}
	while (cap_len > 0 && (cap_out[cap_len - 1] == '\n' || cap_out[cap_len - 1] == ' '))
		cap_out[--cap_len] = '\0';
}

// ---- hooks the Eigenmath core expects the host to define (see upstream main.c)

void
printbuf(char *s, int color)
{
	size_t n, room;
	if (color == BLUE)
		return; // trace output
	if (color == RED)
		cap_error = 1;
	if (cap_out == NULL || cap_cap == 0)
		return;
	n = strlen(s);
	room = cap_cap - 1 - cap_len;
	if (n > room) {
		n = room;
		cap_truncated = 1;
	}
	memcpy(cap_out + cap_len, s, n);
	cap_len += n;
	cap_out[cap_len] = '\0';
}

void
display(void)
{
	fmt();
}

void
eval_draw(struct atom *p1)
{
	(void) p1;
	push_symbol(NIL);
}

void
eval_exit(struct atom *p1)
{
	(void) p1;
	stopf("exit is not available");
}

// ---- public API

static int initialized;

static void
run_quiet(const char *src)
{
	static char buf[1024];
	strncpy(buf, src, sizeof buf - 1);
	buf[sizeof buf - 1] = '\0';
	cap_begin(NULL, 0);
	run(buf);
}

static int
register_defaults(void)
{
	char line[16];
	int c;
	run_quiet("tty=1\n");
	run_quiet("log10(x)=simplify(log(x)/log(10))\n");
	for (c = 'A'; c <= 'Z'; c++) {
		line[0] = (char) c;
		line[1] = '=';
		line[2] = '0';
		line[3] = '\n';
		line[4] = '\0';
		run_quiet(line);
	}
	return cap_error ? -1 : 0;
}

int
em_init(void)
{
	if (initialized)
		return 0;
	initialized = 1;
	return register_defaults();
}

int
em_reset(void)
{
	run_quiet("clear\n");
	return register_defaults();
}

int
em_run(const char *input, char *out, size_t out_cap, int *is_error)
{
	static char buf[EM_MAX_INPUT + 2];
	char *stop;
	size_t n;

	n = strlen(input);
	if (n > EM_MAX_INPUT)
		n = EM_MAX_INPUT;
	memcpy(buf, input, n);
	buf[n] = '\n';
	buf[n + 1] = '\0';

	cap_begin(out, out_cap);
	run(buf);
	cap_end();

	if (is_error)
		*is_error = cap_error;

	if (cap_error && out_cap > 0) {
		// Keep only the message: the core echoes the failing input first.
		stop = NULL;
		for (char *p = strstr(out, "Stop: "); p; p = strstr(p + 1, "Stop: "))
			stop = p;
		if (stop) {
			memmove(out, stop + 6, strlen(stop + 6) + 1);
			cap_len = strlen(out);
		}
	}
	return (int) cap_len;
}

int
em_is_bound(const char *name)
{
	struct atom *p;
	if (setjmp(jmpbuf))
		return -1;
	p = lookup((char *) name);
	if (!isusersymbol(p))
		return 0; // keywords are never plain values
	return get_binding(p) != p;
}

int
em_binding_text(const char *name, char *out, size_t out_cap)
{
	struct atom *p, *b;
	if (setjmp(jmpbuf))
		return -1;
	p = lookup((char *) name);
	if (!isusersymbol(p))
		return -1;
	b = get_binding(p);
	if (b == p)
		return -1;
	cap_begin(out, out_cap);
	print_infixform(b);
	cap_end();
	return (int) cap_len;
}

void
em_each_bound_symbol(em_symbol_fn fn, void *ctx)
{
	int i;
	struct atom *p;
	for (i = 0; i < 27 * BUCKETSIZE; i++) {
		p = symtab[i];
		if (p == NULL || !isusersymbol(p))
			continue;
		if (binding[i] == NULL || binding[i] == symbol(NIL) || binding[i] == p)
			continue;
		fn(p->u.usym.name, ctx);
	}
}

size_t
em_heap_limit_bytes(void)
{
	return (size_t) MAXBLOCKS * BLOCKSIZE * sizeof(struct atom);
}

void
em_interrupt(void)
{
	interrupt = 1;
}
