# Eigenmath and scripting direction

These are design goals, not an implementation commitment. The scripting language should be a small orchestration layer that can call Eigenmath, call calculator/UI services, and return values across those calls.

An Eigenmath result should remain a typed value in the script runtime, not be printed and reparsed as text. Scripts should be able to accept, store, pass through UI calls, and return such values. For example:

```text
fn show_and_return(value) {
    ui.show(value)
    return value
}

let answer = show_and_return(math.evaluate("..."))
```

The syntax is illustrative. The math engine owns symbolic evaluation; scripts provide control flow and glue. Math and UI should be separate host APIs so Eigenmath does not depend on the UI, while a script can interleave calls to both.

The integration needs an explicit value and lifetime boundary. Investigate whether Eigenmath values can be held through a stable typed handle or wrapper, and define ownership, errors, and any conversions before implementing the language. Do not silently coerce symbolic values to floating point or strings. UI functions that only display a value may format it, but should not change the value returned to the script.

Before targeting the RP2350, check Eigenmath's license, C/Zig integration, allocation and stack behavior, and provide limits for script execution and memory use. Prototype the value bridge on the desktop first, including passing a result through a UI call and returning it unchanged.

## Status of the first integration

The REPL milestone vendors Eigenmath (upstream commit `7fd263512b89458393cd3238fda05994af3efb67`, BSD 2-Clause) into `src/cas/c/`. Findings so far:

- **API.** `run(char *)` evaluates input; results and errors come back through a host-defined `printbuf(char *, int color)`. Errors use `setjmp`/`longjmp` inside the core, so the shim (`em_shim.c`) is the only code that touches them.
- **Values are text for now.** `cas.Result` holds the printed text, not a typed handle. The goal above (typed values, passed through UI calls unchanged) is not met yet; `Result` is opaque so a handle can replace it.
- **1D output.** Binding `tty=1` makes Eigenmath print infix text. Clearing `tty` gives its 2D ASCII layout, which is the starting point for typeset output later.
- **Memory.** Atoms come from fixed blocks (`BLOCKSIZE` × `MAXBLOCKS`), capped at 8 blocks (about 1.9 MB with 24-byte atoms). Bignums and some buffers still use `malloc`, so a custom allocator is not in place. The evaluation stack is a 100,000-pointer static array.
- **Limits.** `interrupt` is checked in `eval.c`, so a timeout thread can call `em_interrupt()`; nothing does yet, so a runaway computation freezes the UI.
- **Missing commands.** This Eigenmath has no `factor`, `expand` or `subst`; `eval(f, x, v)` substitutes, and polynomials expand during evaluation.
- **State.** Everything is global and single-instance. Tests share one engine and start from `reset()`.
