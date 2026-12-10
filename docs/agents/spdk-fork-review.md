# Review rules for longhorn/spdk changes

Apply these on top of the repository's own guidance whenever you review a
`longhorn/spdk` change, ours or upstream. Each rule names what to look for and
what the review must show. The review is complete when every rule has either a
finding or a one-line "not applicable" with its reason.

These rules come from longhorn/longhorn#13971: our explicit raid resize
(longhorn/spdk#91) went through 21 review rounds and was still replaced by
longhorn/spdk#95, which fixed the gaps below.

## 1. Longhorn behavior is opt-in per object

Longhorn-specific behavior in a shared SPDK module is enabled per object when
the object is created (a create-time option, like `disable_auto_resize` on
`bdev_raid_create`). The default stays upstream behavior, and the option takes
effect before the object can receive events. The review lists every creator of
the object across `repo/*` and states how each one keeps working. For raid
bdevs that is the engine's RAID1 create, its snapshot-revert re-create, and the
EC engine, whose single-member raid1 relies on the automatic resize.

## 2. Every quiesce window has a guard

For each whole-bdev quiesce in the module that the change can interleave with
(search `spdk_bdev_quiesce` and `spdk_bdev_unquiesce`), the review names the
state that blocks the change from the quiesce until the unquiesce completes.
`spdk_bdev_unquiesce()` recomputes its range from the current block count, so a
size change inside the window fails the unquiesce with -EINVAL and leaves I/O
quiesced. Watch the gaps after a flag is cleared but before the unquiesce
completes: a background process finishing, a delta-bitmap faulty state starting
or stopping, a base bdev removal.

## 3. A reported race is fixed when the fix is local

A race or window that a reviewer (human or Copilot) reports in Longhorn-added
code gets fixed when the fix stays inside the change, even if no current
Longhorn caller reaches it. Recording it as a known limitation instead is a
decision for the user, with the reason written down.

## 4. RPC handlers validate before they compute

An RPC handler checks the object's state before any arithmetic on its geometry:
a raid bdev that is still configuring has `blocklen` 0. Size conversions use the
data block size (`spdk_bdev_get_data_block_size()`), which excludes interleaved
metadata. Each refusal path (not found, wrong state, invalid parameter) has a
unit test.

## 5. Distinct outcomes keep distinct results

When a callee returns one value for several outcomes, the caller tells them
apart before choosing its result. For example, `raid1_resize()` returns false
both when the size does not change and when the size notification fails; the
failure must not reach the caller as success or -EALREADY.

## 6. External input returns errors, not assertions

Code reachable from RPC input or bdev events returns an error with a log line
instead of asserting: Longhorn production builds enable assertions, and an
assertion crash in SPDK has cost customer data.
