# Run the automated tests

From the repository root, run:

```sh
python scripts/run_tests.py
```

The command runs the same default stages as CI on Windows and Linux x86-64. It prints each stage's output and a final summary. It runs all selected stages even if one fails, then exits nonzero if any failed. The default stages do not need a DCS installation or an existing Retribution profile.

## Set up a clean checkout

Install Git, Python 3.11, and Node.js 24 (with npm). Start from a Git checkout. On Ubuntu 24.04, install the system libraries used by headless Qt:

```sh
sudo apt-get update
sudo apt-get install -y libegl1 libgl1 libglib2.0-0t64 libxkbcommon0
```

Create and activate a virtual environment:

```powershell
# Windows (PowerShell)
python -m venv venv
.\venv\Scripts\Activate.ps1
```

```sh
# Linux
python3.11 -m venv venv
. venv/bin/activate
```

In either shell, install the dependencies and run the tests:

```sh
python -m pip install -r requirements.txt
npm --prefix client ci
python scripts/run_tests.py
```

The runner uses a temporary home and settings directories. It runs the default Qt tests offscreen and runs Jest once without watch mode. Lua 5.1 comes from `lupa`; you don't need a separate Lua interpreter.

## Select stages

| Stage | Runs by default? | What it runs |
| --- | --- | --- |
| `python` | Yes | pytest tests under `tests/` and in-package test directories under `game/`, excluding dedicated stages and the fuzz tests excluded by `pytest.ini`. |
| `lua` | Yes | Lua 5.1 unit scripts through pytest. Each repo-owned `*_test.lua` must be registered in the harness, and the shipped plugin scripts are compile/MIST-checked in the same stage. |
| `react` | Yes | Runtime Jest tests through `npm test` in `client/`. |
| `integration` | Yes | pytest tests marked `integration` that need no DCS install. This is the only stage that allows an empty selection. |
| `ui-acceptance` | No | Browser/Qt acceptance tests marked `ui_acceptance`. |
| `dcs` | No | Real-DCS tests marked `dcs`; run only on a suitable DCS host. |

Pass `--stage` once per stage to run only those stages. For example:

```sh
python scripts/run_tests.py --stage python --stage lua
python scripts/run_tests.py --stage ui-acceptance
```

Put tests that need host-only dependencies during collection under `tests/ui_acceptance/` or `tests/real_dcs/`, and mark them `ui_acceptance` or `dcs` respectively. The runner only collects those directories in their corresponding stages. Elsewhere, pytest imports test modules before filtering by marker, so keep host-only imports and setup inside fixtures or test bodies. Set any real installation path explicitly rather than relying on the temporary test profile.

The `lua` stage runs scripts through pytest with `lupa.lua51`. If that runtime is missing, the stage fails rather than skipping. Some scripts also have standalone instructions in their headers, but running a script directly does not run the inventory or plugin checks. The CSAR serialization round-trip also uses Lua 5.1, but it is a Python test: select `--stage python` to include it. Bare `pytest` uses the same default marker filter as the `python` stage, but it can also collect the Lua wrapper. Use the runner for separate stage results.

The kneeboard golden-image tests run in the `python` stage but skip by default. Set `RUN_KNEEBOARD_VISUAL_TESTS=1` before running that stage to enable them. A skip is reported with its reason; deselected tests, such as fuzz tests, are counted separately.

Use `--coverage` to generate coverage reports. Formatting, mypy, and the React production build remain separate CI gates. The client's type-only assertions run in the production build's TypeScript type check, not in Jest.
