--------------------------------------------------------------------------------
-- File:         test-cli/Cases.lua
--
-- Description:  The CLI test matrix -- pure data, plus the flattening into the
--               list of individual test cases.
--
--               This is where new variants are added, and the only file one
--               needs to read to know WHAT is tested. It contains no logic
--               about how a case is executed or compared.
--
--               Every case is prepared, run and observed the SAME way -- there
--               is no per-kind comparison logic anywhere. The tables
--               below are declaration groups that share two defaults (see
--               Cases.GROUPS at the bottom): how the case's work/ directory is
--               filled, and whether the variant runs once per image or once
--               over the whole selection.
--
-- Matrices are derived 1:1 from the upstream POD OPTIONS reference
-- (vendor/exiftool/exiftool, "Option Details").
--
-- SCOPE: how many images a variant is run against. Crossing every option with
-- all vendored test images is mostly redundant -- an output formatter like
-- -s3 or -csv exercises the same code path on the last file as on the 15th,
-- and the cost (reference cache size, generation time) grows with every
-- option added.
--
--   'core' (default) -- one representative per format family (see CORE_IMAGES).
--                       Right for everything whose logic is format-independent:
--                       output formatting, tag selection, grouping, options.
--   'all'            -- all selected images. Reserved for variants where the
--                       format variety IS the test: plain extraction and the
--                       core write paths (writability differs wildly per
--                       format).
--
-- TEST_CLI_SCOPE=all overrides this and runs the full cross product.
--
-- COPY: a row may list further repo-relative files (`copy = { 'src/...' }`)
-- that the case gets in work/ under their basename, with the same pinned
-- times as its images -- for an input that must stay out of the image
-- selection. An entry `{ from = 'src/...', as = 'NAME' }` gives the copy the
-- name NAME instead (one the checkout cannot carry, such as a non-ASCII
-- name); `{ link = 'TARGET', as = 'NAME' }` makes NAME a symbolic link to
-- TARGET, which need not exist (not on Windows, see Driver:prepare).
--
-- IMAGES: a row may instead name its images explicitly, as basenames looked up
-- in both image directories: `images = { 'lex_Vorbis_TagNames.flac' }`. That is
-- for an option branch that only one format (or one fixture) reaches -- a
-- verbose dump, an embedded stream, a tag-name rule. Such a row is not a scope:
-- TEST_CLI_SCOPE=all leaves it alone, TEST_CLI_IMAGES/LIMIT narrow it like any
-- other selection, and a basename that exists in neither directory stops the
-- matrix build.
--------------------------------------------------------------------------------

local Expressions = require('test-cli.Expressions')

local Cases = {}

-- One file per format family: JPEG flavours (EXIF/IPTC/XMP/maker notes/GPS),
-- raw, TIFF, PNG/GIF, video, audio, documents, sidecar, container.
Cases.CORE_IMAGES = {
    'ExifTool.jpg',   -- EXIF + IPTC + XMP in one file (the all-rounder)
    'Canon.jpg',      -- maker notes
    'Nikon.jpg',      -- different maker notes
    'GPS.jpg',        -- GPS group
    'IPTC.jpg',       -- IPTC-heavy
    'ExifTool.tif',   -- TIFF
    'CanonRaw.cr2',   -- raw
    'PNG.png',        -- PNG chunks
    'GIF.gif',        -- GIF
    'QuickTime.mov',  -- video / QuickTime atoms
    'MP3.mp3',        -- audio / ID3
    'PDF.pdf',        -- document
    'XMP.xmp',        -- sidecar
    'Photoshop.psd',  -- PSD (no layers: LayerCount 0; the layer records are
                      --  covered by lex_PhotoshopLayers.psd via `default`)
}

-- Images whose readers print verbose output of their own (the dump-*
-- variants in READ)
-- the GIF images of the GIF write variants in WRITE: the vendored one (comment,
-- XMP, ICC_Profile), a bare GIF87a, an animation with every block type, and
-- an XMP block after the image data
local GIF_WRITE_IMAGES = {
    'GIF.gif', 'lex_GIF_Plain87a.gif', 'lex_GIF_Animated.gif', 'lex_GIF_LateXMP.gif',
}

-- the Jpeg2000 fixtures: box walker branches, uuid boxes, Brotli boxes, a C2PA
-- JUMBF file, JXL codestreams (split into jxlp boxes, bare) with an Orientation,
-- brob boxes of uncompressed Brotli data, JPEG reconstruction data
local J2K_IMAGES = {
    'lex_Jpeg2000_ToEOF.jp2', 'lex_Jpeg2000_UUID.jp2', 'lex_Jpeg2000_Truncated.jp2',
    'lex_Jpeg2000_Fragmented.jpx', 'lex_Jpeg2000_Codestream.jp2', 'lex_Jpeg2000_JUMBF.c2pa',
    'lex_Jpeg2000_BrotliCase.jxl', 'lex_Jpeg2000_BrotliBad.jxl', 'lex_Jpeg2000_Plain.jxl',
    'lex_Jpeg2000_JXLOrient.jxl', 'lex_Jpeg2000_JXLCodestream.jxl',
    'lex_JXL_BrotliStored.jxl', 'lex_JXL_BrotliCut.jxl',
    'JXL3.jxl', 'JXL4.jxl', 'lex_JXL_JbrdExtended.jxl',
}
-- the Jpeg2000 fixtures of the write variants (the C2PA file is not writable)
local J2K_WRITE_IMAGES = {
    'lex_Jpeg2000_ToEOF.jp2', 'lex_Jpeg2000_UUID.jp2', 'lex_Jpeg2000_Truncated.jp2',
    'lex_Jpeg2000_Fragmented.jpx', 'lex_Jpeg2000_Codestream.jp2',
    'lex_Jpeg2000_BrotliCase.jxl', 'lex_Jpeg2000_BrotliBad.jxl', 'lex_Jpeg2000_Plain.jxl',
    'lex_Jpeg2000_JXLOrient.jxl', 'lex_Jpeg2000_JXLCodestream.jxl',
    'lex_JXL_BrotliStored.jxl', 'lex_JXL_BrotliCut.jxl',
    'JXL3.jxl', 'JXL4.jxl', 'lex_JXL_JbrdExtended.jxl',
}
-- JXL files with JPEG reconstruction data ('jbrd' box): plain and Brotli boxes
-- of EXIF and XMP before the main image, no XMP, metadata in every kind of
-- segment (EXIF and XMP in several ones)
local JBRD_IMAGES = {
    'JXL3.jxl', 'JXL4.jxl', 'lex_Jpeg2000_JXLOrient.jxl', 'lex_JXL_JbrdExtended.jxl',
}
-- the R3D images of the red-* variants: the Red directory where the header
-- says, a large one, and one found by searching for its first tag
local RED_IMAGES = { 'Red.r3d', 'lex_Red_LargeDir.r3d', 'lex_Red_XE.r3d' }

-- Samsung: STMN maker notes with a Samsung IFD, encrypted Type2 tags, SEFT
-- trailer blocks (QDIO, SingleShotMeta, Samsung Gallery junk), MP4 INFO and
-- 'sefd' atoms
-- the self-copy cases (w-mn-copy & Co.): maker notes of the main vendors
local SELFCOPY_IMAGES = {
    'Canon.jpg', 'Canon1DmkIII.jpg', 'Nikon.jpg', 'NikonD70.jpg', 'NikonD2Hs.jpg', 'Pentax.jpg',
    'Olympus.jpg', 'Olympus2.jpg', 'OlympusE1.jpg', 'Kodak.jpg', 'Minolta.jpg', 'Panasonic.jpg',
    'Sony.jpg', 'FujiFilm.jpg', 'GPS.jpg', 'ExifTool.jpg', 'lex_Pentax_K5.jpg',
}
-- maker notes whose entry count is patched in place while reading (the
-- rebuilt maker notes carry it), a UserComment that is no valid UTF-8
local PATCHED_COUNT_IMAGES = { 'lex_Olympus_FocusInfoBad.jpg', 'lex_MakerNotes_GE2.jpg' }
local SAMSUNG_IMAGES = {
    'lex_Samsung_STMN.jpg', 'lex_Samsung_Type2.jpg', 'lex_Samsung_Trailer.jpg',
    'lex_Samsung_Gallery.jpg', 'lex_Samsung_INFO.mov',
}

-- the Canon CameraInfo, Canon VignettingCorr, Nikon ShotInfo/NEFInfo/NCTG, Leica
-- AFConfiguration and PanasonicRaw CameraIFD fixtures of the canon-nikon-*
-- variants
local CANON_NIKON_IMAGES = {
    'lex_Canon_AFTrackingR5m2.jpg', 'lex_Canon_AFTracking128.jpg', 'lex_Canon_AFTrackingR6.jpg',
    'lex_Canon_AFTrackingR10.jpg', 'lex_Canon_FirmInfo5DmkIII.jpg', 'lex_Canon_FirmInfoUnknown.jpg',
    'lex_Canon_VignettingCorrWrapped.jpg', 'lex_Canon_VignettingCorrR6EF.jpg',
    'lex_Nikon_ShotInfoZ6III.jpg', 'lex_Nikon_NEFInfo.jpg', 'lex_Leica_AFConfiguration.jpg',
    'lex_PanasonicRaw_FocusDistance.rw2', 'lex_Nikon_Z6IIIRecording.jpg', 'lex_Nikon_Z6IIIMenu.jpg',
    'lex_Nikon_Info1.jpg', 'lex_Nikon_Info2.jpg', 'lex_Nikon_NCTG1.mov', 'lex_Nikon_NCTG2.mov',
}

-- the QuickTime fixtures of the qt-new-* variants
local QT_NEW_IMAGES = {
    'lex_QuickTime_StereoXiaomi.heic', 'lex_QuickTime_VideoExt.mp4', 'lex_QuickTime_LigoGPS116.mp4',
    'lex_QuickTime_InstX6.mp4', 'lex_QuickTime_SoundV2.mov', 'lex_QuickTime_AndroidKeys.mp4',
    'lex_QuickTime_ZeroTrailer.mp4',
}

-- the EXE fixtures of the exe-* variants: UAPI.8 package notes in ELF and PE
-- files, ELF files cut off, PE debug information with and without REPRO entry
local EXE_IMAGES = {
    'lex_EXE_Package.elf', 'lex_EXE_Package32.elf', 'lex_EXE_CutSections.elf', 'lex_EXE_CutHeader.elf',
    'lex_EXE_PkgNote.exe', 'lex_EXE_Repro.exe',
}

-- the mif3 'mini' images of the mini-* and w-mini-* variants: plain,
-- compressed EXIF/XMP, msf3 (neither read nor written) and a 'mini' box
-- whose chunk sizes do not add up
local MINI_IMAGES = {
    'Mini.avif', 'lex_Mini_Compressed.avif', 'lex_Mini_Msf3.avif', 'lex_Mini_Trailing.avif',
}

-- the RIFF fixtures and vendored RIFF images of the riff-* variants
local RIFF_IMAGES = {
    'lex_RIFF_Tags.wav', 'lex_RIFF_Streams.avi', 'lex_RIFF_Embedded.avi', 'lex_RIFF_Anim.webp',
    'lex_RIFF_Lossless.webp', 'lex_RIFF_Header.ofr', 'RIFF.avi', 'RIFF.wav', 'RIFF.webp', 'Pentax.avi',
}

-- the TNEF images of the tnef-* variants
local TNEF_IMAGES = { 'TNEF.tnef', 'lex_TNEF_Props.tnef', 'lex_TNEF_RTF.tnef' }

local DUMP_IMAGES = {
    'DjVu.djvu', 'Font.dfont', 'ICO.ico', 'Jpeg2000.jp2', 'JXL2.jxl', 'LNK.lnk',
    'Lytro.lfp', 'M2TS.mts', 'MIFF.miff', 'Real.ra', 'Real.rm', 'Red.r3d',
    'Sigma.x3f', 'SigmaDP2.x3f', 'TNEF.tnef', 'WTV.wtv', 'ZIP.rar',
}

--------------------------------------------------------------------------------
-- Reading and other single-file calls. One case per image; work/in holds the
-- one file, and '@@' is its (quoted) path.

--------------------------------------------------------------------------------
Cases.READ = {
    -- The one variant that keeps the FULL image set: a plain `exiftool FILE`
    -- is what gives every one of the 148 format modules at least one CLI test,
    -- and it exercises more reader code than any other single call. Every
    -- other variant rides on the core formats -- see the SCOPE note above.
    { label = 'default',        args = '@@', scope = 'all' },
    { label = 'j',              args = '-j @@' },
    { label = 'ver',            args = '-ver @@' },
    { label = 'g',              args = '-g @@' },
    { label = 'g1',             args = '-g1 @@' },
    { label = 'g2',             args = '-g2 @@' },
    { label = 'g3',             args = '-g3 @@' },
    { label = 'G',              args = '-G @@' },
    { label = 'G1',             args = '-G1 @@' },
    { label = 'G2',             args = '-G2 @@' },
    { label = 'G3',             args = '-G3 @@' },
    { label = 'j-g1',           args = '-j -g1 @@' },
    { label = 'j-g2',           args = '-j -g2 @@' },
    { label = 'a',              args = '-a @@' },
    { label = 'a-G1',           args = '-a -G1 @@' },
    { label = 's',              args = '-s @@' },
    { label = 'S',              args = '-S @@' },
    { label = 's2',             args = '-s2 @@' },
    { label = 's3',             args = '-s3 @@' },
    { label = 'n',              args = '-n @@' },
    { label = 'D',              args = '-D @@' },
    { label = 'H',              args = '-H @@' },
    { label = 'struct',         args = '-struct @@' },
    { label = 'd',              args = "-d %Y-%m-%dT%H:%M:%S @@" },
    { label = 'c',              args = "-c %.6f @@" },
    -- Coordinate formatting is -c FMT; there is no -coord option (exiftool
    -- silently ignores an unknown option, so every matrix entry must name a
    -- documented one -- the INERT check in the summary flags those that do
    -- not change the output).
    { label = 'c-gps',          args = '-c "%+.6f" -GPS:all @@' },
    { label = 'T',              args = '-T @@' },
    { label = 'csv',            args = '-csv @@' },
    { label = 'args',           args = '-args @@' },
    { label = 'f',              args = '-f @@' },
    { label = 'u',              args = '-u @@' },
    { label = 'U',              args = '-U @@' },
    { label = 'l',              args = '-l @@' },
    { label = 'L',              args = '-L @@' },
    { label = 'h',              args = '-h @@' },
    { label = 'E',              args = '-E @@' },
    { label = 'b',              args = '-b -MIMEType @@' },
    { label = 'x',              args = '-x File:all @@' },
    { label = 'e',              args = '-e @@' },
    { label = 'ee',             args = '-ee @@' },
    -- Everything the reader can reach, over the FULL image set: -a keeps the
    -- duplicates, -u the unknown tags, -ee the embedded/sub-document data, and
    -- -G1 names the family-1 group of each. `default` only shows what survives
    -- the priority rules; this variant is what catches a tag that is missing
    -- or misnamed underneath (e.g. unknown maker-note entries, ee-only
    -- streams) on formats outside the core selection.
    { label = 'a-u-ee-G1',      args = '-a -u -ee -G1 @@', scope = 'all' },
    { label = 'm',              args = '-m @@' },
    { label = 'q',              args = '-q @@' },
    { label = 'sort',           args = '-sort @@' },
    { label = 'sep',            args = "-sep ' | ' @@" },
    -- Output formats beyond -j/-csv.
    { label = 'X',              args = '-X @@' },
    { label = 'X-struct',       args = '-X -struct @@' },
    { label = 'php',            args = '-php @@' },
    { label = 'php-g1',         args = '-php -g1 @@' },
    -- NOTE: exiftool's $TAG references must be single-quoted -- the harness
    -- runs commands through a shell, which would otherwise expand them itself
    -- (leaving exiftool with an empty expression that silently does nothing).
    { label = 'p-fmt',          args = "-p '$FileName|$FileType|$MIMEType' @@" },
    { label = 't',              args = '-t @@' },
    { label = 's1',             args = '-s1 @@' },
    { label = 'csv-sel',        args = '-csv -FileName -FileType @@' },
    { label = 'csvDelim',       args = "-csv -csvDelim ';' @@" },
    { label = 'listItem',       args = '-listItem 0 -a -Keywords @@' },
    -- Tag selection: single tags, groups, exclusion, wildcards, numeric.
    { label = 'tag-one',        args = '-Model @@' },
    { label = 'tag-many',       args = '-Make -Model -FileType -FileSize @@' },
    { label = 'tag-group',      args = '-EXIF:all @@' },
    { label = 'tag-group2',     args = '-XMP:all -IPTC:all @@' },
    { label = 'tag-exclude',    args = '-a --System:all @@' },
    { label = 'tag-wildcard',   args = '"-*Date*" @@' },
    { label = 'tag-numeric',    args = '-Orientation# -FNumber# @@' },
    { label = 'tag-common',     args = '-S -ImageSize -Megapixels @@' },
    -- Verbose / diagnostic output.
    { label = 'v1',             args = '-v1 @@' },
    { label = 'v2',             args = '-v2 @@' },
    -- Behaviour and API switches.
    { label = 'fast',           args = '-fast -S @@' },
    { label = 'fast2',          args = '-fast2 -S @@' },
    { label = 'scanForXMP',     args = '-scanForXMP -S -XMP:all @@' },
    { label = 'charset-utf8',   args = '-charset UTF8 -S @@' },
    { label = 'charset-latin',  args = '-charset Latin -S @@' },
    { label = 'lang-de',        args = '-lang de -EXIF:all @@' },
    -- translated PrintConv values (XMP boolean structs, PrintConv lists) and
    -- their Decode into the output charset (-L: Latin-1)
    { label = 'lang-de-all',    args = '-lang de @@' },
    { label = 'lang-fr-L',      args = '-lang fr -L @@' },
    -- double-width descriptions: aligned by their display width in columns
    -- (Unicode::GCString), not by their number of characters
    { label = 'lang-ja',        args = '-lang ja @@' },
    { label = 'lang-zh_cn-s',   args = '-lang zh_cn -s @@' },
    { label = 'lang-ko-G1',     args = '-lang ko -a -G1 @@' },
    { label = 'lang-ru-G1',     args = '-lang ru -G1 @@' },
    -- Geolocation names translated by a GeoLang file in the GeoDir (an
    -- extract of the ru translations of the Geolocation500 package; Perl
    -- reads GeoLang/ru.pm, lexiftool the converted GeoLang/ru.lua beside
    -- it): city, region-specific, country and feature type entries; ja has
    -- no file there
    { label = 'geolang-ru',     args = '-api GeoDir=%REPO%/src/test/images/lex_Geolocation_GeoDir ' ..
                                       '-api Geolocation=1 -lang ru -G1 "-Geolocation*" @@',
      images = { 'GPS.jpg', 'Apple.jpg', 'GoPro.jpg', 'Google.jpg' } },
    { label = 'geolang-ru-j',   args = '-api GeoDir=%REPO%/src/test/images/lex_Geolocation_GeoDir ' ..
                                       '-api Geolocation=1 -lang ru -j "-Geolocation*" @@',
      images = { 'Google.jpg' } },
    { label = 'geolang-ja',     args = '-api GeoDir=%REPO%/src/test/images/lex_Geolocation_GeoDir ' ..
                                       '-api Geolocation=1 -lang ja "-Geolocation*" @@',
      images = { 'Google.jpg' } },
    -- the same GeoLang/ru.pm alone in its GeoDir: both read the .pm (lexiftool
    -- as data); the .lua-before-.pm order is a port test (test_cli_port.lua)
    { label = 'geolang-ru-pm',  args = '-api GeoDir=%REPO%/src/test/images/lex_Geolocation_GeoDirPm ' ..
                                       '-api Geolocation=1 -lang ru -G1 "-Geolocation*" @@',
      images = { 'GPS.jpg', 'Apple.jpg', 'GoPro.jpg', 'Google.jpg' } },
    { label = 'api-compact',    args = '-api Compact=NoPadding -j @@' },
    -- ImageDataHash over the FULL image set: the digest is fed by a hash path
    -- of each format module's own (JPEG segments, TIFF strip/tile offsets,
    -- PNG IDAT, QuickTime/HEIC media data, RIFF chunks, JP2/JXL boxes, the
    -- raw readers), so only the full set reaches them all. The other digest
    -- variants ride on the core formats.
    { label = 'imageDataHash',  args = '-ImageDataHash @@', scope = 'all' },
    { label = 'hash-v',         args = '-v -ImageDataHash @@' },
    { label = 'imageDataMD5',   args = '-ImageDataMD5 @@' },
    { label = 'hash-sha256',    args = '-api ImageHashType=SHA256 -ImageDataHash @@' },
    { label = 'hash-sha512',    args = '-api ImageHashType=sha512 -ImageDataHash @@' },
    -- an unknown type warns and keeps MD5; a type without a request does nothing
    { label = 'hash-bad',       args = '-api ImageHashType=SHA1 -ImageDataHash @@' },
    { label = 'hash-type-only', args = '-api ImageHashType=SHA256 -S -FileType @@' },
    { label = 'userParam',      args = "-userParam Lexi=1 -p '$Lexi $FileName' @@" },
    -- a user parameter named like a tag: without '#' the parameter wins in a
    -- tag-name string, with '#' the existing tag does (the parameter is the
    -- default for a file without it), and the UserParam tag takes the case
    -- of the existing tag's name
    { label = 'userParam-tag',  args = "-userParam make=X -userParam model#=Y -p '$Make/$Model' @@",
      images = { 'Canon.jpg', 'PNG.png' } },
    { label = 'userParam-case', args = '-a -G1 -userParam MAKE#=X -userParam MoDeL#=Y -Make -Model @@',
      images = { 'Canon.jpg', 'PNG.png' } },
    { label = 'echo',           args = '-echo LexiStart -S -FileName @@' },
    { label = 'if-jpeg',        args = [[-if '$FileType eq "JPEG"' -S -FileType @@]] },
    { label = 'v',              args = '-v @@' },
    { label = 'F',              args = '-F -S -MakerNotes:all @@' },
    { label = 'z',              args = '-z -S @@' },
    { label = 'use-mwg',        args = '-use MWG -S -MWG:all @@' },
    { label = 'htmlDump',       args = '-htmlDump @@' },
    { label = 'k-pause',        args = '-k -S -FileName @@' },
    { label = 'a-G1-s2',        args = '-a -G1 -s2 @@' },
    { label = 'g1-struct',      args = '-g1 -struct @@' },
    { label = 'n-j',            args = '-n -j @@' },
    { label = 'a-s-G1',         args = '-a -s -G1 @@' },
    -- -g/-G crossed with the structured formats: each of these once took a
    -- path of its own in the tag loop (exiftool:2740-2767) and differed.
    { label = 'j-G1',           args = '-j -G1 @@' },
    { label = 'csv-g1',         args = '-csv -g1 @@' },
    { label = 'h-g1',           args = '-h -g1 @@' },
    { label = 'T-G1',           args = '-T -G1 @@' },
    { label = 'args-g1',        args = '-args -g1 @@' },
    -- several families in one group name, and the last -g/-G winning
    { label = 'G0-1',           args = '-G0:1 @@' },
    { label = 'G1-g0',          args = '-G1 -g0 @@' },
    -- -G with requested tags keeps their order: no group sort (exiftool:1853)
    { label = 'G1-tags',        args = '-G1 -FileType -Make -Model @@' },
    -- -v0 defines $verbose but leaves it false: normal listing (exiftool:1695)
    { label = 'v0-g1',          args = '-v0 -g1 @@' },
    -- -D/-H/-l/-s change the value shape of -j and -X (exiftool:2863-2982)
    { label = 'j-D',            args = '-j -D @@' },
    { label = 'j-H',            args = '-j -H @@' },
    { label = 'j-l',            args = '-j -l @@' },
    { label = 'X-D',            args = '-X -D @@' },
    { label = 'X-l',            args = '-X -l @@' },
    { label = 'X-s',            args = '-X -s @@' },
    -- -f prints requested tags that were not found (exiftool:2732-2736)
    { label = 'f-tags',         args = '-f -G1 -Make -LexiNothing @@' },
    { label = 'X-f-tags',       args = '-X -f -Make -LexiNothing @@' },
    -- an Exclude picks one key per tag name BEFORE the group sort
    { label = 'G2-exclude',     args = '-G2 --FileModifyDate @@' },
    -- the whole IPTC/EXIF block, extracted only when requested
    -- (IPTC.pm:1117-1125, ExifTool.pm:3147-3154)
    { label = 'b-IPTC',         args = '-b -IPTC @@' },
    { label = 'b-EXIF',         args = '-b -EXIF @@' },
    -- -v with requested tags keeps the tag listing (exiftool:1696)
    { label = 'v-tag',          args = '-v -Make @@' },
    -- -t names the tag table as upstream spells it: 'Exif::Main', 'Extra',
    -- one 'Composite' (ExifTool.pm:4613, 8978)
    { label = 'j-t',            args = '-j -t @@' },
    { label = 'X-t',            args = '-X -t @@' },
    -- -E in XML: non-ASCII as HTML entities (exiftool:3741)
    { label = 'X-E',            args = '-X -E @@' },
    -- -b with -X/-j: binary data as base64 ($binaryOutput = 0, exiftool:1645)
    { label = 'X-b',            args = '-X -b @@' },
    { label = 'j-b',            args = '-j -b @@' },
    -- -b alone: PrintConv off, lists joined with newlines (exiftool:1840, 2719)
    { label = 'b-all',          args = '-b @@' },
    -- -n leaves lists to the CLI, which joins them with -sep (exiftool:2726)
    { label = 'n-sep',          args = "-n -sep '|' @@" },
    -- -htmlDump with tags appends them as an HTML table ($html = 2)
    { label = 'htmlDump-tag',   args = '-htmlDump -Make -FileSize @@' },
    -- -htmlDump is -v plus html mode; $html decides after the argument loop
    -- which dump the verbose level becomes (exiftool:1119-1124, 1694-1704)
    { label = 'v-h',            args = '-v -h @@' },
    -- (short label: the -v trace snips Directory, the case path must fit)
    { label = 'hd-j',           args = '-htmlDump -j @@' },
    -- -h/-X/-j exclude each other, the last one wins (exiftool:947-949,
    -- 1114-1115, 1379); -j leaves Duplicates on, -h leaves $escapeHTML set
    { label = 'X-h',            args = '-X -h @@' },
    { label = 'j-h',            args = '-j -h @@' },
    { label = 'h-X',            args = '-h -X @@' },
    { label = 'h-j',            args = '-h -j @@' },
    -- -E escapes through the library's Escape option unless -X (exiftool:1590)
    { label = 'E-j',            args = '-E -j @@' },
    { label = 'E-csv',          args = '-E -csv @@' },
    -- -csv next to -X/-h: the XML/HTML frame per file wins, the tag loop
    -- only collects the CSV header, PrintCSV prints it (exiftool:2643-2685)
    { label = 'X-csv',          args = '-X -csv @@' },
    { label = 'h-csv',          args = '-h -csv @@' },
    -- pure binary output: the first -sep separates list items, a second one
    -- terminates each value (exiftool:1249-1250, 2724, 2802)
    { label = 'b-sep',          args = "-b -sep '|' -sep '\\n' -Keywords -Make @@" },
    -- Option branches only certain formats reach, each on the files that
    -- reach it (an explicit `images` list, see the IMAGES note above).
    -- Vorbis comment names (Vorbis.pm:189-195): the description hides them,
    -- only the tag names in -s/-j show the rule
    { label = 'vorbis-s',       args = '-s -a -u -G1 @@',
      images = { 'lex_Vorbis_TagNames.flac' } },
    { label = 'vorbis-j',       args = '-j @@',
      images = { 'lex_Vorbis_TagNames.flac' } },
    -- Ogg page and packet dumps (Ogg.pm ProcessPacket/ProcessOGG): Theora,
    -- Vorbis and Ogg-FLAC streams
    { label = 'ogg-v2',         args = '-v2 @@',
      images = { 'lex_Ogg_Theora.ogv', 'Vorbis.ogg', 'FLAC.ogg' } },
    -- RIFF chunk trace: chained RIFF/AVIX chunks, LIST_movi under -ee, RF64
    -- with its 64-bit data size
    { label = 'riff-ee-v3',     args = '-ee -v3 @@',
      images = { 'lex_RIFF_AVIX.avi', 'RIFF.avi', 'lex_RIFF_RF64.wav' } },
    { label = 'riff-ee-valid',  args = '-ee -validate @@',
      images = { 'lex_RIFF_AVIX.avi', 'RIFF.avi', 'lex_RIFF_RF64.wav' } },
    -- FastScan: no buffering, LIST_movi ends the parse without -ee
    { label = 'riff-fast-v',    args = '-fast -v @@',
      images = { 'lex_RIFF_AVIX.avi', 'RIFF.avi', 'lex_RIFF_RF64.wav' } },
    -- RIFF tables and chunk readers: WAV/AVI/WebP/OFR chunks, streams, the
    -- BikeBro and Lucas records, unknown chunk IDs, the CSET code page and
    -- the CharsetRIFF option
    { label = 'riff-ee-a',      args = '-ee -a -u -G1 @@',      images = RIFF_IMAGES },
    { label = 'riff-v3',        args = '-v3 @@',                images = RIFF_IMAGES },
    { label = 'riff-a-n',       args = '-a -n -G1 @@',          images = RIFF_IMAGES },
    { label = 'riff-u-v',       args = '-u -v @@',
      images = { 'lex_RIFF_Tags.wav', 'lex_RIFF_Streams.avi', 'lex_RIFF_Embedded.avi' } },
    { label = 'riff-charset',   args = '-charset RIFF=Latin -a -G1 -Title -Software @@',
      images = { 'lex_RIFF_Tags.wav', 'RIFF.wav' } },
    { label = 'riff-charset-0', args = '-api CharsetRIFF=0 -a -G1 -Title -Software @@',
      images = { 'lex_RIFF_Tags.wav', 'RIFF.wav' } },
    { label = 'riff-validate',  args = '-validate -a -G1 @@',
      images = { 'lex_RIFF_Streams.avi', 'lex_RIFF_Header.ofr', 'lex_RIFF_Tags.wav' } },
    { label = 'riff-htmlDump',  args = '-htmlDump @@',
      images = { 'lex_RIFF_Tags.wav', 'lex_RIFF_Streams.avi', 'lex_RIFF_Anim.webp' } },
    { label = 'riff-hash',      args = '-ImageDataHash -v @@',
      images = { 'lex_RIFF_Tags.wav', 'lex_RIFF_Streams.avi', 'lex_RIFF_Anim.webp' } },
    { label = 'riff-fast-a',    args = '-fast -a -G1 @@',
      images = { 'lex_RIFF_Tags.wav', 'lex_RIFF_Streams.avi' } },
    -- TNEF: every property type, named properties, code page, RTF bodies
    { label = 'tnef-a-u',       args = '-a -u -G1 @@',          images = TNEF_IMAGES },
    { label = 'tnef-v3',        args = '-v3 @@',                images = TNEF_IMAGES },
    { label = 'tnef-j-n',       args = '-j -n -u @@',           images = TNEF_IMAGES },
    { label = 'tnef-b-rtf',     args = '-a -b -MessageBodyRTF @@', images = TNEF_IMAGES },
    { label = 'tnef-htmlDump',  args = '-htmlDump @@',          images = { 'lex_TNEF_Props.tnef' } },
    -- MacOS "._" file and InfiRay segments in a verbose dump; MDItem/XAttr
    -- requests outside MacOS
    { label = 'macos-v3',       args = '-v3 @@',                images = { 'MacOS.macos', 'InfiRay.jpg' } },
    { label = 'macos-request',  args = '-a -G1 -api MDItemTags=1 -api XAttrTags=1 -MacOS:all -FileCreateDate @@',
      images = { 'MacOS.macos', 'ExifTool.jpg' } },
    -- audio readers: FLAC block loop, ID3 trailers, ID3v2.4 frame flags, APE
    -- and MPC headers
    { label = 'audio-v3',       args = '-v3 @@',
      images = { 'lex_FLAC_ID3.flac', 'lex_FLAC_ID3v1.flac', 'lex_FLAC_ManyBlocks.flac',
                 'FLAC.flac', 'lex_ID3_FrameFlags.mp3', 'lex_APE_ID3v1.ape', 'APE.ape',
                 'lex_MPC_NoID3.mpc', 'APE.mpc' } },
    -- compressed containers: Flash CWS/FWS tags, compressed and binary PLIST,
    -- deflated DICOM
    { label = 'flash-v3',       args = '-v3 @@',
      images = { 'Flash.swf', 'lex_Flash_CWS.swf' } },
    { label = 'plist-v3',       args = '-v3 @@',
      images = { 'PLIST.aae', 'lex_PLIST_Compressed.aae', 'PLIST-bin.plist' } },
    { label = 'dicom-v',        args = '-v @@',
      images = { 'DICOM.dcm', 'lex_DICOM_Deflated.dcm' } },
    -- 7z headers (LZMA-encoded, plain, encrypted; attributes not the last
    -- file property: followed by an empty kDummy property, and followed by
    -- the modification time, which 7Z.pm loses on its own bug -- a known
    -- deviation of the form 'upstream-fix', Known.lua) and
    -- Rawzor's bzip2-compressed metadata, from which the original raw is
    -- re-assembled and read recursively
    { label = 'archive-v3',     args = '-v3 @@',
      images = { 'lex_7Z_EncodedHeader.7z', 'lex_7Z_PlainHeader.7z',
                 'lex_7Z_Encrypted.7z', 'lex_7Z_ExternalAttr.7z',
                 'lex_7Z_AttrBeforeTime.7z', 'lex_Rawzor_NEF.rwz' } },
    { label = 'archive-j',      args = '-j @@',
      images = { 'lex_7Z_EncodedHeader.7z', 'lex_7Z_PlainHeader.7z',
                 'lex_7Z_Encrypted.7z', 'lex_7Z_ExternalAttr.7z',
                 'lex_7Z_AttrBeforeTime.7z', 'lex_Rawzor_NEF.rwz' } },
    -- the dump of the outer file with the offsets of the embedded raw:
    -- blocks beyond its end are read partially, as Perl's Read does
    { label = 'rwz-htmlDump',   args = '-htmlDump @@',
      images = { 'lex_Rawzor_NEF.rwz' } },
    -- XMP parsing paths: prefix validation, base64 datatype, double-encoded
    -- UTF-8/UTF-16, superfluous BOM
    { label = 'xmp-v',          args = '-v @@',
      images = { 'lex_XMP_InvalidPrefix.xmp', 'lex_XMP_Base64.xmp',
                 'lex_XMP_DoubleUTF8.xmp', 'lex_XMP_DoubleUTF16.xmp',
                 'lex_XMP_SuperfluousBOM.jpg' } },
    -- FastScan 3 stops a TIFF after its type is known (DoProcessTIFF)
    { label = 'tiff-fast3',     args = '-fast3 -S @@',
      images = { 'ExifTool.tif', 'BigTIFF.btf', 'lex_ExifTool_MultiPage.tif',
                 'lex_ExifTool_DNGVersion.tif', 'lex_ExifTool_NRW.nrw' } },
    -- Sony ARW: SR2Private/SR2SubIFD, IDC previews, the MRW block of an A100
    { label = 'arw-v3',         args = '-v3 @@',
      images = { 'lex_Sony_SR2Private.arw', 'lex_Sony_A100.arw' } },
    { label = 'arw-htmlDump',   args = '-htmlDump @@',
      images = { 'lex_Sony_SR2Private.arw', 'lex_Sony_A100.arw' } },
    { label = 'arw-X',          args = '-X @@',
      images = { 'lex_Sony_SR2Private.arw', 'lex_Sony_A100.arw' } },
    -- PPM header parse over more than one read buffer, a comment after the
    -- size, a SEAL comment
    { label = 'ppm-v3',         args = '-v3 @@',
      images = { 'lex_PPM_LongComment.ppm', 'lex_PPM_SEAL.pgm', 'PPM.ppm' } },
    -- GIF blocks traced by -v3 (frames, graphic control, plain text, MIDI,
    -- unknown extensions, an XMP block without its xpacket trailer); the
    -- user-defined application extensions of a config file
    { label = 'gif-v3',         args = '-v3 @@',
      images = { 'lex_GIF_Animated.gif', 'lex_GIF_LateXMP.gif', 'lex_GIF_UserExt.gif', 'lex_GIF_C2PA.gif' } },
    { label = 'gif-userext',    args = '-config %REPO%/src/test/images/lex_GIF_Config/gifext.config -v3 -a -u -G1 @@',
      images = { 'lex_GIF_UserExt.gif' } },
    -- JPEG 2000 box walker: box to end of file, extended length, unknown,
    -- truncated and read-only uuid boxes, Brotli boxes, C2PA JUMBF file
    { label = 'j2k-v3',         args = '-v3 @@',                     images = J2K_IMAGES },
    { label = 'j2k-hash',       args = '-a -G1 -api ImageHashType=SHA256 -ImageDataHash @@', images = J2K_IMAGES },
    { label = 'j2k-hash-v',     args = '-v -ImageDataHash @@',       images = J2K_IMAGES },
    { label = 'j2k-htmlDump',   args = '-htmlDump @@',               images = J2K_IMAGES },
    -- JXL codestream: ImageWidth/ImageHeight/Orientation in the JXL group,
    -- raw values
    { label = 'jxl-n',          args = '-a -n -G1 -s @@',
      images = { 'JXL2.jxl', 'JXL3.jxl', 'lex_Jpeg2000_JXLOrient.jxl', 'lex_Jpeg2000_JXLCodestream.jxl' } },
    -- Redcode R3D: the Red directory tags with their conversions, the
    -- directory sanity check and search, the raw values
    { label = 'red-v3',         args = '-v3 @@',                     images = RED_IMAGES },
    { label = 'red-j',          args = '-j -G1 @@',                  images = RED_IMAGES },
    { label = 'red-n',          args = '-a -u -n -G1 -s @@',         images = RED_IMAGES },
    -- APP12 Ducky block running past the end of the segment
    { label = 'ducky-v3',       args = '-v3 @@',
      images = { 'lex_APP12_BadDucky.jpg' } },
    -- limits against damaged input: a 7z file count, a Rawzor original size
    -- and section offset, a Real metadata size, an LNK extension length, a
    -- negative Microsoft Xtra value length; a PLIST object count is covered
    -- by src/test/test_plist.lua
    { label = 'limits-v3',      args = '-v3 @@',
      images = { 'lex_7Z_TooManyFiles.7z', 'lex_Rawzor_TooLarge.rwz',
                 'lex_Rawzor_BadSection.rwz', 'lex_Real_ZeroSize.rm',
                 'lex_LNK_ShortBeef.lnk', 'lex_Microsoft_XtraShort.mp4' } },
    -- UAPI.8 package notes, damaged ELF files, PE time stamps with a REPRO entry
    { label = 'exe-v3',         args = '-v3 @@',                 images = EXE_IMAGES },
    { label = 'exe-j',          args = '-j -G1 -struct @@',      images = EXE_IMAGES },
    { label = 'exe-n',          args = '-a -G1 -s -n @@',        images = EXE_IMAGES },
    -- garbage in the group names of exiftool's own XMP namespaces, and
    -- namespace prefixes which are names of the internal table variables
    { label = 'xmp-badgroups',  args = '-a -u -G0:1 -s @@', images = { 'lex_XMP_BadGroups.xmp' } },
    -- JVC text maker notes with tags the table does not know
    { label = 'jvc-text-u',     args = '-v3 -a -u -G1 -U @@',
      images = { 'lex_JVC_TextUnknown.jpg', 'JVC.jpg' } },
    -- FujiFilm face recognition records; the M-RAW header of a multi-image RAF
    -- and its embedded raw images; damaged RAF headers
    { label = 'fuji-v3',        args = '-v3 @@',
      images = { 'lex_FujiFilm_FaceRec.jpg', 'lex_FujiFilm_MRAW.raf', 'lex_FujiFilm_Header.raf' } },
    { label = 'fuji-mraw-ee',   args = '-ee -a -u -G3:1 @@', images = { 'lex_FujiFilm_MRAW.raf' } },
    { label = 'fuji-mraw-ee-v', args = '-ee -v @@', images = { 'lex_FujiFilm_MRAW.raf' } },
    -- NikonSettings: missing entries, unknown format code, unused space
    { label = 'nikonset-v3',    args = '-v3 @@',
      images = { 'lex_NikonSettings_Missing.jpg', 'lex_NikonSettings_Unused.jpg' } },
    -- Samsung maker notes, trailers and MP4 atoms
    { label = 'samsung-v3',       args = '-v3 @@',        images = SAMSUNG_IMAGES },
    { label = 'samsung-u-v2',     args = '-u -v2 @@',     images = SAMSUNG_IMAGES },
    { label = 'samsung-htmlDump', args = '-htmlDump @@',
      images = { 'lex_Samsung_STMN.jpg', 'lex_Samsung_Trailer.jpg' } },
    { label = 'samsung-b',        args = '-b -BokehShape @@', images = { 'lex_Samsung_Trailer.jpg' } },
    -- entry counts patched in place (Bad FocusInfo directory, ProcessGE2),
    -- a UserComment without a valid header
    { label = 'patched-count-v3', args = '-v3 @@', images = PATCHED_COUNT_IMAGES },
    { label = 'usercomment-bad',  args = '-v3 -UserComment @@', images = { 'lex_Exif_UserCommentBad.jpg' } },
    -- conversions: a division of a number by zero dies as in Perl's eval,
    -- ConvertTimeSpan on "0" and on a fraction
    { label = 'conv-div-zero',  args = '-a -u -G1 @@', images = { 'lex_FLIR_PlanckZero.jpg' } },
    { label = 'conv-timespan',  args = '-a -u -G1 @@',
      images = { 'lex_HTML_TotalTime0.htm', 'lex_HTML_TotalTime05.htm' } },
    -- OpenEXR attributes: EXIF/XMP subdirectories, generated tag names,
    -- tiledesc/stringvector values, the frames of a multipart image
    { label = 'exr-v3',         args = '-v3 @@',
      images = { 'lex_OpenEXR_ExifXMP.exr', 'lex_OpenEXR_Multipart.exr', 'OpenEXR.exr' } },
    { label = 'exr-ee',         args = '-ee -a -u -G3:1 @@',
      images = { 'lex_OpenEXR_ExifXMP.exr', 'lex_OpenEXR_Multipart.exr', 'OpenEXR.exr' } },
    -- M2TS dashcam GPS on the PIDs the -ee3 scan registers
    { label = 'm2ts-ee3',       args = '-ee3 -a -u -G3:1 @@',
      images = { 'lex_M2TS_DashcamGPS.ts', 'M2TS.mts' } },
    { label = 'm2ts-ee3-v3',    args = '-ee3 -v3 @@',
      images = { 'lex_M2TS_DashcamGPS.ts' } },
    -- the sync-byte check of ProcessM2TS: 0x47 at the same place in the first
    -- four timecodes, a file starting inside a packet, and a stray 0x47 (with
    -- another one a packet length later) in leading garbage
    { label = 'm2ts-sync-v3',   args = '-v3 @@',
      images = { 'lex_M2TS_Sync47.mts', 'lex_M2TS_MidPacket.mts', 'lex_M2TS_Garbage.m2t' } },
    -- MPEG video and audio streams whose first PES carries no frame header:
    -- ParsePID keeps reading the stream until the header turns up
    { label = 'm2ts-late-v3',   args = '-v3 @@', images = { 'lex_M2TS_LateHeader.ts' } },
    -- MISB KLV local sets: BER-OID tag IDs and values, float16/float/double,
    -- IMAPB, error values, Segment and Amend sets, unknown keys with and
    -- without a local set, a truncated record
    { label = 'misb-v3',        args = '-ee -U -v3 @@',
      images = { 'lex_MISB_LocalSets.ts', 'MISB.ts' } },
    { label = 'misb-j',         args = '-ee -U -j @@',
      images = { 'lex_MISB_LocalSets.ts', 'MISB2.ts' } },
    -- Photoshop: Notes annotations in the global tagged blocks of PSD/PSB,
    -- 8-byte resource sizes, little-endian document data in a TIFF, document
    -- data with a bad resource type (warned once, Known.lua)
    { label = 'psd-anno-v3',    args = '-v3 @@',
      images = { 'lex_Photoshop_Annotations.psd', 'lex_Photoshop_Annotations.psb',
                 'lex_Photoshop_DocumentData.tif', 'lex_Photoshop_DocumentDataBadType.tif' } },
    { label = 'psd-anno-j',     args = '-j -G1 @@',
      images = { 'lex_Photoshop_Annotations.psd', 'lex_Photoshop_DocumentData.tif',
                 'lex_Photoshop_DocumentDataBadType.tif' } },
    -- readers that must stop on malformed input: an over-long FLIF varint
    -- (image width, chunk size), PGF images nested in each other's
    -- thumbnails, a TIFF whose first IFD0 entry has an invalid format
    { label = 'bounds-v3',      args = '-v3 @@',
      images = { 'lex_FLIF_LongVarInt.flif', 'lex_FLIF_LongChunkSize.flif', 'lex_PGF_DeepNesting.pgf',
                 'lex_Exif_BadFirstFormat.tif' } },
    -- the hash paths' -v messages on the fixtures that feed them
    { label = 'hash-v-fx',      args = '-v -ImageDataHash @@',
      images = { 'lex_RIFF_AVIX.avi', 'lex_Sony_SR2Private.arw', 'lex_Sony_A100.arw',
                 'lex_ExifTool_DNGVersion.tif', 'lex_ExifTool_NRW.nrw' } },
    -- file type detection (ExtractInfo's loop over the candidate types): the
    -- extension's types first, then all others; unknown-header JPEG/TIFF
    -- scan; unsupported types; FastScan 3 (type only, processType procs) and
    -- FastScan 4 (type from the extension, file not read)
    { label = 'ft-v',           args = '-v @@',
      images = { 'lex_ExifTool_UnknownHeader.jpg', 'lex_ExifTool_WrongExt.tif',
                 'lex_ExifTool_Unsupported.bz2', 'lex_QuickTime_NoExt',
                 'lex_Red_Truncated.r3d', 'lex_FLIR_FFF.fff', 'lex_DICOM_ACR.acr',
                 'lex_MPEG_Video.mpg', 'lex_ExifTool_RecognizedExt.dir',
                 'lex_ExifTool_Zeros.jpg' } },
    { label = 'ft-fast3',       args = '-fast3 -G1 -FileType -FileTypeExtension -MIMEType -Error -Warning @@',
      images = { 'lex_ExifTool_UnknownHeader.jpg', 'lex_ExifTool_WrongExt.tif',
                 'lex_ExifTool_Unsupported.bz2', 'lex_QuickTime_NoExt',
                 'lex_Red_Truncated.r3d', 'lex_FLIR_FFF.fff', 'lex_DICOM_ACR.acr',
                 'lex_MPEG_Video.mpg', 'lex_ExifTool_RecognizedExt.dir',
                 'lex_ExifTool_Zeros.jpg', 'AIFF.aif', 'DjVu.djvu', 'Real.rm', 'Real.ram',
                 'Text.csv', 'XMP.xmp', 'EXE.exe', 'Font.ttf', 'VCard.vcf' } },
    { label = 'ft-fast4',       args = '-fast4 -G1 -FileType -FileTypeExtension -MIMEType -Error -Warning @@',
      images = { 'lex_ExifTool_UnknownHeader.jpg', 'lex_ExifTool_WrongExt.tif',
                 'lex_ExifTool_Unsupported.bz2', 'lex_QuickTime_NoExt',
                 'lex_DICOM_ACR.acr', 'Font.pfm', 'PFM.pfm', 'Canon.jpg' } },
    -- maker notes base fix (MakerNotes.pm FixBase): -fixBase without a value
    -- applies the suggested fix, with a value it forces that base; the
    -- fixtures have shifted value offsets, entry-based offsets and a Canon
    -- TIFF footer with the original maker note offset
    { label = 'fixbase',        args = '-fixBase -a -u -G1 @@',
      images = { 'lex_MakerNotes_BadOffsets.jpg', 'lex_MakerNotes_EntryBased.jpg',
                 'lex_MakerNotes_CanonFooter.jpg', 'Canon.jpg', 'Olympus.jpg',
                 'Sony.jpg' } },
    { label = 'fixbase-8',      args = '-fixBase8 -a -u -G1 @@',
      images = { 'lex_MakerNotes_BadOffsets.jpg', 'lex_MakerNotes_EntryBased.jpg',
                 'lex_MakerNotes_CanonFooter.jpg', 'Canon.jpg', 'Canon1DmkIII.jpg',
                 'Olympus.jpg', 'Pentax.jpg', 'Panasonic.jpg' } },
    { label = 'fixbase-neg',    args = '-F-4 -a -u -G1 @@',
      images = { 'lex_MakerNotes_BadOffsets.jpg', 'lex_MakerNotes_CanonFooter.jpg',
                 'Sony.jpg' } },
    { label = 'makernotes-v',   args = '-v @@',
      images = { 'lex_MakerNotes_BadOffsets.jpg', 'lex_MakerNotes_EntryBased.jpg',
                 'lex_MakerNotes_CanonFooter.jpg' } },
    -- Canon CameraInfo firmware lookup (FindFirmVer) and AF tracking rings,
    -- Canon LensID with an extender, Nikon encrypted offsets table: the
    -- binary-data offsets in -v3, the lists as JSON, the raw values, and the
    -- Nikon piecewise decryption against the decrypt-all mode of -u -u
    { label = 'canon-nikon-v3', args = '-v3 @@',            images = CANON_NIKON_IMAGES },
    { label = 'canon-nikon-j',  args = '-j -G1 @@',         images = CANON_NIKON_IMAGES },
    { label = 'canon-nikon-n',  args = '-a -n -G1 -s @@',   images = CANON_NIKON_IMAGES },
    -- Canon LensInfo in a CR3: the Hook of LensSerialNumber sets the members
    -- the counter Conditions test (all-zero data: no counters in -v3)
    { label = 'canon-cr3-v3',   args = '-v3 @@',            images = { 'CanonRaw.cr3' } },
    -- NEF with a JPEG-compressed thumbnail in IFD0 (FileType override to
    -- NRW, MIME type from the type table) and a Sigma maker note whose
    -- version byte follows a newline byte
    { label = 'override-sigma-v3', args = '-v3 @@',
      images = { 'lex_Exif_NRWFromNEF.nef', 'lex_MakerNotes_SigmaVerNL.jpg' } },
    { label = 'canon-nikon-uu', args = '-a -u -u -G1 -s @@',
      images = { 'lex_Nikon_ShotInfoZ6III.jpg', 'lex_Nikon_Z6IIIRecording.jpg', 'lex_Nikon_Z6IIIMenu.jpg' } },
    -- DJI protobuf timed metadata: tags re-used for similar protocols, GPS
    -- conditions, protobuf-only formats, numbered sub-tables, truncation
    { label = 'dji-ee',         args = '-ee -a -u -G3:1 @@',     images = { 'lex_DJI_Protobuf.mp4' } },
    { label = 'dji-ee-v3',      args = '-ee -v3 @@',             images = { 'lex_DJI_Protobuf.mp4' } },
    { label = 'dji-ee-j',       args = '-ee -j -G3:1 -n @@',     images = { 'lex_DJI_Protobuf.mp4' } },
    -- -p per embedded document: the tag-key cache keyed by document number
    { label = 'dji-ee-p',       args = [[-ee -p '$doc1:model $model $doc3:gpslatitude# ${main:filetype}' @@]],
      images = { 'lex_DJI_Protobuf.mp4' } },
    -- Garmin FIT developer fields with clashing names and invalid values
    { label = 'garmin-ee',      args = '-ee -a -u -G1 @@',       images = { 'lex_Garmin_DevFields.fit' } },
    { label = 'garmin-ee-v3',   args = '-ee -v3 @@',             images = { 'lex_Garmin_DevFields.fit' } },
    -- Exif 3.1 exifEX properties, malformed UTF-8 in the JSON/XML output
    { label = 'xmp-exifex-j',   args = '-j -G1 -struct @@',      images = { 'lex_XMP_ExifEX31.xmp' } },
    { label = 'xmp-exifex-x',   args = '-X @@',                  images = { 'lex_XMP_ExifEX31.xmp' } },
    -- QuickTime: stereo groups and video extended usage, mif3 file type,
    -- Xiaomi EXIF item, skip-atom variants, new Keys/ItemList tags, the
    -- sample-count limit, LIGOGPSINFO at offset 116, Insta360 X6 trailer,
    -- version 2 sound descriptions, Keys in and outside of
    -- com.apple.quicktime, a trailer signature with a length of 0
    { label = 'qt-new',         args = '-ee -a -u -G1 @@',       images = QT_NEW_IMAGES },
    { label = 'qt-new-v3',      args = '-ee -v3 @@',             images = QT_NEW_IMAGES },
    { label = 'qt-new-j',       args = '-ee -j -G1 -n @@',       images = QT_NEW_IMAGES },
    { label = 'qt-new-preview', args = '-b -PreviewImage @@',    images = { 'lex_QuickTime_StereoXiaomi.heic' } },
    -- the JPEG preview in a `skip` atom (DuDuBell M1 layout), beside it a
    -- preview of another layout
    { label = 'qt-skip-preview', args = '-b -PreviewImage @@',
      images = { 'lex_QuickTime_SkipPreview.mov', 'lex_QuickTime_SigmaPreview.mov' } },
    -- the Vivo live-photo 'uuid' box (vivoMediaExtInfo + JSON)
    { label = 'qt-vivo',        args = '-a -u -G1 @@',           images = { 'lex_Vivo_LivePhoto.mp4' } },
    { label = 'qt-vivo-v3',     args = '-v3 @@',                 images = { 'lex_Vivo_LivePhoto.mp4' } },
    { label = 'qt-vivo-j',      args = '-j -G1 @@',              images = { 'lex_Vivo_LivePhoto.mp4' } },
    -- Pentax ImageTone 33024 (GR IV Monochrome: Standard, also given by
    -- Custom 1-3)
    { label = 'pentax-imagetone', args = '-G1 -ImageTone -ImageTone# @@',
      images = { 'lex_Pentax_ImageToneGRIV.jpg', 'Pentax.jpg' } },
    -- HEIF/AVIF verbose: iloc byte sizes, extent indices (iloc version 1)
    -- and a zero length size (one full extent only), the 'altr' entity group,
    -- an invalid 'grpl' entry
    { label = 'qt-avif-v2',     args = '-v2 @@',
      images = { 'QuickTime.avif', 'lex_QuickTime_IlocV1.avif', 'lex_QuickTime_BadGrpl.avif' } },
    -- mif3 'mini' box: the bitstream header (all of it with -U), the ICC,
    -- EXIF and XMP chunks, compressed or not
    { label = 'mini',           args = '-a -u -U -G1 @@',        images = MINI_IMAGES },
    { label = 'mini-v3',        args = '-v3 @@',                 images = MINI_IMAGES },
    { label = 'mini-j',         args = '-j -G1 -n -U @@',        images = MINI_IMAGES },
    -- shortcuts in the RequestTags/IgnoreTags API options (ExpandShortcuts)
    { label = 'api-reqtags',    args = '-api RequestTags=ls-l -G1 @@' },
    { label = 'api-ignoretags', args = '-api IgnoreTags=CommonIFD0 -a -G1 @@' },
    -- IgnoreGroups API option: tags of the listed family 0/1 groups are not
    -- extracted (a leading digit names the family)
    { label = 'api-ignoregroups', args = '-api IgnoreGroups=MakerNotes,XMP-dc,1IFD1 -a -u -G1 @@',
      images = { 'ExifTool.jpg', 'XMP.jpg', 'Canon.jpg', 'Nikon.jpg', 'FujiFilm.jpg' } },
    { label = 'api-reqtags-grp', args = '-api RequestTags=System:ls-l -G1 @@',
      images = { 'Canon.jpg' } },
    -- Plot settings accumulate over several -api Plot options
    { label = 'api-plot',       args = '-plot -api Plot=Size=300x200 -api Plot=Title=T -FNumber -ISO @@',
      images = { 'Canon.jpg', 'ExifTool.jpg' } },
    -- GlobalTimeShift taken from a given tag, onto a date Time::Local
    -- rejects (month 18): the shift fails and the value stays as it is
    { label = 'gts-baddate',    args = '-globalTimeShift FileModifyDate+1 -PostScript:CreateDate @@',
      images = { 'PostScript.eps' } },
    -- Geolocation database directory set through Options (GeoDir)
    { label = 'api-geodir-bad', args = '-api GeoDir=nonexistent -api Geolocation -G1 -Geolocation* @@',
      images = { 'GPS.jpg' } },
    { label = 'api-geodir-off', args = '-api GeoDir^= -api Geolocation -G1 -Geolocation* @@',
      images = { 'GPS.jpg' } },
    -- a GeoDir whose Geolocation.dat ends after the cities: a warning, then
    -- the bundled database
    { label = 'api-geodir-trunc', args = '-api GeoDir=%REPO%/src/test/images/lex_Geolocation_GeoDirTrunc ' ..
                                         '-api Geolocation -G1 -Geolocation* @@',
      images = { 'GPS.jpg' } },
    -- a GeoDir whose Geolocation.dat ends inside the country list: a
    -- warning, then the bundled database, the partly read list cleared
    { label = 'api-geodir-trunc-list', args = '-api GeoDir=%REPO%/src/test/images/lex_Geolocation_GeoDirTruncList ' ..
                                              '-api Geolocation -G1 -Geolocation* @@',
      images = { 'GPS.jpg' } },
    -- family 5 groups (SavePath): the metadata path of each tag, MXF's
    -- object-tree names, XMP-embedded directories
    { label = 'G5',             args = '-G5 -a -u @@' },
    { label = 'G5-path',        args = '-G5 -a -u @@',
      images = { 'MXF.mxf', 'Google.jpg', 'XMP.svg' } },
    { label = 'G1-5-j',         args = '-j -G1:5 -a @@',
      images = { 'MXF.mxf' } },
    -- family 6 groups and binary values (SaveFormat, SaveBin): EXIF formats,
    -- the "hex" and "rat" fields of -j -l
    { label = 'G6',             args = '-G6 -a -u @@' },
    { label = 'j-l-savebin',    args = '-j -l -G1:6 -api SaveBin -a @@' },
    { label = 'j-l-savebin-fx', args = '-j -l -G1:6 -api SaveBin -a @@',
      images = { 'LNK.lnk', 'CanonVRD.dr4', 'lex_PhotoshopLayers.psd' } },
    -- DR4 directory entries: verbose directory headers, per-entry format/flags
    { label = 'dr4-v3',         args = '-v3 @@',
      images = { 'CanonVRD.dr4' } },
    -- the CanonDR4 block on request
    { label = 'dr4-b',          args = '-b -CanonDR4 @@',
      images = { 'CanonVRD.dr4' } },
    -- ExtractEmbedded: the frames of an MRC extended header (one more frame
    -- claimed than present) and of a FLIR SEQ file (raw data of the later
    -- frames only with -ee2)
    { label = 'mrc-ee',         args = '-ee -a -u -G3:1 @@',
      images = { 'MRC.mrc', 'lex_MRC_Frames.mrc' } },
    { label = 'mrc-ee-v3',      args = '-ee -v3 @@',
      images = { 'lex_MRC_Frames.mrc' } },
    { label = 'seq-ee',         args = '-ee -a -u -G3:1 @@',
      images = { 'lex_FLIR_SEQ.seq', 'lex_FLIR_FFF.fff', 'FLIR.jpg' } },
    { label = 'seq-ee2',        args = '-ee2 -a -u -G3:1 @@',
      images = { 'lex_FLIR_SEQ.seq' } },
    { label = 'seq-ee-v3',      args = '-ee -v3 @@',
      images = { 'lex_FLIR_SEQ.seq' } },
    -- ExtractEmbedded given as a string through -api
    { label = 'api-ee-0',       args = '-api ExtractEmbedded=0 -a -u -G1 @@',
      images = { 'QuickTime.mov', 'Garmin.fit', 'ExifTool.jpg' } },
    { label = 'api-ee-3',       args = '-api ExtractEmbedded=3 -a -u -G3:1 @@',
      images = { 'QuickTime.mov', 'lex_FLIR_SEQ.seq' } },
    -- LargeFileSupport: headers that claim offsets or sizes beyond 2 GB in
    -- small files; 0 refuses them, 2 warns, the default 1 goes on
    { label = 'lfs-0',          args = '-api LargeFileSupport=0 -a -u -G1 @@',
      images = { 'lex_BigTIFF_HugeOffsets.btf', 'lex_InDesign_Large.indd',
                 'lex_ASF_LargeObject.wmv', 'lex_AIFF_LargeChunk.aif',
                 'lex_ZIP_RARLargeBlock.rar', 'lex_Matroska_LargeBlock.mkv' } },
    { label = 'lfs-2',          args = '-api LargeFileSupport=2 -a -u -G1 @@',
      images = { 'lex_BigTIFF_HugeOffsets.btf', 'lex_InDesign_Large.indd',
                 'lex_ASF_LargeObject.wmv', 'lex_AIFF_LargeChunk.aif',
                 'lex_ZIP_RARLargeBlock.rar', 'lex_Matroska_LargeBlock.mkv' } },
    { label = 'lfs-2-v3',       args = '-api LargeFileSupport=2 -v3 @@',
      images = { 'lex_BigTIFF_HugeOffsets.btf', 'lex_InDesign_Large.indd',
                 'lex_ASF_LargeObject.wmv', 'lex_AIFF_LargeChunk.aif' } },
    -- verbose and HTML dumps of the readers around them
    { label = 'btf-htmlDump',   args = '-htmlDump @@',
      images = { 'BigTIFF.btf', 'lex_BigTIFF_HugeOffsets.btf' } },
    { label = 'lfs-fmt-v3',     args = '-v3 @@',
      images = { 'ASF.wmv', 'InDesign.indd', 'AIFF.aif', 'lex_AIFF_EmptyChunks.aif' } },
    -- Option values as Perl passes them: -api and -v2/-fast2/-if2/-htmlDump0
    -- hand over strings ('0', '2'), which Perl reads as false resp. as a
    -- number; one image per reader that tests or compares the value
    { label = 'api-v2',         args = '-api Verbose=2 @@',
      images = { 'ExifTool.tif', 'QuickTime.heic', 'CanonRaw.crw' } },
    { label = 'api-v3',         args = '-api Verbose=3 @@',
      images = { 'PICT.pict', 'AFCP.jpg' } },
    { label = 'api-fast2',      args = '-api FastScan=2 -a -u -G1 @@',
      images = { 'Canon.jpg', 'Text1.txt' } },
    { label = 'api-fast3',      args = '-api FastScan=3 -a -G1 @@',
      images = { 'PostScript.eps', 'XMP.xmp' } },
    { label = 'if2',            args = [[-if2 '$make' -Make @@]],
      images = { 'Canon.jpg' } },
    { label = 'api-limit-10',   args = '-api LimitLongValues=10 -a -u -U -G1 @@',
      images = { 'Canon.jpg' } },
    { label = 'api-nowarning',  args = '-api NoWarning -a -G1 @@',
      images = { 'ExifTool.jpg' } },
    { label = 'api-composite-0', args = '-api Composite=0 -a -G1 @@',
      images = { 'ExifTool.jpg' } },
    { label = 'api-m-0',        args = '-api IgnoreMinorErrors=0 -a -G1 @@',
      images = { 'ExifTool.jpg' } },
    { label = 'api-binary-0',   args = '-api Binary=0 -a -G1 @@',
      images = { 'ExifTool.jpg' } },
    { label = 'api-validate-0', args = '-api Validate=0 -a -u -G1 @@',
      images = { 'ExifTool.jpg' } },
    -- -validate: the Validate tag with its warnings on the core formats, and
    -- the module-local checks on the images that reach them (EXIF text
    -- headers, PNG date and CRC, QuickTime duplicates, Sony HiddenData, XMP
    -- namespace scopes, wrong extension, IPTC record without a tag)
    { label = 'validate',       args = '-validate -warning -error -a -G1 @@' },
    { label = 'validate-fx',    args = '-validate -warning -error -a -G1 @@',
      images = { 'lex_Exif_TextHeader.tif', 'lex_PNG_Validate.png',
                 'lex_QuickTime_Validate.mov', 'lex_Sony_HiddenData.jpg',
                 'lex_Sony_HiddenDataMissing.jpg', 'lex_XMP_Namespaces.xmp',
                 'lex_ExifTool_DNGVersion.tif', 'lex_ExifTool_WrongExt.tif',
                 'lex_ExifTool_NRW.nrw', 'FotoStation.jpg', 'lex_WriteExif_SamplesPerPixel.tif' } },
    { label = 'validate-v',     args = '-validate -v @@',
      images = { 'lex_PNG_Validate.png', 'lex_QuickTime_Validate.mov',
                 'lex_Sony_HiddenData.jpg' } },
    { label = 'api-datefmt-0',  args = '-api DateFormat=0 -a -G1 @@',
      images = { 'IPTC.jpg' } },
    { label = 'api-coordfmt-0', args = '-api CoordFormat=0 -a -u -G1 @@',
      images = { 'GPS.jpg' } },
    { label = 'api-coordfmt',   args = '-api CoordFormat -a -u -G1 @@',
      images = { 'GPS.jpg' } },
    { label = 'api-blockext-2', args = '-api BlockExtract=2 -a -u -G1 @@',
      images = { 'XMP.jpg' } },
    { label = 'api-unknown-2',  args = '-api Unknown=2 -a -u -G1 @@',
      images = { 'Matroska.mkv' } },
    { label = 'api-struct-2',   args = '-api Struct=2 -a -u -G1 @@',
      images = { 'JSON.json' } },
    -- a structure as the value of a tag with a ValueConv: no Require'd
    -- values are looked up from its fields (only a Composite tag has them),
    -- the conversion gets the hash itself
    { label = 'struct-conv',    args = '-struct -a -G1 -j -b @@',
      images = { 'lex_JSON_StructConv.json' } },
    { label = 'api-makernotes-0', args = '-api MakerNotes=0 -a -u -G1 @@',
      images = { 'CanonRaw.crw' } },
    { label = 'api-qtutc-0',    args = '-api QuickTimeUTC=0 -a -G1 -Time:All @@',
      images = { 'QuickTime.mov' } },
    { label = 'api-htmlDump-2', args = '-api HtmlDump=2 @@',
      images = { 'ExifTool.jpg' } },
    { label = 'htmlDump0',      args = '-htmlDump0 @@',
      images = { 'GE.jpg' } },
    { label = 'm-ge',           args = '-m -a -u -G1 @@',
      images = { 'GE.jpg' } },
    -- Composite values as numbers (ToFloat sees the inputs as Perl strings)
    -- and their build order when maker notes are skipped; a GeoTiff
    -- directory kept by RequestAll and met again in a later TIFF
    { label = 'composite-n',    args = '-n -a -G1 -Composite:all @@',
      images = { 'Lytro.lfp', 'DNG.dng' } },
    { label = 'composite-j-l',  args = '-j -l -Composite:all @@',
      images = { 'Lytro.lfp' } },
    { label = 'fast2-a-u-G1',   args = '-fast2 -a -u -G1 @@',
      images = { 'DNG.dng' } },
    { label = 'api-reqall-geotiff', args = '-api RequestAll -a -G1 -Warning -GTModelType -GeoTiffAsciiParams @@',
      images = { 'Jpeg2000.jp2' } },
    -- verbose and HTML dumps found on the way
    { label = 'opt-v2',         args = '-v2 @@',
      images = { 'Flash.flv', 'FLIF.flif' } },
    { label = 'opt-v3',         args = '-v3 @@',
      images = { 'Garmin.fit', 'FLIF.flif', 'GIF.gif' } },
    { label = 'opt-htmlDump',   args = '-htmlDump @@',
      images = { 'Panasonic.rw2' } },
    -- verbose dumps of the container readers: every level prints its own
    -- lines (directory headers, chunk/box/resource traces, decoded blocks,
    -- extension tails, descriptor lists), -v5 the unabridged hex
    { label = 'dump-v',         args = '-v @@',     images = DUMP_IMAGES },
    { label = 'dump-v2',        args = '-v2 @@',    images = DUMP_IMAGES },
    { label = 'dump-v3',        args = '-v3 @@',    images = DUMP_IMAGES },
    { label = 'dump-v5',        args = '-v5 @@',    images = DUMP_IMAGES },
    { label = 'dump-htmlDump',  args = '-htmlDump @@',
      images = { 'Jpeg2000.jp2', 'JXL2.jxl', 'MIFF.miff', 'SigmaDP2.x3f',
                 'lex_OpenEXR_ExifXMP.exr' } },
    -- encrypted PDFs (RC4 40/128-bit, AES-128/256; empty user password):
    -- the owner password, and -m to decrypt the large AES-encrypted stream
    -- that is skipped otherwise
    { label = 'pdf-password',   args = '-password owner -a -G1 @@',
      images = { 'lex_PDF_RC4_40.pdf', 'lex_PDF_RC4_128.pdf',
                 'lex_PDF_AES128.pdf', 'lex_PDF_AES256.pdf' } },
    { label = 'pdf-aes-large',  args = '-m -a -G1 @@',
      images = { 'lex_PDF_AES128.pdf' } },
}

-- The TimeZone option (one ExifTool object here, as in Perl, where it sets
-- $ENV{TZ} for the process): the value read as the C library of the
-- platform reads $ENV{TZ} -- a zone ID, a POSIX TZ string, a bare offset --
-- over localtime (ConvertUnixTime, -d %z through TimeLocal), mktime and %Z
-- (-d through strftime); the copies' FileModifyDate lies after 2038, the
-- -80 year shift moves the dates before 1970, and QuickTimeUTC converts
-- the QuickTime dates as UTC into the zone.
Cases.TIME_ZONES = {
    { 'est5edt', 'EST5EDT' },
    { 'ny',      'America/New_York' },
    { 'berlin',  'Europe/Berlin' },
    { 'p05',     '<+05>-5' },
    { 'plus5',   '+05:00' },
    { 'minus5',  '-05:00' },
    { 'utc',     'UTC' },
}
for _, z in ipairs(Cases.TIME_ZONES) do
    local api = "-api 'TimeZone=" .. z[2] .. "' "
    local fmt = "-d '%Y:%m:%d %H:%M:%S %z %Z' "
    local list = Cases.READ
    list[#list + 1] = { label = 'tz-d-' .. z[1], args = api .. fmt .. '-a -G1 -Time:all @@' }
    list[#list + 1] = { label = 'tz-plain-' .. z[1], args = api .. '-a -G1 -Time:all @@',
                        images = { 'ExifTool.jpg', 'QuickTime.mov', 'PDF.pdf', 'XMP.xmp' } }
    list[#list + 1] = { label = 'tz-past-' .. z[1],
                        args = api .. "-globalTimeShift '-80:0:0 0:0:0' " .. fmt .. '-a -G1 -Time:all @@',
                        images = { 'ExifTool.jpg', 'Canon.jpg', 'Nikon.jpg', 'QuickTime.mov', 'PNG.png' } }
    list[#list + 1] = { label = 'tz-qtutc-' .. z[1], args = '-api QuickTimeUTC ' .. api .. '-a -G1 -Time:all @@',
                        images = { 'QuickTime.mov', 'QuickTime.m4a', 'QuickTime.heic', 'CanonRaw.cr3' } }
end

--------------------------------------------------------------------------------
-- Writing and copying. Like the group above, plus work/src.jpg as the '%SRC%'
-- source for -tagsFromFile/-file1. What the call did shows up in work/ and thus
-- in stat.txt -- no special "which file counts" rule is needed.
--------------------------------------------------------------------------------
Cases.WRITE = {
    -- The write-side counterpart to read/default: XMP is the most widely
    -- writable group, so this one call gives every format module at least one
    -- write test -- and the "which formats are writable at all" matrix that
    -- goes with it. Every other write variant rides on the core formats.
    { label = 'w-Subject',      args = '-XMP:Subject=LexiTest @@', scope = 'all' },
    { label = 'w-Keywords+',    args = '-Keywords+=LexiTest @@' },
    { label = 'w-Author',       args = '-Author=Jane Doe @@' },
    { label = 'w-Orientation',  args = '-Orientation#=1 @@' },
    { label = 'w-all-del',      args = '-all= @@' },
    { label = 'w-tagsFromFile', args = '-tagsFromFile %SRC% -all:all @@' },
    -- Trailing slash: -o takes a DIRECTORY here, so the output keeps the source
    -- name and extension. (A bare path would make exiftool derive the output
    -- format from that path's extension instead.)
    { label = 'w-o',            args = '-o %OUT%/ -all @@' },
    { label = 'w-overwrite',    args = '-overwrite_original -XMP:Subject=LexiTest @@' },
    { label = 'w-in-place',     args = '-overwrite_original_in_place -Artist=LexiTest @@' },
    -- -P keeps FileModifyDate across the write.
    { label = 'w-preserve',     args = '-P -overwrite_original -Artist=LexiTest @@' },
    -- Date arithmetic instead of assignment.
    { label = 'w-shift',        args = '-overwrite_original "-AllDates+=1:0:0 0:0:0" @@' },
    { label = 'w-shift-copy',   args = '-overwrite_original -globalTimeShift "0:0:0 1:0:0" -tagsFromFile %SRC% -AllDates @@' },
    -- Dates through GetUnixTime: one Time::Local rejects, one it takes with
    -- fractional seconds
    { label = 'w-baddate',      args = '-overwrite_original "-QuickTime:CreateDate=2007:02:30 00:00:00" "-QuickTime:ModifyDate=2007:01:01 12:00:60.5" @@',
      images = { 'QuickTime.mov' } },
    -- Geotime without a track log
    { label = 'w-geotime-notrack', args = '-overwrite_original "-geotime=2011:10:26 19:07:28Z" @@',
      images = { 'Canon.jpg' } },
    -- Deletion at tag and group level.
    { label = 'w-del-tag',      args = '-overwrite_original -Artist= @@' },
    { label = 'w-del-group',    args = '-overwrite_original -EXIF:all= @@' },
    { label = 'w-del-xmp',      args = '-overwrite_original -XMP:all= @@' },
    -- Write-mode restrictions (-wm cg: create groups only, never update).
    { label = 'w-wm-cg',        args = '-overwrite_original -wm cg -Artist=LexiTest @@' },
    { label = 'w-wm-w',         args = '-overwrite_original -wm w -Artist=LexiTest @@' },
    -- Conditional and typed writes.
    { label = 'w-if',           args = [[-overwrite_original -if '$FileType eq "JPEG"' -Artist=LexiTest @@]] },
    { label = 'w-numeric',      args = '-overwrite_original -Orientation#=6 @@' },
    { label = 'w-sep',          args = '-overwrite_original -sep ", " -Keywords="a, b, c" @@' },
    { label = 'w-charset',      args = '-overwrite_original -charset UTF8 -Artist="Ümläut" @@' },
    -- a copied value with malformed UTF-8 is fixed when XMP is written
    { label = 'w-xmp-fixutf8',  args = '-overwrite_original "-XMP-dc:Description<XMP-dc:Title" @@',
      images = { 'lex_XMP_ExifEX31.xmp' } },
    -- the exifEX tags of Exif 3.0/3.1: plain, structures and their
    -- flattened fields, printed and numeric values
    { label = 'w-xmp-exifex',   args = '-overwrite_original "-XMP-exifEX:GPSAltitudeRef=Below Sea Level" ' ..
                                       '-XMP-exifEX:LightSource=Daylight ' ..
                                       '"-XMP-exifEX:LearningOptOutIn={NumberOfSets=2,Values=[1,2]}" ' ..
                                       '"-XMP-exifEX:DevelopmentType={DevelopmentCharacteristic=Small Differences,' ..
                                       'FactoryDefault=Unknown Settings}" -XMP-exifEX:DistortionCorrection=Yes ' ..
                                       '-XMP-exifEX:NoiseReduction=High -XMP-exifEX:DevelopmentTypeDescription=x @@',
      images = { 'Writer.jpg', 'lex_XMP_ExifEX31.xmp' } },
    { label = 'w-xmp-exifex-n', args = '-overwrite_original -n -XMP-exifEX:GPSAltitudeRef=1 ' ..
                                       '-XMP-exifEX:DevelopmentTypeCharacteristic=4 ' ..
                                       '-XMP-exifEX:LearningOptOutInValues=5 -XMP-exifEX:ShadingCorrection=0 @@',
      images = { 'Writer.jpg', 'lex_XMP_ExifEX31.xmp' } },
    -- StrictXMP (default 1): XMP outside the standard location of the file
    -- type (a MIE trailer of a JPEG) is left alone with a warning; with 0 it
    -- is edited, with a warning as well. The JPEG inside a RAF is written at
    -- the standard JPEG path (WriteRAF switches the path's file type along
    -- with FILE_TYPE)
    { label = 'w-xmp-strict',   args = '-XMP-dc:Title=x @@ -execute -G1 -a -XMP-dc:Title @@',
      images = { 'ExifTool.jpg', 'FujiFilm.raf' } },
    { label = 'w-xmp-strict-0', args = '-api StrictXMP=0 -XMP-dc:Title=x @@ -execute -G1 -a -XMP-dc:Title @@',
      images = { 'ExifTool.jpg', 'FujiFilm.raf' } },
    -- the XMP of the JpgFromRaw in an X3F sits at the standard JPEG path
    -- (WriteX3F switches the path's file type along with FILE_TYPE)
    { label = 'w-x3f-xmp',      args = '-XMP-dc:Title=x @@ -execute -G1 -a -XMP:all @@',
      images = { 'SigmaDP2.x3f' } },
    -- the dcterms namespace: Provenance, and the two dates (Avoid: a plain
    -- CreateDate does not go there; no inverse print conversion)
    { label = 'w-xmp-dcterms',  args = '-XMP-dcterms:Provenance=prov "-XMP-dcterms:CreateDate#=2020:01:02 03:04:05Z" ' ..
                                       '-XMP-dcterms:ModifyDate=2021 "-CreateDate=2022:03:04 05:06:07" @@ ' ..
                                       '-execute -G1 -a -XMP:all -EXIF:CreateDate @@',
      images = { 'Writer.jpg' } },
    { label = 'w-struct',      args = '-overwrite_original "-XMP:Contributor=[{Name=A},{Name=B}]" @@' },
    -- Copying with an explicit source->target mapping, not just -all:all.
    { label = 'w-tff-map',      args = '-overwrite_original -tagsFromFile %SRC% "-XMP:Creator<EXIF:Artist" @@' },
    { label = 'w-tff-group',    args = '-overwrite_original -tagsFromFile %SRC% -EXIF:all @@' },
    { label = 'w-addTFF',       args = '-overwrite_original -addTagsFromFile %SRC% -Keywords @@' },
    -- -v0 while writing prints the "========" line (exiftool:2291)
    { label = 'w-v0',           args = '-v0 -overwrite_original -Artist=LexiTest @@' },
    -- Info strings encrypted on writing, RC4 only: AES encrypts with a random
    -- IV (seeded from the time and the process id), so the written bytes
    -- differ from run to run
    { label = 'w-pdf-rc4',      args = '-overwrite_original -Title=LexiTest -Author=LexiTest @@',
      images = { 'lex_PDF_RC4_40.pdf', 'lex_PDF_RC4_128.pdf' } },
    -- PPM comment rewrite, and the SEAL comment deleted with its group
    { label = 'w-ppm-comment',  args = '-Comment=LexiTest @@',
      images = { 'lex_PPM_LongComment.ppm', 'lex_PPM_SEAL.pgm', 'PPM.ppm' } },
    { label = 'w-ppm-seal-del', args = '-v -SEAL:all= @@',
      images = { 'lex_PPM_LongComment.ppm', 'lex_PPM_SEAL.pgm' } },
    -- GIF: the comment created before the first image (a GIF87a header
    -- promoted to GIF89a), replaced, edited and deleted; XMP and ICC_Profile
    -- application extensions created, rewritten and written as a block; an
    -- XMP block after the image data ("Duplicate XMP block created"); and the
    -- animation, text, MIDI and unknown blocks and the data after the trailer
    -- copied through
    { label = 'w-gif-comment',  args = '-v3 -Comment=LexiTest @@', images = GIF_WRITE_IMAGES },
    { label = 'w-gif-comment-del', args = '-v3 -Comment= @@',
      images = { 'GIF.gif', 'lex_GIF_Animated.gif' } },
    { label = 'w-gif-comment-edit', args = '-v3 "-Comment-=first comment" -Comment=LexiTest @@',
      images = { 'lex_GIF_Animated.gif' } },
    { label = 'w-gif-xmp',      args = '-v3 -XMP:Title=LexiTest @@', images = GIF_WRITE_IMAGES },
    { label = 'w-gif-xmp-block', args = '-v3 "-XMP<=%AUX%/XMP.xmp" @@', images = GIF_WRITE_IMAGES },
    { label = 'w-gif-icc',      args = '-v3 "-ICC_Profile<=%AUX%/ICC_Profile.icc" @@', images = GIF_WRITE_IMAGES },
    { label = 'w-gif-all-del',  args = '-v3 -all= @@', images = GIF_WRITE_IMAGES },
    -- a C2PA_GIF application extension (JUMBF) deleted on its own and with
    -- everything else
    { label = 'w-gif-c2pa-del', args = '-v3 -JUMBF:all= @@', images = { 'lex_GIF_C2PA.gif' } },
    { label = 'w-gif-c2pa-all', args = '-v3 -all= @@', images = { 'lex_GIF_C2PA.gif' } },
    { label = 'w-gif-new',      args = '-v3 -Comment=LexiTest -XMP:Title=LexiTest "-ICC_Profile<=%AUX%/ICC_Profile.icc" @@',
      images = { 'lex_GIF_Plain87a.gif', 'lex_GIF_Animated.gif' } },
    -- user-defined writable GIF application extensions (a config file): data
    -- in sub-blocks, with length bytes and null padding, and a writable
    -- directory -- edited, created, deleted, written as a block, and a value
    -- with a null byte where the length bytes forbid one
    { label = 'w-gif-userext',  args = '-config %REPO%/src/test/images/lex_GIF_Config/gifext.config ' ..
                                       '-v3 -LexTestText=LexiTest -LexTestPadded=LexiTest @@',
      images = { 'lex_GIF_UserExt.gif', 'lex_GIF_Plain87a.gif' } },
    { label = 'w-gif-userext-dir', args = '-config %REPO%/src/test/images/lex_GIF_Config/gifext.config ' ..
                                       '-v3 "-LexTestXMP<=%AUX%/XMP.xmp" @@',
      images = { 'lex_GIF_UserExt.gif', 'lex_GIF_Plain87a.gif' } },
    { label = 'w-gif-userext-del', args = '-config %REPO%/src/test/images/lex_GIF_Config/gifext.config ' ..
                                       '-v3 -LexTestText= -LexTestPadded= -LexTestXMP:all= @@',
      images = { 'lex_GIF_UserExt.gif', 'lex_GIF_Plain87a.gif' } },
    { label = 'w-gif-userext-null', args = '-config %REPO%/src/test/images/lex_GIF_Config/gifext.config ' ..
                                       '"-LexTestPadded<=%REPO%/src/test/images/lex_GIF_Config/nullbyte.txt" @@',
      images = { 'lex_GIF_UserExt.gif', 'lex_GIF_Plain87a.gif' } },
    -- JPEG 2000/JXL writing: the RAF box walker, the colr box (created,
    -- with each ColorSpecMethod), the XML tag, Brotli boxes compressed and
    -- uncompressed, a bare JXL codestream wrapped in a container
    { label = 'w-j2k-artist',   args = '-v3 -Artist=LexiTest -XMP:Subject=x @@', images = J2K_WRITE_IMAGES },
    { label = 'w-j2k-all',      args = '-v3 -all= @@', images = J2K_WRITE_IMAGES },
    { label = 'w-j2k-colr',     args = '-v3 -ColorSpace=sRGB @@',
      images = { 'Jpeg2000.jp2', 'lex_Jpeg2000_ToEOF.jp2', 'lex_Jpeg2000_UUID.jp2' } },
    { label = 'w-j2k-icc',      args = '-v3 "-ICC_Profile<=%AUX%/ICC_Profile.icc" @@',
      images = { 'Jpeg2000.jp2', 'lex_Jpeg2000_ToEOF.jp2', 'lex_Jpeg2000_UUID.jp2' } },
    { label = 'w-j2k-colr-prec', args = '-v3 -ColorSpecPrecedence=1 @@', images = { 'Jpeg2000.jp2' } },
    { label = 'w-j2k-colr-m1',  args = '-v3 -ColorSpecMethod=1 @@',  images = { 'Jpeg2000.jp2' } },
    { label = 'w-j2k-colr-m2',  args = '-v3 -ColorSpecMethod=2 @@',  images = { 'Jpeg2000.jp2' } },
    { label = 'w-j2k-colr-m4',  args = '-v3 -ColorSpecMethod=4 @@',  images = { 'Jpeg2000.jp2' } },
    { label = 'w-j2k-colr-m7',  args = '-v3 -ColorSpecMethod#=7 @@', images = { 'Jpeg2000.jp2' } },
    { label = 'w-j2k-xml',      args = [[-v3 '-XML=<x/>' '-XML=<y/>' @@]], images = { 'Jpeg2000.jp2' } },
    { label = 'w-jxl-compress', args = '-v3 -api Compress=1 -Artist=LexiTest -XMP:Subject=x @@',
      images = { 'lex_Jpeg2000_Plain.jxl', 'lex_Jpeg2000_BrotliCase.jxl', 'JXL2.jxl',
                 'lex_JXL_BrotliStored.jxl' } },
    { label = 'w-jxl-uncompress', args = '-v3 -api Compress=0 -XMP:Subject=x @@',
      images = { 'lex_Jpeg2000_Plain.jxl', 'lex_Jpeg2000_BrotliCase.jxl', 'JXL2.jxl',
                 'lex_JXL_BrotliStored.jxl' } },
    { label = 'w-jxl-wrap-compress', args = '-m -v3 -api Compress=1 -Artist=LexiTest -XMP:Subject=x @@',
      images = { 'JXL.jxl' } },
    { label = 'w-jxl-wrap-orient', args = '-m -v3 -Artist=LexiTest @@',
      images = { 'lex_Jpeg2000_JXLCodestream.jxl' } },
    -- JXL with a jbrd box (JPEG reconstruction data), whose metadata is edited
    -- as that of the JPEG it rebuilds: every kind of segment created, edited
    -- and deleted, Brotli boxes on and off
    { label = 'w-jxl-jbrd',     args = '-Artist=LexiTest -XMP:Subject=x -IPTC:Keywords=y -Comment=LexiTest ' ..
                                       '-JFIF:XResolution=99 "-ICC_Profile<=%AUX%/ICC_Profile.icc" @@',
      images = JBRD_IMAGES },
    { label = 'w-jxl-jbrd-c1',  args = '-v3 -api Compress=1 -Artist=LexiTest -XMP:Subject=x @@', images = JBRD_IMAGES },
    { label = 'w-jxl-jbrd-c0',  args = '-v3 -api Compress=0 -Artist=LexiTest -XMP:Subject=x @@', images = JBRD_IMAGES },
    { label = 'w-jxl-jbrd-exif-del', args = '-v3 -EXIF:all= @@', images = JBRD_IMAGES },
    { label = 'w-jxl-jbrd-xmp-del', args = '-v3 -XMP:all= @@',
      images = { 'JXL3.jxl', 'JXL4.jxl', 'lex_JXL_JbrdExtended.jxl' } },
    { label = 'w-jxl-jbrd-replace', args = '-all= -Artist=LexiTest -XMP:Subject=x -IPTC:Keywords=y -Comment=LexiTest @@',
      images = JBRD_IMAGES },
    -- the jbrd box deleted: the EXIF and XMP of its segments go into boxes;
    -- alone (the extended XMP: d-jxl-jbrd-next), with an edit, together with
    -- -all= in both orders; new XMP for a file without it (XMPToolkit makes the
    -- written files independent of exiftool's version)
    { label = 'w-jxl-jbrd-del', args = '-JPEGReconstructionData= @@',
      images = { 'JXL3.jxl', 'JXL4.jxl', 'lex_Jpeg2000_JXLOrient.jxl' } },
    { label = 'w-jxl-jbrd-del-edit', args = '-JPEGReconstructionData= -Artist=LexiTest -XMP:Subject=x ' ..
                                            '-XMPToolkit=LexiTest @@',
      images = JBRD_IMAGES },
    { label = 'w-jxl-jbrd-del-all', args = '-all= -JPEGReconstructionData= @@', images = JBRD_IMAGES },
    { label = 'w-jxl-jbrd-all-del', args = '-JPEGReconstructionData= -all= @@', images = { 'JXL3.jxl' } },
    -- an edit that changes nothing; groups excluded from -all=
    { label = 'w-jxl-jbrd-noop', args = '-o %OUT%/ -XMP:Label= @@', images = { 'JXL3.jxl', 'JXL4.jxl' } },
    { label = 'w-jxl-jbrd-keep', args = '-all= --EXIF:all @@',
      images = { 'JXL3.jxl', 'lex_Jpeg2000_JXLOrient.jxl' } },
    { label = 'w-jxl-jbrd-keep-xmp', args = '-all= --XMP:all @@', images = { 'lex_JXL_JbrdExtended.jxl' } },
    -- APP12 Ducky: Quality, Comment and Copyright edited, created in a new
    -- segment and deleted; the bare Comment goes to the COM segment (Ducky's
    -- is Avoid/Priority 0); a block running past the segment end
    { label = 'w-ducky',        args = '-v3 -Ducky:Quality=50 -Ducky:Comment=LexiTest "-Ducky:Copyright=(c) Lexi Ü" @@',
      images = { 'ExifTool.jpg', 'Canon.jpg', 'lex_APP12_BadDucky.jpg' } },
    { label = 'w-ducky-comment', args = '-v3 -Comment=LexiTest -Quality=60 @@',
      images = { 'ExifTool.jpg', 'Canon.jpg' } },
    { label = 'w-ducky-del',    args = '-v3 -Ducky:Comment= -Ducky:Quality= @@',
      images = { 'ExifTool.jpg', 'lex_APP12_BadDucky.jpg' } },
    -- PLUS MediaSummaryCode: the warnings of ValidateMediaSummary (through
    -- SetWarning: reported by -v2, or as the reason a value is rejected)
    { label = 'w-plus-msc-count', args = '-v2 "-XMP-plus:MediaSummaryCode=PLUS V0121 U002; 1IAB 1ABC 2BCD" @@',
      images = { 'XMP.xmp' } },
    { label = 'w-plus-msc-items', args = '-v2 "-XMP-plus:MediaSummaryCode=PLUS V0121 U001; 1IAC 1ABC 2BCD" @@',
      images = { 'XMP.xmp' } },
    { label = 'w-plus-msc-ver', args = '-v2 "-XMP-plus:MediaSummaryCode=|PLUS|X1|U001|1IAA1ABC|" @@',
      images = { 'XMP.xmp' } },
    { label = 'w-plus-msc-bad', args = '-v2 -XMP-plus:MediaSummaryCode=XYZ @@',
      images = { 'XMP.xmp' } },
    { label = 'w-plus-msc-std', args = '-v2 "-XMP-plus:MediaSummaryCode=|XXX|V1|U1|" @@',
      images = { 'XMP.xmp' } },
    { label = 'w-plus-msc-num', args = '-v2 "-XMP-plus:MediaSummaryCode=|PLUS|V1|X1|" @@',
      images = { 'XMP.xmp' } },
    { label = 'w-plus-msc-len', args = '-v2 "-XMP-plus:MediaSummaryCode=PLUS V0121 U001; 1IAB 1ABC 2BC" @@',
      images = { 'XMP.xmp' } },
    { label = 'w-plus-msc-cnt', args = '-v2 "-XMP-plus:MediaSummaryCode=PLUS V0121 U001; 2IAB 1ABC 2BCD" @@',
      images = { 'XMP.xmp' } },
    { label = 'w-plus-msc-item', args = '-v2 "-XMP-plus:MediaSummaryCode=PLUS V0121 U001; 1IAB 1ABC ABCD" @@',
      images = { 'XMP.xmp' } },
    -- JVC maker notes: the EXIF-format Main table, and the text maker notes
    -- (not writable)
    { label = 'w-jvc',          args = '-v3 -JVC:Quality=Low -JVC:CPUVersions=x @@',
      images = { 'JVC.jpg', 'lex_JVC_TextUnknown.jpg' } },
    -- Pentax write conversions: the reverse of PrintFilter (DigitalFilter),
    -- CryptShutterCount, the OTHER conversions, s/// results as values,
    -- out-of-range and non-numeric input
    { label = 'w-pentax-filter', args = '-v3 "-DigitalFilter01=Soft Focus, SoftFocus=2, ShadowBlur=On" ' ..
          '"-DigitalFilter02=Color Filter, Color=Blue, Density=Dark" @@',
      images = { 'lex_Pentax_K5.jpg' } },
    { label = 'w-pentax-filter-bad', args = '-v3 "-DigitalFilter01=Toy Camera, Shading=x" -DigitalFilter02=Bogus ' ..
          '"-DigitalFilter03#=1 2 3" -DigitalFilter04=0 @@',
      images = { 'lex_Pentax_K5.jpg' } },
    { label = 'w-pentax-shutter', args = '-v3 -Pentax:ShutterCount=5000 -Pentax:Date=2011:01:02 @@',
      images = { 'lex_Pentax_K5.jpg', 'Pentax.jpg' } },
    { label = 'w-pentax-battery', args = '-v3 "-BodyBatteryVoltage1=7.5 V" -BodyBatteryVoltage2=abc @@',
      images = { 'lex_Pentax_K5.jpg' } },
    { label = 'w-pentax-other', args = '-v3 "-IntervalShooting=Shot 3 of 9" -ClarityControl=-3 "-AutoBracketing=0.7 EV, Sharpness+2" @@',
      images = { 'lex_Pentax_K5.jpg' } },
    { label = 'w-pentax-edge', args = '-v3 -Pentax:LensFStops=0 -Pentax:LensFocalLength=1.5 -Pentax:AEExposureTime=-1 ' ..
          '-Pentax:SRFocalLength=abc -Pentax:FlashExposureCompSet= @@',
      images = { 'Pentax.jpg' } },
    { label = 'w-pentax-copy', args = '-v3 -tagsfromfile @ -Pentax:all @@',
      images = { 'Pentax.jpg', 'lex_Pentax_K5.jpg' } },
    -- maker note and full self-copies with and without -n: Conditions on
    -- data members that hold the new (string) value while writing, Perl
    -- numification of string operands, ValueConv numbers copied unrounded
    { label = 'w-mn-copy',    args = '-tagsfromfile @ -makernotes:all @@', images = SELFCOPY_IMAGES },
    { label = 'w-mn-copy-n',  args = '-n -tagsfromfile @ -makernotes:all @@', images = SELFCOPY_IMAGES },
    { label = 'w-all-copy',   args = '-tagsfromfile @ -all:all @@', images = SELFCOPY_IMAGES },
    { label = 'w-all-copy-n', args = '-n -tagsfromfile @ -all:all @@', images = SELFCOPY_IMAGES },
    -- maker notes rebuilt from the data whose entry count ProcessExif/
    -- ProcessGE2 patched; a UserComment copy whose RawConvInv fails on
    -- malformed UTF-8 (the old value is kept); a Minolta ValueConvInv on the
    -- undef Model of the target ("Use of uninitialized value"); a float
    -- beyond FLT_MAX packs as Inf
    { label = 'w-patched-copy',   args = '-tagsfromfile @ -all:all @@', images = PATCHED_COUNT_IMAGES },
    { label = 'w-patched-copy-n', args = '-n -tagsfromfile @ -all:all @@', images = PATCHED_COUNT_IMAGES },
    { label = 'w-usercomment-copy', args = '-v3 -tagsfromfile @ -all:all @@',
      images = { 'lex_Exif_UserCommentBad.jpg' } },
    -- CFAPattern's PrintConvInv: the reason a pattern is rejected (unknown
    -- colour, rows of different length) is the error message; spaces and
    -- brackets are stripped per colour
    { label = 'w-cfapattern-color', args = '-v3 "-ExifIFD:CFAPattern=[Blue,Purple][Green,Red]" @@',
      images = { 'Writer.jpg' } },
    { label = 'w-cfapattern-rows', args = '-v3 "-ExifIFD:CFAPattern=[Blue,Green][Green]" @@',
      images = { 'Writer.jpg' } },
    { label = 'w-cfapattern', args = '-v3 "-ExifIFD:CFAPattern= [ red , green ] [ green , blue ] " @@',
      images = { 'Writer.jpg' } },
    { label = 'w-minolta-copy-v2', args = '-v2 -n -tagsfromfile @ -makernotes:all @@',
      images = { 'Minolta.jpg' } },
    -- a division by zero in an inverse conversion; XMP rationals keep their
    -- sign as written (Rationalize returns the matched strings)
    { label = 'w-div-zero',       args = '-v2 -DistortionScale=0 @@', images = { 'Panasonic.rw2' } },
    { label = 'w-xmp-rational',   args = '-v2 -XMP-exif:ExposureCompensation=+1/3 -XMP-exif:FNumber=+28/10 @@',
      images = { 'XMP.jpg' } },
    { label = 'w-float-max',      args = '-v3 -n -TargetDistanceSetting=3.40282346638529e+38 @@',
      images = { 'CanonRaw.crw' } },
    -- deleting a Permanent tag runs the ValueConvInv on '' (pack of undef
    -- warns); the dummy WRITE_PROC call skips Kodak's SubIFD2-6 tags
    { label = 'w-permanent-del', args = '-v2 -Pentax:Date= -Pentax:Date=abc @@', images = { 'Pentax.jpg' } },
    { label = 'w-kodak-del',     args = '-v2 -ExposureTime= @@', images = { 'Kodak.jpg' } },
    -- inverse conversions on non-numeric input: the warning of the first
    -- numification is the error, as in Perl
    { label = 'w-conv-bad', args = '-v2 -FlashOutput=abc -AFAperture=1.7x -ExposureBracketValue=x ' ..
          '-FlashExposureComp=1/3 -ProgramShift=abc -FocalLength=abc -ISO=0x1f @@',
      images = { 'NikonD70.jpg', 'Canon.jpg', 'Olympus.jpg' } },
    { label = 'w-olympus-conv', args = '-v2 -BodyFirmwareVersion=1.234 -MaxApertureAtMaxFocal=5.6 ' ..
          '-WhiteBalanceTemperature=Auto -SensorTemperature=30 @@',
      images = { 'Olympus.jpg', 'OlympusE1.jpg' } },
    -- WriteRAF: plain, M-RAW, and the header/padding/JPEG errors
    { label = 'w-raf',          args = '-v3 -Artist=LexiTest -FujiFilm:Quality=FINE @@',
      images = { 'FujiFilm.raf', 'lex_FujiFilm_MRAW.raf', 'lex_FujiFilm_MRAWLen.raf',
                 'lex_FujiFilm_MRAWLayout.raf', 'lex_FujiFilm_PadJunk.raf', 'lex_FujiFilm_BadPtr.raf',
                 'lex_FujiFilm_Corrupt.raf', 'lex_FujiFilm_Truncated.raf', 'lex_FujiFilm_BadJPEG.raf' } },
    { label = 'w-raf-m',        args = '-m -Artist=LexiTest @@', images = { 'lex_FujiFilm_PadJunk.raf' } },
    -- Samsung: encrypted Type2 tags, conversions, maker note copy, trailers
    { label = 'w-samsung-crypt',  args = "-v3 '-WB_RGGBLevelsAuto=1 2 3 4' '-WB_RGGBLevelsBlack=1 2 3 4' " ..
          "'-ColorMatrix=1 -2 3 -4 5 -6 7 -8 9' '-ToneCurveSRGB=3 1 2 3 4 5 6' " ..
          "'-ChromaticAberration=2 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20 21' @@",
      images = { 'lex_Samsung_Type2.jpg' } },
    { label = 'w-samsung-conv',   args = "-v3 -LocalLocationName=Seoul '-CameraTemperature=5 C' '-FocalLengthIn35mmFormat=50 mm' @@",
      images = { 'lex_Samsung_Type2.jpg' } },
    { label = 'w-samsung-copy',   args = '-tagsfromfile @ -makernotes:all @@', images = SAMSUNG_IMAGES },
    { label = 'w-samsung-trailer', args = '-v3 -Artist=LexiTest @@',
      images = { 'lex_Samsung_Trailer.jpg', 'lex_Samsung_Gallery.jpg', 'lex_Samsung_STMN.jpg', 'lex_Samsung_INFO.mov' } },
    -- MacOS system tags outside MacOS (SetSystemTags: "Can only set MDItem
    -- tags on MacOS"), with and without other tags to write
    { label = 'w-macos-other',  args = '-v2 -MDItemFSLabel=1 -XAttrQuarantine= "-FileCreateDate=2024:01:02 03:04:05" -Artist=LexiTest @@',
      images = { 'ExifTool.jpg' } },
    { label = 'w-macos-only',   args = '-MDItemUserTags=a -MDItemFinderComment=x @@',
      images = { 'ExifTool.jpg' } },
    -- WebP chunks: EXIF with an "Exif\0\0" header, "XMP\0", animation and
    -- lossless images, VP8X added or dropped
    { label = 'w-webp-add',     args = '-v3 -XMP-dc:Title=LexiTest -EXIF:Artist=LexiTest @@',
      images = { 'lex_RIFF_Anim.webp', 'lex_RIFF_Lossless.webp', 'RIFF.webp' } },
    { label = 'w-webp-del',     args = '-v3 -XMP:all= -EXIF:all= @@',
      images = { 'lex_RIFF_Anim.webp', 'RIFF.webp' } },
    { label = 'w-webp-copy',    args = '-tagsfromfile @ -all:all @@',
      images = { 'lex_RIFF_Anim.webp', 'lex_RIFF_Lossless.webp', 'RIFF.webp' } },
    { label = 'w-riff-other',   args = '-Artist=LexiTest @@',
      images = { 'lex_RIFF_Tags.wav', 'lex_RIFF_Streams.avi' } },
    -- unknown maker notes rewritten through their table's WRITE_PROC
    -- (Exif::WriteExif, a PrintIM directory inside)
    { label = 'w-unknown-mn',   args = '-v3 -Artist=LexiTest @@',
      images = { 'Unknown.jpg' } },
    -- MinoltaRaw ISOSetting in an ARW: the inverse conversion, the PrintConv
    -- names, a zero and a value it rejects (and the A100 rewrite through
    -- FinishARW)
    { label = 'w-mrw-iso',      args = '-MinoltaRaw:ISOSetting=283 @@',
      images = { 'lex_Sony_SR2Private.arw', 'lex_Sony_A100.arw' } },
    { label = 'w-mrw-iso-auto', args = '-MinoltaRaw:ISOSetting=Auto @@',
      images = { 'lex_Sony_SR2Private.arw', 'lex_Sony_A100.arw' } },
    { label = 'w-mrw-iso-0',    args = '-MinoltaRaw:ISOSetting=0 @@',
      images = { 'lex_Sony_SR2Private.arw', 'lex_Sony_A100.arw' } },
    { label = 'w-mrw-iso-bad',  args = '-MinoltaRaw:ISOSetting=abc @@',
      images = { 'lex_Sony_SR2Private.arw', 'lex_Sony_A100.arw' } },
    -- EXIF of a PSD (Photoshop EXIFInfo) and an MRW (MinoltaTTW) through
    -- their WriteProc WriteTIFF: the EXIF block copied (refused for these
    -- file types), the EXIF deleted, then created anew
    { label = 'w-exif-writetiff', args = '-v3 -overwrite_original -tagsFromFile %SRC% -EXIF -XMP-dc:Title=LexiTest @@ ' ..
                                         '-execute -v3 -overwrite_original -EXIF:all= @@ ' ..
                                         '-execute -v3 -overwrite_original -Artist=LexiTest @@',
      images = { 'Photoshop.psd', 'Minolta.mrw' } },
    -- option values given as strings on the write side
    { label = 'w-api-m-0',      args = '-api IgnoreMinorErrors=0 -Artist=LexiTest @@',
      images = { 'JXL.jxl' } },
    { label = 'w-api-v2',       args = '-api Verbose=2 -Artist=LexiTest @@',
      images = { 'ExifTool.jpg', 'GE.jpg' } },
    -- writing EXIF next to Sony HiddenData (a wrong offset is fixed, missing
    -- data is dropped) and into a PNG with bad CRCs (minor error)
    { label = 'w-hidden',       args = '-Artist=LexiTest @@',
      images = { 'lex_Sony_HiddenData.jpg', 'lex_Sony_HiddenDataMissing.jpg' } },
    { label = 'w-png-crc',      args = '-Artist=LexiTest @@',
      images = { 'lex_PNG_Validate.png' } },
    { label = 'w-png-crc-m',    args = '-m -Artist=LexiTest @@',
      images = { 'lex_PNG_Validate.png' } },
    -- a large iCCP chunk deflated again (memLevel decides the bytes beyond
    -- about 16k deflate symbols): rewritten in place, and created anew
    { label = 'w-png-iccp',     args = '-tagsFromFile @ -ICC_Profile @@',
      images = { 'lex_PNG_LargeICC.png' } },
    { label = 'w-png-iccp-new', args = '-tagsFromFile %REPO%/src/test/images/lex_PNG_LargeICC.png -ICC_Profile @@',
      images = { 'PNG.png' } },
    -- GeoHPosErr: a Perl expression of $GPSDOP (any case) evaluated for each
    -- geotagged fix with a DOP; an invalid one is a minor warning, which only
    -- -v shows
    { label = 'w-geotag-hposerr', args = [[-geotag %REPO%/src/test/images/lex_Geotag_DOP.gpx -api 'GeoHPosErr=$GPSDOP*5' ]] ..
                                         [['-Geotime=2003:05:24 17:09:21Z' @@]],
      images = { 'ExifTool.jpg' } },
    { label = 'w-geotag-hposerr-lc', args = [[-geotag %REPO%/src/test/images/lex_Geotag_DOP.gpx ]] ..
                                         [[-api 'GeoHPosErr=sprintf("%.1f", $gpsdop * 2 + 1)' '-Geotime=2003:05:24 17:09:41Z' @@]],
      images = { 'ExifTool.jpg' } },
    { label = 'w-geotag-hposerr-syntax', args = [[-v -geotag %REPO%/src/test/images/lex_Geotag_DOP.gpx -api 'GeoHPosErr=$GPSDOP*' ]] ..
                                         [['-Geotime=2003:05:24 17:09:21Z' @@]],
      images = { 'ExifTool.jpg' } },
    { label = 'w-geotag-hposerr-die', args = [[-v -geotag %REPO%/src/test/images/lex_Geotag_DOP.gpx -api 'GeoHPosErr=$GPSDOP/0' ]] ..
                                         [['-Geotime=2003:05:24 17:09:21Z' @@]],
      images = { 'ExifTool.jpg' } },
    -- 70Mai dashcam .txt track log ("$V02" header; epoch time, status,
    -- lat, lon, track*100, speed in cm/s): a 'V' fix skipped, a lower-case
    -- status and decimal seconds accepted; -v4 lists the fixes, and the
    -- interpolated values show in full in the MIE trailer's verbose lines
    { label = 'w-geotag-70mai', args = [[-v4 -geotag %REPO%/src/test/images/lex_Geotag_70Mai.txt ]] ..
                                       [['-Geotime=2026:11:17 08:00:03.2Z' @@]],
      images = { 'ExifTool.jpg' } },
    -- QuickTime alternate-language tags: Keys entries (created, kept alive
    -- by an alternate while the default is deleted), ItemList 'data' atoms
    -- with language/country codes, UserData international text, and the
    -- codes they reject
    { label = 'w-qt-lang-keys', args = '-v3 -Keys:Title=K1 -Keys:Title-de=K2 -Keys:Artist-fr-FR=K3 @@',
      images = { 'QuickTime.mov', 'QuickTime.m4a' } },
    { label = 'w-qt-lang-keys-alt', args = '-v3 -Keys:Artist= -Keys:Artist-fr=X -Keys:Album-de=Y @@',
      images = { 'QuickTime.mov' } },
    { label = 'w-qt-lang-ilst', args = '-v3 -ItemList:Title-de=X -ItemList:Title-fr-CA=Y -ItemList:Title-ger=W -ItemList:Artist=Z @@',
      images = { 'QuickTime.mov', 'QuickTime.m4a' } },
    { label = 'w-qt-lang-ilst-def', args = '-v3 -ItemList:Title= -ItemList:Title-de=X @@',
      images = { 'QuickTime.mov', 'QuickTime.m4a' } },
    { label = 'w-qt-lang-udta', args = '-v3 -UserData:Title-ger=G -UserData:Title=T -UserData:Information-ger=I -UserData:Artist=A2 -UserData:Composer= @@',
      images = { 'QuickTime.mov', 'QuickTime.m4a' } },
    { label = 'w-qt-lang-bad',  args = '-v3 -ItemList:Title-x=Y -UserData:Artist-ger-DE=X -UserData:Make-fr=Y @@',
      images = { 'QuickTime.mov' } },
    -- Keys entries deleted (the ItemList renumbered), and track Keys
    -- (Audio/VideoKeys, created once the track's media type is known)
    { label = 'w-qt-keys-del',  args = '-v3 -Keys:Album= -Keys:Comment=C2 @@',
      images = { 'QuickTime.mov' } },
    { label = 'w-qt-keys-av',   args = '-v3 -AudioKeys:AudioGain=0.5 -VideoKeys:LensModel=L -VideoKeys:LensModel-de=LL @@',
      images = { 'QuickTime.mov', 'lex_WriteQuickTime_ExtRef.mp4' } },
    -- QuickTime writes per track (CUR_WRITE_GROUP Track1..n)
    { label = 'w-qt-track',     args = '-v3 "-Track1:TrackModifyDate=2020:01:01 00:00:00" @@',
      images = { 'QuickTime.mov' } },
    -- new 'uuid' atoms, their UUID taken from the tag's Condition: XMP at
    -- the top level of an MP4/M4A file, GSpherical XMP in the video track
    { label = 'w-qt-uuid',      args = '-v3 -XMP:Title=LexiTest -XMP-GSpherical:Spherical=True ' ..
                                       '-XMP-GSpherical:StitchingSoftware=LexiTest @@',
      images = { 'QuickTime.m4a', 'QuickTime.mov', 'lex_DJI_Protobuf.mp4', 'lex_QuickTime_InstX6.mp4' } },
    -- a user-defined 'uuid' atom of a config file (its UUID only in the
    -- Condition string): created, edited and read back
    { label = 'w-qt-uuid-config', args = '-config %REPO%/src/test/config/perl/quicktime_uuid.config ' ..
                                       '-v3 -XMP:Title=LexiTest @@ -execute -v3 -XMP:Title=Again -XMP:Subject=x @@ ' ..
                                       '-execute -a -G1 -s -XMP:all @@',
      images = { 'QuickTime.m4a', 'lex_DJI_Protobuf.mp4' } },
    -- QuickTime files with trailers (known ones identified from the end of
    -- the file, others from their first bytes after the last atom), garbage
    -- or HTML at the end, an Insta360 box, an external data reference,
    -- movie fragments, a sidx box, and boxes that must come last
    { label = 'w-qt-file',      args = '-v -XMP:Subject=x @@',
      images = { 'lex_WriteQuickTime_Trailers.mov', 'lex_WriteQuickTime_Kenwood.mov',
                 'lex_WriteQuickTime_RIFFTrailer.mov', 'lex_WriteQuickTime_UnknownTrailer.mov',
                 'lex_WriteQuickTime_Garbage.mov', 'lex_WriteQuickTime_HTML.mov',
                 'lex_WriteQuickTime_InstBox.mp4', 'lex_WriteQuickTime_ExtRef.mp4',
                 'lex_WriteQuickTime_Fragmented.mp4', 'lex_WriteQuickTime_SIDX.mp4',
                 'lex_WriteQuickTime_VRD.cr3', 'lex_WriteQuickTime_MotionPhoto.heic' } },
    { label = 'w-qt-file-m',    args = '-v -m -XMP:Subject=x @@',
      images = { 'lex_WriteQuickTime_Garbage.mov', 'lex_WriteQuickTime_HTML.mov' } },
    { label = 'w-qt-trail-del', args = '-v -Trailer:all= @@',
      images = { 'lex_WriteQuickTime_Trailers.mov', 'lex_WriteQuickTime_Kenwood.mov' } },
    { label = 'w-qt-trail-one', args = '-v -Insta360:all= -MIE-Doc:Title=new @@',
      images = { 'lex_WriteQuickTime_Trailers.mov' } },
    { label = 'w-qt-trail-mie', args = '-v -MIE:all= @@',
      images = { 'lex_WriteQuickTime_Trailers.mov' } },
    -- an error in a non-QuickTime directory (a bad IFD0 offset in an HEIC
    -- Exif item, in the CMT1 box of a CR3) is demoted to a warning beginning
    -- with "[error]", and the directory is copied as it was; if nothing else
    -- is written the file is not updated ("Nothing written due to metadata
    -- errors", exit status 1); StrictWrite keeps it an error
    { label = 'w-qt-demote',    args = '-v -Artist=x -Copyright=y @@',
      images = { 'lex_WriteQuickTime_BadExifItem.heic', 'lex_WriteQuickTime_BadCMT1.cr3' } },
    { label = 'w-qt-demote-xmp', args = '-v -Artist=x -XMP:Label=q @@',
      images = { 'lex_WriteQuickTime_BadExifItem.heic', 'lex_WriteQuickTime_BadCMT1.cr3' } },
    { label = 'w-qt-strictwrite', args = '-v -api StrictWrite=1 -Artist=x -XMP:Label=q @@',
      images = { 'lex_WriteQuickTime_BadExifItem.heic', 'lex_WriteQuickTime_BadCMT1.cr3' } },
    -- HEIC item properties: only those of the primary item are written, and
    -- none is deleted
    { label = 'w-qt-iprp',      args = '-v3 -QuickTime:Rotation#=3 @@',
      images = { 'lex_WriteQuickTime_Rotation.heic' } },
    { label = 'w-qt-iprp-del',  args = '-v3 -QuickTime:Rotation= @@',
      images = { 'lex_WriteQuickTime_Rotation.heic' } },
    -- WriteLast boxes (after the media data): rewritten, created, deleted
    { label = 'w-qt-last',      args = '-v3 "-MotionPhotoVideo<=%AUX%/Writer.jpg" @@',
      images = { 'lex_WriteQuickTime_MotionPhoto.heic' } },
    { label = 'w-qt-last-del',  args = '-v3 -MotionPhotoVideo= @@',
      images = { 'lex_WriteQuickTime_MotionPhoto.heic' } },
    -- the Vivo 'uuid' box stays at the end of the file (WriteLast), also
    -- behind a newly created XMP 'uuid' box
    { label = 'w-qt-vivo-xmp',  args = '-v3 -XMP:Title=x @@',
      images = { 'lex_Vivo_LivePhoto.mp4' } },
    { label = 'w-qt-vivo-qt',   args = '-v3 -QuickTime:Title=x @@',
      images = { 'lex_Vivo_LivePhoto.mp4' } },
    { label = 'w-qt-vrd',       args = '-v3 "-CanonVRD<=%AUX%/CanonVRD.vrd" @@',
      images = { 'CanonRaw.cr3', 'lex_WriteQuickTime_VRD.cr3' } },
    { label = 'w-qt-vrd-del',   args = '-v3 -CanonVRD:all= @@',
      images = { 'lex_WriteQuickTime_VRD.cr3' } },
    -- CanonDR4 copied as a block (the DR4 data of the source file, wrapped
    -- into a new VRD trailer of a JPEG or replacing the VRD of a VRD file)
    { label = 'w-vrd-dr4',      args = '-v3 -tagsFromFile %AUX%/CanonVRD.dr4 -CanonDR4 @@',
      images = { 'ExifTool.jpg', 'CanonVRD.vrd' } },
    -- new XMP item in a HEIC, deflated by the Compress option
    { label = 'w-qt-compress',  args = '-v3 -api Compress=1 -XMP:Subject=x @@',
      images = { 'QuickTime.heic' } },
    -- WriteLast boxes in WriteLast order ('sefd' after 'mpvd'), the
    -- Insta360 X6 'inst' box ending at the trailer end, the Xiaomi EXIF item
    -- rewritten through WriteJPEG (and recreated in the usual format when
    -- EXIF is deleted)
    { label = 'w-qt-lastorder', args = '-v3 -XMP:Subject=x @@',
      images = { 'lex_WriteQuickTime_SefdOrder.heic' } },
    { label = 'w-qt-x6',        args = '-v3 -XMP:Subject=x @@',
      images = { 'lex_QuickTime_InstX6.mp4' } },
    { label = 'w-qt-xiaomi',    args = '-v3 -Artist=LexiTest @@',
      images = { 'lex_QuickTime_StereoXiaomi.heic' } },
    { label = 'w-qt-xiaomi-del', args = '-v3 -EXIF:all= -Artist=LexiTest @@',
      images = { 'lex_QuickTime_StereoXiaomi.heic' } },
    -- a Xiaomi EXIF item with an APP segment after the EOI, written twice:
    -- the item grows by the new tag only
    { label = 'w-qt-xiaomi-eoi', args = '-v3 -Artist=LexiTest @@ -execute -v3 -Artist=LexiTest2 @@ ' ..
                                       '-execute -a -G1 -EXIF:all @@',
      images = { 'lex_QuickTime_XiaomiEOI.heic' } },
    -- Keys tags of the com.* namespaces: changed, created and deleted, the
    -- tag IDs written in full; a file ending like a trailer of length 0
    { label = 'w-qt-androidkeys', args = '-v2 -Keys:AndroidTimeZone=+05:30 -Keys:LogVideoInfo=LexiLog ' ..
                                        '-Keys:XiaomiExifInfo=LexiInfo -Keys:Artist=LexiTest @@ ' ..
                                        '-execute -a -G1:7 -Keys:all @@ -execute -b -Keys:all @@',
      images = { 'lex_QuickTime_AndroidKeys.mp4', 'QuickTime.mov' } },
    { label = 'w-qt-androidkeys-del', args = '-v2 -Keys:AndroidTimeZone= -Keys:LogVideoInfo= ' ..
                                            '-Keys:XiaomiExifInfo= @@ -execute -a -G1:7 -Keys:all @@',
      images = { 'lex_QuickTime_AndroidKeys.mp4' } },
    { label = 'w-qt-zerotrailer', args = '-v3 -Keys:Title=LexiTest @@',
      images = { 'lex_QuickTime_ZeroTrailer.mp4' } },
    -- QuickTimeUndLang: 'und' (0x55c4) written instead of 0 for the default
    -- language of ItemList, UserData and Keys values; a language code in a
    -- UserData value with extra bytes before it (IText > 6)
    { label = 'w-qt-undlang',   args = '-v3 -api QuickTimeUndLang=1 -ItemList:Title=X -UserData:Title=Y ' ..
                                       '-Keys:Title=Z "-UserData:Rating=Entity=ABCD Criteria=EFGH x" @@',
      images = { 'QuickTime.mov', 'QuickTime.m4a' } },
    { label = 'w-qt-lang-itext', args = '-v3 "-UserData:Rating-ger=Entity=ABCD Criteria=EFGH x" ' ..
                                        '"-UserData:Classification-fra=Entity=ABCD Index=3 y" @@',
      images = { 'QuickTime.mov' } },
    -- mif3 'mini' box: EXIF written and XMP deleted (Mini.t test 3), EXIF
    -- and XMP compressed (test 4) or uncompressed, ICC added, a large XMP
    -- block (large_metadata_flag), everything deleted
    { label = 'w-mini',         args = '-v3 -EXIF:Artist=LexiTest -XMP:all= @@', images = MINI_IMAGES },
    { label = 'w-mini-compress', args = '-v3 -api Compress=1 -api Compact=all -ForceWrite=xmp @@',
      images = MINI_IMAGES },
    { label = 'w-mini-uncompress', args = '-v3 -api Compress=0 -XMP:Subject=x @@', images = MINI_IMAGES },
    { label = 'w-mini-icc',     args = '-v3 "-ICC_Profile<=%AUX%/ICC_Profile.icc" @@',
      images = { 'Mini.avif', 'lex_Mini_Compressed.avif' } },
    { label = 'w-mini-large',   args = '-v3 "-XMP<=%AUX%/XMP.xmp" @@',
      images = { 'Mini.avif', 'lex_Mini_Compressed.avif' } },
    { label = 'w-mini-del',     args = '-v3 -all= @@', images = MINI_IMAGES },
    -- the Orientation of the 'mini' header, by group and (with -n) together
    -- with the EXIF one
    { label = 'w-mini-orient',  args = '-v3 "-Mini:Orientation=Rotate 90 CW" @@',
      images = { 'Mini.avif', 'lex_Mini_Compressed.avif' } },
    { label = 'w-mini-orient-n', args = '-v3 -n -Orientation=6 @@',
      images = { 'Mini.avif', 'lex_Mini_Compressed.avif' } },
    -- QuickTimePad: padded XMP rewritten in place
    { label = 'w-qt-pad',       args = '-v3 -api QuickTimePad=1 -XMP:Subject=x @@',
      images = { 'CanonRaw.cr3', 'lex_WriteQuickTime_VRD.cr3' } },
    -- Sony RAW: the ExifIFD written before the SubIFDs
    { label = 'w-arw-order',    args = '-m -v3 -Artist=LexiTest @@', images = { 'lex_WriteExif_SonyARW.arw' } },
    -- TIFF-based files rewritten by DoProcessTIFF: the 'ExifMeta' header
    -- signature of an EXIF file, an EXIF file larger than its block read,
    -- TIFF variants told apart by the header identifier, a BigTIFF named
    -- .tif, trailers after the TIFF data (blank, unknown after 64 kB of
    -- zeros, after a pad byte, AFCP, A100 raw data), a DOS EPS preview and
    -- an empty APP1 EXIF segment
    { label = 'w-tiff-file',    args = '-v -Artist=x @@',
      images = { 'lex_ExifTool_ExifMeta.exif', 'lex_ExifTool_LargeExif.exif',
                 'lex_ExifTool_ORF.tif', 'lex_ExifTool_DCP.tif', 'lex_ExifTool_HDP2.tif',
                 'lex_ExifTool_PanasonicRaw.raw', 'lex_ExifTool_BigTIFF.tif',
                 'lex_ExifTool_BlankTrailer.tif', 'lex_ExifTool_LongTrailer.tif',
                 'lex_ExifTool_PadTrailer.tif', 'lex_ExifTool_AFCPTrailer.tif',
                 'lex_Sony_A100.arw', 'lex_PostScript_DOSTIFF.eps',
                 'lex_ExifTool_EmptyExif.jpg' } },
    { label = 'w-tiff-trail-del', args = '-v -Trailer:all= @@',
      images = { 'lex_ExifTool_LongTrailer.tif', 'lex_ExifTool_AFCPTrailer.tif' } },
    -- an EXIF file created from scratch, a new EXIF block in the requested
    -- byte order, a new GPS directory in a CR3 (byte order of its EXIF)
    { label = 'w-exif-new',     args = '-o out/new.exif @@',
      images = { 'Canon.jpg' } },
    { label = 'w-exif-order',   args = '-api ByteOrder=II -Artist=x @@',
      images = { 'PNG.png' } },
    { label = 'w-cr3-gps',      args = '-v -GPSLatitude=12.5 -GPSLatitudeRef=N @@',
      images = { 'lex_ExifTool_NoGPS.cr3' } },
    -- DNG version check after writing (a minor error unless -m)
    { label = 'w-dng-version',  args = '"-DNGVersion=1 8 0 0" @@',
      images = { 'DNG.dng' } },
    { label = 'w-dng-version-m', args = '-m "-DNGVersion=1 8 0 0" @@',
      images = { 'DNG.dng' } },
    -- CompositeImageExposureTimes: packed EXIF values and the XMP structure
    { label = 'w-compexp',      args = '"-CompositeImageExposureTimes=1/8 0.5 0.25 1/30 1/60 1/1000 0.001 3 4 0.01 0.02 1.5" '
          .. '"-XMP-exifEX:CompositeImageExposureTimes={TotalExposurePeriod=0.5,NumberOfSequences=2,Values=[0.1,0.2]}" @@',
      images = { 'Canon.jpg' } },
    -- the EXIF thumbnail (IFD1) added where there is none (EXIF without
    -- IFD1, JFIF without EXIF, bare JPEG) or replaced, and deleted (the JFXX
    -- and CIFF thumbnails of ExifTool.jpg stay); one too large for an APP1
    -- segment: multi-segment EXIF, refused with NoMultiExif and by the CIFF
    -- APP0 of ExifTool.jpg; no JPEG: a minor error unless -m
    { label = 'w-thumb-add',    args = '-v3 "-ThumbnailImage<=%AUX%/Writer.jpg" @@',
      images = { 'Canon.jpg', 'IPTC.jpg', 'Writer.jpg', 'Nikon.jpg' } },
    { label = 'w-thumb-del',    args = '-v3 -ThumbnailImage= @@',
      images = { 'Nikon.jpg', 'ExifTool.jpg', 'Apple.jpg' } },
    { label = 'w-thumb-multiseg', args = '-v3 "-ThumbnailImage<=%REPO%/src/test/images/lex_WriteExif_LargeThumb.jpg" @@',
      images = { 'Canon.jpg', 'IPTC.jpg', 'ExifTool.jpg' } },
    { label = 'w-thumb-nomulti', args = '-api NoMultiExif=1 ' ..
                                        '"-ThumbnailImage<=%REPO%/src/test/images/lex_WriteExif_LargeThumb.jpg" @@',
      images = { 'Canon.jpg' } },
    { label = 'w-thumb-invalid', args = '"-ThumbnailImage<=%AUX%/XMP.xmp" @@', images = { 'Canon.jpg' } },
    { label = 'w-thumb-invalid-m', args = '-m "-ThumbnailImage<=%AUX%/XMP.xmp" @@', images = { 'Canon.jpg' } },
    -- an OtherImage of a JPEG that cannot be read: a minor error unless -m
    { label = 'w-otherimage',   args = '-v3 -Artist=x @@', images = { 'lex_WriteExif_BadOtherImage.jpg' } },
    { label = 'w-otherimage-m', args = '-m -v3 -Artist=x @@', images = { 'lex_WriteExif_BadOtherImage.jpg' } },
    -- FujiFilm SmoothSkinEffect and AreaOptimalDRange maker note tags
    { label = 'w-fuji-arearange', args = '-v2 -SmoothSkinEffect=Strong -AreaOptimalDRange=Off ' ..
                                         '-AreaOptimalDRangeNight=Off @@',
      images = { 'lex_FujiFilm_AreaDRange.jpg' } },
    -- Z6III menu, recording and custom settings in the encrypted ShotInfo
    { label = 'w-nikon-z6iii', args = '-v2 -Temperature2Start="25 C" -ImageSize=Small -WhiteBalanceSetting=Cloudy ' ..
                                      '-FocusShiftNumberShots=300 -PixelShiftDelay="10 s" -MovieISOAutoMax#=1600 ' ..
                                      '-ZebraPatternToneRange=Midtones -CHModeShootingSpeed="7 fps" ' ..
                                      '-EVFWarmDisplayBrightness=1 -ExposureDelayTime#=2000 -Language=French @@',
      images = { 'lex_Nikon_Z6IIIRecording.jpg', 'lex_Nikon_Z6IIIMenu.jpg' } },
    -- the small Nikon blocks beside ShotInfo: tags whose Condition holds in one
    -- of the two files only, the error history with a shifted date, and
    -- OpticalCenterShift, which is not writable
    { label = 'w-nikon-info', args = '-v2 -MeteringMode=Spot -LensColorCorrectionFactors="1.5 0.75" ' ..
                                     '-ErrorCode2="Lens Error (0x09)" -ErrorBatteryVoltage2="7.5 V" ' ..
                                     '-ErrorTime1+=1:30 -ErrorTime4="2026:01:02 03:04:05" ' ..
                                     '-RadialDistortionCoefficient4=-0.5 -OpticalCenterShiftX=3 ' ..
                                     '-DiffractionCompensation=Off -SkinSoftening=Low -HEStripByteCount=4711 ' ..
                                     '-PortraitImpressionHue=+2.5 -PortraitImpressionBrightness=-3 ' ..
                                     '-SubjectDetectionUsed=Animals -NativeISOMin=400 ' ..
                                     '-AF-CPrioritySelection=Focus @@',
      images = { 'lex_Nikon_Info1.jpg', 'lex_Nikon_Info2.jpg' } },
    { label = 'w-nikon-info-cond', args = '-v2 -PictureControlAdjust="Default Settings" ' ..
                                          '-PictureControlQuickAdjust=-3 -BurstStartSlotNumber=1 ' ..
                                          '-BurstInfoValid=No -FlashGroupACompensation=+1.0 ' ..
                                          '-FlashGroupBCompensation=+1.0 -FlashGroupCCompensation=-0.3 ' ..
                                          '-MultiExposureMode="Image Overlay" -AFImageWidth=3000 ' ..
                                          '-FocusDistanceRangeWidth=7 @@',
      images = { 'lex_Nikon_Info1.jpg', 'lex_Nikon_Info2.jpg' } },
    -- a value that does not fit its byte (a known deviation)
    { label = 'w-nikon-hue-range', args = '-PortraitImpressionHue=99 @@', images = { 'lex_Nikon_Info1.jpg' } },
    -- a value with RawConvInv is rounded only when it is written
    { label = 'w-rawconvinv-round', args = '-v2 -Canon:MaxFocalLength=70.3 -Canon:MinFocalLength=20.7 @@',
      images = { 'Canon.jpg' } },
    -- write-only tags are not set through wildcards ("write-only and
    -- unsafe"), nor copied from a file without naming them as destination
    { label = 'w-writeonly-wild', args = '-v2 "-Geosyn?=1" "-Force*=EXIF" "-Sym*=out/x.jpg" -Artist=x @@',
      images = { 'Canon.jpg' } },
    { label = 'w-writeonly-copy', args = '-v2 -tagsFromFile import.json @@ -execute -v2 -tagsFromFile import.json ' ..
                                       '-Geosync -SymLink -HardLink @@ -execute -v2 -tagsFromFile import.json "-Geosync<Geosync" @@',
      copy = { 'src/test/images/lex_Import_Dangerous/import.json' }, images = { 'Canon.jpg' } },
    -- CSV and JSON import: SourceFile, FileName, Directory, SymLink and
    -- HardLink of the database are not written, neither with all columns nor
    -- with the tags named
    { label = 'w-csv-dangerous', args = '-v2 -csv=import.csv @@',
      copy = { 'src/test/images/lex_Import_Dangerous/import.csv' }, images = { 'Canon.jpg' } },
    { label = 'w-csv-dangerous-tags', args = '-v2 -csv=import.csv -Artist -FileName -SymLink -HardLink @@',
      copy = { 'src/test/images/lex_Import_Dangerous/import.csv' }, images = { 'Canon.jpg' } },
    { label = 'w-json-dangerous', args = '-v2 -json=import.json @@',
      copy = { 'src/test/images/lex_Import_Dangerous/import.json' }, images = { 'Canon.jpg' } },
    { label = 'w-json-dangerous-tags', args = '-v2 -json=import.json -all @@',
      copy = { 'src/test/images/lex_Import_Dangerous/import.json' }, images = { 'Canon.jpg' } },
    -- the maker-note PreviewImage: not created where there is none, replaced
    -- in the EXIF segment, and one too large for it moved into a trailer
    { label = 'w-preview-new',  args = '-v3 "-PreviewImage<=%AUX%/Writer.jpg" @@',
      images = { 'Canon.jpg', 'Writer.jpg' } },
    { label = 'w-preview-repl', args = '-v3 "-PreviewImage<=%AUX%/Writer.jpg" @@',
      images = { 'Casio2.jpg', 'Minolta.jpg', 'NikonD2Hs.jpg', 'OlympusE1.jpg', 'Pentax.jpg' } },
    { label = 'w-preview-large', args = '-v3 "-PreviewImage<=%REPO%/src/test/images/lex_WriteExif_LargeThumb.jpg" @@',
      images = { 'Casio2.jpg', 'Minolta.jpg', 'NikonD2Hs.jpg', 'OlympusE1.jpg', 'Pentax.jpg' } },
    -- PreviewImage and JpgFromRaw in the SubIFDs of a DNG, whose offset tags
    -- depend on the Compression and SubfileType of their directory: deleted,
    -- replaced, and PreviewImage copied from a file that has none for it
    { label = 'w-dng-preview-del', args = '-v2 -PreviewImage= @@',
      images = { 'DNG.dng' } },
    { label = 'w-dng-preview-repl', args = '-v2 "-PreviewImage<=%AUX%/Writer.jpg" @@',
      images = { 'DNG.dng' } },
    { label = 'w-dng-preview-copy', args = '-v2 -tagsFromFile %AUX%/ExifTool.jpg -PreviewImage @@',
      images = { 'DNG.dng' } },
    { label = 'w-dng-jpgfromraw-del', args = '-v2 -JpgFromRaw= @@',
      images = { 'DNG.dng' } },
    { label = 'w-dng-jpgfromraw-repl', args = '-v2 "-JpgFromRaw<=%AUX%/Writer.jpg" @@',
      images = { 'DNG.dng' } },
    -- a serial number that is not hexadecimal is rejected (hex() warns)
    { label = 'w-canon-serial-nohex', args = '-v2 "-Canon:SerialNumber=#00000001" @@',
      images = { 'Canon.jpg' } },
    -- a new file name that differs from an existing file in case only
    -- (IsSameFile: a temporary file tells a case-insensitive filesystem)
    { label = 'w-samefile',     args = '-o SRC.JPG %SRC% -execute -FileName=SRC.JPG %SRC%',
      images = { 'Canon.jpg' } },
    -- an output file name that is a dangling symbolic link exists: nothing
    -- is written through it (the link stays, its target does not appear)
    { label = 'w-o-symlink',    args = '-o out/link.jpg -Artist=x @@',
      copy = { { link = 'victim.jpg', as = 'out/link.jpg' } },
      images = { 'Canon.jpg' } },
    -- new EXIF and XMP items in an AVIF: their IDs skip the ID of the
    -- 'altr' entity group (QuickTime.t test 23); an invalid 'grpl' entry
    -- stops the write; iloc version 1 with a zero length size
    { label = 'w-qt-grpl',      args = '-v3 -EXIF:Artist=Example -XMP-dc:Title=Example @@',
      images = { 'QuickTime.avif', 'lex_QuickTime_BadGrpl.avif', 'lex_QuickTime_IlocV1.avif' } },
    -- 3FR (TIFF-based) is writable again
    { label = 'w-3fr',          args = '-Artist=x @@ -execute -G1 -FileType -Artist @@',
      images = { 'lex_Hasselblad_Write.3fr' } },
    -- Hasselblad maker notes: an IFD tag, a PrintConvInv, BinaryData tags
    -- in two subdirectories, and WhiteBalance (ValueConv without inverse)
    { label = 'w-hasselblad',   args = '-v3 -Hasselblad:DriveMode=Continuous -Hasselblad:FocusMode=AF-C ' ..
      '"-Hasselblad:AFBox=Count=2 Center=1,2 Size=3,4 Unknown=5,6" -Hasselblad:WhiteBalance=Daylight @@ ' ..
      '-execute -a -u -G1 -Hasselblad:all @@',
      images = { 'Hasselblad.jpg' } },
    -- C2PA JUMBF in a TIFF (tag 0xcd41) is kept when another tag is written,
    -- and goes with -JUMBF:all=
    { label = 'w-tiff-c2pa',    args = '-v3 -Artist=x @@ -execute -a -G1 -Artist -JUMBF:all -JSON:all @@',
      images = { 'lex_Exif_C2PA.tif' } },
    { label = 'w-tiff-c2pa-del', args = '-v3 -JUMBF:all= @@ -execute -a -G1 -JUMBF:all -JSON:all @@',
      images = { 'lex_Exif_C2PA.tif' } },
}

-- The TimeZone option on the write side: QuickTime dates written as local
-- times (QuickTimeUTC) before 1970 and after 2038, OffsetTime and an XMP
-- date taken from the local FileModifyDate, a FileModifyDate written as a
-- local time (its mtime in stat.txt), shifted dates, and a geotag time
-- without a zone; each read back in the same zone.
for _, z in ipairs(Cases.TIME_ZONES) do
    local api = "-api 'TimeZone=" .. z[2] .. "' "
    local list = Cases.WRITE
    list[#list + 1] = { label = 'w-tz-qt-' .. z[1],
                        args = '-api QuickTimeUTC ' .. api .. "'-QuickTime:CreateDate=1960:07:01 12:00:00' " ..
                               "'-QuickTime:ModifyDate=2050:01:15 12:00:00' @@ -execute -api QuickTimeUTC " ..
                               api .. '-G1 -QuickTime:CreateDate -QuickTime:ModifyDate @@',
                        images = { 'QuickTime.mov' } }
    list[#list + 1] = { label = 'w-tz-offset-' .. z[1],
                        args = api .. "'-OffsetTimeOriginal<FileModifyDate' '-XMP-xmp:CreateDate<FileModifyDate' " ..
                               "'-FileModifyDate=2050:07:01 12:00:00' @@ -execute " .. api ..
                               '-G1 -OffsetTimeOriginal -XMP-xmp:CreateDate -FileModifyDate @@',
                        images = { 'ExifTool.jpg' } }
    list[#list + 1] = { label = 'w-tz-shift-' .. z[1],
                        args = api .. "-globalTimeShift '-70:0:0 0:0:0' '-XMP-xmp:ModifyDate<FileModifyDate' " ..
                               "'-XMP-xmp:MetadataDate<DateTimeOriginal' @@ -execute " .. api ..
                               '-G1 -XMP-xmp:ModifyDate -XMP-xmp:MetadataDate @@',
                        images = { 'ExifTool.jpg' } }
    list[#list + 1] = { label = 'w-tz-geotag-' .. z[1],
                        args = api .. "-geotag %AUX%/Geotag.gpx '-Geotime=2003:05:24 17:09:21' @@ -execute " ..
                               '-G1 -n -GPSLatitude -GPSLongitude -GPSDateTime @@',
                        images = { 'ExifTool.jpg' } }
end

--------------------------------------------------------------------------------
-- Whole-directory invocations, and calls that need no file at all. These run
-- ONCE over the whole image selection rather than per image, because their
-- subject is the directory: renames, changed mtimes, backup files, extra output
-- files.
-- Placeholders: %IN% work/in, %OUT% the empty work/out, %SRC% the
-- shared -tagsFromFile source, %AUX% the pristine image dir (read-only helper
-- inputs like geotag logs), %REPO% the checkout root (config files). Note that
-- exiftool's own %-formats (%Y, %%f, %%e) live in the same string --
-- placeholder substitution is literal, so they pass through untouched.
--------------------------------------------------------------------------------
local function jbrdCases(...)
    local files = {}
    for i, name in ipairs({ ... }) do files[i] = 'src/test/images/lex_JXL_JbrdCases/' .. name .. '.jxl' end
    return files
end

Cases.DIR = {
    -- a Brotli-compressed JUMBF box in a JXL (a directory of its own, so that
    -- no write variant meets it: writing it makes Perl print an interpreter
    -- warning, "Use of uninitialized value in delete"); `copy` places it in
    -- work/ with pinned times, as the image selection is (a file read from the
    -- checkout itself shows its real, changing FileAccessDate)
    { label = 'd-jxl-brotli-jumbf', args = '-v3 -a -u -G1 BrotliJUMBF.jxl',
      copy = { 'src/test/images/lex_Jpeg2000_BrotliJUMBF/BrotliJUMBF.jxl' } },
    -- JXL files with JPEG reconstruction data (a directory of their own, since
    -- exiftool loses metadata in most write variants): an EXIF box with a wrong
    -- offset, an empty one, two XMP boxes, an XMP box too large for a JPEG
    -- segment, an Adobe segment, EXIF and XMP behind the main image; read,
    -- edited, and edited without the jbrd box
    { label = 'd-jxl-jbrd',     args = '-v3 -a -u -G1 Adobe.jxl BadExif.jxl LargeXMP.jxl Late.jxl TwoXMP.jxl',
      copy = jbrdCases('Adobe', 'BadExif', 'LargeXMP', 'Late', 'TwoXMP') },
    -- the hash is exiftool's in all of them, with or without metadata
    { label = 'd-jxl-jbrd-hash', args = '-ImageDataHash Adobe.jxl BadExif.jxl EmptyExif.jxl LargeXMP.jxl Late.jxl TwoXMP.jxl',
      copy = jbrdCases('Adobe', 'BadExif', 'EmptyExif', 'LargeXMP', 'Late', 'TwoXMP') },
    { label = 'd-jxl-jbrd-late-w', args = '-o %OUT%/ -Artist=LexiTest -Comment=x -XMP:all= Late.jxl',
      copy = jbrdCases('Late') },
    { label = 'd-jxl-jbrd-late-del', args = '-o %OUT%/ -JPEGReconstructionData= -XMP:Title=LexiTest Late.jxl',
      copy = jbrdCases('Late') },
    { label = 'd-jxl-jbrd-late-all', args = '-o %OUT%/ -all= Late.jxl', copy = jbrdCases('Late') },
    { label = 'd-jxl-jbrd-empty', args = '-a -u -G1 EmptyExif.jxl', copy = jbrdCases('EmptyExif') },
    { label = 'd-jxl-jbrd-empty-w', args = '-o %OUT%/ -XMP:Title=LexiTest -XMPToolkit=LexiTest EmptyExif.jxl',
      copy = jbrdCases('EmptyExif') },
    { label = 'd-jxl-jbrd-loss-w', args = '-o %OUT%/ -Artist=LexiTest BadExif.jxl LargeXMP.jxl TwoXMP.jxl',
      copy = jbrdCases('BadExif', 'LargeXMP', 'TwoXMP') },
    { label = 'd-jxl-jbrd-large-del', args = '-o %OUT%/ -JPEGReconstructionData= -Artist=LexiTest LargeXMP.jxl ' ..
      '-execute -a -G1 -XMP:all -EXIF:all %OUT%/LargeXMP.jxl', copy = jbrdCases('LargeXMP') },
    { label = 'd-jxl-jbrd-adobe-w', args = '-o %OUT%/ -Artist=LexiTest -Comment= Adobe.jxl', copy = jbrdCases('Adobe') },
    { label = 'd-jxl-jbrd-adobe-del', args = '-o %OUT%/ -all= Adobe.jxl', copy = jbrdCases('Adobe') },
    -- the file after one whose jbrd box is deleted stays as it is
    { label = 'd-jxl-jbrd-next', args = '-JPEGReconstructionData= lex_JXL_JbrdExtended.jxl XMP.jpg',
      copy = { 'src/test/images/lex_JXL_JbrdExtended.jxl', 'vendor/exiftool/t/images/XMP.jpg' } },
    -- Canon VignettingCorr: SetupVignettingCorr changes the shared tag table
    -- for each file, and what it sets stays for the next one (a Format, a
    -- RawConv that drops the value, the Hooks that move the offsets): one
    -- call over the 4th layout, the wrapped layout, the 4th layout again and
    -- a packet of no known layout, read and written
    { label = 'd-canon-vignetting', args = '-v3 -a -u -G1 lex_Canon_VignettingCorrR6EF.jpg ' ..
      'lex_Canon_VignettingCorrWrapped.jpg lex_Canon_VignettingCorrR6EF.jpg CanonRaw.cr3',
      copy = { 'src/test/images/lex_Canon_VignettingCorrR6EF.jpg',
               'src/test/images/lex_Canon_VignettingCorrWrapped.jpg',
               'vendor/exiftool/t/images/CanonRaw.cr3' } },
    { label = 'd-canon-vignetting-w', args = '-o %OUT%/ -v3 "-DistortionCorrParams2=16384 1 2 3 4 5 6 7 8 9" ' ..
      '"-VignettingCorrParams=8191 1 2 3 4 5 6 7 8 9 10 11 12" lex_Canon_VignettingCorrWrapped.jpg ' ..
      'lex_Canon_VignettingCorrR6EF.jpg -execute -a -u -G1 -Canon:all %OUT%',
      copy = { 'src/test/images/lex_Canon_VignettingCorrR6EF.jpg',
               'src/test/images/lex_Canon_VignettingCorrWrapped.jpg' } },
    -- Leica5 AFConfiguration (a BinaryData subdirectory of an int8u[4]
    -- entry) and the other new Leica5 tags written, the whole entry written
    -- as well (refused: "Data too long"), read back
    { label = 'd-leica-afconfig-w', args = '-o %OUT%/a.jpg -AFMode=Tracking -FocusMode=MF ' ..
      '-AFDetection=Car -AFModeSelector=Spot "-AFPointPosition=0.5 0.125" lex_Leica_AFConfiguration.jpg ' ..
      '-execute -o %OUT%/b.jpg "-AFConfiguration=1 0 2 2" lex_Leica_AFConfiguration.jpg ' ..
      '-execute -a -u -G1 -Leica:all %OUT%',
      copy = { 'src/test/images/lex_Leica_AFConfiguration.jpg' } },
    -- Rename into a target dir via a date format (the classic archiving call).
    { label = 'd-rename',       args = '"-FileName<CreateDate" -o %OUT% -d "%Y-%m-%d-%H.%Cases.%S-<NAME>-%%f.%%e" %IN%' },
    -- Same, with a weekday name (%a) -- locale-dependent, hence the pinned LC_ALL.
    { label = 'd-rename-wday',  args = '"-FileName<CreateDate" -o %OUT% -d "%Y-%m-%d-%a-%H%M%S-name.%%e" %IN%' },
    -- Copy a tag onto the filesystem timestamp: the result is stat(), not bytes.
    { label = 'd-tag2mtime',    args = "'-CreateDate>FileModifyDate' %IN%" },
    -- Time shift on the AllDates shortcut, in place (no _original backups).
    { label = 'd-shift',        args = '-overwrite_original "-AllDates-=0:0:0 1:0:0" %IN%' },
    -- Same shift without -overwrite_original: _original backups MUST appear.
    { label = 'd-shift-backup', args = '"-AllDates+=0:0:0 0:30:0" %IN%' },
    -- -P preserves FileModifyDate across a write.
    { label = 'd-preserve',     args = '-P -overwrite_original -Artist=LexiTest %IN%' },
    -- ... also for a Latin-1 argument naming a UTF-8 file name (-charset
    -- filename=Latin): SetFileTime sets the times through the handle of the
    -- file Open opened under the encoded name (utime on a filehandle)
    { label = 'd-preserve-latin', args = '-charset filename=Latin -P -Artist=LexiTest caf\xe9.jpg',
      copy = { { from = 'vendor/exiftool/t/images/ExifTool.jpg', as = 'caf\xc3\xa9.jpg' } } },
    -- Output into directories that do not exist yet (CreateDirectory, one
    -- level after the other), by -o and by the FileName/Directory tags.
    { label = 'd-o-newdirs',    args = '-o %OUT%/a/b/c/ -Artist=LexiTest %IN%/ExifTool.jpg %IN%/Canon.jpg' },
    -- -o- creates the output file only if something changed (Canon.jpg has
    -- no Comment: "unchanged", no file; ExifTool.jpg loses its Comment:
    -- created); plain -o copies the unchanged file. -out- for one file.
    { label = 'd-o-nocopy',     args = '-o- %OUT%/ -Comment= %IN%/Canon.jpg %IN%/ExifTool.jpg' },
    { label = 'd-o-copy',       args = '-o %OUT%/ -Comment= %IN%/Canon.jpg %IN%/ExifTool.jpg' },
    { label = 'd-out-nocopy',   args = '-out- %OUT%/x.jpg -Comment= %IN%/Canon.jpg' },
    { label = 'd-filename-newdirs', args = '"-FileName=%OUT%/n1/n2/%%f_new.%%e" -P %IN%/ExifTool.jpg' },
    { label = 'd-directory-newdirs', args = '-Directory=%OUT%/d1/d2 %IN%/Canon.jpg' },
    { label = 'd-recurse',      args = '-r -S -FileName -FileSize %IN%' },
    -- a directory reached again through a symbolic link is skipped with a
    -- warning: a link to its own directory, and the second of two links to
    -- one directory outside (without the links on Windows, see
    -- Driver:prepare)
    { label = 'd-recurse-cycle', args = '-r -S -FileName -FileSize %OUT%',
      copy = { { from = 'vendor/exiftool/t/images/ExifTool.jpg', as = 'out/a.jpg' }, { link = '.', as = 'out/loop' } },
      images = { 'Canon.jpg' } },
    { label = 'd-recurse-sibling', args = '-r -S -FileName -FileSize %OUT%',
      copy = { { from = 'vendor/exiftool/t/images/ExifTool.jpg', as = 'out/a.jpg' },
               { link = '../in', as = 'out/link1' }, { link = '../in', as = 'out/link2' } },
      images = { 'Canon.jpg' } },
    { label = 'd-ext',          args = '-ext jpg -S -FileType %IN%' },
    { label = 'd-if',           args = [[-if '$FileType eq "JPEG"' -S -FileName %IN%]] },
    -- Every Perl expression the documentation shows (exiftool POD: -if,
    -- "Advanced formatting feature" with its helper functions; ExifTool.pod
    -- SetNewValuesFromFile; the shipped fmt_files), run by perl.eval in the
    -- port: they must give exactly upstream's result.
    { label = 'd-expr-if-eq',   args = [[-S -FileName -if '$make eq "Canon"' %IN%]] },
    { label = 'd-expr-if-ge',   args = [[-S -FileName -if '$CreateDate ge "2006:04:02"' %IN%]] },
    { label = 'd-expr-if-not',  args = [[-S -FileName -if 'not $exif:iso' %IN%]] },
    { label = 'd-expr-if-re',   args = [[-S -FileName -if '$keywords =~ /harvey/i' %IN%]] },
    { label = 'd-expr-if-nre',  args = [[-S -FileName -if '$fileattributes !~ /Hidden/' %IN%]] },
    { label = 'd-expr-trs',     args = [[-p '${make;tr/ /_/;s/__+/_/g}' %IN%]] },
    { label = 'd-expr-list',    args = [[-p '${subject@;$_=undef if /xxx/}' %IN%]] },
    { label = 'd-expr-empty',   args = [[-p '${model;}' %IN%]] },
    { label = 'd-expr-datefmt', args = [[-d %Y -p '${createdate#;DateFmt("%Y-%m-%d_%H%M%S")}' %IN%]] },
    { label = 'd-expr-shift',   args = [[-p '${createdate;ShiftTime("-1:0:0 0")}' %IN%]] },
    { label = 'd-expr-nodups',  args = [[-sep '##' -p '${keywords;NoDups}' %IN%]] },
    { label = 'd-expr-nodups1', args = [[-sep '##' -p '${keywords;NoDups(1)}' %IN%]] },
    { label = 'd-expr-settags', args = [[-p '${previewimage;SetTags}' -b %IN%/ExifTool.jpg]] },
    { label = 'd-expr-settag2', args = [[-p '${previewimage;SetTags("comment=test","title<filename")}' -b %IN%/ExifTool.jpg]] },
    { label = 'd-expr-subst',   args = [[-p '${FileName;s/\.[^.]*$//}' %IN%]] },
    { label = 'd-expr-trparen', args = [[-p '${model; tr(/\\\\?*:|"><)(_) }.jpg' %IN%]] },
    { label = 'd-expr-gpx',     args = [[-p %REPO%/vendor/exiftool/fmt_files/gpx.fmt %IN%]] },
    { label = 'd-expr-kmltrk',  args = [[-ee -p %REPO%/vendor/exiftool/fmt_files/kml_track.fmt %IN%]] },
    -- (beyond the documentation: constructs users write, run by perl.eval)
    { label = 'd-expr-my',      args = [[-p '${keywords;my @a = split /, /, $_; $_ = "$a[0]/" . scalar(@a)}' %IN%]] },
    { label = 'd-expr-sprintf', args = [[-p '${make;$_ = lc($_) . sprintf("_%03d", length)}' %IN%]] },
    { label = 'd-expr-block',   args = [[-p '${createdate;my ($y,$m) = /^(\d+):(\d+)/; if ($y > 2003) { $_ = "new $m" } else { $_ = "old $1" }}' %IN%]] },
    { label = 'd-expr-foreach', args = [[-p '${keywords;my $n = 0; for my $k (split /, /) { $n++ unless $k =~ /^\d/ } $_ = "$n words"}' ]] ..
                                       [[-p '${filename;my $s = ""; foreach (split //) { last if $_ eq "."; next if /\d/; $s .= $_ } $_ = $s}' %IN%]] },
    { label = 'd-expr-cfor',    args = [[-p '${createdate;my @t = /(\d+)/g; my $s = 0; for (my $i = 0; $i < @t; $i += 2) { $s += $t[$i] } $_ = $s}' ]] ..
                                       [[-p '${createdate;my @t = /(\d+)/g; my $s = 0; $s += shift @t while @t; $_ = $s}' %IN%]] },
    { label = 'd-expr-hash',    args = [[-p '${make;my %abbr = (Canon => "C", NIKON => "N", FUJIFILM => "F"); ]] ..
                                       [[$_ = exists $abbr{$_} ? $abbr{$_} : "?"} ${keywords;my %seen; ]] ..
                                       [[$_ = join "+", grep { !$seen{lc $_}++ } split /, /}' %IN%]] },
    { label = 'd-expr-refs',    args = [[-p '${keywords;my $r = [split /, /]; $_ = scalar(@$r) . ":" . ($$r[-1] // "") . ":$r->[0]"} ]] ..
                                       [[${make;my $h = { name => $_, len => length }; $_ = "$h->{name}/$$h{len}/" . ref $h}' %IN%]] },
    { label = 'd-expr-return',  args = [[-S -FileName -if 'return 0 unless defined $Make; my @w = split / /, $Make; return @w == 1' %IN%]] },
    { label = 'd-expr-self',    args = [[-p '${filename;$_ = ref $self} ${make;$_ = $self->GetValue("Model") . "|" . ]] ..
                                       [[join(",", sort { $a <=> $b } (3, 1, 2))}' %IN%]] },
    -- (-if fails on a Perl warning: an undef tag value, a string that is no
    --  number; with -v the warning is shown)
    { label = 'd-expr-if-raw',  args = [[-S -FileName -if '$Orientation# != 1' %IN%]],
      images = { 'Canon.jpg', 'MWG.jpg', 'Pentax.jpg', 'QuickTime.mov' } },
    { label = 'd-expr-if-nreb', args = [[-S -FileName -if '$Keywords !~ /\btest\b/i' %IN%]],
      images = { 'IPTC.jpg', 'ExifTool.jpg', 'ExifTool.tif', 'MWG.jpg', 'QuickTime.mov' } },
    { label = 'd-expr-if-rvar', args = [[-S -FileName -if '$Make and $Model =~ /$Make/i' %IN%]],
      images = { 'Canon.jpg', 'Nikon.jpg', 'ExifTool.jpg', 'QuickTime.mov' } },
    { label = 'd-expr-if-warn', args = [[-v -if '$Orientation# != 1 or $Make != 1' %IN%]],
      images = { 'Canon.jpg', 'Nikon.jpg', 'QuickTime.mov' } },
    { label = 'd-expr-case',    args = [[-p '${model;s/(\w+)/\u\L$1/g}' %IN%]] },
    { label = 'd-expr-case2',   args = [[-p '${make;$_ = "\U$_\E-\l$_-\Q$_"} ${model;s/(\w)(\w*)/\l$1\U$2/g}' %IN%]] },
    { label = 'd-expr-slice',   args = [[-p '${CreateDate;$_ = (split / /)[0]}' %IN%]] },
    { label = 'd-expr-slice2',  args = [[-p '${CreateDate;my ($s, @r) = (split /:/)[-1, 0, 1]; $_ = join "|", $s, @r, (1, 2)[5]}' %IN%]] },
    { label = 'd-expr-sort',    args = [[-p '${keywords;$_ = join ",", sort { lc($a) cmp lc($b) } split /, /} ]] ..
                                       [[${ImageSize;$_ = join "x", sort { $b <=> $a } split /x/}' %IN%]] },
    { label = 'd-expr-reverse', args = [[-p '${filename;$_ = reverse} ${keywords;$_ = join "/", reverse split /, /}' %IN%]] },
    { label = 'd-expr-pkgfunc', args = [[-p '${FileSize#;$_ = Image::ExifTool::ConvertFileSize($_)} ${FileSize#;$_ = ConvertFileSize($_ * 3)}' %IN%]] },
    { label = 'd-expr-warn',    args = [[-p '${model;$_ = $_ + 1}' %IN%]] },
    -- (Perl's compile-time "Useless use of ... in void context": -if fails on
    --  it, ${TAG;EXPR} warns -- the last warning is the one shown)
    { label = 'd-expr-if-void', args = [[-v -if '$Model; $Make eq "Canon"' -p '$filename' %IN%]],
      images = { 'Canon.jpg', 'Nikon.jpg' } },
    { label = 'd-expr-void',    args = [[-p '${make;$self;"abc" if $_;s/C/K/}' %IN%]],
      images = { 'Canon.jpg', 'Nikon.jpg' } },
    { label = 'd-expr-void2',   args = [[-p '${filename;my @a = (1); @a; $_ .= "x", 1}' %IN%]],
      images = { 'Canon.jpg', 'Nikon.jpg' } },
    -- map/grep (blocks and expressions, list and scalar context), s///e,
    -- keys of %info (the tags the condition names), seeded rand (Perl's
    -- drand48 sequence), $1 before the expression's own first match (the
    -- caller's, here the text up to the first '}'), substr outside of the
    -- string (undef and a warning), the two-argument ShiftTime
    { label = 'd-expr-map',     args = [[-p '${keywords;$_ = join "|", map { uc } split /, /} ${keywords;$_ = scalar(grep { /e/ } split /, /)} ]] ..
                                       [[${model;$_ = join ",", map { ($_, length) } grep !/^\d/, split / /}' %IN%]] },
    { label = 'd-expr-subste',  args = [[-p '${filename;s/(\d)/$1*2/ge} ${model;s/(\w+)/length($1)/e} ${make;s/(.)/sprintf("%02x",ord $1)/ge}' %IN%]] },
    { label = 'd-expr-keys',    args = [[-if 'defined $Make and join(",", sort keys %info) eq "Make,Model" and ]] ..
                                       [[scalar(keys %info) == 2 and $Model =~ /^[A-Z]/' -p '$filename' %IN%]] },
    { label = 'd-expr-rand',    args = [[-p '${filename;srand(42);$_ = int(rand(1000)) . " " . rand(10) . " " . srand(7) . " " . rand}' %IN%]],
      images = { 'Canon.jpg', 'Nikon.jpg' } },
    { label = 'd-expr-outer1',  args = [[-p '${model;/(\d+)/;$_ = "$1|$&"} ${make;/(Z+)/;$_ = "$1|$&"}' %IN%]] },
    { label = 'd-expr-substr',  args = [[-p '${filename;$_ = substr($_, 9)} ${make;$_ = substr($_, -9, 2) // "u"}' %IN%]] },
    { label = 'd-expr-shift2',  args = [[-p '${DateTimeOriginal;ShiftTime($_,"1:2:3 4:5:6")} ]] ..
                                       [[${CreateDate;my $t = $_; ShiftTime($t, "-0:0:1 0:0:0"); $_ = $t}' %IN%]] },
    { label = 'd-fileorder',    args = '-fileOrder FileName -S -FileName %IN%' },
    -- -w writes one sidecar text file per input; the tree is the result.
    { label = 'd-sidecar',      args = '-w %OUT%/%%f.txt -S -Model %IN%' },
    { label = 'd-csv',          args = '-csv -FileName -FileSize %IN%' },
    -- a missing file among the found ones: error message, no empty [] and
    -- the right "could not be read" count (exiftool:1990, 2312)
    -- the column order comes from the first file, including the tags it
    -- lacks; -f fills them with '-' (exiftool:2818-2856, 3903-3926)
    { label = 'd-csv-order',    args = '-csv -Make -Keywords -Artist %IN%' },
    { label = 'd-csv-f',        args = '-csv -f -G1 -Keywords -Make -LexiNothing %IN%' },
    { label = 'd-j-missing',    args = '-j -FileName %IN%/lex_missing.jpg %IN%/ExifTool.jpg' },
    { label = 'd-tagsFromFile', args = '-tagsFromFile %SRC% -Artist -Copyright -o %OUT% %IN%' },
    -- Two commands in one invocation, with shared trailing arguments.
    { label = 'd-execute',      args = '-S -FileName %IN% -execute -S -FileType %IN%' },
    { label = 'd-common_args',  args = '-FileName -execute -FileType -common_args -S %IN%' },
    -- Options that need a second file, a helper input or produce extra files.
    { label = 'd-W',            args = '-W %OUT%/%%f_%%t.txt -S -Model %IN%' },
    { label = 'd-Wext',         args = '-W %OUT%/%%f.txt -Wext jpg -S -Model %IN%' },
    { label = 'd-efile',        args = '-efile %OUT%/errors.txt -S -FileType %IN%' },
    { label = 'd-echo4',        args = '-echo4 LexiStderr -S -FileName %IN%' },
    { label = 'd-progress',     args = '-progress -S -FileName %IN%' },
    { label = 'd-ignore',       args = '-r -i out -S -FileName %IN%' },
    { label = 'd-srcfile',      args = '-srcfile %%d%%f.jpg -S -FileName %IN%' },
    { label = 'd-file1',        args = '-file1 %SRC% -S -File1:Artist %IN%' },
    { label = 'd-diff',         args = '-diff %SRC% %IN%/ExifTool.jpg' },
    -- NOTE: a config file is Perl code; lexiftool reads only its data
    -- (doc/configuration.md, compared with Perl in test_perlconfig.lua).
    -- Here: the lookup, a missing file warns "Config file not found" and the
    -- command runs without configuration.
    { label = 'd-config',       args = '-config %REPO%/vendor/exiftool/config_files/missing.config -S -FileType %IN%' },
    -- The bundled config files whose conversions are Perl code -- loops,
    -- return, references, nested structures -- which perl.eval runs.
    -- (local_time.config is left out: it sets the TimeZone option to the
    -- city's zone name, and what that gives depends on the platform's zone
    -- database.)
    { label = 'd-config-age',   args = '-config %REPO%/vendor/exiftool/config_files/age.config ' ..
                                       '-userParam Birthday=1975:06:07 -S -Age -DateTimeOriginal %IN%',
      images = { 'ExifTool.jpg', 'Canon.jpg', 'GPS.jpg', 'QuickTime.mov', 'PNG.png' } },
    { label = 'd-config-agefmt', args = '-config %REPO%/vendor/exiftool/config_files/age.config ' ..
                                        "-userParam Birthday=2003:11:30 -userParam 'AgeFormat=%d y %d m %d d %d:%d:%d' " ..
                                        '-S -Age %IN%',
      images = { 'ExifTool.jpg', 'Canon.jpg', 'GPS.jpg' } },
    { label = 'd-config-timezone', args = '-config %REPO%/vendor/exiftool/config_files/time_zone.config -S -TimeZone %IN%',
      images = { 'GPS.jpg', 'PhotoMechanic.jpg', 'Apple.jpg', 'Google.jpg', 'CanonRaw.cr3', 'GoPro.jpg', 'MWG.jpg',
                 'Ricoh2.jpg', 'ExifTool.jpg' } },
    { label = 'd-config-framecount', args = '-config %REPO%/vendor/exiftool/config_files/frameCount.config ' ..
                                            '-S -FrameCount %IN%',
      images = { 'QuickTime.mov', 'Pentax.avi', 'CanonRaw.cr3', 'ExifTool.jpg' } },
    { label = 'd-config-regions', args = '-config %REPO%/vendor/exiftool/config_files/convert_regions.config ' ..
                                         '-struct -j -Composite:all %IN%',
      images = { 'lex_MWG_Regions.xmp' } },
    { label = 'd-config-regions-rot', args = '-config %REPO%/vendor/exiftool/config_files/rotate_regions.config ' ..
                                             '-struct -j -Composite:all %IN%',
      images = { 'lex_MWG_Regions.xmp' } },
    { label = 'd-config-regions-w', args = '-config %REPO%/vendor/exiftool/config_files/convert_regions.config ' ..
                                           "'-RegionInfoMP<MyRegionMP' '-ImageRegion<MyRegionIPTC' " ..
                                           '-o %OUT%/regions.xmp %IN%/lex_MWG_Regions.xmp',
      images = { 'lex_MWG_Regions.xmp' } },
    { label = 'd-geotag',       args = '-geotag %AUX%/Geotag.log "-Geotime<DateTimeOriginal" %IN%' },
    -- The GlobalTimeShift offset carries over to the next file, where a date
    -- Time::Local rejects ("2007-30-01") keeps its value
    { label = 'd-gts-baddate',  args = '-api "GlobalTimeShift=DateCreated+0:0:1 0" -DateCreated -HTML-dc:Date %IN%/PostScript.eps %IN%/HTML.html',
      images = { 'PostScript.eps', 'HTML.html' } },
    -- NOTE: -w, not -W. exiftool rejects "-plot -W" outright ("Sorry, -W may
    -- not be combined with ..."), which made this variant test nothing at all
    -- until the INERT check flagged it. With -plot the -w argument is a
    -- complete file name with no format codes (POD, "-plot").
    { label = 'd-plot',         args = '-plot -w %OUT%/plot.svg -FileSize %IN%' },
    { label = 'd-zip',          args = '-z -S -FileType %IN%' },
    -- Two-step: write, then remove the backups the write created.
    { label = 'd-del-original', args = '-Artist=LexiTest %IN% -execute -delete_original! %IN%' },
    { label = 'd-restore',      args = '-Artist=LexiTest %IN% -execute -restore_original %IN%' },
    { label = 'd-list_dir',     args = '-list_dir -S -FileName %IN%' },
    -- File-less calls: their answer does not depend on any image, so running
    -- them once here beats repeating them for every file in the read track.
    { label = 'd-list',         args = '-list' },
    { label = 'd-listw',        args = '-listw' },
    { label = 'd-listf',        args = '-listf' },
    { label = 'd-listr',        args = '-listr' },
    -- (with -v the extension lists print each type's description, the
    --  description form of GetFileType)
    { label = 'd-listf-v',      args = '-listf -v' },
    { label = 'd-listr-v',      args = '-listr -v' },
    { label = 'd-listd',        args = '-listd' },
    { label = 'd-listg',        args = '-listg' },
    { label = 'd-listg1',       args = '-listg1' },
    { label = 'd-listwf',       args = '-listwf' },
    { label = 'd-listgeo',      args = '-listgeo' },
    { label = 'd-listx',        args = '-listx -EXIF:all' },
    -- (the whole database: -listx -EXIF:all never reaches a maker-note or
    --  XMP table, so a PrintConv list of code refs (CanonCustom) or a missing
    --  TABLE_DESC (XMP::pdf) slipped past d-listx alone)
    { label = 'd-listx-all',    args = '-listx' },
    -- (-lang 0 is false in Perl: all languages, as without -lang)
    { label = 'd-listx-lang0',  args = '-listx -lang 0 -EXIF:all' },
    { label = 'd-ver',          args = '-ver' },
    -- NOTE: the help text is deliberately NOT tested here. lexiftool's usage is
    -- not upstream's verbatim but derived from it by tools/usage_rules.lua, so
    -- comparing the two would need a tool-specific rewrite in the comparison --
    -- the one asymmetry this harness must not have. What that check really
    -- guards is "src/lexiftool/usage.lua is not stale after a vendor update",
    -- which is a freshness check on a generated file: it lives in
    -- src/test/test_usage.lua and gates `make check`, rather than sitting in a
    -- report-only comparison run.
}

--------------------------------------------------------------------------------
-- -stay_open sessions. A long-running exiftool reads its arguments from an
-- ARGFILE that keeps growing: commands are appended one at a time, each closed
-- by -execute[NUM], and the caller waits for the "{ready[NUM]}" line on stdout
-- before it sends the next one. Upstream has no .t file for this mode, so the
-- harness plays the caller itself: `feed` is the session as the caller sends
-- it -- strings are written as they are, `{ ready = N }` waits until the
-- tool's stdout holds N "{ready" markers (which only works if the tool
-- flushes after each, as upstream does), `{ sleep = S }` pauses S seconds,
-- `{ file = NAME }` writes the bytes of work/NAME (an image read from stdin).
-- `via` says where the strings go: 'stdin' (default; args read `-@ -`) or
-- 'file', a growing work/args.txt that the args name as %ARGFILE%. The
-- session runs in work/, and %IN% inside a feed string is the relative 'in'
-- (unquoted: an ARGFILE line is one argument as it stands), so the ARGFILE
-- is the same in both trees. Same prepare as DIR: the core images in
-- work/in, the session names the ones it wants.
-- A wait that runs out (20 s) is not an error of the harness but an
-- observation: feed.txt in the case directory records every step and whether
-- its wait was answered, so a missing or unflushed "{ready}" shows up as a
-- difference like any other.
--------------------------------------------------------------------------------
Cases.STAY = {
    -- (a) several commands in one session, each on another file, each
    --     answered by its own {readyNUM}
    { label = 's-execute', args = '-stay_open True -@ -', feed = {
        '-S\n-FileName\n%IN%/ExifTool.jpg\n-execute1\n', { ready = 1 },
        '-S\n-Make\n-Model\n%IN%/Canon.jpg\n-execute2\n', { ready = 2 },
        '-j\n-FileType\n%IN%/PNG.png\n-execute3\n', { ready = 3 },
        '-stay_open\nFalse\n',
    } },
    -- (b) write in the session, then read the written value back in the next
    --     command of the same session
    { label = 's-write-read', args = '-stay_open True -@ -', feed = {
        '-overwrite_original\n-Artist=LexiStay\n-XMP:Subject=stay\n%IN%/ExifTool.jpg\n-execute1\n', { ready = 1 },
        '-S\n-Artist\n-XMP:Subject\n%IN%/ExifTool.jpg\n-execute2\n', { ready = 2 },
        '-stay_open\nFalse\n',
    } },
    -- (b') write IPTC with -IPTCDigest=new into a TIFF whose Photoshop block
    --     has a non-8BIM resource after the IPTCDigest, then validate the
    --     source and the written copy in the same session: the write must
    --     leave the tag tables as they were, and the stored digest must be
    --     the one of the padded IPTC-NAA block
    { label = 's-iptcdigest', args = '-stay_open True -@ -',
      copy = { 'src/test/images/lex_Photoshop_DigestMeSa.tif' }, feed = {
        '-validate\n-warning\n-a\nlex_Photoshop_DigestMeSa.tif\n-execute1\n', { ready = 1 },
        '-IPTC:City=Lund\n-IPTC:CodedCharacterSet=UTF8\n-IPTCDigest=new\n-o\nout/digest.tif\n'
            .. 'lex_Photoshop_DigestMeSa.tif\n-execute2\n', { ready = 2 },
        '-validate\n-warning\n-a\nlex_Photoshop_DigestMeSa.tif\n-execute3\n', { ready = 3 },
        '-validate\n-warning\n-a\n-S\n-IPTCDigest\n-CurrentIPTCDigest\nout/digest.tif\n-execute4\n', { ready = 4 },
        '-stay_open\nFalse\n',
    } },
    -- (b'') user parameters persist across the commands of a session until
    --     cleared with PARAM=, the parameter named like a tag (without '#')
    --     winning over it, the one with '#' only where the tag is missing
    { label = 's-userparam', args = '-stay_open True -@ -', feed = {
        "-userParam\nmake=X\n-userParam\nmodel#=Y\n-p\n$Make/$Model\n%IN%/Canon.jpg\n-execute1\n", { ready = 1 },
        "-p\n$Make/$Model\n%IN%/PNG.png\n-execute2\n", { ready = 2 },
        "-userParam\nmake=\n-a\n-G1\n-Make\n-Model\n%IN%/Canon.jpg\n%IN%/PNG.png\n-execute3\n", { ready = 3 },
        '-stay_open\nFalse\n',
    } },
    -- (c) failing commands in the middle (a missing file, an aborted command);
    --     the session carries on, and ${status} reports the command's result
    { label = 's-error', args = '-stay_open True -@ -', feed = {
        '-S\n-FileName\n%IN%/lex_missing.jpg\n-echo3\nstatus ${status}\n-execute1\n', { ready = 1 },
        '-S\n-FileName\n-require\n99\n%IN%/ExifTool.jpg\n-execute2\n', { ready = 2 },
        '-S\n-FileName\n%IN%/ExifTool.jpg\n-echo3\nstatus ${status}\n-execute3\n', { ready = 3 },
        '-stay_open\nFalse\n',
    } },
    -- (d) -stay_open False ends the session: the arguments that followed
    --     `-@ -` on the command line run as the last command, then the tool
    --     exits at the end of the input; a plain -execute answers {ready}
    { label = 's-false', args = '-stay_open True -@ - -S -FileType %IN%/GIF.gif', feed = {
        '-S\n-FileName\n%IN%/Canon.jpg\n-execute\n', { ready = 1 },
        '-stay_open\nFalse\n',
    } },
    -- (d') with -q and no -execute number upstream flushes but prints no
    --     {ready}; a numbered -execute still gets its marker
    { label = 's-quiet', args = '-stay_open True -@ -', feed = {
        '-q\n-S\n-FileName\n%IN%/ExifTool.jpg\n-execute7\n', { ready = 1 },
        '-q\n-S\n-Make\n%IN%/Canon.jpg\n-execute\n', { sleep = 1 },
        '-stay_open\nFalse\n',
    } },
    -- (e) the ARGFILE is a regular file that grows while it is read: lines
    --     arrive late and split in the middle, the reader waits at its end
    { label = 's-growing', args = '-stay_open True -@ %ARGFILE%', via = 'file', feed = {
        '-S\n-File', { sleep = 0.4 }, 'Name\n%IN%/ExifTool.jpg\n-exec', { sleep = 0.4 },
        'ute1\n', { ready = 1 },
        '# a comment line\n  -Make  \n%IN%/Canon.jpg\n', { sleep = 0.4 }, '-execute2\n', { ready = 2 },
        '-stay_open\nFalse\n',
    } },
    -- (e') the caller closes the pipe without -stay_open False: end of
    --     input on a piped stdin ends the session, the tool exits after the
    --     commands it has answered
    { label = 's-eof', args = '-stay_open True -@ -', feed = {
        '-S\n-FileName\n%IN%/ExifTool.jpg\n-execute1\n', { ready = 1 },
        '-S\n-Make\n%IN%/Canon.jpg\n-execute2\n', { ready = 2 },
    } },
    -- (e'') not a session: an ARGFILE on stdin with #[CSTR] lines -- only
    --     the C escapes \a \b \f \n \r \t are special, any other
    --     backslash just keeps the next character; ", $ and @ stay as they
    --     are (-echo prints the argument as it arrives)
    { label = 's-cstr', args = '-@ -', feed = {
        '-echo\n#[CSTR]a"b $c @d \\e \\\\f \\"g\\" \\$h \\@i\\tj\\nk\\q end\\\n' ..
        '-echo\n#[CSTR]trailing backslash\\\n' ..
        '-echo\n# a plain comment line\nplain\n',
    } },
    -- (f) not a session: an image on stdin (`-` as the file name). A ZIP
    --     read from a pipe takes the IO::String branch of ProcessZIP (the
    --     System tags of a pipe say nothing about the image)
    { label = 's-stdin-zip', args = '-a -u -G1 -x System:all -',
      copy = { 'vendor/exiftool/t/images/OOXML.docx' },
      feed = { { file = 'OOXML.docx' } } },
    -- (g) the System tags of an image on stdin come from the handle, here
    --     the pipe: its permissions and file type, no FileSize (a pipe's
    --     size isn't useful); its times are the clock's and are left out
    { label = 's-stdin-system', args = '-G1 -System:all -FileAttributes -x Time:all -FileType -',
      copy = { 'vendor/exiftool/t/images/Canon.jpg' },
      feed = { { file = 'Canon.jpg' } } },
    -- (h) FastScan on a pipe: an empty atom needs no seek back to check
    --     for truncation (a pipe cannot seek back)
    { label = 's-stdin-qt-fast', args = '-fast -a -u -G1 -x System:all -',
      copy = { 'src/test/images/lex_QuickTime_VideoExt.mp4' },
      feed = { { file = 'lex_QuickTime_VideoExt.mp4' } } },
}

--------------------------------------------------------------------------------
-- The expression corpus (Expressions.lua): one case per expression, over the
-- fixed image set Expressions.IMAGES placed in work/in. Like the dir group,
-- one call over the whole directory; nothing is written.
--------------------------------------------------------------------------------
-- (a shell-quoted word for Util.shellSplit: '...' with every ' as '"'"')
local function shellQuote(s)
    return "'" .. s:gsub("'", [['"'"']]) .. "'"
end
Cases.EXPR = {}
for _, e in ipairs(Expressions.LIST) do
    if not e.skip then
        local x = e.variant or e.expr
        local args
        if e.kind == 'if' then
            args = '-if ' .. shellQuote(x) .. [[ -p '$filename']]
        elseif e.kind == 'api' then
            args = '-api ' .. shellQuote(e.option .. '=' .. x) .. ' -S ' .. Expressions.API_TAGS
        else
            args = '-p ' .. shellQuote(x)
        end
        if e.opts then args = e.opts .. ' ' .. args end
        Cases.EXPR[#Cases.EXPR + 1] = { label = 'x-' .. e.id, args = args .. ' %IN%',
                                        images = Expressions.IMAGES }
    end
end

--------------------------------------------------------------------------------
-- Groups
--
-- There is no "track" mechanism. Every case is prepared, run and observed the
-- SAME way; the matrices above differ only in two orthogonal, declarative
-- properties, and the group name is a label for the report, not a code path.
--
--   prepare -- how the case's work/ directory is filled
--   over    -- 'each': one case per image; 'all': one case over the whole
--              selection (a call whose subject is a directory, or which needs
--              no file at all)
--------------------------------------------------------------------------------
Cases.GROUPS = {
    { name = 'read',  list = Cases.READ,  prepare = 'file',     over = 'each' },
    { name = 'write', list = Cases.WRITE, prepare = 'file+src', over = 'each' },
    { name = 'dir',   list = Cases.DIR,   prepare = 'corpus',   over = 'all'  },
    { name = 'stay',  list = Cases.STAY,  prepare = 'corpus',   over = 'all'  },
    { name = 'expr',  list = Cases.EXPR,  prepare = 'corpus',   over = 'all'  },
}

-- One flat, ordered list of cases. Every case carries everything needed to run
-- it, so the harness is a single loop and sharding across parallel workers is a
-- plain index modulo.
--
-- opts.images      all selected images (absolute paths)
-- opts.coreImages  the core subset (see the SCOPE note above)
-- opts.known       basename -> path of every image in both directories,
--                  selected or not (resolves a row's `images`)
-- opts.groups      set of group names to include, e.g. { read = true }
-- opts.allScope    true to force every variant onto the full image set
--
-- A case's `dir` is its slot in an observation tree: <group>/<label>/<name>.
-- Labels that differ only in case (`S` and `s`, `j-G1` and `j-g1`) would be
-- ONE directory on a case-insensitive filesystem (NTFS, APFS), with two
-- workers writing into it; the lower-case twin therefore gets `~lc` appended
-- in the directory name (the label itself, and so the report, is unchanged).
function Cases.build(opts)
    local selected = {}
    for _, img in ipairs(opts.images) do selected[img] = true end
    -- A row's explicit image list: every name must exist (checked for all
    -- groups, so a typo surfaces whatever TEST_CLI_TRACK says); only the
    -- selected ones become cases.
    local function explicit(group, v)
        local imgs = {}
        for _, name in ipairs(v.images) do
            local path = opts.known[name]
            if not path then
                error(('%s/%s: unknown image "%s"'):format(group.name, v.label, name), 0)
            end
            if selected[path] then imgs[#imgs + 1] = path end
        end
        return imgs
    end
    for _, group in ipairs(Cases.GROUPS) do
        for _, v in ipairs(group.list) do
            if v.images then explicit(group, v) end
        end
    end

    local cases = {}
    for _, group in ipairs(Cases.GROUPS) do
        if opts.groups[group.name] then
            local lowerCount = {}
            for _, v in ipairs(group.list) do
                local lc = v.label:lower()
                lowerCount[lc] = (lowerCount[lc] or 0) + 1
            end
            for _, v in ipairs(group.list) do
                local imgs
                if v.images then
                    imgs = explicit(group, v)
                else
                    imgs = (opts.allScope or v.scope == 'all')
                        and opts.images or opts.coreImages
                end
                local dirLabel = v.label
                if lowerCount[v.label:lower()] > 1 and v.label == v.label:lower() then
                    dirLabel = v.label .. '~lc'
                end
                local function add(name, images)
                    cases[#cases + 1] = {
                        group = group.name, label = v.label, name = name,
                        args = v.args, images = images, feed = v.feed, via = v.via,
                        copy = v.copy,
                        prepare = group.prepare, over = group.over,
                        dir = group.name .. '/' .. dirLabel .. '/' .. name,
                    }
                end
                if group.over == 'all' then
                    add('all', imgs)
                else
                    for _, img in ipairs(imgs) do
                        add(img:match('[^/]+$'), { img })
                    end
                end
            end
        end
    end
    return cases
end

return Cases
