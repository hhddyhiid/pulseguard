#!/bin/sh
# Everything a reviewer can run without a testnet or a key: build, the full suite, and the whole loop
# (including the control run) on a local anvil chain. Same as `make verify`, for boxes without make.
set -eu
cd "$(dirname "$0")"
echo "== forge build"
forge build
echo "== forge test"
forge test
echo "== local end-to-end loop"
python3 ops/local_demo.py
echo "== verify: contracts build, tests pass, the local loop protects a position, and the control fires nothing"
