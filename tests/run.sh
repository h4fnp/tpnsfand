#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
# runs all test_*.sh in this directory
cd "$(dirname "$0")" || exit 1
fail=0
for t in test_*.sh; do
  echo "=== $t"
  bash "$t" || fail=1
done
if [ "$fail" -eq 0 ]; then
  echo "ALL TESTS PASSED"
else
  echo "TESTS FAILED" >&2
  exit 1
fi
