#!/bin/sh
# fetch.sh - runs during every builder image build (Dockerfile.*):
# downloads the third-party sources into the current directory. The C
# libraries are pinned here (URL + SHA256, the only place with their
# versions); the Lua C modules are taken at their latest release, as
# LUAMODS names them (standalone/luamods.sh; the Makefile resolves it once
# and passes it to all three images, so the Windows, macOS and Linux
# executables are built from identical sources).
#
# The tarball names written here are what deps.sh unpacks; luamods.txt
# (the LUAMODS line) is where deps.sh takes the modules' versions from.

set -eu

fetch() {   # fetch <local name> <sha256> <url> [<mirror url>...]
    # Each URL in turn until one downloads; the pinned SHA256 decides, so a
    # mirror can only ever supply the identical file.
    name=$1 sha=$2
    shift 2
    for url in "$@"; do
        if curl -fsSL --retry 3 -o "$name" "$url"; then
            echo "$sha  $name" | sha256sum -c -
            return
        fi
        echo "fetch.sh: $url failed, trying the next source" >&2
    done
    echo "fetch.sh: no source for $name could be downloaded" >&2
    return 1
}

# ---- C libraries ------------------------------------------------------------
fetch lua.tar.gz \
    1c4b4068d67061f2a2231ad2b5422e77acea1487ea9890f6320af614f4373dce \
    https://www.lua.org/ftp/lua-5.5.1.tar.gz \
    https://www.tecgraf.puc-rio.br/lua/ftp/lua-5.5.1.tar.gz
fetch pcre2.tar.bz2 \
    47fe8c99461250d42f89e6e8fdaeba9da057855d06eb7fc08d9ca03fd08d7bc7 \
    https://github.com/PCRE2Project/pcre2/releases/download/pcre2-10.47/pcre2-10.47.tar.bz2
fetch zlib.tar.gz \
    bb329a0a2cd0274d05519d61c667c062e06990d72e125ee2dfa8de64f0119d16 \
    https://github.com/madler/zlib/releases/download/v1.3.2/zlib-1.3.2.tar.gz
fetch brotli.tar.gz \
    816c96e8e8f193b40151dad7e8ff37b1221d019dbcb9c35cd3fadbfe6477dfec \
    https://github.com/google/brotli/archive/refs/tags/v1.2.0.tar.gz
fetch zstd.tar.gz \
    eb33e51f49a15e023950cd7825ca74a4a2b43db8354825ac24fc1b7ee09e6fa3 \
    https://github.com/facebook/zstd/releases/download/v1.5.7/zstd-1.5.7.tar.gz
fetch xz.tar.gz \
    0014c7886930454fe8bd4228665b51af55eeae560ea135c9c4cd33f55b2591d9 \
    https://github.com/tukaani-project/xz/releases/download/v5.8.4/xz-5.8.4.tar.gz
fetch bzip2.tar.gz \
    ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269 \
    https://sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz

# ---- Lua C modules: the latest release of each (luamods.sh) ------------------
# GitHub's tarball of the release tag; no checksum to compare with, as the
# version is only known now
LUAMODS=${LUAMODS:-$(sh "$(dirname "$0")/luamods.sh")}
for m in $LUAMODS; do
    name=${m%%=*} rest=${m#*=}
    repo=${rest%@*} tag=${rest##*@}
    curl -fsSL --retry 3 -o "$name.tar.gz" \
        "https://github.com/$repo/archive/refs/tags/$tag.tar.gz"
    echo "fetch.sh: $name $tag ($repo)"
done
echo "$LUAMODS" > luamods.txt

echo "fetch: all sources downloaded, the pinned ones verified"
