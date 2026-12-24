#!/bin/sh
# Xcode Cloud runs this right after cloning the repo.
# project.yml is the source of truth; regenerate Waqt.xcodeproj from it so
# changes made without a Mac (e.g. from a cloud Claude session) still build.
set -e
cd "$CI_PRIMARY_REPOSITORY_PATH"
brew install xcodegen
xcodegen generate
