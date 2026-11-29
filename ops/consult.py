#!/usr/bin/env python3
"""Ask the two consultant models to review the PulseGuard entry.

Usage: python3 consult.py <prompt_file> <context_file> [model]
Prints each model's answer plus token usage. Keys come from /root/.hermes/.env.
"""
import json
import os
import re
import sys

import requests

ENV_PATH = "/root/.hermes/.env"


def load_env(path=ENV_PATH):
    env = {}
    with open(path) as fh:
        for line in fh:
            m = re.match(r"^([A-Z0-9_]+)=(.*)$", line.strip())
            if m:
                env[m.group(1)] = m.group(2).strip().strip('"').strip("'")
    return env


ENV = load_env()
XC = ENV.get("XINGCHI_API_KEY", "")
AR = ENV.get("AGENTROUTER_API_KEY", "")

prompt = open(sys.argv[1]).read()
context = open(sys.argv[2]).read()
which = sys.argv[3] if len(sys.argv) > 3 else "both"
user_msg = prompt + "\n\n---\n\n" + context


def xingchi():
    url = "https://api.xingchiapi.com/v1/responses"
    payload = {
        "model": "gpt-6.1-sol",
        "input": [
            {"role": "system", "content": [{"type": "input_text", "text": "You are a meticulous hackathon judge and senior Solidity reviewer."}]},
            {"role": "user", "content": [{"type": "input_text", "text": user_msg}]},
        ],
        "reasoning": {"effort": "high"},
        "max_output_tokens": 4000,
    }
    r = requests.post(url, headers={"Authorization": f"Bearer {XC}", "content-type": "application/json"},
                      data=json.dumps(payload), timeout=600)
    print("== XINGCHI gpt-6.1-sol HTTP", r.status_code)
    if r.status_code != 200:
        print(r.text[:1500])
        return
    data = r.json()
    text = []
    for item in data.get("output", []):
        for part in item.get("content", []) or []:
            if part.get("type") in ("output_text", "text"):
                text.append(part.get("text", ""))
    print("usage:", data.get("usage"))
    print("\n".join(text) if text else json.dumps(data)[:3000])


def agentrouter():
    url = "https://agentrouter.org/v1/chat/completions"
    payload = {
        "model": "gpt-6.2-astra",
        "messages": [
            {"role": "system", "content": "You are a meticulous hackathon judge and senior Solidity reviewer."},
            {"role": "user", "content": user_msg},
        ],
        "max_tokens": 4000,
    }
    headers = {
        "Authorization": f"Bearer {AR}",
        "content-type": "application/json",
        "User-Agent": "curl/8.5.0",
        "Accept": "application/json",
    }
    r = requests.post(url, headers=headers, data=json.dumps(payload), timeout=600)
    print("== AGENTROUTER gpt-6.2-astra HTTP", r.status_code)
    if r.status_code != 200:
        print(r.text[:1500])
        return
    data = r.json()
    print("usage:", data.get("usage"))
    try:
        print(data["choices"][0]["message"]["content"])
    except Exception:  # noqa: BLE001
        print(json.dumps(data)[:3000])


if which in ("both", "xc"):
    xingchi()
if which in ("both", "ar"):
    agentrouter()
