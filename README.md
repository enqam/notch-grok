# notch-grok

Focus callouts on macOS that drop out of the notch, written by Grok.

A watcher samples the frontmost app. When you drift inside a planned block, it writes a plain draft from the facts.
Grok rewrites the draft, guards check the rewrite, and a native AppKit binary draws it as a pure-black island under
the notch. The island shows the block as a line of time, with the off-task minutes as red bars.

![island](docs/island.png)

## Run

```sh
./nudge/build.sh                 # swiftc, about 5 s. Needs Xcode or the Command Line Tools
python3 notch_grok.py --demo     # one callout under the notch. Live Grok if XAI_API_KEY is set, a sample if not
```

Watch for real:

```sh
export XAI_API_KEY=xai-...
python3 notch_grok.py watch --plan examples/plan.json
python3 notch_grok.py spend      # USD spent today and this month, against the caps
```

Requirements: macOS 14+ and Python 3.9+, standard library only. Browser hosts (YouTube, X) are read with
AppleScript, so the first run asks for Automation permission. App names work without it.

## Architecture

```
notch_grok.py   watcher ─▶ facts + plain draft ─▶ Grok (xAI Responses API) ─▶ guards ─▶ nudge alert …
nudge/          Nudge.swift: one AppKit file, no dependencies. CLI in, pixels out.
```

- **Watcher.** It reads the frontmost app with `lsappinfo`, and the active tab's host with `osascript` for Safari,
  Chrome, Arc and Brave. It merges consecutive off-task samples into runs. Once the off-task total passes
  `threshold_min` it calls out, then waits `cooldown_min` before the next one.
- **Voice.** `POST https://api.x.ai/v1/responses`. The model writes 3 options and picks one, as JSON. Temperature is 1.
- **Guards.** These reject a rewrite:
  - one that doesn't fit the island (title ≤ 70 chars, text ≤ 16 words);
  - one with a number that isn't in the facts or the draft (no invented minutes, times or counts);
  - one that isn't valid JSON, an HTTP error, or a timeout.

  A rejected rewrite is replaced by the plain draft, so a callout never says more than the facts.
- **nudge.** It has three sizes of one black shape:
  - `toast`: a capsule that never takes focus;
  - `alert`: an island with a time line, waste bars, a hero number and two lines of text;
  - `overlay`: full screen, closed only by a typed commitment.

  The shape springs out of the notch's rect (`auxiliaryTopLeftArea` / `auxiliaryTopRightArea`) and goes back into
  it. `--snap out.png` renders off-screen for tests. Every flag is listed in the header of `nudge/Nudge.swift`.

## Why Grok, and what it costs

A focus tool lives or dies by whether you read the second callout. Grok writes blunt, specific lines that don't
read like a system notification.

| `--model` / `NOTCH_GROK_MODEL` | latency | cost per callout | notes |
|---|---|---|---|
| `grok-4.7` (default) | 11–13 s | ~$0.009 | newest flagship, `reasoning.effort=low` |
| `fast` = `grok-4.20-0309-non-reasoning` | ~1.3 s | ~$0.0005–0.0008 | ~10× faster, ~10–15× cheaper, blunter |

These figures were measured with the demo prompt (about 2.3k tokens in) on 7 Dec 2026. Run `spend` to see yours. The
watcher runs Grok after it has already decided to speak, so a 12 s rewrite only delays a callout. If you want the
callout the moment you drift, use `fast`.

## Cost guardrails

- **Hard caps:** `NOTCH_GROK_DAY_USD` (default `0.10`) and `NOTCH_GROK_MONTH_USD` (default `2.00`).
- **Pre-flight check:** before each call, the worst case (every prompt token uncached, plus the full
  `max_output_tokens`) is added to what has already been spent. If the total would cross a cap, no request is sent.
- **Real cost, not estimates:** every call is booked from the API's own `usage.cost_in_usd_ticks` (1 tick =
  10⁻¹⁰ USD) to `~/.notch-grok/spend.jsonl`. The ledger stores the time, model, ticks, USD and seconds, never the
  text.
- **No key, no spend:** without `XAI_API_KEY`, everything still works and shows the plain draft.

## Config

| env | default | |
|---|---|---|
| `XAI_API_KEY` | none | xAI key |
| `NOTCH_GROK_MODEL` | `grok-4.7` | `fast`, or any xAI model id |
| `NOTCH_GROK_EFFORT` | `low` | `low`, `medium`, `high` or `none` (reasoning models only) |
| `NOTCH_GROK_DAY_USD` / `NOTCH_GROK_MONTH_USD` | `0.10` / `2.00` | hard caps |
| `NOTCH_GROK_HOME` | `~/.notch-grok` | ledger, `commitments.log`; `touch $NOTCH_GROK_HOME/off` to tone nudge down to a capsule |

## Tests

```sh
python3 -m unittest -v     # guards, caps, ledger, watcher maths; offline
```

MIT
