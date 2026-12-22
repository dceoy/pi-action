#!/usr/bin/env bats

setup() {
  repo_root="$(git -C "${BATS_TEST_DIRNAME}" rev-parse --show-toplevel)"
}

@test "release workflow concurrency group does not collide with called reusable workflows" {
  release="${repo_root}/.github/workflows/release.yml"
  run python3 - "${release}" << 'PYCODE'
import re
import sys
from pathlib import Path

workflow = Path(sys.argv[1]).read_text()
match = re.search(r"^concurrency:\n  group:\s*(.+)$", workflow, re.MULTILINE)
assert match, "top-level concurrency.group not found in release.yml"
group = match.group(1).strip().strip("'\"")
reserved = {
    "github-release-${{ github.repository }}",
    "github-major-version-tag-${{ github.repository }}",
    "github-release-pins-${{ github.repository }}",
}
assert group not in reserved, f"concurrency group {group!r} collides with called reusable workflow"
PYCODE
  [ "${status}" -eq 0 ]
}
