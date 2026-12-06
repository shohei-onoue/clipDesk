#!/bin/sh
# Web版をビルドして公開する。ビルド番号（日時）をアプリと version.json の両方に入れ、
# 古い版を使っている人のメイン画面に「更新」ボタンが出るようにする（lib/core/app_update.dart）。
set -eu
cd "$(dirname "$0")/.."
build=$(date +%Y%m%d%H%M)
flutter build web --release --build-number="$build" --dart-define=BUILD_NUMBER="$build" \
  --dart-define=CLIPDESK_MIGRATED_BACKEND="${CLIPDESK_MIGRATED_BACKEND:-false}"
firebase deploy --only hosting
echo "公開したビルド番号: $build"
