#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TASK_OUTPUT="$(mktemp -d "${TMPDIR:-/tmp}/lingmou-skill-tests.XXXXXX")"
trap 'rm -rf "$TASK_OUTPUT"' EXIT
"$ROOT/scripts/with-xcode.sh" swiftc \
    "$ROOT/AIStatusBar/Sources/SkillInstaller.swift" \
    "$ROOT/tests/SkillInstallerTests/main.swift" -o "$TASK_OUTPUT/tests"
"$TASK_OUTPUT/tests" "$TASK_OUTPUT"
python3 "$ROOT/tests/SkillInstallerTests/test_cli.py"
python3 -c 'import pathlib, sys; compile(pathlib.Path(sys.argv[1]).read_text(), sys.argv[1], "exec")' \
    "$ROOT/AIStatusBar/Resources/Skills/lingmou-data/scripts/lingmou-data"
