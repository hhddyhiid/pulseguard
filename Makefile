.PHONY: build test verify local snapshot test-report docs readme deploy seed arm sync control trigger latency video dashboard-data all clean status

build:
	forge build

test:
	forge test -vv

# One command from a clean checkout: compiles, runs the suite, and replays the whole loop on a local
# chain (the reactive stand-in, the callback, the guard and a control run that must not fire).
verify: build test local
	@echo "verify: contracts build, tests pass, and the local loop protects a position while the control run fires nothing"

local:
	python3 ops/local_demo.py

snapshot:
	forge test --json | python3 -c "import json,sys; d=json.load(sys.stdin); print(sum(len(v['test_results']) for v in d.values()), 'tests')"

test-report:
	python3 ops/test_report.py

# One source of truth: README, the judge guide and the submission text are generated from the record.
docs:
	python3 ops/fill_docs.py

# --- testnet (Base Sepolia + Reactive Lasna); each step is idempotent -------------------------
deploy:
	python3 ops/deploy.py contracts

seed:
	python3 ops/deploy.py liquidity

arm:
	python3 ops/deploy.py rule

sync:
	python3 ops/deploy.py sync

control:
	python3 ops/deploy.py control

trigger:
	python3 ops/deploy.py trigger

latency:
	python3 ops/latency.py

status:
	python3 ops/deploy.py status

# The run tables in README.md are generated from the record, so a number cannot drift by hand.
readme:
	python3 ops/fill_readme.py

# --- recording -------------------------------------------------------------------------------
dashboard-data:
	cp deployments.json evidence.json dashboard/

video:
	python3 ops/build_video.py

# One recorded run, in the only order that works (subscriptions before logs).
all: build test deploy seed arm sync control trigger latency dashboard-data readme docs video

clean:
	forge clean && rm -rf demo/frames demo/audio
