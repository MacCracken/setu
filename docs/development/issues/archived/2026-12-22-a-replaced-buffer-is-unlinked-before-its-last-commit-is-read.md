# A replaced buffer is unlinked while a COMMIT that names it may still be unread

**Filed:** 2026-12-22 by thoth 0.63.1 · **Status:** fixed in 0.9.2 (2026-12-24), see Resolution · **Severity:** Medium, on Linux only · **Affects:** setu 0.9.1

`setu_client_present` with a new size sends ATTACH(new), closes and unlinks the buffer it replaces, and then sends COMMIT. If the
compositor has not yet read the COMMIT of the frame before, that COMMIT now names a buffer that is gone. aethersafha disconnects a
Linux client for it at once, as its client contract says (section 5), so **dragging a window's edge ends the client.**

Measured with thoth 0.63.0 on aethersafha 0.18.3 in QEMU: four of five guests at 1920 × 1080 lost the window in the first ordinary drag.
Against a stand-in that serves once every 5 ms, 69 of 1,278 COMMITs named a buffer that was gone.

On AGNOS the kernel keeps a mapped buffer until it is unmapped and an error is only counted, and six drags there did no harm.

## Proposed fix

Keep the replaced buffer until the next present has been sent: one more buffer is held for one present. A scratch build that does so lost
no window in four guests, and no COMMIT named a missing buffer. Only moving the unlink to after the new COMMIT is not enough: one guest of
two still lost its window.

## Consumer-side workaround

thoth 0.63.1 adopts a new size at most ten times a second.

## Resolution

Fixed in setu 0.9.2, in `src/client.cyr`. A present at a new size sends `ATTACH` and `COMMIT` first. On Linux the replaced buffer then
stays until the compositor has taken every record sent, which setu asks the socket (`SIOCOUTQ` answers 0): at the start of a present,
again just before its ATTACH, and in an idle `setu_client_poll_input`. `setu_client_close` frees whatever is left.

This is more than the proposed fix. Keeping the buffer until the next present has been sent was tried too, with a stand-in that serves
every 5 ms and a client that presents a new size every 2 ms, both by a fixed clock. In each of three runs 258 to 260 of 1,278 COMMITs
still named a buffer that was gone when they were taken. All but one a run were dropped for a later one; that one was the first COMMIT of
the connection, which the stand-in applies as soon as it is taken, as aethersafha does. With the socket asked, no COMMIT did. 0.9.1
measured the same way gave 770 to 802 in six runs.

At most 32 replaced buffers wait, and all go together once every record has been taken. The 33rd new size since setu last saw that gets -45,
with nothing sent, rather than cost the client a buffer that a COMMIT may still name.

Reproduced on cyrius 6.7.24 before the fix, against the same stand-in and against aethersafha 0.18.3's own dispatch code: 40 of 40 drags
lost the window with 0.9.1 and none with 0.9.2. `programs/resize_test.cyr` covers it. It does not build on 0.9.1's source, which has no
`SETU_C_OLDN`, `SETU_C_OLD` or `SETU_OLD_MAX`. With only those names and the larger `SETU_C_SZ` added there it builds and fails, 34 times
on a COMMIT whose buffer is gone. A drag in a real desktop session was not repeated.

On AGNOS nothing waits: the replaced slot is freed right after the new COMMIT. (The kernel does not keep it until it is unmapped, as this
note supposed: `shm_free`#74 ends the id at once. What makes the drags there harmless is that aethersafha only counts the error.)

thoth can drop its limit of ten sizes a second once it takes setu 0.9.2.
