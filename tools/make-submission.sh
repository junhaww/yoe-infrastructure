#!/usr/bin/env bash
# 제출용 zip 만들기: 학번_이름_최종과제.zip
#   - git 이 무시하는 파일(.gitignore)은 넣지 않는다 → tfstate, tfvars, 키, ops 접속 파일, .terraform 제외
#   - 금지 파일 이름 검사 + gitleaks 로 한 번 더 검사한 뒤에만 만든다
#   사용법: tools/make-submission.sh 32235033 홍길동
set -Eeuo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd)"
ID="${1:?학번}"; NAME="${2:?이름}"
ROOT="$ID"
ARCHIVE="${ID}_${NAME}_최종과제.zip"
cd "$REPO"
mapfile -t FILES < <(git ls-files -co --exclude-standard)
bad=$(printf '%s\n' "${FILES[@]}" | grep -E '(\.tfstate|terraform\.tfvars$|\.env$|_ed25519|\.pem$|ssh_config$|lab\.env$|/\.terraform/)' || true)
[ -z "$bad" ] || { echo "제출 금지 파일이 포함됨:"; echo "$bad"; exit 1; }
STAGE=$(mktemp -d)
mkdir -p "$STAGE/$ROOT"
for f in "${FILES[@]}"; do mkdir -p "$STAGE/$ROOT/$(dirname "$f")"; cp -p "$f" "$STAGE/$ROOT/$f"; done
if command -v gitleaks >/dev/null 2>&1; then
  gitleaks dir "$STAGE/$ROOT" --config .gitleaks.toml --redact --no-banner
else
  MSYS_NO_PATHCONV=1 docker run --rm -v "$STAGE":/s -v "$REPO/.gitleaks.toml":/cfg.toml:ro zricethezav/gitleaks:v8.21.2 \
    dir "/s/$ROOT" --config /cfg.toml --redact --no-banner
fi
[ -f "$STAGE/$ROOT/docs/REPORT.pdf" ] || echo "경고: docs/REPORT.pdf 가 없다"
# 한글 폴더 이름이 Windows 에서 깨지지 않도록 UTF-8 플래그를 붙이는 Python zipfile 로 묶는다
ZIPPY='import os,sys,zipfile
root,out=sys.argv[1],sys.argv[2]
with zipfile.ZipFile(out,"w",zipfile.ZIP_DEFLATED) as z:
    for d,_,fs in os.walk(root):
        for f in fs:
            p=os.path.join(d,f); z.write(p,p)'
if command -v python3 >/dev/null 2>&1 && python3 -c 'import sys' >/dev/null 2>&1; then
  (cd "$STAGE" && python3 -c "$ZIPPY" "$ROOT" "$ARCHIVE")
else
  MSYS_NO_PATHCONV=1 docker run --rm -v "$STAGE":/s -w /s python:3.12-slim python -c "$ZIPPY" "$ROOT" "$ARCHIVE"
fi
mv "$STAGE/$ARCHIVE" "$REPO/$ARCHIVE"
rm -rf "$STAGE"
ls -l "$REPO/$ARCHIVE"
