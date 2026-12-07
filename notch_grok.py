#!/usr/bin/env python3
"""notch-grok: a focus watcher that speaks through the notch, in Grok's voice.

    python3 notch_grok.py --demo                 one sample callout under the notch (live Grok if XAI_API_KEY is set)
    python3 notch_grok.py watch --plan plan.json watch the frontmost app; call out drift inside planned blocks
    python3 notch_grok.py spend                  USD spent on xAI today / this month, and the caps

Flow: sample the frontmost app every --every seconds -> inside a planned block, count off-task minutes -> past the
threshold, write a plain draft from the facts -> Grok rewrites it (xAI Responses API) -> guards check the rewrite
(shape, every number grounded in the facts) -> nudge draws it as a pure-black island out of the notch. Any failure,
or a spent budget, falls back to the plain draft. Nothing is ever shown that the facts do not support.

Config (environment; flags override):
    XAI_API_KEY            xAI key. Without it every callout uses the plain draft.
    NOTCH_GROK_MODEL       grok-4.7 (default) | fast (= grok-4.20-0309-non-reasoning) | any xAI model id
    NOTCH_GROK_EFFORT      reasoning effort for reasoning models: low (default) | medium | high | none
    NOTCH_GROK_DAY_USD     hard daily cap, default 0.10
    NOTCH_GROK_MONTH_USD   hard monthly cap, default 2.00
    NOTCH_GROK_HOME        state dir (spend ledger, commitments), default ~/.notch-grok

Standard library only. macOS 14+ for the notch UI; the Grok client runs anywhere.
"""
import argparse
import datetime as dt
import json
import os
import re
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent
NUDGE = ROOT / "nudge" / "nudge"
HOME = Path(os.environ.get("NOTCH_GROK_HOME") or Path.home() / ".notch-grok")
LEDGER = HOME / "spend.jsonl"  # one line per paid call: time, model, ticks, usd, seconds. No text is stored.
API = "https://api.x.ai/v1/responses"

# Model presets, measured on this repo's demo (~2.3k tokens in, 3 options out), 7 Dec 2026:
#   grok-4.7, effort low                 11-13 s   ~$0.009 per callout     newest flagship, best copy (default)
#   grok-4.20-0309-non-reasoning (fast)  ~1.3 s    ~$0.0005-0.0008         ~10x faster, ~10-15x cheaper, blunter copy
# The default caps ($0.10/day, $2/month) buy ~8-10 flagship callouts a day, or well over 100 fast ones.
# Your own numbers: `python3 notch_grok.py spend`.
PRESETS = {"fast": "grok-4.20-0309-non-reasoning", "flagship": "grok-4.7"}
DEFAULT_MODEL = "grok-4.7"
# List prices in USD ticks (1 tick = 1e-10 USD) per token: input, cached input, output. From GET /v1/language-models.
# Used only for the pre-flight worst-case check; what a call really cost comes from usage.cost_in_usd_ticks.
PRICE_TICKS = {
    "grok-4.7": (20000, 5000, 60000),
    "grok-4.20-0309-non-reasoning": (12500, 2000, 25000),
}
TICK = 1e-10
MAX_OUT = {True: 1500, False: 400}  # max_output_tokens with / without reasoning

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

def resolve_model(name=None):
    m = name or os.environ.get("NOTCH_GROK_MODEL") or DEFAULT_MODEL
    return PRESETS.get(m, m)


def effort_for(model):
    if "non-reasoning" in model:
        return None
    e = (os.environ.get("NOTCH_GROK_EFFORT") or "low").lower()
    return None if e in ("", "none", "off") else e


def caps():
    return float(os.environ.get("NOTCH_GROK_DAY_USD", "0.10")), float(os.environ.get("NOTCH_GROK_MONTH_USD", "2.00"))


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


def worst_case_usd(model, prompt_chars):
    """Upper bound for one call: every prompt token uncached (~3.5 chars/token, rounded up) + the full output cap."""
    pin, _, pout = PRICE_TICKS.get(model, PRICE_TICKS[DEFAULT_MODEL])
    tokens_in = prompt_chars // 3 + 200
    return (tokens_in * pin + MAX_OUT[effort_for(model) is not None] * pout) * TICK


def record(model, usage, sec):
    """Book what the call cost. xAI reports it as usage.cost_in_usd_ticks; the price table is only a fallback."""
    ticks = usage.get("cost_in_usd_ticks")
    if ticks is None:
        pin, pcached, pout = PRICE_TICKS.get(model, PRICE_TICKS[DEFAULT_MODEL])
        cached = (usage.get("input_tokens_details") or {}).get("cached_tokens", 0)
        ticks = (usage.get("input_tokens", 0) - cached) * pin + cached * pcached + usage.get("output_tokens", 0) * pout
    usd = ticks * TICK
    HOME.mkdir(parents=True, exist_ok=True)
    with open(LEDGER, "a") as f:
        f.write(json.dumps({"at": dt.datetime.now().strftime("%Y-%m-%d %H:%M:%S"), "model": model,
                            "ticks": int(ticks), "usd": round(usd, 6), "sec": round(sec, 1)}) + "\n")
    return usd


# ---------------------------------------------------------------- Grok

def grok(user_msg, model):
    """-> (title, text, usd, seconds) from the xAI Responses API. Raises on any failure."""
    key = os.environ.get("XAI_API_KEY", "").strip()
    if not key:
        raise RuntimeError("XAI_API_KEY not set")
    effort = effort_for(model)
    body = {"model": model, "max_output_tokens": MAX_OUT[effort is not None], "temperature": 1.0,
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
    usd = record(model, d.get("usage") or {}, sec)  # paid for, whatever the guards say next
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


def voice(facts, draft_title, draft_text, model=None):
    """Grok's words for a callout the watcher already decided to show, or the plain draft.
    -> (title, text, by) where by names who wrote the words."""
    model = resolve_model(model)
    user_msg = f"""What the watcher saw:
{facts[-4000:]}

Its plain draft (bland on purpose; take the verdict and the facts, not the words):
{draft_title}. {draft_text}

Write the pop-up from scratch in your own voice."""
    day, month = spent()
    cap_day, cap_month = caps()
    need = worst_case_usd(model, len(SYSTEM) + len(user_msg))
    if not os.environ.get("XAI_API_KEY"):
        log("voice: no XAI_API_KEY, plain draft")
        return draft_title, draft_text, ""
    if day + need > cap_day or month + need > cap_month:
        log(f"voice: cap reached (${day:.4f}/{cap_day:.2f} today, ${month:.4f}/{cap_month:.2f} this month), plain draft")
        return draft_title, draft_text, ""
    try:
        title, text, usd, sec = grok(user_msg, model)
    except Exception as e:
        log(f"voice: {model} failed ({type(e).__name__}: {e}), plain draft")
        return draft_title, draft_text, ""
    why = check(facts, draft_title, draft_text, title, text)
    if why:
        log(f"voice: {model} rejected ({why}): {title!r} / {text!r}; plain draft")
        return draft_title, draft_text, ""
    log(f"voice: {model} {sec:.1f}s ${usd:.4f}")
    return title, text, "Grok " + model.split("-")[1]


# ---------------------------------------------------------------- the notch

def iso(t):
    return t.strftime("%Y-%m-%dT%H:%M")


def hm(minutes):
    minutes = max(0, int(round(minutes)))
    return f"{minutes}m" if minutes < 60 else f"{minutes // 60}h" if minutes % 60 == 0 else f"{minutes // 60}h {minutes % 60:02d}m"


def ensure_nudge():
    if NUDGE.exists():
        return True
    if not shutil.which("swiftc"):
        log("nudge is not built and swiftc is missing (xcode-select --install), printing instead")
        return False
    log("building nudge (first run only)...")
    return subprocess.run([str(ROOT / "nudge" / "build.sh")]).returncode == 0


def show(title, text, by, block, wastes, snap=None, dry=False):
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
    if snap:
        args += ["--snap", snap, "--snapafter", "1.2"]
    if dry or not ensure_nudge():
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
    log(f"watching; model {resolve_model(args.model)}, caps ${caps()[0]:.2f}/day ${caps()[1]:.2f}/month")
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
                title, text, by = voice(facts, dt_, dx, args.model)
                show(title, text, by, block, wastes, dry=args.dry_run)
                last_call = time.time()
        time.sleep(args.every)


# ---------------------------------------------------------------- demo

SAMPLE = ("Twelve minutes of YouTube in Deep work.", "Close it. 1h 10m left, and the draft is not writing itself.")


def demo(args):
    """Zero config: a block that started 50 minutes ago, two off-task runs, one callout under the notch."""
    now = dt.datetime.now().replace(second=0, microsecond=0)
    block = (now - dt.timedelta(minutes=50), now + dt.timedelta(minutes=70), "Deep work")
    wastes = [(now - dt.timedelta(minutes=35), now - dt.timedelta(minutes=23), "YouTube"),
              (now - dt.timedelta(minutes=9), now - dt.timedelta(minutes=5), "X")]
    facts, draft_title, draft_text = facts_and_draft(block, wastes, now)
    print(facts, file=sys.stderr)
    if os.environ.get("XAI_API_KEY"):
        title, text, by = voice(facts, draft_title, draft_text, args.model)
    else:
        log("demo: no XAI_API_KEY, showing a sample callout (export XAI_API_KEY=... for a live one)")
        title, text, by = SAMPLE[0], SAMPLE[1], "sample"
    print(f"{title}\n{text}\n(by {by or 'plain draft'})")
    show(title, text, by, block, wastes, snap=args.snap, dry=args.dry_run)


def spend_report(_args):
    day, month = spent()
    cap_day, cap_month = caps()
    print(f"today ${day:.4f} of ${cap_day:.2f} · this month ${month:.4f} of ${cap_month:.2f} · "
          f"model {resolve_model()} · ledger {LEDGER}")


def main():
    ap = argparse.ArgumentParser(description="Focus callouts under the macOS notch, written by Grok.")
    ap.add_argument("--demo", action="store_true", help="one sample callout, no config needed")
    ap.add_argument("--model", help="grok-4.7 (default) | fast | any xAI model id (env NOTCH_GROK_MODEL)")
    ap.add_argument("--snap", help="demo: render the island to this PNG off-screen instead of showing it")
    ap.add_argument("--dry-run", action="store_true", help="print the nudge command instead of running it")
    sub = ap.add_subparsers(dest="cmd")
    w = sub.add_parser("watch", help="watch the frontmost app against a plan")
    w.add_argument("--plan", required=True)
    w.add_argument("--every", type=int, default=30, help="seconds between samples")
    w.add_argument("--model", default=argparse.SUPPRESS)
    w.add_argument("--dry-run", action="store_true", default=argparse.SUPPRESS)
    sub.add_parser("spend", help="USD spent on xAI today / this month")
    args = ap.parse_args()
    if args.demo:
        demo(args)
    elif args.cmd == "watch":
        watch(args)
    elif args.cmd == "spend":
        spend_report(args)
    else:
        ap.print_help()


if __name__ == "__main__":
    main()
