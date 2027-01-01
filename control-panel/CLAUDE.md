## Commands

- run: `./run.sh` (serves the dashboard on 127.0.0.1:8760; live service, `--doctor` for a no-server check)
- test: `pytest -q`
- test-changed: `scripts/test_changed.sh`
- lint: n/a: dropped (kuhy, 2026-11-27)
- coverage: `python3 -m pytest -q --cov --cov-branch --cov-report=lcov`
- coverage-gaps: `coverage-gaps coverage.lcov`
- deploy: `git -C ~/src/digital-wellbeing/control-panel pull --ff-only && ~/src/digital-wellbeing/control-panel/install.sh` (updates the live checkout, rebuilds web/dist, restarts control-panel-web, exits 1 unless /api/health answers)
