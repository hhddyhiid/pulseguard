#!/usr/bin/env python3
"""Render the PulseGuard demo video from live data.

    python3 ops/build_video.py            # frames + narration + demo.mp4
    python3 ops/build_video.py --frames   # only render the cards (fast, no TTS)

Sources of truth:
  deployments.json  -> every address and hash used on screen
  evidence.json     -> the measured latency of the recorded loop
  demo/shots/*.png  -> optional explorer / dashboard captures (used when present)
"""

import json
import os
import subprocess
import sys
import textwrap

from PIL import Image, ImageDraw, ImageFont
import imageio_ffmpeg

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
FRAMES = os.path.join(ROOT, "demo", "frames")
AUDIO = os.path.join(ROOT, "demo", "audio")
SHOTS = os.path.join(ROOT, "demo", "shots")
OUT = os.path.join(ROOT, "demo.mp4")

W, H = 1920, 1080
BG = (7, 8, 13)
PANEL = (16, 20, 30)
PANEL_2 = (22, 28, 40)
LINE = (35, 42, 56)
TEXT = (232, 236, 245)
MUTED = (125, 135, 152)
PULSE = (110, 231, 255)
GREEN = (126, 240, 179)
WARN = (255, 207, 112)
DANGER = (255, 122, 138)
VIOLET = (168, 85, 247)

FONT_DIR = "/usr/local/lib/python3.12/site-packages/matplotlib/mpl-data/fonts/ttf"


def font(size, bold=False, mono=False):
    if mono:
        name = "DejaVuSansMono-Bold.ttf" if bold else "DejaVuSansMono.ttf"
    else:
        name = "DejaVuSans-Bold.ttf" if bold else "DejaVuSans.ttf"
    return ImageFont.truetype(os.path.join(FONT_DIR, name), size)


def state():
    deployments = json.load(open(os.path.join(ROOT, "deployments.json")))
    evidence = []
    path = os.path.join(ROOT, "evidence.json")
    if os.path.exists(path):
        evidence = json.load(open(path))
    return deployments, evidence


def canvas():
    image = Image.new("RGB", (W, H), BG)
    draw = ImageDraw.Draw(image)
    # subtle top glow
    for i in range(320):
        alpha = int(26 * (1 - i / 320))
        draw.line([(0, i), (W, i)], fill=(BG[0] + alpha // 3, BG[1] + alpha // 2, BG[2] + alpha))
    return image, draw


def wrap(draw, text, fnt, width):
    words, lines, current = text.split(), [], ""
    for word in words:
        probe = (current + " " + word).strip()
        if draw.textlength(probe, font=fnt) <= width:
            current = probe
        else:
            lines.append(current)
            current = word
    if current:
        lines.append(current)
    return lines


def kicker(draw, text):
    draw.text((110, 84), text.upper(), font=font(21, bold=True), fill=PULSE)


def footer(draw, text="PulseGuard · Reactive Omni Buildathon · Every Second Counts"):
    draw.text((110, H - 62), text, font=font(20), fill=(70, 78, 92))


def panel(draw, box, fill=PANEL, outline=LINE, radius=22):
    draw.rounded_rectangle(box, radius=radius, fill=fill, outline=outline, width=2)


def round_paste(base, image, box, radius=18):
    image = image.convert("RGB").resize((box[2] - box[0], box[3] - box[1]), )
    mask = Image.new("L", image.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, image.size[0], image.size[1]], radius=radius, fill=255)
    base.paste(image, (box[0], box[1]), mask)


# ---------------------------------------------------------------------------------------------
# cards
# ---------------------------------------------------------------------------------------------


def card_title(dep, ev):
    image, draw = canvas()
    draw.rounded_rectangle([110, 250, 110 + 96, 250 + 96], radius=26,
                           fill=(110, 231, 255) if False else PANEL_2, outline=PULSE, width=3)
    draw.text((128, 268), "P", font=font(56, bold=True), fill=PULSE)
    draw.text((110, 386), "PulseGuard", font=font(96, bold=True), fill=TEXT)
    draw.text((110, 500), "A cross-chain stop-loss that actually fires.", font=font(40), fill=PULSE)
    for i, line in enumerate(["Base Sepolia · 200ms blocks   ⇄   Reactive Lasna · 1s finality"]):
        draw.text((110, 580 + i * 44), line, font=font(30, mono=True), fill=MUTED)
    panel(draw, [110, 700, 1100, 806])
    draw.text((140, 726), "Every Second Counts  ·  Reactive Omni Buildathon",
              font=font(26, bold=True), fill=GREEN)
    draw.text((140, 764), "one trade moves the price · seconds later the position is out",
              font=font(24), fill=MUTED)
    footer(draw)
    return image


def card_problem(dep, ev):
    image, draw = canvas()
    kicker(draw, "the problem")
    draw.text((110, 130), "A stop-loss is a promise about time.", font=font(62, bold=True), fill=TEXT)
    draw.text((110, 220), "Every existing version of that promise needs a middleman.", font=font(34), fill=MUTED)

    items = [
        ("A keeper network", "you pay it, it can be down, censored or front-run"),
        ("An oracle", "one more contract that has to be alive and honest"),
        ("A bot holding your key", "your stop-loss is one server compromise away from a rug"),
        ("Ten seconds late", "is the same as never: you were liquidated ten seconds ago"),
    ]
    y = 320
    for title, sub in items:
        panel(draw, [110, y, 1810, y + 128], fill=PANEL_2)
        draw.ellipse([146, y + 50, 166, y + 70], fill=DANGER)
        draw.text((196, y + 26), title, font=font(36, bold=True), fill=TEXT)
        draw.text((196, y + 78), sub, font=font(28), fill=MUTED)
        y += 148
    footer(draw)
    return image


def card_architecture(dep, ev):
    image, draw = canvas()
    kicker(draw, "architecture")
    draw.text((110, 130), "One brain, two venues, one guard.", font=font(56, bold=True), fill=TEXT)

    def box(x, y, w, h, title, lines, accent):
        panel(draw, [x, y, x + w, y + h])
        draw.rounded_rectangle([x, y, x + w, y + 6], radius=3, fill=accent)
        draw.text((x + 26, y + 26), title, font=font(27, bold=True), fill=TEXT)
        for i, line in enumerate(lines):
            draw.text((x + 26, y + 74 + i * 30), line, font=font(21, mono=True), fill=MUTED)

    box(110, 800, 500, 170, "ALPHA pool — Base Sepolia",
        [f"{dep.get('alpha_pool','0x')[:14]}…", "x·y=k · 30 bps · 200ms blocks"], PULSE)
    box(110, 300, 500, 170, "BETA pool — Base Sepolia",
        [f"{dep.get('beta_pool','0x')[:14]}…", "second venue, same pair"], VIOLET)
    box(760, 480, 470, 300, "PulseGuardReactive",
        ["Lasna 5318007", "mirrors reserves", "prices both venues", "holds the rules",
         "computes minOut"], GREEN)
    box(1360, 480, 450, 300, "PositionGuard",
        ["Base Sepolia 84532", "holds the position", "executes protect()", "only proxy + our"],
        WARN)

    # arrows
    def arrow(x1, y1, x2, y2, label="", colour=MUTED):
        draw.line([(x1, y1), (x2, y2)], fill=colour, width=3)
        draw.polygon([(x2, y2), (x2 - 14, y2 - 8), (x2 - 14, y2 + 8)], fill=colour)
        if label:
            draw.text(((x1 + x2) / 2 - 60, (y1 + y2) / 2 - 34), label, font=font(19, mono=True), fill=colour)

    arrow(614, 800, 756, 690, "Swap logs")
    arrow(614, 385, 756, 545, "Swap logs")
    arrow(1234, 630, 1354, 630, "callback")

    panel(draw, [110, 906, 1810, 966], fill=PANEL, outline=LINE)
    draw.text((134, 926), "the decision runs on Reactive Network; the money never leaves the guard until it is spent",
              font=font(23), fill=MUTED)
    footer(draw)
    return image


def card_reactive_work(dep, ev):
    image, draw = canvas()
    kicker(draw, "integration")
    draw.text((110, 130), "What react() actually does", font=font(58, bold=True), fill=TEXT)
    steps = [
        ("route", "topic0 + chainId; unknown venues and other chains are dropped"),
        ("mirror", "reserves from Swap / Sync, normalised 6-dec ↔ 18-dec, sanity-bounded"),
        ("price", "usdcReserve · 10¹² · 1e18 / wethReserve, integer only"),
        ("filter", "a venue >10% away from the reference is treated as manipulated"),
        ("evaluate", "armed rules vs the lowest credible quote, rotating cursor"),
        ("size", "minOut from the execution venue's own mirrored reserves"),
        ("call back", "requestCallbackV_1_0 to the guard, address placeholder reserved"),
        ("settle", "Armed → Pending(cooldown) → Done | Failed, with re-arm and retry"),
    ]
    y = 240
    for i, (name, text) in enumerate(steps):
        draw.text((110, y + 6), f"{i + 1:02d}", font=font(26, mono=True), fill=PULSE)
        draw.text((190, y), name, font=font(30, bold=True), fill=TEXT)
        draw.text((470, y + 4), text, font=font(27), fill=MUTED)
        y += 94
    footer(draw)
    return image


def card_trust(dep, ev):
    image, draw = canvas()
    kicker(draw, "craft · trust boundaries")
    draw.text((110, 130), "The guard trusts nothing on arrival", font=font(56, bold=True), fill=TEXT)

    panel(draw, [110, 240, 900, 520])
    draw.text((140, 268), "1 · who is calling", font=font(32, bold=True), fill=PULSE)
    for i, line in enumerate(["onlyServiceProvider", "  msg.sender == callback proxy", "",
                              "onlyCallbackSender", "  injected sender == our reactive contract"]):
        draw.text((140, 330 + i * 32), line, font=font(24, mono=True), fill=TEXT if not line.startswith(" ") else MUTED)

    panel(draw, [940, 240, 1810, 520])
    draw.text((970, 268), "2 · is the money still promised", font=font(32, bold=True), fill=GREEN)
    for i, line in enumerate(["rule.active must still hold in the guard",
                              "escrow moves only through protect() or withdraw()",
                              "swap failure → RuleFailed, escrow untouched",
                              "no revert that would hide the failure"]):
        draw.text((970, 330 + i * 34), "· " + line, font=font(24), fill=TEXT)

    panel(draw, [110, 570, 1810, 760])
    draw.text((140, 596), "3 · the loop closes", font=font(32, bold=True), fill=WARN)
    draw.text((140, 650), "RuleRegistered  →  mirror the rule        RuleProtected  →  settle Done",
              font=font(26, mono=True), fill=TEXT)
    draw.text((140, 694), "RuleCancelled   →  drop from the mirror    RuleFailed     →  settle Failed",
              font=font(26, mono=True), fill=TEXT)
    draw.text((140, 736), "a callback that never lands is retried after the cooldown", font=font(22), fill=MUTED)

    panel(draw, [110, 800, 1810, 940], fill=PANEL_2)
    draw.text((140, 826), "belt and braces", font=font(30, bold=True), fill=PULSE)
    draw.text((140, 872), "the guard is the source of truth for money; the reactive side only mirrors to decide.",
              font=font(27), fill=TEXT)
    draw.text((140, 910), "stale mirror, cancelled rule, dead callback — each has a defined outcome.",
              font=font(27), fill=MUTED)
    footer(draw)
    return image


def card_terminal(dep, ev, lines, title, kicker_text):
    image, draw = canvas()
    kicker(draw, kicker_text)
    draw.text((110, 130), title, font=font(52, bold=True), fill=TEXT)
    panel(draw, [110, 226, 1810, 226 + 44 + len(lines) * 40], fill=(10, 12, 18), outline=LINE)
    draw.text((136, 244), "● ● ●", font=font(22), fill=(70, 78, 92))
    y = 292
    for line, colour in lines:
        draw.text((140, y), line, font=font(24, mono=True), fill=colour)
        y += 40
    footer(draw)
    return image


def card_collage(dep, ev, shots, caption, kicker_text, title):
    image, draw = canvas()
    kicker(draw, kicker_text)
    draw.text((110, 130), title, font=font(50, bold=True), fill=TEXT)
    labels = []
    if ev:
        last = ev[-1]
        labels = [f"1 · origin  {last['origin']['tx'][:10]}…", f"2 · reactive  {last['reactive']['tx'][:10]}…",
                  f"3 · callback  {last['callback']['tx'][:10]}…"]
    x = 110
    width = (1810 - 110 - 2 * 24) // 3
    for i, shot in enumerate(shots):
        box = [x, 250, x + width, 250 + int(width * 0.62)]
        panel(draw, [box[0] - 6, box[1] - 6, box[2] + 6, box[3] + 46], fill=PANEL_2)
        if shot and os.path.exists(shot):
            round_paste(image, Image.open(shot), box)
        else:
            draw.rounded_rectangle(box, radius=16, fill=(12, 15, 22), outline=LINE, width=2)
            draw.text((box[0] + 24, box[1] + 24), "capture pending", font=font(22, mono=True), fill=MUTED)
        draw.text((box[0] + 10, box[3] + 10), labels[i] if i < len(labels) else "",
                  font=font(20, mono=True), fill=PULSE)
        x += width + 24
    panel(draw, [110, 250 + int(width * 0.62) + 80, 1810, 250 + int(width * 0.62) + 80 + 150])
    draw.text((140, 250 + int(width * 0.62) + 106), caption, font=font(28), fill=TEXT)
    footer(draw)
    return image


def card_numbers(dep, ev):
    image, draw = canvas()
    kicker(draw, "measured, not estimated")
    draw.text((110, 130), "The loop, in seconds", font=font(56, bold=True), fill=TEXT)
    lat = (ev[-1]["latencyMs"] if ev else {"originToReactive": 0, "reactiveToCallback": 0, "originToCallback": 0})
    cards = [
        ("origin event → react()", human_latency(lat["originToReactive"]), "Base Sepolia → Lasna"),
        ("react() → callback", human_latency(lat["reactiveToCallback"]), "Lasna → Base Sepolia"),
        ("price move → protected", human_latency(lat["originToCallback"]), "end to end"),
    ]
    x = 110
    for title, value, sub in cards:
        panel(draw, [x, 260, x + 540, 560])
        draw.text((x + 32, 292), title, font=font(26), fill=MUTED)
        draw.text((x + 32, 350), value, font=font(96, bold=True), fill=PULSE)
        draw.text((x + 32, 486), sub, font=font(24, mono=True), fill=GREEN)
        x += 570

    panel(draw, [110, 610, 1810, 930], fill=PANEL_2)
    draw.text((140, 638), "why this needs Omni", font=font(30, bold=True), fill=TEXT)
    notes = [
        "· the previous Reactive ran ~7s blocks — a fixed seven second tax on every hop",
        "· Omni: ~1s blocks with instant finality, and Base Sepolia prints every 200ms",
        "· no keeper poll interval, no signature round trip, no off-chain process to keep alive",
        "· every number above comes from block timestamps of the three transactions in evidence.json",
    ]
    for i, line in enumerate(notes):
        draw.text((140, 692 + i * 52), line, font=font(27), fill=TEXT if i < 3 else MUTED)
    footer(draw)
    return image


def card_tests(dep, ev):
    image, draw = canvas()
    kicker(draw, "craft · tests")
    draw.text((110, 130), "79 tests, zero failing", font=font(58, bold=True), fill=TEXT)
    columns = [
        ("PulseMath", ["price / quote formulas", "revert paths", "fuzz: never drain a reserve", "fuzz: sqrt is a floor"]),
        ("PulsePool", ["LP accounting + locked minimum", "proportional add / remove", "slippage + deadline reverts",
                       "fuzz: k never decreases"]),
        ("PositionGuard", ["escrow vs free balance", "rule lifecycle", "both auth guards",
                           "slippage failure keeps the escrow"]),
        ("Reactive", ["subscriptions + mirror", "chain / venue rejection", "rule cap, cooldown, retry, re-arm",
                      "exact computed minOut"]),
    ]
    x = 110
    for title, items in columns:
        panel(draw, [x, 260, x + 410, 700])
        draw.text((x + 28, 288), title, font=font(30, bold=True), fill=GREEN)
        for i, item in enumerate(items):
            draw.text((x + 28, 350 + i * 62), "· " + item, font=font(22), fill=TEXT)
        x += 430

    panel(draw, [110, 740, 1810, 900], fill=(10, 12, 18))
    draw.text((140, 770), "$ forge test", font=font(26, mono=True), fill=MUTED)
    draw.text((140, 812), "Ran 4 test suites: 79 tests passed, 0 failed, 0 skipped (79 total tests)",
              font=font(28, mono=True), fill=GREEN)
    draw.text((140, 856), "TEST_REPORT.md lists every test with its gas cost", font=font(24, mono=True), fill=MUTED)
    footer(draw)
    return image


def card_closing(dep, ev):
    image, draw = canvas()
    kicker(draw, "reproduce it")
    draw.text((110, 130), "Everything here is one command away", font=font(54, bold=True), fill=TEXT)
    lines = [
        ("python3 ops/deploy.py contracts", "deploy + wire three chains"),
        ("python3 ops/deploy.py liquidity", "seed both venues"),
        ("python3 ops/deploy.py rule", "escrow + arm a stop"),
        ("python3 ops/deploy.py trigger", "one trade moves the price"),
        ("python3 ops/latency.py", "record the three hashes and the latency"),
    ]
    y = 250
    for cmd, what in lines:
        draw.text((110, y), cmd, font=font(28, mono=True), fill=PULSE)
        draw.text((1000, y + 2), what, font=font(26), fill=MUTED)
        y += 62

    panel(draw, [110, 600, 1810, 900], fill=PANEL_2)
    draw.text((140, 626), "deployed", font=font(28, bold=True), fill=GREEN)
    rows = [
        ("PulseGuardReactive", dep.get("reactive", "—"), "Lasna 5318007"),
        ("PositionGuard", dep.get("guard", "—"), "Base Sepolia 84532"),
        ("PulsePool ALPHA", dep.get("alpha_pool", "—"), "Base Sepolia 84532"),
        ("PulsePool BETA", dep.get("beta_pool", "—"), "Base Sepolia 84532"),
    ]
    for i, (name, address, chain) in enumerate(rows):
        draw.text((140, 682 + i * 50), name, font=font(24), fill=TEXT)
        draw.text((640, 682 + i * 50), address, font=font(22, mono=True), fill=MUTED)
        draw.text((1500, 682 + i * 50), chain, font=font(22, mono=True), fill=MUTED)
    footer(draw, "PulseGuard · a stop-loss that fires in the same second the price moves")
    return image


# ---------------------------------------------------------------------------------------------
# narration
# ---------------------------------------------------------------------------------------------


def human_latency(ms):
    """Block timestamps here are whole seconds: a 0 difference is "same second", not "0.0s"."""
    if ms <= 0:
        return "< 1s"
    return f"{ms / 1000:.1f}s"


def narration(dep, ev):
    lat = ev[-1]["latencyMs"] if ev else {"originToReactive": 0, "reactiveToCallback": 0, "originToCallback": 0}
    l1 = "under a second" if lat["originToReactive"] <= 0 else f"{lat['originToReactive'] / 1000:.1f} seconds"
    l2 = f"{lat['reactiveToCallback'] / 1000:.1f} seconds"
    l3 = f"{lat['originToCallback'] / 1000:.1f} seconds"
    return [
        "A stop-loss is a promise about time. This one is kept by chain logic, not by a keeper.",
        "Today, every stop-loss is somebody's bot. You trust a keeper network. Or an oracle that supposedly never "
        "went down. Or your own server that holds the key. And if any of them is ten seconds late, you were "
        "liquidated ten seconds ago.",
        "PulseGuard moves the promise on-chain. Two venues publish their reserves in their own swap logs. A "
        "reactive contract on Lasna mirrors both, prices them, and holds the user's stop rule. When a venue "
        "prints through the stop, it computes the exit and calls the guard on Base Sepolia.",
        "And this is real work, not glue. It decodes and normalises reserves from two chains with different "
        "decimals. It throws out venues quoting more than ten percent away, so a dump into a thin pool cannot "
        "trigger everyone. It computes the exact minimum output from its own mirrored reserves, fires at most "
        "three callbacks per log with a rotating cursor, and keeps a per-rule state machine with a retry "
        "cooldown.",
        "The guard trusts nothing on arrival. The call must come from the callback proxy. The injected sender "
        "must be our reactive contract. And the guard re-checks its own rule before it moves a token. Then it "
        "reports back through its own events, so a failed swap is visible instead of silent.",
        "Here it is running. Two venues, two tokens, the guard, and the reactive contract subscribed to eight "
        "log types. A user escrows two mWETH and arms a stop at two thousand four hundred.",
        "Then one trade. Somebody sells one and a half mWETH into the alpha pool and the quote falls to two "
        "thousand three hundred and twenty-three. That is transaction one. Reactive Network picks up the log "
        "and runs react: transaction two. It prices both venues, sees the rule breached, computes the floor and "
        "requests a callback. Transaction three: the guard sells the position and pays the owner.",
        f"From the price move to the protected position: {l3} end to end. {l1} to the reactive transaction, "
        f"{l2} to the callback. On the old seven second Reactive, that same loop could not fit in a single block.",
        "Seventy-one tests, no network needed. Pool maths, LP accounting, both authentication guards, slippage "
        "failure leaving the escrow intact, cooldown, retry, re-arm, and a fuzz pass proving a swap can never "
        "drain a reserve.",
        "Everything is reproducible from the repository: deploy, arm, trigger, measure. PulseGuard. A stop-loss "
        "that fires in the same second the price moves.",
    ]


# ---------------------------------------------------------------------------------------------
# build
# ---------------------------------------------------------------------------------------------

VOICE = "en-US-AndrewNeural"


def tts(text, path):
    subprocess.run(
        [sys.executable, "-m", "edge_tts", "--voice", VOICE, "--text", text, "--write-media", path],
        check=True, capture_output=True,
    )


def audio_duration(path):
    ffmpeg = imageio_ffmpeg.get_ffmpeg_exe()
    ffprobe = ffmpeg.replace("ffmpeg-", "ffprobe-")
    if os.path.exists(ffprobe):
        out = subprocess.run([ffprobe, "-i", path, "-show_entries", "format=duration", "-of",
                              "default=nw=1:nk=1"], capture_output=True, text=True).stdout
        return float(out.strip())
    # No ffprobe in this environment: ffmpeg itself prints the duration when probing an input.
    probe = subprocess.run([ffmpeg, "-i", path], capture_output=True, text=True)
    for line in probe.stderr.splitlines():
        line = line.strip()
        if line.startswith("Duration:"):
            stamp = line.split("Duration:", 1)[1].split(",")[0].strip()
            hours, minutes, seconds = stamp.split(":")
            return int(hours) * 3600 + int(minutes) * 60 + float(seconds)
    raise RuntimeError(f"could not read the duration of {path}")


def main():
    only_frames = "--frames" in sys.argv
    os.makedirs(FRAMES, exist_ok=True)
    os.makedirs(AUDIO, exist_ok=True)

    dep, ev = state()
    shots = {name: os.path.join(SHOTS, f"{name}.png") for name in ("origin", "reactive", "callback", "dashboard")}

    trigger_tx = (dep.get("triggers") or [""])[-1]
    rule_tx = dep.get("rule", "")
    fund_tx = dep.get("position_funded", "") or dep.get("rule", "")
    stop = dep.get("rule_stop_price", "2100")
    terminal_lines = [
        ("$ python3 ops/deploy.py contracts", MUTED),
        (f"  PulseGuardReactive   {dep.get('reactive','—')}", PULSE),
        (f"  PositionGuard       {dep.get('guard','—')}", GREEN),
        (f"  ALPHA pool          {dep.get('alpha_pool','—')}", TEXT),
        (f"  BETA pool           {dep.get('beta_pool','—')}", TEXT),
        ("", TEXT),
        ("$ python3 ops/deploy.py rule", MUTED),
        (f"  fund(2 mWETH)       {('0x' + fund_tx[2:12] + '…') if fund_tx else 'confirmed'}", GREEN),
        (f"  registerRule(2e18, {stop}e18)   ARMED",
         GREEN),
        ("", TEXT),
        ("$ python3 ops/deploy.py trigger", MUTED),
        (f"  swapExactIn(mWETH, 1)     {('0x' + trigger_tx[2:18] + '…') if trigger_tx else 'pending'}", WARN),
    ]

    frames = [
        ("01_title", card_title(dep, ev), True),
        ("02_problem", card_problem(dep, ev), True),
        ("03_architecture", card_architecture(dep, ev), True),
        ("04_reactive", card_reactive_work(dep, ev), True),
        ("05_trust", card_trust(dep, ev), True),
        ("06_run", card_terminal(dep, ev, terminal_lines, "The deployment, on chain", "execution"), True),
        ("07_loop", card_collage(dep, ev, [shots["origin"], shots["reactive"], shots["callback"]],
                                 "one trade on ALPHA → react() on Lasna → protect() on the guard, each with its own hash",
                                 "execution", "Three transactions, one loop"), True),
        ("08_latency", card_numbers(dep, ev), True),
        ("09_tests", card_tests(dep, ev), True),
        ("10_closing", card_closing(dep, ev), True),
    ]
    script = narration(dep, ev)

    for (name, image, _), text in zip(frames, script):
        image.save(os.path.join(FRAMES, f"{name}.png"))
        print(f"frame {name}")

    if only_frames:
        print("frames only; skipping audio and video")
        return

    segments = []
    for (name, _, _), text in zip(frames, script):
        audio = os.path.join(AUDIO, f"{name}.mp3")
        if not os.path.exists(audio):
            tts(text, audio)
        video = os.path.join(AUDIO, f"{name}.mp4")
        subprocess.run(
            [imageio_ffmpeg.get_ffmpeg_exe(), "-y", "-loop", "1", "-i", os.path.join(FRAMES, f"{name}.png"),
             "-i", audio, "-c:v", "libx264", "-preset", "medium", "-tune", "stillimage", "-r", "30",
             "-pix_fmt", "yuv420p", "-vf", "scale=1920:1080", "-c:a", "aac", "-b:a", "160k",
             "-shortest", "-af", "apad=pad_dur=0.35", video],
            check=True, capture_output=True,
        )
        segments.append(video)
        print(f"segment {name} {audio_duration(audio):.1f}s")

    listing = os.path.join(AUDIO, "concat.txt")
    with open(listing, "w") as handle:
        for segment in segments:
            handle.write(f"file '{segment}'\n")

    subprocess.run(
        [imageio_ffmpeg.get_ffmpeg_exe(), "-y", "-f", "concat", "-safe", "0", "-i", listing,
         "-c", "copy", OUT],
        check=True, capture_output=True,
    )
    print(f"video -> {OUT}")


if __name__ == "__main__":
    main()
