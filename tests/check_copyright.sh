#!/usr/bin/env bash
# SPDX-FileCopyrightText: 2026 AMP Works, LLC
# SPDX-License-Identifier: Apache-2.0

# Check that every code file has the SPDX header with this repo's exact owner and
# licence (.copyright.toml), and that REUSE.toml is current. CI's `reuse lint` only
# checks that some header is there. Run before pushing: bash tests/check_copyright.sh
# The tool lives in the claude-skills checkout; COPYRIGHT_AUDIT overrides its path.
# Prints SKIP and passes when the tool or a Python >= 3.11 is missing.
set -euo pipefail

TOOL="${COPYRIGHT_AUDIT:-$HOME/src/claude-skills/bin/copyright-audit.py}"
# A relative override is relative to the caller's directory, so resolve it before the cd.
case "$TOOL" in /*) ;; *) TOOL="$PWD/$TOOL" ;; esac
cd "$(dirname "$0")/.."

if [ ! -f "$TOOL" ]; then
  echo "SKIP: copyright-audit.py not found at $TOOL"
  exit 0
fi

PY=""
for p in python3 python3.13 python3.12 python3.11; do
  if "$p" -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then PY="$p"; break; fi
done
if [ -z "$PY" ]; then
  echo "SKIP: no Python >= 3.11 found (copyright-audit.py needs it)"
  exit 0
fi

if out="$("$PY" "$TOOL" check --repo . 2>&1)"; then
  printf '%s\n' "$out"
else
  printf '%s\n' "$out" >&2
  echo "if headers or REUSE.toml are out of date: $PY $TOOL apply --repo ." >&2
  exit 1
fi
