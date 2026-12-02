#!/usr/bin/env python3
"""notch-grok: call out drift inside planned blocks, in Grok's voice.

    python3 notch_grok.py watch --plan plan.json
    python3 notch_grok.py spend

The watcher decides when to speak and writes a plain draft from the facts; Grok (xAI Responses API) rewrites it.
Guards drop a rewrite that overflows the island or uses a number the facts do not contain. No XAI_API_KEY,
an error, a failed guard or a spent budget: the plain draft is shown.

Env: XAI_API_KEY, NOTCH_GROK_MODEL (grok-4.20-0309-non-reasoning), NOTCH_GROK_EFFORT (none),
     NOTCH_GROK_DAY_USD (0.08), NOTCH_GROK_MONTH_USD (2.50), NOTCH_GROK_HOME (~/.notch-grok)
"""
import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent
NUDGE = ROOT / "nudge" / "nudge"
HOME = Path(os.environ.get("NOTCH_GROK_HOME") or Path.home() / ".notch-grok")
LEDGER = HOME / "spend.jsonl"  # one line per paid call: time, model, usd, seconds. No text is stored.
API = "https://api.x.ai/v1/responses"
# grok-4.7 on low effort (tried first) thought 2-3.7k tokens per callout: 20-40 s and $0.014-0.024 each, garbled lines.
# The non-reasoning model answers in ~1 s for ~$0.001-0.003 and sounds more like Grok. Effort none = no reasoning field.
MODEL = os.environ.get("NOTCH_GROK_MODEL", "grok-4.20-0309-non-reasoning")
EFFORT = os.environ.get("NOTCH_GROK_EFFORT", "none")
PRICE = (1.25, 0.20, 2.50)  # USD per 1M input / cached input / output tokens, grok-4.20 (docs.x.ai; grok-4.7: 2/0.5/6)
DAY_USD = float(os.environ.get("NOTCH_GROK_DAY_USD", "0.08"))
MONTH_USD = float(os.environ.get("NOTCH_GROK_MONTH_USD", "2.50"))

SYSTEM = """You write one pop-up for a focus tool on macOS. The pop-up is a black island under the notch: a time line
is already drawn above two short lines of text. You write those two lines.

Voice: direct, confrontational, clear, human. Talk to the user as "you", like a blunt friend who calls out the
excuse to their face. No coach filler, no pep talk, no therapy voice, no robotic telemetry. Swearing is fine when it
lands.

- title: the callout. Max 10 words. Readable in half a second.
- text: what is at stake, or the next physical move. Max 14 words.

Rules:
- Apps, sites and tasks by their human name (YouTube, X, "the report"), never bundle ids or raw browser names.
- Facts only from the input. Never invent numbers, durations, times or events. Do no time arithmetic.
- Today vs tomorrow exactly as given.
- No emoji, no ALL CAPS, no exclamation marks, no em dashes.

Write 3 options, then pick the sharpest one that stays 100% true to the input.
Reply with ONLY JSON: {"options": [{"title": "...", "text": "..."}, ...], "pick": 0}"""


def log(msg):
    print(f"[{dt.datetime.now():%H:%M:%S}] {msg}", file=sys.stderr)


# ---------------------------------------------------------------- budget

def spent(now=None):
    """-> (USD today, USD this month) from the ledger."""
    now = now or dt.datetime.now()
    day = month = 0.0
    try:
        for line in LEDGER.read_text().splitlines():
            r = json.loads(line)
            if r["at"][:7] == now.strftime("%Y-%m"):
                month += r["usd"]
                if r["at"][:10] == now.strftime("%Y-%m-%d"):
                    day += r["usd"]
    except FileNotFoundError:
        pass
    return day, month


def record(usage, sec):
    cached = (usage.get("input_tokens_details") or {}).get("cached_tokens", 0)
    usd = ((usage.get("input_tokens", 0) - cached) * PRICE[0] + cached * PRICE[1] + usage.get("output_tokens", 0) * PRICE[2]) / 1e6
    HOME.mkdir(parents=True, exist_ok=True)
    with open(LEDGER, "a") as f:
        f.write(json.dumps({"at": dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S"), "model": MODEL,
                            "usd": round(usd, 6), "sec": round(sec, 1)}) + "\n")
    return usd


# ---------------------------------------------------------------- Grok

def grok(user_msg):
    """-> (title, text, usd, seconds) from the xAI Responses API. Raises on any failure."""
    key = os.environ.get("XAI_API_KEY", "").strip()
    if not key:
        raise RuntimeError("XAI_API_KEY not set")
    effort = None if EFFORT in ("", "none") else EFFORT
    body = {"model": MODEL, "max_output_tokens": 1500 if effort else 400, "temperature": 1.0,
            "input": [{"role": "system", "content": SYSTEM}, {"role": "user", "content": user_msg}]}
    if effort:
        body["reasoning"] = {"effort": effort}
    req = urllib.request.Request(API, data=json.dumps(body).encode(),
                                 headers={"Content-Type": "application/json", "Authorization": f"Bearer {key}"})
    t0 = time.time()
    try:
        d = json.loads(urllib.request.urlopen(req, timeout=60).read())
    except urllib.error.HTTPError as e:
        raise RuntimeError(f"xAI HTTP {e.code}: {e.read()[:200].decode(errors='replace')}") from None
    sec = time.time() - t0
    usd = record(d.get("usage") or {}, sec)  # paid for, whatever the guards say next
    out = "".join(c.get("text", "") for o in d.get("output", []) if o.get("type") == "message"
                  for c in o.get("content", []))
    j = json.loads(re.search(r"\{.*\}", out, re.S).group(0))
    opts = j.get("options") or [j]
    o = opts[min(int(j.get("pick", 0)), len(opts) - 1)]
    return o["title"].strip(), o["text"].strip(), usd, sec


def check(facts, draft_title, draft_text, title, text):
    """Guards on a rewrite. Returns the reason it fails, or '' when it may be shown."""
    if not title or not text:
        return "empty"
    if len(title) > 70 or len(text) > 100 or len(text.split()) > 16:
        return "too long for the island"  # one fact line + one move line
    grounded = set(re.findall(r"\d+", f"{facts} {draft_title} {draft_text}"))
    invented = [n for n in re.findall(r"\d+", f"{title} {text}") if n not in grounded]
    if invented:
        return f"number not in the facts: {', '.join(invented)}"
    return ""

def voice(facts, draft_title, draft_text):
    """Grok's words for a callout the watcher already decided to show, or the plain draft.
    -> (title, text, by) where by names who wrote the words."""
    if not os.environ.get("XAI_API_KEY"):
        return draft_title, draft_text, ""
    day, month = spent()
    if day >= DAY_USD or month >= MONTH_USD:
        log(f"voice: budget reached (${day:.3f} today, ${month:.2f} this month), plain draft")
        return draft_title, draft_text, ""
    user_msg = f"""What the watcher saw:
{facts[-4000:]}

Its plain draft (bland on purpose; take the verdict and the facts, not the words):
{draft_title}. {draft_text}

Write the pop-up from scratch in your own voice."""
    try:
        title, text, usd, sec = grok(user_msg)
    except Exception as e:
        log(f"voice: {MODEL} failed ({type(e).__name__}: {e}), plain draft")
        return draft_title, draft_text, ""
    why = check(facts, draft_title, draft_text, title, text)
    if why:
        log(f"voice: {MODEL} rejected ({why}): {title!r} / {text!r}; plain draft")
        return draft_title, draft_text, ""
    log(f"voice: {MODEL} {sec:.1f}s ${usd:.4f}")
    return title, text, "Grok " + MODEL.split("-")[1]


# ---------------------------------------------------------------- the notch

def iso(t):
    return t.strftime("%Y-%m-%dT%H:%M")


def hm(minutes):
    minutes = max(0, int(round(minutes)))
    return f"{minutes}m" if minutes < 60 else f"{minutes // 60}h" if minutes % 60 == 0 else f"{minutes // 60}h {minutes % 60:02d}m"


def show(title, text, by, block, wastes, dry=False):
    """Draw the island: the block as a time line, off-task runs as hot bars, the words under it."""
    start, end, label = block
    args = [str(NUDGE), "alert", "--title", title, "--move", text,
            "--line", f"{iso(start)}/{iso(end)}",
            "--seg", f"{iso(start)}/{iso(end)}={label}!past",
            "--secs", "60"]
    if wastes:
        args += ["--waste", "|".join(f"{iso(a)}/{iso(b)}={name} {hm((b - a).total_seconds() / 60)}" for a, b, name in wastes)]
    if by:
        args += ["--by", by]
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
    log(f"watching; voice {MODEL if os.environ.get('XAI_API_KEY') else 'off (no XAI_API_KEY)'}")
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
                facts, dt_, dx = facts_and_draft(block, wastes, now)
                title, text, by = voice(facts, dt_, dx)
                show(title, text, by, block, wastes, dry=args.dry_run)
                last_call = time.time()
        time.sleep(args.every)



def spend_report(_args):
    day, month = spent()
    print(f"today ${day:.4f} of ${DAY_USD:.2f} · this month ${month:.4f} of ${MONTH_USD:.2f} · model {MODEL}")


def main():
    ap = argparse.ArgumentParser(description="Call out drift from a plan, as pop-ups written by Grok.")
    sub = ap.add_subparsers(dest="cmd")
    w = sub.add_parser("watch", help="watch the frontmost app against a plan")
    w.add_argument("--plan", required=True)
    w.add_argument("--every", type=int, default=30, help="seconds between samples")
    w.add_argument("--dry-run", action="store_true", help="print the nudge command instead of running it")
    sub.add_parser("spend", help="USD spent on xAI today / this month")
    args = ap.parse_args()
    if args.cmd == "watch":
        watch(args)
    elif args.cmd == "spend":
        spend_report(args)
    else:
        ap.print_help()


if __name__ == "__main__":
    main()
