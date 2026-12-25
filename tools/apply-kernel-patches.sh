#!/bin/bash
# apply-kernel-patches.sh - turn a Linux v7.4 checkout into the o1s kernel tree.
#
# Puts linux/ on a fresh "o1s-7.4" branch at v7.4 and applies
# kernel/patches/o1s-7.4-tree: the 000*.patch commits with git am, then the
# 9999 working-tree patch with git apply. Works without a git identity
# (it uses a fixed one for the commits) and recovers from a failed earlier try.
#
# Usage:
#   git clone --depth 1 --branch v7.4 \
#     https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git linux
#   tools/apply-kernel-patches.sh            (LINUX=path/to/linux)
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/.." && pwd)
LINUX=${LINUX:-$ROOT/linux}
P=$ROOT/kernel/patches/o1s-7.4-tree
BRANCH=${BRANCH:-o1s-7.4}
fail() { echo "apply-kernel-patches: $*" >&2; exit 1; }
[ -d "$LINUX/.git" ] || [ -f "$LINUX/.git" ] || fail "no git checkout at $LINUX (clone Linux v7.4 there first)"
ls "$P"/000*.patch >/dev/null 2>&1 || fail "no patches in $P"
cd "$LINUX"
G=(git -c user.name="o1s build" -c user.email="o1s-build@localhost" -c core.autocrlf=false)

git rev-parse -q --verify 'v7.4^{commit}' >/dev/null ||
  fail "tag v7.4 not found (clone with: --branch v7.4)"

# Leftovers from an earlier failed attempt.
[ -d "$(git rev-parse --git-path rebase-apply)" ] && { echo "== aborting an unfinished git am"; "${G[@]}" am --abort || true; }
if [ -n "$(git status --porcelain --untracked-files=normal)" ]; then
  if [ "${FORCE:-0}" = 1 ]; then
    echo "== FORCE=1: discarding local changes in $LINUX"
  else
    fail "$LINUX has local changes. Re-run with FORCE=1 to discard them, or use a fresh clone."
  fi
fi

echo "== $BRANCH branch at v7.4"
"${G[@]}" checkout -q -f -B "$BRANCH" v7.4
git clean -qfd

echo "== applying $(ls "$P"/000*.patch | wc -l) commits"
"${G[@]}" am -q --keep-cr --whitespace=nowarn "$P"/000*.patch
echo "== applying the working-tree patch"
"${G[@]}" apply --whitespace=nowarn "$P"/9999-o1s-working-tree.patch

echo "== done: $(git log --oneline v7.4..HEAD | wc -l) commits + working-tree changes on $BRANCH"
echo "   next: KERNEL_LLVM=1 STOCK=<your Lineage boot.img> tools/build.sh"
