# notch-grok

Pop-ups for macOS in one AppKit file: a toast, an alert card, and a full-screen overlay that only a typed
commitment closes.

    ./nudge/build.sh
    nudge/nudge alert --title "Back to it." --msg "The report is still open."

Watch the frontmost app against a plan and call out drift inside a block:

    python3 notch_grok.py watch --plan examples/plan.json

With `XAI_API_KEY` set, Grok rewrites each callout (xAI Responses API). Spend is capped per day and per month
(`NOTCH_GROK_DAY_USD`, `NOTCH_GROK_MONTH_USD`); `python3 notch_grok.py spend` shows where it stands. Without a key,
or past a cap, the watcher's plain draft is shown.
