# setu — development overview

> setu (सेतु — *bridge*) is the AGNOS **native display-protocol contract
> lib** — the wire between GUI clients and the `aethersafha` compositor. Its
> messages are **only** pixel / input / surface-lifecycle **types**; alongside
> them it ships a pure wire **codec**, the shared-buffer present path and the
> one transport every client shares. It is **agent-free by design**.

## Why setu exists

The sovereign desktop narrows to one seam: the (complete) dhancha client ↔
the (running) aethersafha compositor. The founding architectural decision
(see the design proposal,
`agnosticos/docs/development/planning/native-display-protocol.md`) is **two
planes, not one**:

- **DISPLAY plane — `setu`** (this repo): pixels, input, surface lifecycle.
  **Zero agent-awareness.** This is what keeps the desktop AI-optional by
  construction.
- **AGENT plane** — aethersafha as a `bote` MCP host (a *separate*
  endpoint, gated by `t-ron`, driven by `daimon`). Surfaces exposed as MCP
  resources, drive-verbs as MCP tools. This shares **no wire and no message
  type** with setu.

Putting the agent story anywhere near the display wire would couple "the OS
stands on its own with zero AI" to an agent runtime. The split makes that
impossible by construction: a plain GUI app speaks only setu.

## What's in the lib

The contract (types + a pure codec) plus the one transport every consumer
shares, so the wire and its framing each have a single definition.

| Module | Role |
|---|---|
| `src/error.cyr` | `SetuErr` — the shared error vocabulary (`SETU_OK` / `_ERR_OOM` / `_ERR_BADMSG` / `_ERR_SHORT` / `_ERR_UNSUPPORTED` / `_ERR_OTHER`). |
| `src/proto.cyr` | `SetuMsgKind`, the `SetuMsg` record `{ kind, argc, args[8] }`, per-kind constructors, the expected-argc table, validation, and `setu_title_into` / `setu_title_take`, the two ends of a title in pieces. |
| `src/keys.cyr` | `setu_key_char`: what a key's number types. `setu_key_held`: the modifier bits of a key event, from the eight modifier keys. |
| `src/codec.cyr` | `setu_encode` / `setu_decode` / `setu_encoded_len` + the LE i64 byte marshalling. Pure, allocation-light, bounds-checked. |
| `src/buf.cyr` | The shared-buffer present path: pixels travel out-of-band, keyed by an integer id (agnos kernel shm; a `/dev/shm` file on Linux). On Linux the name is untrusted ground (0.8.13): the create is `O_EXCL` and skips a name that exists, and the reopens are `O_NONBLOCK \| O_NOFOLLOW` and accept only a regular file, judged on the descriptor they opened. When a buffer goes is `client.cyr`'s business. |
| `src/client.cyr` | The reference transport every client uses: the `#97` channel band on agnos (the compositor endows the channel at spawn), AF_UNIX `SOCK_SEQPACKET` on Linux, where it also provides the listen / accept side. Every read that waits takes a deadline (`setu_read_blk_ms` / `setu_read_msg_ms`; the defaults are 8 s on agnos and none on Linux), and every socket it opens on Linux is close-on-exec. The `SetuClient` handle holds one shared buffer, and for a while the ones that a resize replaced (below). It also keeps the title and the cursor that the program set, and sends them when the desktop can take them. |

### A resize and the buffer it replaces

A `COMMIT` tells the compositor to open the buffer that the last `ATTACH`
named. It may do so long after the client sent it, so a buffer may go only when
no unread `COMMIT` can name it. `setu_client_present` therefore sends `ATTACH`
and `COMMIT` for the new buffer first, and if either cannot be sent it frees the
new buffer and keeps the old one.

On Linux the replaced buffer then goes on a list in the client's handle.
Nothing on the wire says that a record was taken, so setu asks the socket:
`ioctl(SIOCOUTQ)` answers 0 once the other end has received every record. Each
present asks at its start and again just before its `ATTACH`, and each idle
`setu_client_poll_input` asks too, but only while the list holds something. A 0
frees the whole list. The second question is there because making and filling
the buffer is most of a present: a compositor that reads in that time has taken
everything, and the next present would find a `COMMIT` unread again.

The list holds `SETU_OLD_MAX` (32) buffers, as many as the resizing presents in
the 64 records aethersafha takes in one frame. It empties only on a 0, so it
counts the new sizes since the last 0 and not the unread records: a client that
outruns its compositor can fill it even when few records wait each time setu asks.
When it is full a resize answers -45 and sends nothing, and the client gets its
size by asking again once the compositor has caught up. Freeing the oldest
instead could take away the buffer the compositor opens next.

A client that dies without `setu_client_close` leaves its buffers in `/dev/shm`,
now up to 33 in a row. A later process with the same pid counts its ids from 1
again, so `setu_buf_create` skips up to `SETU_BUF_CREATE_TRIES` (256) taken
names in one call, enough for what seven such clients leave.

**On agnos the list goes by time.** A channel cannot be asked what was received.
The compositor takes `COMMIT`s at the start of a frame and copies the pixels near
its end, so a slot that was freed right after the `COMMIT` could go in between,
and the window had no content in that frame. A replaced slot therefore stays for
250 ms (`SETU_OLD_KEEP_MS`), longer than a frame of a slow desktop, and the next
present or idle poll after that frees it. A slot is one of 16 for the whole
system, so a client keeps two at most (`SETU_OLD_SLOTS`): a third takes the place
of the oldest, whatever its age. With the held one and the new one that makes
four in the middle of a present. When all 16 are in use, the waiting ones go at
once and it is tried again, so no size is refused for what is only kept. A size
that there is no slot for is another matter: without a graphics card none holds
more than 2 MB. The kernel gives the same answer to both, so setu tries the
smallest size too, and if that can be had, what waits stays.
`setu_client_has_room` asks the same way without presenting, for a client that
would draw a smaller frame.

A client that sleeps until its connection has something to read would keep its
last replaced slots for as long as it sleeps. `setu_client_due` says how many
milliseconds until one may go (-1 = none waits), and a poll then frees it. On
Linux it is always -1.

Which rule counts is a variable, `SETU_OLD_BY_TIME`, and not an `#ifdef` around
the code. `kept_slot_test` sets it on Linux, so CI runs agnos's rule, with files
in place of the kernel's slots. That agnos has it on is checked in the source, by
`scripts/check-slots-kept-on-agnos.sh`.

### Module order

`[lib].modules` in `cyrius.cyml` (what `cyrius distlib` concatenates into
`dist/setu.cyr`, includes stripped) and the include list in `src/lib.cyr`
share one dependency order: `error` (no deps) → `proto` → `keys` (uses
`proto`'s key bits) → `codec` (uses `error` and `proto`) → `buf` (stdlib only) → `client` (uses `proto`, `codec` and `buf`).
Stdlib includes live only in `src/lib.cyr`, which is what keeps the
concatenated bundle compile-clean. Reorder or add a module in both places
together, then re-run `cyrius distlib` and confirm the bundle still
compiles.

### The wire

```
  [ kind ][ argc ][ arg0 ] ... [ arg(argc-1) ]    little-endian i64 words
```

`(2 + argc) * 8` bytes. `argc` is validated against the per-kind table
**before** it sizes any read, so a forged frame cannot drive an
out-of-bounds arg loop. `setu_decode` treats input as **untrusted** — every
read is bounds-checked; short / bad-argc / unknown-kind frames return a
negated `SetuErr`, never a partial message.

### Message ABI (frozen for 0.x)

| Kind (value) | Dir | Args |
|---|---|---|
| `SETU_HELLO` (1) | C↔S | version, role |
| `SETU_CREATE_SURFACE` (2) | C→S | w, h, flags |
| `SETU_SURFACE_CREATED` (3) | S→C | id |
| `SETU_CONFIGURE` (4) | S→C | id, w, h, state |
| `SETU_ATTACH` (5) | C→S | id, w, h, stride, fmt, buf_id |
| `SETU_COMMIT` (6) | C→S | id |
| `SETU_CLOSE` (7) | C↔S | id |
| `SETU_INPUT_KEY` (8) | S→C | id, usage, state (`SetuKeyState`, below); `setu_key_char` (`src/keys.cyr`, since 0.12.0) says what a usage types |
| `SETU_INPUT_PTR_MOVE` (9) | S→C | id, x, y |
| `SETU_INPUT_PTR_BTN` (10) | S→C | id, button, state |
| `SETU_INPUT_FOCUS` (11) | S→C | id, focused |
| `SETU_INPUT_PTR_SCROLL` (12) | S→C | id, delta (signed; + = wheel-up) |
| `SETU_CLIP_OFFER` (13) | C↔S | id, serial, bytes (0 = there is nothing) |
| `SETU_CLIP_ASK` (14) | C↔S | id, serial, offset, bytes |
| `SETU_CLIP_TEXT` (15) | C↔S | id, place (serial << 32 \| offset), four words with 32 bytes of text |
| `SETU_THEME` (16) | S→C | id, four words with the theme's name (32 bytes, 0 behind its end) |
| `SETU_CAPS` (17) | S→C | id, what the desktop can (`SetuCap` bits) |
| `SETU_TITLE` (18) | C→S | id, place (serial << 32 \| bytes << 16 \| at), four words with 32 bytes of the title |
| `SETU_CURSOR` (19) | C→S | id, shape (`SetuCursor`) |

`CREATE_SURFACE`'s flags are how a client asks for something. A compositor passes over a flag that it does not know.

| Flag | Asks for |
|---|---|
| `SETU_SURF_FULL_KEYS` (1) | presses and releases; without it presses alone, and `state` is 0 |
| `SETU_SURF_PREMULTIPLIED` (2) | blending per pixel |
| `SETU_SURF_CLIPBOARD` (4) | the clipboard, and Ctrl with C, X, V and A |
| `SETU_SURF_THEME` (8) | the theme's name |
| `SETU_SURF_CHORDS` (16) | every key with Ctrl that the desktop does not keep, and what is held with every key |
| `SETU_SURF_CAPS` (32) | to be told what the desktop can do |

`SETU_INPUT_KEY`'s `state` on a surface with `FULL_KEYS`: 1 the key is down, 2 Ctrl, 4 Shift, 8 Alt and 16 Super are held.
Without `CHORDS` there are only 1, and 2 for the clipboard's keys with `CLIPBOARD`.

**The clipboard (13 to 15, since 0.10.0)** goes only to and from a surface that was created with
`SETU_SURF_CLIPBOARD` (4). Who has text offers it; who wants it asks for some of it from an offset on, and
again from where that ends. The receiver sets the pace, because agnos drops the oldest record of a full
channel: a text sent at once would push keys out of it, and lose its own beginning. A piece says where it
belongs, because one can be missing. No shared buffer is used, since any process can read those by their number.
How much is asked for at once, who may ask, and what is kept is not setu's:
[takhti](https://github.com/MacCracken/takhti) has both ends.

The flag also asks for Ctrl with C, X, V and A, which arrive as `SETU_INPUT_KEY` with `SETU_KEY_CTRL` (2)
beside `SETU_KEY_DOWN` (1) in the last argument. A compositor that does not know the flag passes it over and
never sends an offer, which is how a client learns whether there is a clipboard.

**The theme (16, since 0.11.0)** goes only to a surface that was created with `SETU_SURF_THEME` (8). It names what the
desktop shows, by the name rupa has for it, and a program that does not know the name keeps the theme it has. It comes once
ahead of `SETU_SURFACE_CREATED` and again with every change. A program that wants to draw its first frame in that theme makes
its surface with `setu_client_open`, before it draws, instead of leaving that to the first present. A compositor that does not
know the flag never sends one, and `setu_client_theme` stays empty.

**What the desktop can (17)** is one record ahead of `SETU_SURFACE_CREATED`, and only for a surface with `SETU_SURF_CAPS`: a
client that does not know the kind takes it for a wrong answer, and its window never opens. The bits are `SETU_CAP_CHORDS` (1),
`SETU_CAP_TITLE` (2) and `SETU_CAP_CURSOR` (4). A compositor puts them together from what it does; setu has no constant for all
of them, or one that only moved its setu tag would claim what it cannot. An older compositor says nothing, and that is the
answer: `setu_client_can` is 0 for everything. It also comes in any order with the theme.

**Keys with Ctrl.** `setu_client_request_chords` sets `CHORDS`, `FULL_KEYS` and `CAPS`. A compositor treats a surface with
`CHORDS` as one with `FULL_KEYS`. Every key event then says which modifiers are held: presses, releases, bare keys and the
modifier keys' own, there after the change. A window that gets the keyboard while Shift is held never saw Shift go down, and on
agnos an event can be lost, so the word is what counts. Which keys the desktop keeps for itself is its own to say; aethersafha
has them in its client contract.

**The title (18)** is UTF-8, 128 bytes at most, and goes in pieces of 32, because a record holds 64 bytes. ⛔ Any piece can be
missing: agnos drops the oldest record of a full channel and does not say so. So each piece has the serial and the length of its
title and where it belongs. `setu_title_take` gives a title out when every piece of it came in its place, and otherwise nothing,
so half a title is never shown, nor one made of two. A title of 0 bytes takes it away. What it is made of is for the compositor
to look at: line ends, control characters and bytes that are no UTF-8 all pass.

**The cursor (19)** is the arrow (0), the text cursor (1), the hand (2) or none (3), over the window's own content. A compositor
shows the arrow for a number that it does not know.

setu keeps both in the client's handle. `setu_client_set_title` and `setu_client_set_cursor` may be called at any time and never
wait: before there is a window they go out behind `SETU_SURFACE_CREATED` and ahead of the first frame, and what found no room goes
out with an idle `setu_client_poll_input`, a title always from its start and under a new serial. The same title again sends
nothing. ⛔ To a desktop that did not say that it can, nothing is ever sent: an older one passes over each such record, but stops
reading that client for the frame. Whenever the window gets the keyboard, what was ever set is sent once more, five records at
most, so a title that agnos lost is put right at the next focus.

**The close (7)** goes both ways. The desktop's asks the client to end. The client's, which `setu_client_close` sends before it
frees its buffers, says that it is done with its window. aethersafha up to 0.19.8 takes the latter for an error and does what it
does when the connection ends, on both targets.

**`SETU_ATTACH` names a shared buffer; no fd is passed.** The present path
keeps pixels off the wire, and there is no `SCM_RIGHTS`. `buf_id` (arg5,
`setu_attach_buf`) is the integer id of a kernel/OS-owned buffer from
`src/buf.cyr` — agnos kernel shm (`sys_shm_*`), `/dev/shm/setu-buf-<id>` on
Linux — that the client writes and the compositor reads by id; a plain
integer crosses both transports unchanged. `buf_id = 0` is the legacy inline
form (`setu_attach`): pixels follow the frame. It is retired, since setu sends
at most 64 bytes per record on both targets and no real surface fits; the
client never sends it and aethersafha refuses it. The connection fd belongs to
`client.cyr`.

## What setu is NOT

- **Not a compositor.** setu ships the transport primitives and the client
  every app uses; surface management, compositing and input routing live in
  aethersafha.
- **Not agent-aware.** No MCP / bote / t-ron / daimon concept. Introspection
  and drive-verbs ride the separate agent plane.
- **Not the paradigm.** Window/interaction model (tiling vs floating) is a
  compositor UX call; setu is paradigm-agnostic — it moves surfaces, buffers,
  and input, nothing more.

## Building & testing

```bash
cyrius deps                                            # resolve stdlib into lib/
cyrius build programs/smoke.cyr build/setu-smoke        # link-check
cyrius build programs/codec_test.cyr build/codec_test   # a RUN test
./build/codec_test                                      # exit 0 = PASS
cyrius distlib                                          # regenerate dist/setu.cyr + dist/setu.deps
cyrius distlib --check                                  # is the committed dist/ current? (writes nothing)
```

setu is a library, so there is no CLI binary. `[build].entry` is
`programs/smoke.cyr`, which links the whole include chain and prints a
banner: `cyrius build` proves `src/lib.cyr` parses and links. It calls
nothing, so DCE hides an undefined function in the transport;
`programs/reach_test.cyr` makes every transport entry point reachable so
that case is a build error.

Testing is headless RUN tests, the sadish/dhancha discipline. CI builds
`smoke.cyr` and every `programs/*_test.cyr` for Linux and `--agnos`, and
runs the tests on Linux. The `codec_test` RUN suite round-trips every
kind (encode→decode, assert kind + argc + args identical, incl. signed /
large args) and asserts the parser rejects a truncated frame, a bad-argc
frame, and an unknown kind. This is the proof the contract holds.
`read_deadline_test` measures the read deadlines against forked peers and
takes about 9 s, most of it one check that the Linux default is still waiting
past the agnos default (8 s). It arms a 60 s watchdog, because a regression
there is a hang rather than a wrong answer. `buf_safety_test` plants a FIFO, a
symlink, a directory, a leased file, a short file and a stale file at buffer
names and times each refusal. It arms a 30 s watchdog for the same reason,
which also removes what it planted. `resize_test` plays both ends of a
connection in one process, so it decides which records the compositor has taken
when the client presents its next size, and checks every buffer's bytes. One
check has a second process take the records while a present makes its buffer. It
also presents past the names that seven crashed clients leave.
`zero_alloc_test` reads the allocator's own count (`alloc_used()`) around 10,000
calls of each per-message and per-frame function over a real connection, and
requires 0 bytes. `title_test` spells out the bytes of `SETU_CAPS`, `SETU_TITLE`
and `SETU_CURSOR`, tries every loss of the pieces of one to three titles in a
row, and sends the receiver every place and every length there can be, with its
record between two guards. `tell_test` is a client against an older desktop, a
new one, one that reads nothing and one that has gone. `kept_slot_test` is
agnos's rule for a replaced slot.

`tell_test` and `kept_slot_test` hold both ends of a connection
(`programs/both_ends.cyr`), so they run on agnos too, over a real channel and
against the kernel's own slots, as `title_test`, `codec_test`, `keys_test` and
`client_test` do. CI only builds them for agnos. To run them there, put them on
a disk image with a program that starts one after the other as `/bin/agnsh`, as
agnos's `scripts/smoke/chan-ring3-smoke.sh` does with its own.

`cyrius coverage` counts the RUN programs through `[coverage] programs` in
`cyrius.cyml`. It counts the functions they name, not what runs.

Commit `dist/` exactly as `cyrius distlib` writes it. CI fails if either
file differs from a fresh regeneration (`cyrius distlib --check`), if the
bundle does not compile, or if `programs/reach_test.cyr` cannot be built
against the bundle with `--no-deps`, for Linux and for agnos. That last check
is what proves `dist/setu.deps` is enough: without `--no-deps` the manifest's
leaves are auto-prepended and hide a short sidecar.

### Toolchain

The pin is `[package].cyrius` in `cyrius.cyml`; CI and the release workflow
install exactly that version. `lib/` is vendored from the pinned toolchain's
stdlib by `cyrius deps` (or `cyrius lib sync --full` locally) and is not
committed.

⚠ Until 0.8.13 the pin was kept matched to dhancha, setu's primary consumer.
Since 0.8.14 it is setu's own: at 0.9.2 setu is on 6.7.24, and so are aethersafha
and thoth, while dhancha, puka, crab, jalwa and cyrius-doom are on 6.7.18. Each
compiles `dist/setu.cyr` from source on its own pin, so nothing forces them to
move, but setu's CI proves the bundle on its own pin only. At 0.9.2 all seven
were built by hand on their own pins, for Linux and agnos, against this bundle.

`src/` may use what the lowest of those pins compiles, which is 6.7.18. Until
0.9.1 it was held to 6.6 syntax, because dhancha, puka and crab were on 6.6.6 and
a lone `!` there compiled `if (!x)` as `if (x)` without a word. No published
consumer is below 6.7.18 any more (2026-12-24). Newer syntax than the lowest pin
waits, and so does a stdlib function that only a newer cyrius has.

### Dependencies

Cyrius stdlib only, no external libs. The declared set is `[deps].stdlib`
in `cyrius.cyml`: the 12 leaves setu's own builds and tests have in scope.
What consumers are told is narrower. Since cyrius 6.6.18, `cyrius distlib`
derives `dist/setu.deps` by compiling the bundle on six targets, and writes the
same leaves into `dist/setu.cyr` as a `# Requires` block: `syscalls`, `alloc`,
`string`, `fmt`, `io` and `chrono`. Neither `[deps].stdlib` nor the includes in
`src/lib.cyr` reach it. The wire codec needs none of it: little-endian
marshalling uses the `load8` / `store8` builtins.

`cyrius distlib` warns that 8 names stay undefined on x86_64-windows
(`O_CLOEXEC`, `O_NONBLOCK`, `EEXIST`, `EAGAIN`, `EINTR`, `sys_fstat`,
`sys_unlinkat`, `sys_accept4`). That is expected: setu has no Windows arm. The
warning does not change distlib's exit status.

| Module | What setu uses it for |
|---|---|
| `string` | `strlen`: error names, banners, socket paths. `memset`, `memcpy` and `memeq`: a new client's record and its title. |
| `fmt` | `fmt_int_buf`: the `/dev/shm/setu-buf-<id>` path (`buf.cyr`, Linux). |
| `alloc` | `alloc` / `alloc_init`: message records from the constructors, client state, and the one-time buffers of connect, listen, the first poll and the first present. Since 0.8.13 no per-message or per-frame call allocates; their frame buffers are function-local. `zero_alloc_test` reads `alloc_used()`. |
| `io` | `getenv`: `$SETU_SOCKET` on Linux, `AGNOS_CHAN` on agnos. On agnos `io.cyr` delegates to `args_agnos.cyr`'s `_agnos_getenv` (agnos has no `/proc`), and since cyrius 6.6.6 includes that file itself. |
| `syscalls` | AF_UNIX `sys_socket` / `sys_connect` / `sys_bind` / `sys_listen` / `sys_accept4` / `sys_recvfrom` / `sys_unlinkat`, `fd_wait_ready` (the poll(2) in which a Linux read waits), `sys_ioctl` (`SIOCOUTQ`) and `EAGAIN` / `EINTR` (Linux); `sys_open` / `sys_fstat` with the per-arch `O_*` flags (`O_NOFOLLOW` differs between x86_64 and arm64, and is named in the stdlib since cyrius 6.6.4), `STAT_MODE` / `STAT_SIZE`, `EEXIST`, `sys_getpid`, `sys_ftruncate` and `sys_unlink` for the `/dev/shm` buffers (Linux, 0.8.13); the `sys_chan_*` channel band, `sys_shm_*` buffers and the read-deadline clocks `sys_uptime_us` / `sys_uptime_ms` (agnos); `SYS_WRITE` / `SYS_EXIT`. |
| `chrono` | `clock_now_ns`: the monotonic clock behind the Linux read deadline (0.8.12), included from `src/lib.cyr`. `read_deadline_test` also times the reads with `clock_now_ms` and paces its peers with `sleep_ms`; `buf_safety_test` times its refusals with `clock_now_ns` and paces its watchdog with `sleep_ms`. It backed the agnos read-retry sleep until 0.8.2 and was unreferenced from then until 0.8.12. |
| `args` | `argc()` / `args_init()` in `programs/reach_test.cyr`, `programs/unix_transport_test.cyr`, `programs/read_deadline_test.cyr`, `programs/buf_safety_test.cyr`, `programs/resize_test.cyr`, `programs/zero_alloc_test.cyr`, `programs/tell_test.cyr` and `programs/kept_slot_test.cyr`. Before cyrius 6.6.6 it was also what put `_agnos_getenv` in scope for `io`'s `getenv` on agnos. |
| `vec`, `str`, `assert`, `result`, `net` | ⚠ Not referenced by setu's own code, and every build is clean with them undeclared (measured at 0.8.10). `vec` and `result` are compiled in regardless, because `fmt` and `io` include them. `net` and `result` served the TCP transport removed in 0.8.4; `vec` / `str` / `assert` date from the scaffold. They stay declared until a deliberate prune. None is in `dist/setu.deps` since cyrius 6.6.18, so a prune no longer changes what consumers are told to declare; for `vec` / `str` / `assert` it still means removing their `src/lib.cyr` includes, or setu's own build keeps compiling them in. |

## Roadmap

- **Current.** Full message ABI (19 kinds) + pure codec + RUN tests, the
  shared-buffer present path, and the reference transport on both targets:
  the `#97` channel band on agnos, AF_UNIX `SOCK_SEQPACKET` on Linux. How it
  got here is in `CHANGELOG.md`.
- **Next — contract-driven.** setu grows only if the *contract* needs a new
  field or kind (e.g. a format, or which layout a keyboard has), appended without
  renumbering, as `SETU_INPUT_PTR_SCROLL` was in 0.8.8.

- **Open — a read on agnos that sleeps.** On agnos `setu_read_blk_ms` spins
  until its deadline, because `chan_recv` never waits. Since agnos 1.57.18 epoll
  can watch a channel, and since cyrius 6.7.22 the stdlib's `fd_wait_ready` waits
  on it there with a time limit and answers -38 on an older kernel. What is left
  is to call it, keep the spin for -38, and show on agnos that the peer still
  gets to run and that the one epoll fd it holds for the process is acceptable to
  every client.

## Relationship to other repos

- **aethersafha** (compositor) and its clients — **dhancha** (widget toolkit),
  **puka** (terminal), **crab** (file manager), **jalwa** (media player),
  **thoth** and **cyrius-doom** — all compile setu, so the wire has exactly one
  definition.
- Design rationale: `agnosticos/docs/development/planning/native-display-protocol.md`
  (§2 = setu scope, §5 = lib intent); `dhancha/docs/development/sovereign-desktop.md`;
  the Wayland-refusal rationale in `agnosticos/docs/design-patterns.md`.
