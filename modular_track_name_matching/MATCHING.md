# Name-based Q-Link matching and the modular layout files

Status: in use. `qmatch.lua` and `qjson.lua` are embedded into `OXIE16.lua` by `tools/embed-libs.py`; the "Q-Links" view
of the web editor (`web/qlinks.js` of mpc-live-web-e16, the same rules) writes the file. `tests/test_qlinks.js` compares the two.

What differs from the first draft below:

* The file is `MPC Documents/Devices/OXIE16/qlinks.json`, read by the bridge (`oxie16_read`), so spaces survive. It is
  checked every two seconds.
* It works in all four modes. A page of `project1`, `project2` or `track` without anchors is for the whole mode.
* `names`: the 16 names when the layout was made. A label or color applies only while its Q-Link has that name.
* A layout is about places: "Q-Link 3" of a mapped page and the hybrid cell 3 show what the layout puts on place 3.
* `stable_reads` is 1, `unmatch_reads` 2 and `unmatch_min` 1 in the script: a half-loaded screen does not have the
  names of any layout, so nothing is gained by waiting. `settings` and `abbreviations` of the file are not used yet.
* The names are read every 60 ms while a page shows Q-Links (`S.mp.follow`).

## 1. Goal

On the Screen Q-Link mode the 16 Q-Links change with whatever screen is open on the MPC. The MPC
script recognises **which Q-Link page it is looking at from one or two characteristic parameter
names**, then applies the layout the user defined for that page: which MPC Q-Link sits on which E16
knob, the 4-character label, the colour. The E16 does none of this; it receives the usual
labels, colours and values and stays a dumb surface.

Non-goals: matching on the other Q-Link modes (their order is chosen on the MPC itself and the script
already knows the mode from the E16 page), editing UI (a later web app reads and writes this format).

## 2. File format

One JSON file per layout set (`oxie16-qlayout`, version 1; schema: `schema/qlayout.schema.json`).

| key | meaning |
| --- | --- |
| `format`, `version` | constants `"oxie16-qlayout"`, `1` |
| `meta` | free text (`name`, `note`, `author`, `mpc_os`), ignored by the matcher |
| `settings` | `stable_reads` (2), `unmatch_reads` (4), `unmatch_min` (4), see section 5 |
| `colors` | named colour groups, `"name": "#RRGGBB"` |
| `abbreviations` | raw name -> label (max 4 characters) used by every page and every mode |
| `pages[]` | the layouts, see below |

A page: `id` (unique), `title`, `mode` (`screen` default, `project1`, `project2`, `track`), `priority`
(default 0), `match` (required for `screen`), `slots[]`.

`match`: `anchors[]` (1 to 4 of `{ "name": ..., "at": 0..15 optional }`), `require` (`all` default, or `any`),
`exclude[]` (names that must NOT be present), `min_assigned` (default 0, at least that many of the 16
Q-Links must have a name).

A slot: `e16` (channel 0..15, 0 = bottom-left knob; default = array position), `from`
(`{ "index": n }`, `{ "name": "...", "nth": 1 }` or `{ "dark": true }`; default = same index as `e16`),
`label` (max 4 chars, otherwise the automatic abbreviation), `color` (`#RRGGBB` or a name from `colors`,
otherwise the automatic group colour), `hidden`.

## 3. Name comparison

`norm(name)` = strip a track scope (`Audio 004 (Model)` -> `Model`, the last balanced group, only when
prefix and group both contain a letter: the existing `qnrm()` rule), upper-case, keep only `A-Z0-9`.
So `Time Division`, `TIME_DIVISION`, `TimeDivision` and ` time  division ` are the same key. This is
deliberate: the file may have lost its spaces on the way in (section 7). ASCII only.

## 4. Matching

Only pages of the current mode are candidates. A page is **eligible** when
`assigned >= min_assigned`, no `exclude` name is present and the anchors are satisfied: `require: all`
needs every anchor, `any` needs at least one. An anchor with `at` is satisfied only when that exact
Q-Link index carries that name; without `at` the name may be anywhere.

Among eligible pages the best one wins by, in order: fraction of anchors found, number of anchors
(specificity), `priority`, coverage (fraction of the page's `from.name` slots present), file order.
A reading no page accepts means "no layout": the script falls back to today's behaviour (identity
order, automatic labels, automatic colours). Existing setups therefore keep working without any file.

## 5. Stabilisation

The MPC reports empty or half-loaded names while a bank loads (the device log shows all 16 Q-Links
going to empty on every page change). The matcher therefore:

* ignores a reading with no assigned names completely (no change);
* switches only after the **same** new best page won `stable_reads` reads in a row;
* drops the current layout only after `unmatch_reads` unmatched reads in a row, and only reads with at
  least `unmatch_min` assigned names count (a sparse reading proves nothing).

## 6. Resolution

For the chosen page and the reading, `resolve` yields for each E16 channel `src` (the MPC Q-Link index to
bind the encoder to, or nil = dark), `label`, `color`. `from.name` finds the Q-Link by name wherever it
currently sits (`nth` picks the n-th duplicate); a name that is absent makes the slot dark and is
reported in `missing`. Channels without a slot keep identity (`src = channel`), **unless** their
Q-Link was claimed by another slot; then they go dark. This is what makes reordering possible without
listing all 16 slots.

## 7. Loading on the MPC

* `mpc.filesystem.Read` **drops every space, tab and line break**. Files for the device must contain
  no raw whitespace inside strings: space = `\u0020` (the exporter does this; pretty-printed files
  are fine on a PC but must be exported). Names survive anyway (section 3), labels with a space
  (`Ch I`) only with the escape. The decoder `qjson.lua` accepts input without any whitespace.
* The repo already builds `OXIE16.lua` as ONE script (`tools/minify-lua.sh`); whether `require` works on
  the device is untested, so the build concatenates `qjson.lua` and `qmatch.lua` as `S.qjson = ...` and
  `S.qm = ...`. Each file is one closure and needs no top-level local: `OXIE16.lua` is close to the
  200-local limit of the main chunk.
* Size: the example is 2 KB. Parse once at load and on an explicit reload (for instance a Shift
  gesture or the next project load), not per tick. `FileSizeMB` is megabyte-granular and no use as change detection.

## 8. Collecting real names (`qdump`)

All fixtures so far are synthetic: the device log only shows the abbreviated labels, not the raw
TargetNames. `script/qdump_snippet.lua` logs the 16 raw names whenever they change
(`qdump page=16 ["Time Division","Swing",...]`). Open the screens you want to lay out, copy the
`qdump` lines; they become the anchors, the test fixtures and the import for the web app.

## 9. Hook points in OXIE16.lua

| where | change |
| --- | --- |
| page entry (`CCPAGE` handler) | send the Q-Link mode first, then read names (also fixes the stale first push) |
| `readQ()` | after the raw names: `M:update(qraw, mode)`; on `changed` build `resolve()` and push everything |
| `bindNative()` | bind `AddInfiniteCCToQLink(ch, CCLO, src)` with the resolved `src` instead of `ch`; rebind only on a layout change, never while an encoder was turned in the last 15 ticks |
| `sendQSlot()` | `label`/`color`/dark from the resolved slot, else the existing automatic path (`qlabel`, `qthemeColor`) |
| VOL A hybrid mirror | `ql(i)` becomes `ql(src(i))` for the mirrored page; its cells use the Project 2 layout |
| `refresh()` | `S.qm` active only on the Q pages; project modes use the page of their mode without matching |

The matched page `id` is also the natural cache key for the planned E16-side label cache.

## 10. Open questions

1. Real raw names for the Screen pages (section 8).
2. Are TargetNames stable across MPC OS versions and UI languages? If not, `meta.mpc_os` plus anchors with
   `require: any` are the mitigation; the web app should show the dump it imported from.
3. Native binding is per encoder channel; confirm on device that rebinding at a layout change is safe
   (the existing hard rules about mode commands apply: nothing while a page is shown and being turned).
