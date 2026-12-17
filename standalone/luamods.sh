#!/bin/sh
# luamods.sh - prints the Lua C modules the standalone executable and the
# embedded C API link, each at its latest GitHub release, as one line of
# NAME=OWNER/REPO@TAG words (the form fetch.sh reads from LUAMODS).
#
# The latest release is where github.com/OWNER/REPO/releases/latest
# redirects to; a repository without a release fails the script. The C
# libraries below these modules stay pinned in fetch.sh.
#
# Run on the host by Makefile.standalone (the result goes into the image
# build as the build argument LUAMODS, so a new release rebuilds the image
# from fetch.sh on), and by fetch.sh itself when LUAMODS is not set.

set -eu

out=
for m in luafilesystem=lunarmodules/luafilesystem \
         carray=osch/lua-carray \
         lpcre=osch/lua-lpcre \
         compress=osch/lua-compress \
         digest=osch/lua-digest \
         cipher=osch/lua-cipher; do
    repo=${m#*=}
    url=$(curl -fsSL --retry 3 -o /dev/null -w '%{url_effective}' \
              "https://github.com/$repo/releases/latest")
    tag=${url##*/releases/tag/}
    if [ "$tag" = "$url" ] || [ -z "$tag" ]; then
        echo "luamods.sh: no latest release found for $repo ($url)" >&2
        exit 1
    fi
    out="$out${out:+ }$m@$tag"
done
echo "$out"
