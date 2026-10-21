# notch-grok

Pop-ups for macOS in one AppKit file: a toast, an alert card, and a full-screen overlay that only a typed
commitment closes.

    swiftc -O nudge/Nudge.swift -o nudge/nudge
    nudge/nudge alert --title "Back to it." --msg "The report is still open."

Watch the frontmost app against a plan and call out drift inside a block:

    python3 notch_grok.py watch --plan examples/plan.json
