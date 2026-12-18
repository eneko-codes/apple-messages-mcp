#!/bin/bash
set -euo pipefail

ROOT="${CHECK_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

FOUND="$(grep -rnE 'ScriptingBridge|SBApplication|SBObject|SBElementArray' "$ROOT/Sources" "$ROOT/Package.swift" || true)"

if [ -n "$FOUND" ]; then
  echo "$FOUND" >&2
  echo "!! ScriptingBridge is not used in this repository: it turns a refused read into an empty value, hides the error number of an event, and raises Objective-C exceptions that cannot be caught from Swift." >&2
  echo "!! Send Apple events through MessagesConnection (Sources/MessagesMCPCore/AppleEvents.swift), build them from MessagesTerms (MessagesDictionary.swift) and read replies through MessagesSession (MessagesSession.swift)." >&2
  exit 1
fi

echo "    no ScriptingBridge"
