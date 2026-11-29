#!/usr/bin/env python3
"""Probe the two model providers used as consultants: list models and read quota.

Runs on the French VPS where the keys live (read from /root/.hermes/.env).
Prints only non-secret information: model ids, balances, HTTP status codes.
"""
import json
import os
import re

import requests

ENV_PATH = "/root/.hermes/.env"
KEY_NAMES = ("XINGCHI_API_KEY", "AGENTROUTER_API_KEY")


def load_env(path=ENV_PATH):
    env = {}
    with open(path) as fh:
        for line in fh:
            line = line.strip()
            m = re.match(r"^([A-Z0-9_]+)=(.*)$", line)
            if m:
                env[m.group(1)] = m.group(2).strip().strip('"').strip("'")
    return env


ENV = load_env()
XC = ENV.get("XINGCHI_API_KEY", "")
AR = ENV.get("AGENTROUTER_API_KEY", "")


def get(url, key, timeout=25):
    try:
        r = requests.get(url, headers={"Authorization": f"Bearer {key}"}, timeout=timeout)
        return r.status_code, r.text[:2000]
    except Exception as exc:  # noqa: BLE001
        return None, f"ERR {exc}"


print("xingchi key len", len(XC), "agentrouter key len", len(AR))

for base in ("https://api.xingchiapi.com/v1",):
    code, body = get(f"{base}/models", XC)
    print("XC models", code, body[:600])
    for path in ("/dashboard/billing/subscription", "/dashboard/billing/credit_grants", "/user/balance"):
        code, body = get(base + path, XC)
        print("XC", path, code, body[:400])

for base in ("https://agentrouter.org/v1", "https://api.agentrouter.org/v1"):
    code, body = get(f"{base}/models", AR)
    print("AR models", base, code)
    if code == 200:
        try:
            ids = [m.get("id") for m in json.loads(body).get("data", [])]
            print("  count", len(ids))
            print("  astra/sol:", [i for i in ids if i and ("astra" in i or "sol" in i or "gpt-6" in i)][:20])
        except Exception:  # noqa: BLE001
            print("  raw", body[:400])
    else:
        print("  body", body[:300])
    for path in ("/dashboard/billing/subscription", "/user/balance", "/credits"):
        code, body = get(base + path, AR)
        print("AR", path, code, body[:300])
