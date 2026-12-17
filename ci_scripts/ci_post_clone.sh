#!/bin/sh
# Xcode Cloud: перед сборкой пересоздаём проект из project.yml (XcodeGen).
set -e
cd "$CI_PRIMARY_REPOSITORY_PATH"
# Номер сборки выше прежних из Codemagic, чтобы TestFlight не отклонил загрузку.
if [ -n "$CI_BUILD_NUMBER" ]; then
  sed -i '' "s/CURRENT_PROJECT_VERSION: \".*\"/CURRENT_PROJECT_VERSION: \"$((1000 + CI_BUILD_NUMBER))\"/" project.yml
fi
brew install xcodegen
xcodegen generate
