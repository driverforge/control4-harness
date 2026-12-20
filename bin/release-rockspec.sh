#!/bin/sh
set -eu

tag="${1:?usage: release-rockspec.sh vMAJOR.MINOR.PATCH}"
if ! printf '%s\n' "$tag" | grep -Eq '^v(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)$'; then
  printf '%s\n' "Invalid release tag: $tag" >&2
  exit 1
fi

version="${tag#v}-1"
rockspec="control4-harness-$version.rockspec"
sed -e "s/^version = \"dev-1\"$/version = \"$version\"/" \
    -e "/url = \"git+https:/a\\
  tag = \"$tag\",
" control4-harness-dev-1.rockspec > "$rockspec"
printf '%s\n' "$rockspec"
