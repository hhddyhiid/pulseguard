.PHONY: build test local snapshot deploy seed arm trigger latency video clean

build:
	forge build

test:
	forge test -vv

local:
	python3 ops/local_demo.py

snapshot:
	forge test --json | python3 -c "import json,sys; d=json.load(sys.stdin); print(sum(len(v['test_results']) for v in d.values()), 'tests')"

deploy:
	python3 ops/deploy.py contracts

seed:
	python3 ops/deploy.py liquidity

arm:
	python3 ops/deploy.py rule

trigger:
	python3 ops/deploy.py trigger

latency:
	python3 ops/latency.py

video:
	python3 ops/build_video.py

clean:
	forge clean && rm -rf demo/frames demo/audio
