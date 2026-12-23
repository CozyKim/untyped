#!/bin/zsh
# 앱의 프롬프트를 설정된 서버로 돌려 결과표를 출력한다. 합격 기준은 없고 사람이 읽고 판단한다.
# 사용법: ./Scripts/evaluate-prompts.sh [dictation|translate|tone|rewrite]   다른 모델: MODEL=<이름> ./Scripts/evaluate-prompts.sh
set -euo pipefail
setopt extended_glob
ROOT="${0:A:h}/.."
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT
# 프롬프트를 복사하지 않고 앱의 소스를 그대로 컴파일한다. KeepAlive만 Core에 기대므로 뺀다.
swiftc -swift-version 6 -o "$BUILD/evaluate" "$ROOT/Scripts/evaluate-prompts/main.swift" \
    "$ROOT"/Sources/Untyped/Refine/*.swift~*/KeepAlive.swift
"$BUILD/evaluate" "$@"
