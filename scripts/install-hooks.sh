#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
if git config --get core.hooksPath >/dev/null; then
    echo "Review existing core.hooksPath before installing." >&2
    exit 1
fi
scanner=$(command -v "${GITLEAKS_BIN:-gitleaks}")
"$scanner" version
hook=$(git rev-parse --git-path hooks/pre-push)
mkdir -p "$(dirname "$hook")"
if [ -e "$hook" ] && ! cmp -s scripts/pre-push "$hook"; then
    echo "Existing pre-push hook requires manual integration." >&2
    exit 1
fi
git config --local sono.gitleaks "$scanner"
if [ ! -e "$hook" ]; then
    install -m 755 scripts/pre-push "$hook"
fi
chmod +x "$hook"
exclude=$(git rev-parse --git-path info/exclude)
for pattern in /docs/ /validation/ /AGENTS.md; do
    grep -qxF "$pattern" "$exclude" 2>/dev/null || printf '\n%s\n' "$pattern" >> "$exclude"
done
