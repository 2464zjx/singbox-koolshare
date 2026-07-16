#!/bin/sh
set -eu

PROJECT_ROOT=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
OUTPUT=${1:-${PROJECT_ROOT}/dist/singbox.tar.gz}

cd "${PROJECT_ROOT}/tools/subconv"
go test -mod=vendor ./...
go vet -mod=vendor ./...
CGO_ENABLED=0 GOOS=linux GOARCH=arm64 \
    go build -mod=vendor -buildvcs=false -trimpath -ldflags '-s -w' \
    -o "${PROJECT_ROOT}/plugin/singbox/bin/singbox-sub" .

python3 "${PROJECT_ROOT}/tools/package.py" --output "${OUTPUT}"
python3 "${PROJECT_ROOT}/tools/verify_package.py" "${OUTPUT}"
sha256sum "${OUTPUT}"
