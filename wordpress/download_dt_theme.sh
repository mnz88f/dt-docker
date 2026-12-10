#!/usr/bin/env bash
# Download the latest Disciple.Tools theme

set -euo pipefail

THEME_URL="https://github.com/DiscipleTools/disciple-tools-theme/releases/latest/download/disciple-tools-theme.zip"
THEMES_DIR="./themes"
mkdir -p "$THEMES_DIR"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT # Delete when script is finished

for tool in curl unzip; do
    if ! command -v "$tool" >/dev/null; then
        echo "Error: $tool is not installed." >&2
        exit 1
    fi
done

echo "Downloading $THEME_URL"
curl --fail --location --silent --show-error \
    --output "$TMP_DIR/theme.zip" "$THEME_URL"

echo "Extracting"
unzip -q "$TMP_DIR/theme.zip" -d "$TMP_DIR/extracted"

# Replace each extracted folder completely, so files removed upstream
# don't linger from an older version
for item in "$TMP_DIR/extracted"/*; do
    name="$(basename "$item")"
    rm -rf "${THEMES_DIR:?}/$name" # Fail with an error if THEMES_DIR is empty
    mv "$item" "$THEMES_DIR/$name"

    # Make sure the non-root user in the container can read everything
    # chmod -R u+rwX,go+rX "$THEMES_DIR/$name"

    version="$(grep -m1 -i '^[[:space:]]*Version:' "$THEMES_DIR/$name/style.css" 2>/dev/null \
        | sed 's/.*:[[:space:]]*//' || true)"
    echo "Installed $name ${version:+(version $version)} into $THEMES_DIR"
done
