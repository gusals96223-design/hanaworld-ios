#!/bin/bash
# 맥에서만 돈다(CI 의 "Test options merge"). 설정 합치기 규칙이 안드로이드 앱과 같은지 본다.
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)/options_test"
clang -fobjc-arc -Wall -Werror -framework Foundation Natives/hana/HanaOptions.m tests/options_test.m -o "$OUT"
"$OUT" tests/options-cases.json
