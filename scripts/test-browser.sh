#!/bin/bash
# Builds the test server and drives localGPT Home in a browser, with synthetic data in temporary folders.
# It never opens the real home and changes no settings.
# BROWSER is chromium (the default) or webkit. HOME_TEST_SERVER is a server built elsewhere, which skips the build.
# Extra arguments go to Node, such as: scripts/test-browser.sh --test-name-pattern "wrong key"
set -euo pipefail
cd "$(dirname "$0")/.."
if ! (cd Tests/Browser && node -e 'require("playwright")') 2> /dev/null; then
    echo "The browser tests need Playwright. Install it once with:"
    echo "  npm ci --prefix Tests/Browser && (cd Tests/Browser && npx playwright install chromium webkit)"
    exit 1
fi
if [[ -z "${HOME_TEST_SERVER:-}" ]]; then
    swift build --product HomeTestServer
    HOME_TEST_SERVER="$(swift build --show-bin-path)/HomeTestServer"
fi
export HOME_TEST_SERVER BROWSER="${BROWSER:-chromium}"
echo "Browser tests in $BROWSER at $(git log -1 --format='%H %s' 2> /dev/null || echo "an unknown commit")"
cd Tests/Browser
node --test --test-concurrency=2 --test-reporter=spec "$@"
