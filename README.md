# Calculator Sokol starter

A Zig + Sokol desktop simulator and future RP2350 firmware project.

## Locked decisions

- Virtual LCD: 320 × 240 (4:3), RGB565 in the eventual controller emulator.
- The LCD is 320 × 240.
- The desktop simulator opens an unbroken 692 × 240 presentation: 320 × 240 LCD at left and 372 × 240 on-screen keypad at right.
- The desktop keypad is a visual simulator panel, not part of the LCD or native hardware UI.
- The keypad mirrors the 60-switch CSV layout: 6 columns × 10 rows.
- The desktop window is resizable and letterboxes the combined simulator presentation.
- Keyboard simulation supports both typed characters / physical-key mapping and clickable on-screen keys.
- The desktop build uses Sokol. Sokol must not leak into shared calculator or display-controller code.
- The hardware build will later replace the simulation bus with the RP2350B parallel GPIO bus.

## Requirements

- Zig 0.17.1
- A desktop toolchain supported by Sokol.
- On Linux, Sokol's documented X11/audio development packages may be required.

## Fetch Sokol

From this directory:

```sh
zig fetch --save=sokol git+https://github.com/floooh/sokol-zig.git
```

This writes the exact fetched package hash into `build.zig.zon`. Commit the resulting manifest so builds are reproducible.

## Build and run

```sh
zig build run
```

Build without launching:

```sh
zig build sim
```

Run the native placeholder:

```sh
zig build run-native
```

Run tests:

```sh
zig build test
```

## Pico memory budgets

The 320 × 240 RGB565 display surface is 153,600 bytes. The simulator checks this
against the RP2350's 520 KiB SRAM and 8 MiB PSRAM limits in `src/memory.zig`.

- Keep the full RGB565 framebuffer in PSRAM.
- Keep frequently changed state, input state, and UI controls in SRAM.
- Keep generated font bitmaps and other read-only assets in flash or PSRAM.
- Add new long-lived or frame-sized allocations to `src/memory.zig` before using them.

## Simulator UI

- The 320 × 240 LCD uses one RGB565 framebuffer, redrawn by dirty region (status, history, edit line, soft keys, border).
- The 372 × 240 side panel uses the 60-key CSV layout and relabels itself for the active modifier layer.
- Iosevka Fixed is rasterized once into a glyph atlas (`src/ui/text.zig`); drawing never allocates.
- The LCD and keypad move together as one 692 × 240 presentation when the window scales. It opens at 2×.
- Mouse clicks on the side panel generate the same logical key presses as the keyboard, and the clicked key flashes.

### Keyboard

Printable characters you type go straight into the edit line. Other keys map to switches:

| Key | Switch |
|---|---|
| Enter / Backspace / Esc | ENTER / BKSP / ESC |
| Arrows, Home | UP, DOWN, LEFT, RIGHT, HOME |
| F1–F4 | SEL1–SEL4 (soft keys) |
| F5 / F6 / F7 | SHIFT / ALPHA / CTRL |
| F8 / F9 / F10 | MENU / VARS / STO> |

## REPL

Type an expression and press ENTER. Plain input goes to [Eigenmath](https://github.com/georgeweigt/eigenmath) unchanged; `cas:` commands are translated first (`src/cas/commands.zig`):

| Command | Eigenmath |
|---|---|
| `cas:simplify(e)` | `simplify(e)` |
| `cas:diff(f, x)` | `d(f,x)` |
| `cas:integral(f, x)` | `integral(f,x)` |
| `cas:defint(f, x, a, b)` | `defint(f,x,a,b)` |
| `cas:roots(p, x)` | `roots(p,x)` (rational roots only) |
| `cas:solve(a = b, x)` | built on Eigenmath algebra, see below |
| `cas:nroots(p, x)` | `nroots(p,x)` |
| `cas:taylor(f, x, n, a)` | `taylor(f,x,n,a)` (defaults: x, 5, 0) |
| `cas:subst(e, x, v)` | `eval(e,x,v)` |
| `cas:expand(e)` | evaluates `e` (Eigenmath expands polynomials itself) |
| `cas:float(e)`, `cas:rationalize(e)` | same name |

Where the variable is omitted it defaults to `x`. Results are 1D text for now.

### Variables

- `A`–`Z` are numeric registers, default 0, and are never symbolic.
- Lowercase single letters and names that are not yet defined are CAS symbols. Only those may be the variable of a `cas:` command; `cas:diff(A^2,A)` or a variable that currently holds a value is rejected.
- `a=3` assigns. `ANS` inserts `last`. `STO>` inserts a store marker (drawn as `→`): `5+1 » B` evaluates to `B = 6` and stores 6 in `B`; with nothing before the marker it stores the last answer. The next letter after `STO>` comes out capital (a register).
- `VARS` lists variables. ENTER inserts the selected name, CTRL then BKSP clears it.

### Modifiers

SHIFT and ALPHA are one-shot: tap, then press a key. Tapping again cancels. CTRL is the lock key and is itself never locked: CTRL then ALPHA (or SHIFT) locks that modifier. Tap the locked key, or CTRL then it, to unlock. ESC and ON clear everything.

The LCD border shows what is active: orange SHIFT, light blue ALPHA, light green CTRL. Combinations split the ring into equal clockwise segments, and locks use a thicker ring.

ALPHA types a–z in alphabetical order, left to right and top to bottom across the keypad (number keys included); SHIFT+ALPHA types A–Z (registers). ENTER with SHIFT evaluates numerically; CTRL+ENTER inserts the selected result. UP/DOWN select an earlier entry and ENTER pulls its input back into the edit line. MENU flips the soft-key page. TRIG opens a menu of trig and hyperbolic functions (arrows, ENTER inserts). A missing closing `)` is added when you press ENTER.

CTRL shortcuts (no ALPHA needed): CTRL+a select all, c copy, x cut, v paste, z undo; CTRL+k opens the catalog of commands and functions; CTRL+x² opens the mode screen (angle unit radians/degrees, colors later; the angle unit is stored and shown but not applied to results yet).

Editing keys: SHIFT+LEFT/RIGHT extend the selection by one character, SHIFT+UP/DOWN select to the start/end of the line, CTRL+UP/DOWN jump to the start/end. On a physical keyboard, held Shift/Ctrl with the arrow keys act as those modifiers, and Ctrl+A/C/X/V/Z/K work directly.

`cis(x)` is cos(x) + i sin(x) in the angle unit from the mode screen (CTRL+x²): `cis(90)` is `i` in degrees. SHIFT+cis wraps the line as `cas:polar(z)`, which shows `r∠θ` with θ in the current unit. The unit only affects `cis` and polar results; `sin`/`cos`/`tan` are still radians.

Evaluations stop after 5 seconds with "stopped: took longer than 5 s" (checked between Eigenmath evaluation steps, so one huge integer operation can still overrun).

`cas:solve(equation, x)` returns a single value or a vector `(a,b)`, and can solve for one variable in terms of others (`cas:solve(y=2*x+1)` gives `1/2 y - 1/2`).
- Polynomials: exact up to degree 2 (symbolic coefficients, complex and irrational roots). Even polynomials such as `x^4-5x^2+4` are solved in x². Otherwise rational roots from `roots` are divided out and the rest solved exactly, with `nroots` decimals as the fallback (degree up to 6).
- One function of x (`cos(x)=1/2`, `exp(x)=2`, `sqrt(x)=2`, `1/x=2`): substitute the function, solve the polynomial, invert, repeat. Candidates are checked by substitution, so extraneous roots drop out. Trig answers are principal values (sin and cos give both solutions within one period).
- Anything else (`cos(x)=x`, `sin(x)+cos(x)=0`) falls back to a numeric scan for real roots in [-30, 30] and prints decimals; it can miss roots that touch zero without crossing.

## Tests and snapshots

```sh
zig build test
```

`src/tests.zig` is the single test root. To look at the UI without opening the simulator, render a scripted session to an image:

```sh
zig build snapshot -- out.ppm "cas:diff(x^2*sin(x),x)" "a=3" --shift
```

Each quoted argument is typed and ENTER pressed (end it with `;` to leave it unsent); `--shift`, `--alpha`, `--ctrl`, `--lock-alpha`, `--vars`, `--sto`, `--up` and `--menu` press those keys.

## Architecture planned after milestone 1

```text
calculator application
        |
  platform-neutral APIs
        |
  +-----+-----------------------+
  |                             |
desktop simulation          RP2350B firmware
  |                             |
ILI9342C command bus         parallel GPIO bus
  |                             |
controller emulator          E26RE-RW300-N
  |
RGB565 framebuffer
  |
Sokol texture presentation
```

The ILI9342C command driver should be shared. Only the bus implementation changes:
- simulation bus: feeds command/data writes into the controller emulator;
- hardware bus: emits the required 9-bit parallel transfers to the physical display.

Sokol only presents the emulator framebuffer. It does not implement the ILI9342C protocol.

Eigenmath's C source is vendored in `src/cas/c/` (BSD 2-Clause, see its `LICENSE`) and built with Zig's C compiler; `vendor.sh` there regenerates it from an upstream checkout. Its atom heap is capped by `MAXBLOCKS` (see `src/memory.zig`). See [Eigenmath and scripting direction](docs/eigenmath-scripting.md) for exploratory integration goals.

## Next milestone

Add:
1. `display/bus.zig` — small command/data write interface;
2. `display/ili9342c.zig` — shared controller driver;
3. `display/sim/controller.zig` — command interpreter and RGB565 framebuffer;
4. LCD texture upload and presentation.

Do not add the hardware backend until the simulated command path is testable.
