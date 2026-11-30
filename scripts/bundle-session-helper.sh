#!/bin/sh
set -eu
# MuxifySessionHelper built the helper into the same products folder as the app. A fresh copy on every build:
# Xcode's embed step skipped the copy after a change of signing identity alone, and left the old signature inside.
helper="Muxify Session Helper.app"
destination="$TARGET_BUILD_DIR/$CONTENTS_FOLDER_PATH/Helpers"
mkdir -p "$destination"
rm -rf "$destination/$helper.new"
ditto "$BUILT_PRODUCTS_DIR/$helper" "$destination/$helper.new"
# The app's identity, so the app's seal accepts it. The app is signed after this phase.
codesign --force --sign "${EXPANDED_CODE_SIGN_IDENTITY:--}" "$destination/$helper.new"
rm -rf "$destination/$helper"
mv "$destination/$helper.new" "$destination/$helper"
