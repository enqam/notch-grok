#!/usr/bin/env python3
"""notch-grok watcher: call out drift inside planned blocks, as pop-ups under the menu bar.

    python3 notch_grok.py watch --plan plan.json

Samples the frontmost app every --every seconds. Inside a planned block, consecutive off-task samples become runs;
past threshold_min off-task minutes it shows one callout (then waits cooldown_min). Build nudge first:
    swiftc -O nudge/Nudge.swift -o nudge/nudge
"""
import argparse
import datetime as dt
import json
import re
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent
NUDGE = ROOT / "nudge" / "nudge"


def log(msg):
    print(f"[{dt.datetime.now():%H:%M:%S}] {msg}", file=sys.stderr)



# ---------------------------------------------------------------- the notch

def hm(minutes):
    minutes = max(0, int(round(minutes)))
    return f"{minutes}m" if minutes < 60 else f"{minutes // 60}h" if minutes % 60 == 0 else f"{minutes // 60}h {minutes % 60:02d}m"


def show(title, text, block, wastes, dry=False):
    args = [str(NUDGE), "alert", "--title", title, "--msg", text, "--secs", "60"]
    if dry or not NUDGE.exists():
        print(" ".join(repr(a) if " " in a else a for a in args), flush=True)
        return
    subprocess.run(args)


# ---------------------------------------------------------------- watcher

BROWSERS = {"Safari": 'tell application "Safari" to get URL of front document',
            "Google Chrome": 'tell application "Google Chrome" to get URL of active tab of front window',
            "Arc": 'tell application "Arc" to get URL of active tab of front window',
            "Brave Browser": 'tell application "Brave Browser" to get URL of active tab of front window'}


def frontmost():
    """-> (app name, host or '') of the frontmost window. Browser hosts need the Automation permission."""
    try:
        asn = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True, timeout=5).stdout.strip()
        info = subprocess.run(["lsappinfo", "info", "-only", "name", asn], capture_output=True, text=True, timeout=5).stdout
        # either `"LSDisplayName"="App"` or, on some macOS builds, a header line `"App" ASN:0x0-...`
        app = (re.search(r'"(?:LSDisplayName|name)"="([^"]*)"', info) or re.match(r'\s*"([^"]+)"\s+ASN:', info)).group(1)
    except Exception:
        return "", ""
    host = ""
    if app in BROWSERS:
        r = subprocess.run(["osascript", "-e", BROWSERS[app]], capture_output=True, text=True, timeout=5)
        m = re.match(r"https?://(?:www\.)?([^/:]+)", r.stdout.strip())
        host = m.group(1) if m else ""
    return app, host


def load_plan(path):
    """plan.json: {"blocks": [{"start": "09:30", "end": "12:00", "label": "Deep work"}],
                   "off_task": {"apps": ["Steam"], "hosts": {"youtube.com": "YouTube", "x.com": "X"}},
                   "threshold_min": 5, "cooldown_min": 15}"""
    p = json.loads(Path(path).read_text())
    p.setdefault("off_task", {})
    p["off_task"].setdefault("apps", [])
    p["off_task"].setdefault("hosts", {})
    p.setdefault("threshold_min", 5)
    p.setdefault("cooldown_min", 15)
    return p


def current_block(plan, now):
    for b in plan["blocks"]:
        s = dt.datetime.combine(now.date(), dt.time.fromisoformat(b["start"]))
        e = dt.datetime.combine(now.date(), dt.time.fromisoformat(b["end"]))
        if s <= now < e:
            return s, e, b.get("label", "Focus")
    return None


def off_task_name(plan, app, host):
    hosts = plan["off_task"]["hosts"]
    for h, name in hosts.items():
        if host == h or host.endswith("." + h):
            return name
    return app if app in plan["off_task"]["apps"] else ""


def runs(samples, every):
    """Consecutive off-task samples of one name -> [(start, end, name)]."""
    out = []
    for t, name in samples:
        if not name:
            continue
        if out and out[-1][2] == name and (t - out[-1][1]).total_seconds() <= every * 1.5:
            out[-1] = (out[-1][0], t + dt.timedelta(seconds=every), name)
        else:
            out.append((t, t + dt.timedelta(seconds=every), name))
    return out


def facts_and_draft(block, wastes, now):
    start, end, label = block
    per = {}
    for a, b, name in wastes:
        per[name] = per.get(name, 0) + (b - a).total_seconds() / 60
    total = sum(per.values())
    worst = max(per, key=per.get)
    done = (now - start).total_seconds() / 60
    left = (end - now).total_seconds() / 60
    facts = (f"Planned block: {label}, {start:%H:%M} to {end:%H:%M}, today. Now {now:%H:%M}.\n"
             f"Into the block: {hm(done)}. Left: {hm(left)}.\n"
             f"Off-task in this block: {hm(total)} (" + ", ".join(f"{k} {hm(v)}" for k, v in per.items()) + ").\n"
             f"On task: {hm(done - total)}.")
    return facts, f"{hm(per[worst])} on {worst} during {label}", f"{hm(left)} left in the block"


def watch(args):
    plan = load_plan(args.plan)
    samples, last_call, cur = [], 0.0, None
    log("watching")
    while True:
        now = dt.datetime.now()
        block = current_block(plan, now)
        if block != cur:
            samples, cur = [], block
        if block:
            app, host = frontmost()
            samples.append((now, off_task_name(plan, app, host)))
            wastes = runs(samples, args.every)
            off = sum((b - a).total_seconds() for a, b, _ in wastes) / 60
            if off >= plan["threshold_min"] and time.time() - last_call > plan["cooldown_min"] * 60 and samples[-1][1]:
                _facts, title, text = facts_and_draft(block, wastes, now)
                show(title, text, block, wastes, dry=args.dry_run)
                last_call = time.time()
        time.sleep(args.every)


def main():
    ap = argparse.ArgumentParser(description="Call out drift from a plan, as pop-ups under the menu bar.")
    sub = ap.add_subparsers(dest="cmd")
    w = sub.add_parser("watch", help="watch the frontmost app against a plan")
    w.add_argument("--plan", required=True)
    w.add_argument("--every", type=int, default=30, help="seconds between samples")
    w.add_argument("--dry-run", action="store_true", help="print the nudge command instead of running it")
    args = ap.parse_args()
    if args.cmd == "watch":
        watch(args)
    else:
        ap.print_help()


if __name__ == "__main__":
    main()
