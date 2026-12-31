--------------------------------------------------------------------------------
-- File:         test-cli/Known.lua
--
-- Description:  Known deviations: cases whose difference comes from internals
--               of the Perl interpreter the port cannot reproduce
--               (doc/cli-tests.md, "Known deviations"). Shared by the CLI
--               golden test (Known.GOLDEN, read by Report.lua) and the corpus
--               run (CorpusReport.KNOWN).
--
--               The form 'upstream-bug' covers the other kind: an obvious bug
--               in exiftool that the port does not reproduce (doc/
--               differences.md, "Upstream bugs the port does not reproduce"),
--               the form 'upstream-fix' an obvious bug that makes exiftool
--               print a wrong result where the port prints the right one,
--               and the form 'perl-bug' a bug of the Perl interpreter itself,
--               in the releases and on the platform recorded for it: it
--               applies only to a reference built by such a Perl (the "perl"
--               line of the reference's run.txt).
--
--               An entry is never a suppression: a case counts as "known" only
--               while its difference has exactly the recorded form -- only the
--               named file differs, and in it only the recorded lines (missing
--               from the test side, reordered, without the variable name, or
--               the other of two recorded hash-order variants), or, for an
--               upstream bug, the reference shows exactly exiftool's abort and
--               the test side exactly the recorded correct result, or, for a
--               wrong result of exiftool, exactly the recorded edits turn the
--               reference into the test side, or, for a Perl bug, every
--               differing line has exactly the wrong value of that bug in the
--               reference and the right one on the test side. Any other
--               difference in the same case makes it an ordinary difference
--               again; a known case that has become identical is reported so
--               its entry can go.
--------------------------------------------------------------------------------

local Util = require('test-cli.Util')

local Known = {}

-- An entry, keyed by case directory:
--   file  the only file that may differ;
--   lines Lua pattern for the only lines that may differ;
--   form  'missing' -- the lines are in the reference only (Perl prints a
--         warning the port cannot), 'order' -- the same lines in another
--         order (Perl hash order), 'unnamed' -- the same lines, but the
--         test side has the warning without Perl's variable name
--         ("Use of uninitialized value $x in", also a capture variable
--         such as $7 -> "Use of uninitialized value in"), 'hash-order' -- Perl's hash order decides: exiftool
--         walks a hash (`keys %h`) whose order Perl fixes per process (the
--         harness pins PERL_HASH_SEED, which still leaves reference keys to
--         their addresses), lexiftool walks it in its own fixed order
--         (perl.keys), and the two give different ones of the possible
--         results. `hunks` records both variants verbatim: a list of
--         { ref = { lines }, test = { lines } } (ref not empty); the test
--         side must be the reference with every hunk's ref lines (found in
--         this order) replaced by its test lines, and nothing else (`lines`
--         unused), 'upstream-bug' -- exiftool dies on a bug of its own that
--         the port does not reproduce (`file` and `lines` unused): the
--         reference must show exactly that abort -- a non-zero exit status,
--         stderr.txt exactly the lines of `die`, stdout.txt a prefix of the
--         expected output (what exiftool wrote before dying) -- and the test
--         side exactly the expected result, which is the reference of the
--         same case for the image `twin` (an archive that differs from this
--         one only where the bug is not triggered) with every plain string
--         `from` of the pairs in `subst` replaced by its `to`; only
--         stdout.txt, stderr.txt and exit.txt may differ, 'upstream-fix' --
--         exiftool gives a wrong result on a bug of its own that the port
--         does not reproduce (`file` and `lines` unused): `edits` maps each
--         file that may differ to its edits, and every file of the case that
--         differs must be one of them (a write case's stat.txt covers its
--         work/ entries). An edit is either a list of hunks as
--         for 'hash-order' (the reference's lines with every hunk's ref
--         lines, found in this order, replaced by its test lines, must give
--         exactly the test side) or `{ bytes = { ref = S, image = NAME,
--         offset = N, length = L } }`: the reference is exactly the string
--         S and the test side exactly the L bytes at offset N of the fixture
--         NAME (src/test/images), for binary output such as -b; in a stat
--         file's hunks the permission number is spelled <mode> (it is the
--         platform's), the number the matching reference lines carry, 'perl-bug'
--         -- a bug of the Perl interpreter (`bug`, a key of Known.PERL_BUGS)
--         that the port does not reproduce; the entry applies only where
--         the reference's Perl runs on the bug's platform, and matches only
--         where it is one of the bug's releases; the bug's `check` decides
--         about the differing lines (`lines` unused);
--   why   the reason, one sentence.

-- Perl's `use warnings` on an undef $lensModel in Canon.pm PrintLensID
-- (`$lensModel =~ / \+ ((EXTENDER )?RF)?.../`), shown by -v as a Conv warning.
Known.WHY_LENSMODEL = 'Perl reads the variable name in "Use of uninitialized value $lensModel" from ' ..
    'its op tree; the facade warns as Perl does but sees only the value, not the variable name'
Known.PAT_LENSMODEL = '^  Warning = PrintConv LensID: Use of uninitialized value %$lensModel in pattern match'

-- The golden cases (Cases.lua): Sigma.x3f has no LensModel, so every -v level
-- that prints the conversions carries the warning.
Known.GOLDEN = {}
for _, label in ipairs({ 'dump-v', 'dump-v2', 'dump-v3', 'dump-v5' }) do
    Known.GOLDEN['read/' .. label .. '/Sigma.x3f'] = { file = 'stdout.txt', lines = Known.PAT_LENSMODEL,
                                                       form = 'unnamed', why = Known.WHY_LENSMODEL }
end

-- ReadFilesInfo in 7Z.pm reads the "external" byte of the attributes from the
-- outer stream instead of the property buffer, so it swallows the id of the
-- property that follows and reads the rest of the header out of step
-- (doc/differences.md). lex_7Z_AttrBeforeTime.7z (lex_7Z_PlainHeader.7z with
-- the modification time moved after the attributes) loses its ModifyDate
-- that way, with a warning.
Known.WHY_7Z_ATTR = '7Z.pm ReadFilesInfo reads the attributes\' "external" byte from the outer stream, so the ' ..
    'property after the attributes (here the modification time) is lost; the port reads it from the property'
local Z7_ATTR_HUNKS = {
    ['read/default'] = { file = 'stdout.txt',
        ref = { 'Warning                         : Error extracting value for ModifyDate' },
        test = { 'Modify Date                     : 2020:01:02 02:04:05+00:00' } },
    ['read/archive-j'] = { file = 'stdout.txt',
        ref = { '  "Warning": "Error extracting value for ModifyDate",' },
        test = { '  "ModifyDate": "2020:01:02 02:04:05+00:00",' } },
    ['read/archive-v3'] = { file = 'stdout.txt',
        ref = { '  Warning = Error extracting value for ModifyDate' },
        test = { 'Last write time detected.',
                 '  ModifyDate = 1577930645' } },
    ['read/imageDataHash'] = { file = 'stderr.txt',
        ref = { 'Warning: Error extracting value for ModifyDate - in/lex_7Z_AttrBeforeTime.7z' },
        test = {} },
}
for c, hunk in pairs(Z7_ATTR_HUNKS) do
    Known.GOLDEN[c .. '/lex_7Z_AttrBeforeTime.7z'] = {
        form = 'upstream-fix', why = Known.WHY_7Z_ATTR,
        edits = { [hunk.file] = { { ref = hunk.ref, test = hunk.test } } } }
end
Known.GOLDEN['read/a-u-ee-G1/lex_7Z_AttrBeforeTime.7z'] = {
    form = 'upstream-fix', why = Known.WHY_7Z_ATTR,
    edits = { ['stdout.txt'] = {
        { ref = { '[ExifTool]      Warning                         : Error extracting value for ModifyDate' },
          test = {} },
        { ref = { '[ZIP]           Archived File Name              : a.txt' },
          test = { '[ZIP]           Modify Date                     : 2020:01:02 02:04:05+00:00',
                   '[ZIP]           Archived File Name              : a.txt' } } } } }

-- Two MISB.pm group-name bugs, both in lex_MISB_LocalSets.ts with -G1: the
-- SetGroup1 of the UAS Datalink Segment and Amend sets is read only from the
-- top-level keys, which never have it, so their tags stay "UASDatalink"; and
-- the time stamps of all MISB local sets share one Groups hash (%timeInfo),
-- which takes the family 1 group of the first one asked for -- here
-- "UASDatalink" for the Range Image, Composite Imaging and Geopositioning
-- time stamps (doc/differences.md "MISB Segment and Amend sets", "MISB time
-- stamps"). The port gives each tag the group of its own set.
Known.WHY_MISB_GROUPS = 'MISB.pm never applies the SetGroup1 of the Segment/Amend sets and shares one Groups ' ..
    'hash among all %timeInfo time stamps, so these tags show the family 1 group "UASDatalink"; the port ' ..
    'gives them their own set\'s group'
Known.GOLDEN['read/a-u-ee-G1/lex_MISB_LocalSets.ts'] = {
    form = 'upstream-fix', why = Known.WHY_MISB_GROUPS,
    edits = { ['stdout.txt'] = {
        { ref = { '[UASDatalink]   Checksum                        : 7263',
                  '[UASDatalink]   Range Image Precision Time Stamp: 2023:11:14 22:13:21.000000Z',
                  '[UASDatalink]   Comp Imaging Precision Time Stamp: 2023:11:14 22:13:22.000000Z' },
          test = { '[UASDatalink]   Checksum                        : 7263' } },
        { ref = { '[UASDatalink]   GPS Track                       : 45.0006866559853',
                  '[UASDatalink]   Mission ID                      : SegMission',
                  '[UASDatalink]   GPS Track                       : 90.0013733119707',
                  '[UASDatalink]   GPS Latitude                    : 54 deg 40\' 52.76" N',
                  '[UASDatalink]   Tail Number                     : AmendTail',
                  '[UASDatalink]   GPS Track                       : 180.002746623941',
                  '[UASDatalink]   Geopos Precision Time Stamp     : 2023:11:14 22:13:23.000000Z' },
          test = { '[UASDatalink]   GPS Track                       : 45.0006866559853' } },
        { ref = { '[SAR]           Aperture Duration               : 1000 us' },
          test = { '[SAR]           Aperture Duration               : 1000 us',
                   '[RangeImage]    Range Image Precision Time Stamp: 2023:11:14 22:13:21.000000Z' } },
        { ref = { '[Georeg]        Correspondence Points Row Col   : (Binary data 2 bytes, use -b option to extract)' },
          test = { '[Georeg]        Correspondence Points Row Col   : (Binary data 2 bytes, use -b option to extract)',
                   '[CompImage]     Comp Imaging Precision Time Stamp: 2023:11:14 22:13:22.000000Z' } },
        { ref = { '[CompImage]     Z-Order                         : 3' },
          test = { '[CompImage]     Z-Order                         : 3',
                   '[Segment]       Mission ID                      : SegMission',
                   '[Segment]       GPS Track                       : 90.0013733119707',
                   '[Segment]       GPS Latitude                    : 54 deg 40\' 52.76" N',
                   '[Amend]         Tail Number                     : AmendTail',
                   '[Amend]         GPS Track                       : 180.002746623941' } },
        { ref = { '[Geopos]        Image Rows                      : 1080' },
          test = { '[Geopos]        Image Rows                      : 1080',
                   '[Geopos]        Geopos Precision Time Stamp     : 2023:11:14 22:13:23.000000Z' } } } } }

-- -listx (sorted): exiftool's -listx asks the Composite Imaging time stamp
-- first, so every %timeInfo time stamp of the other MISB tables carries
-- g1='CompImage'; the port lists each with its own table's group (no g1)
local MISB_LISTX = {
    " <tag id='1' name='RangeImagePrecisionTimeStamp' type='int64u' writable='false' g1='CompImage' g2='Time'>",
    " <tag id='131' name='TakeOffTime' type='int64u' writable='false' g1='CompImage' g2='Time'>",
    " <tag id='2' name='GPSDateTime' type='int64u' writable='false' g1='CompImage' g2='Time'>",
    " <tag id='2' name='PrecisionTimeStamp' type='int64u' writable='false' g1='CompImage' g2='Time'>",
    " <tag id='23' name='RefFramePrecisionTimeStamp' type='int64u' writable='false' g1='CompImage' g2='Time'>",
    " <tag id='43' name='GeoposPrecisionTimeStamp' type='int64u' writable='false' g1='CompImage' g2='Time'>",
    " <tag id='72' name='EventStartTime' type='int64u' writable='false' g1='CompImage' g2='Time'>",
}
for _, label in ipairs({ 'd-listx-all', 'd-listx-lang0' }) do
    local hunks = {}
    for _, line in ipairs(MISB_LISTX) do
        hunks[#hunks + 1] = { ref = { line }, test = { (line:gsub(" g1='CompImage'", '')) } }
    end
    Known.GOLDEN['dir/' .. label .. '/all'] = {
        form = 'upstream-fix', why = Known.WHY_MISB_GROUPS,
        edits = { ['stdout.txt'] = hunks } }
end

-- Photoshop.pm ProcessDocumentData warns an error of ReadResource in the
-- resource loop and again after it, so exiftool counts the one warning twice
-- (doc/differences.md); lex_Photoshop_DocumentDataBadType.tif holds a
-- resource with the signature XXXX. The -v3 output shows the warning once in
-- both.
Known.WHY_PSD_RESWARN = 'Photoshop.pm ProcessDocumentData warns a ReadResource error in its loop and again ' ..
    'after it, so it is counted twice ("[x2]"); the port warns it once'
for c, line in pairs({
    ['read/default'] = 'Warning                         : Bad resource type',
    ['read/a-u-ee-G1'] = '[ExifTool]      Warning                         : Bad resource type',
    ['read/psd-anno-j'] = '  "ExifTool:Warning": "Bad resource type",',
}) do
    Known.GOLDEN[c .. '/lex_Photoshop_DocumentDataBadType.tif'] = {
        form = 'upstream-fix', why = Known.WHY_PSD_RESWARN,
        edits = { ['stdout.txt'] = {
            { ref = { (line:gsub('type', 'type [x2]', 1)) }, test = { line } } } } }
end

-- The hex variant of PDBModifyDate in EXE.pm, used for a PE file with a REPRO
-- debug entry, lacks the Format 'int32u' of the date variant, so exiftool
-- prints only the first byte of the hash (doc/differences.md "PE files of
-- reproducible builds"); lex_EXE_Repro.exe.
Known.WHY_EXE_REPRO = 'EXE.pm lacks the Format of the hex PDBModifyDate, so only the first byte of the value ' ..
    'is read; the port reads all four'
for c, hunk in pairs({
    ['read/default'] = { 'PDB Modify Date                 : 0x000000c4', 'PDB Modify Date                 : 0xf1e2d3c4' },
    ['read/a-u-ee-G1'] = { '[EXE]           PDB Modify Date                 : 0x000000c4',
                           '[EXE]           PDB Modify Date                 : 0xf1e2d3c4' },
    ['read/exe-j'] = { '  "EXE:PDBModifyDate": "0x000000c4",', '  "EXE:PDBModifyDate": "0xf1e2d3c4",' },
    ['read/exe-n'] = { '[EXE]           PDBModifyDate                   : 196',
                       '[EXE]           PDBModifyDate                   : 4058174404' },
}) do
    Known.GOLDEN[c .. '/lex_EXE_Repro.exe'] = {
        form = 'upstream-fix', why = Known.WHY_EXE_REPRO,
        edits = { ['stdout.txt'] = { { ref = { hunk[1] }, test = { hunk[2] } } } } }
end
Known.GOLDEN['read/exe-v3/lex_EXE_Repro.exe'] = {
    form = 'upstream-fix', why = Known.WHY_EXE_REPRO,
    edits = { ['stdout.txt'] = { {
        ref = { '  | PDBModifyDate = 196',
                '  | - Tag 0x0000 (1 bytes, int8u[1]):',
                '  |     0438: c4                                              [.]' },
        test = { '  | PDBModifyDate = 4058174404',
                 '  | - Tag 0x0000 (4 bytes, int32u[1]):',
                 '  |     0438: c4 d3 e2 f1                                     [....]' } } } } }
-- Nikon.pm GetTagEnd takes the tag ID of the last tag as its byte offset, so
-- the int32u %RecordingInfoZ6III is only decrypted up to byte 46 and the card
-- write speeds behind it are garbage (doc/differences.md "Recording info of
-- Z6III videos"); lex_Nikon_Z6IIIRecording.jpg.
Known.WHY_NIKON_RECORDING = 'Nikon.pm decrypts %RecordingInfoZ6III only partly (GetTagEnd ignores the FORMAT ' ..
    'of the table); the port decrypts the whole block'
do
    local function speeds(lines)
        local ref, test = {}, {}
        for i, l in ipairs(lines) do
            ref[i], test[i] = l[1], l[2]
        end
        return { ref = ref, test = test }
    end
    local names = { { 'Card Write Speed Max            ', '3472.5 MB/s', '87.5 MB/s' },
                    { 'Card Write Speed Min            ', '2644.7 MB/s', '12.0 MB/s' },
                    { 'Card Write Speed Average        ', '2630.1 MB/s', '55.5 MB/s' } }
    local unknown = { { 'Card Write Speed Last 20        ',
                        '856292885 3306336963 2272208545 2039853999 2607976301 3982455643 1871751033 559550663 ' ..
                        '67082309 358895859 1461004497 3375321567 1802013085 1025577355 1066310057 1910814455 ' ..
                        '3538270965 1694432803 637790721 414840591',
                        '1000000 2000000 3000000 4000000 5000000 6000000 7000000 8000000 9000000 10000000 ' ..
                        '11000000 12000000 13000000 14000000 15000000 16000000 17000000 18000000 19000000 20000000' },
                      { 'Card Write Speed Next Slot      ', '991880332', '1' },
                      { 'Recording Event Flags           ', '0xfda9232', '0x1a2b' } }
    local default, all, json, num = {}, {}, {}, {}
    for _, n in ipairs(names) do
        default[#default + 1] = { n[1] .. ': ' .. n[2], n[1] .. ': ' .. n[3] }
        all[#all + 1] = { '[Nikon]         ' .. n[1] .. ': ' .. n[2], '[Nikon]         ' .. n[1] .. ': ' .. n[3] }
        local key = '  "Nikon:' .. n[1]:gsub(' ', '') .. '": "'
        json[#json + 1] = { key .. n[2] .. '",', key .. n[3] .. '",' }
    end
    for _, n in ipairs(unknown) do
        all[#all + 1] = { '[Nikon]         ' .. n[1] .. ': ' .. n[2], '[Nikon]         ' .. n[1] .. ': ' .. n[3] }
    end
    for _, n in ipairs({ { 'Max    ', '3472.461981', '87.5' }, { 'Min    ', '2644.735403', '12' },
                         { 'Average', '2630.124777', '55.5' } }) do
        local name = '[Nikon]         ' .. string.format('%-32s', 'CardWriteSpeed' .. n[1]:gsub(' ', '')) .. ': '
        num[#num + 1] = { name .. n[2], name .. n[3] }
    end
    for c, lines in pairs({ ['read/default'] = default, ['read/a-u-ee-G1'] = all, ['read/canon-nikon-j'] = json,
                            ['read/canon-nikon-n'] = num }) do
        Known.GOLDEN[c .. '/lex_Nikon_Z6IIIRecording.jpg'] = {
            form = 'upstream-fix', why = Known.WHY_NIKON_RECORDING, edits = { ['stdout.txt'] = { speeds(lines) } } }
    end
end

-- The RawConvInv of PortraitImpressionHue/-Brightness turns off the check of
-- the new value in Nikon.pm, so that 99 is written as -29 (doc/differences.md
-- "Portrait impression values out of range").
Known.WHY_NIKON_HUE = 'Nikon.pm doesn\'t check a new PortraitImpressionHue and writes one out of range ' ..
    'modulo 256; the port rejects it'
Known.GOLDEN['write/w-nikon-hue-range/lex_Nikon_Info1.jpg'] = {
    form = 'upstream-fix', why = Known.WHY_NIKON_HUE,
    edits = {
        ['exit.txt'] = { { ref = { '0' }, test = { '1' } } },
        ['stat.txt'] = { {
            ref = { './in/lex_Nikon_Info1.jpg\t1547 runtime <mode>\t8839a00be624bcdb',
                    './in/lex_Nikon_Info1.jpg_original\t1547 fixed <mode>\t156935e1f5b1afdb' },
            test = { './in/lex_Nikon_Info1.jpg\t1547 fixed <mode>\t156935e1f5b1afdb' } } },
        ['stderr.txt'] = { {
            ref = { "Character in 'C' format wrapped in pack at <REPO>/vendor/exiftool/lib/Image/ExifTool.pm " ..
                    'line 6045, <EXIFTOOL_FILE2> chunk 6.' },
            test = { 'Warning: Value above int8u maximum for Nikon:PortraitImpressionHue', 'Nothing to do.' } } },
        ['stdout.txt'] = { { ref = { '    1 image files updated' }, test = { } } },
    } }

-- -listx (sorted) shows the type of the two tags; the MISB entry above
-- covers the same cases
for _, label in ipairs({ 'd-listx-all', 'd-listx-lang0' }) do
    local k = Known.GOLDEN['dir/' .. label .. '/all']
    local line = " <tag id='0' name='PDBModifyDate' index='1' type='int8u' writable='false'>"
    local fixed = line:gsub('int8u', 'int32u')
    table.insert(k.edits['stdout.txt'], 1, { ref = { line, line }, test = { fixed, fixed } })
    k.why = k.why .. '; ' .. Known.WHY_EXE_REPRO
end

-- JPEG XL files with JPEG reconstruction data (doc/differences.md): JXL.pm
-- loses metadata, or damages the file, in the cases below. `written` is an
-- edit of a written file in stat.txt: name, then size, times and hash of the
-- reference and of the port.
Known.WHY_JBRD_COPY = 'JXL.pm Finish_jbrd copies unchanged boxes with length and type exchanged; ' ..
    'the port copies them as they are'
Known.WHY_JBRD_KEEP = 'JXL.pm Finish_jbrd deletes the groups excluded from -all= and the Adobe segment ' ..
    'as well; the port keeps them, as both do for a JPEG'
Known.WHY_JBRD_NEW = 'JXL.pm Finish_jbrd silently doesn\'t write new XMP when the jbrd box is deleted; ' ..
    'the port adds an XMP box'
Known.WHY_JBRD_EXTXMP = 'JXL.pm Finish_jbrd appends extended XMP in file order, which fails here, and its ' ..
    'ForceWrite rewrites the next file; the port puts it in order and merges it'
Known.WHY_JBRD_EMPTY = 'JXL.pm Finish_jbrd ignores the XMP box after an empty Brotli EXIF box; the port reads it'
Known.WHY_JBRD_LOSS = 'JXL.pm Finish_jbrd writes the file without the EXIF or XMP it can\'t store, and only ' ..
    'the last of two XMP boxes; the port reports an error and writes nothing'
local function written(name, ref, test)
    local function line(v) return ('./%s\t%d %s <mode>\t%s'):format(name, v[1], v[2], v[3]) end
    return { ref = { line(ref) }, test = { line(test) } }
end
for c, e in pairs({
    ['write/w-jxl-jbrd-noop/JXL3.jxl'] = { Known.WHY_JBRD_COPY, written('out/JXL3.jxl',
        { 722, 'runtime', 'cf169032736fa327' }, { 722, 'runtime', '46124fff2b1b0272' }) },
    ['write/w-jxl-jbrd-noop/JXL4.jxl'] = { Known.WHY_JBRD_COPY, written('out/JXL4.jxl',
        { 865, 'runtime', '39b63b15595c7e70' }, { 865, 'runtime', '7d8c5192d405ac9f' }) },
    ['dir/d-jxl-jbrd-late-all/all'] = { Known.WHY_JBRD_COPY, written('out/Late.jxl',
        { 263, 'runtime', 'b0fa736ec9aa933e' }, { 263, 'runtime', '209b98ec7ee3da91' }) },
    ['write/w-jxl-jbrd-keep/JXL3.jxl'] = { Known.WHY_JBRD_KEEP, written('in/JXL3.jxl',
        { 263, 'runtime', '209b98ec7ee3da91' }, { 322, 'runtime', '8b91559c536150dc' }) },
    ['write/w-jxl-jbrd-keep/lex_Jpeg2000_JXLOrient.jxl'] = { Known.WHY_JBRD_KEEP, written('in/lex_Jpeg2000_JXLOrient.jxl',
        { 312, 'runtime', '9daa1b874835189b' }, { 378, 'runtime', 'b3886b3c6955a2d5' }) },
    ['write/w-jxl-jbrd-keep-xmp/lex_JXL_JbrdExtended.jxl'] = { Known.WHY_JBRD_KEEP, written('in/lex_JXL_JbrdExtended.jxl',
        { 263, 'runtime', '209b98ec7ee3da91' }, { 885, 'runtime', '3a2cf75077125188' }) },
    ['dir/d-jxl-jbrd-adobe-del/all'] = { Known.WHY_JBRD_KEEP, written('out/Adobe.jxl',
        { 263, 'runtime', '209b98ec7ee3da91' }, { 284, 'runtime', '75488c8239ddb26e' }) },
    ['write/w-jxl-jbrd-del-edit/lex_Jpeg2000_JXLOrient.jxl'] = { Known.WHY_JBRD_NEW, written('in/lex_Jpeg2000_JXLOrient.jxl',
        { 338, 'runtime', '5941d7edc6a7ddd7' }, { 3169, 'runtime', 'a51605a658e1454e' }) },
    ['dir/d-jxl-jbrd-empty-w/all'] = { Known.WHY_JBRD_EMPTY, written('out/EmptyExif.jxl',
        { 3121, 'runtime', '665e1239dffe61e4' }, { 3205, 'runtime', '96d24d9cb275e027' }) },
}) do
    Known.GOLDEN[c] = { form = 'upstream-fix', why = e[1], edits = { ['stat.txt'] = { e[2] } } }
end
Known.GOLDEN['dir/d-jxl-jbrd-empty/all'] = {
    form = 'upstream-fix', why = Known.WHY_JBRD_EMPTY,
    edits = { ['stdout.txt'] = { {
        ref = { '[System]        File Size                       : 676 bytes' },
        test = { '[System]        File Size                       : 676 bytes',
                 '[XMP-dc]        Subject                         : Test',
                 '[XMP-x]         XMP Toolkit                     : Image::ExifTool 13.70' } } } } }
Known.GOLDEN['dir/d-jxl-jbrd-loss-w/all'] = {
    form = 'upstream-fix', why = Known.WHY_JBRD_LOSS,
    edits = {
        ['exit.txt'] = { { ref = { '0' }, test = { '1' } } },
        ['stat.txt'] = { { ref = { './out/BadExif.jxl\t726 runtime <mode>\t628e28dfe5aa1664',
                                   './out/LargeXMP.jxl\t326 runtime <mode>\t87063c1b4949c176',
                                   './out/TwoXMP.jxl\t629 runtime <mode>\t99706e17f3bca6d0' }, test = { } } },
        ['stderr.txt'] = { { ref = { 'Warning: Bad Exif header - BadExif.jxl', 'Warning: XMP too large - LargeXMP.jxl' },
                             test = { 'Error: Bad Exif header - BadExif.jxl',
                                      'Error: Multiple XMP boxes before main image - TwoXMP.jxl',
                                      'Error: XMP too large - LargeXMP.jxl' } } },
        ['stdout.txt'] = { { ref = { '    3 image files created' },
                             test = { '    0 image files updated', '    3 files weren\'t updated due to errors' } } },
    } }
Known.GOLDEN['write/w-jxl-jbrd-del-edit/lex_JXL_JbrdExtended.jxl'] = {
    form = 'upstream-fix', why = Known.WHY_JBRD_EXTXMP,
    edits = {
        ['exit.txt'] = { { ref = { '1' }, test = { '0' } } },
        ['stat.txt'] = { {
            ref = { './in/lex_JXL_JbrdExtended.jxl\t1384 fixed <mode>\t1e31ab16f8ea895e' },
            test = { './in/lex_JXL_JbrdExtended.jxl\t3437 runtime <mode>\t68506213c0f57173',
                     './in/lex_JXL_JbrdExtended.jxl_original\t1384 fixed <mode>\t1e31ab16f8ea895e' } } },
        ['stderr.txt'] = { { ref = { 'Error: XMP format error (no closing tag for x:xmpmeta) - in/lex_JXL_JbrdExtended.jxl' },
                             test = { } } },
        ['stdout.txt'] = { { ref = { '    0 image files updated', '    1 files weren\'t updated due to errors' },
                             test = { '    1 image files updated' } } },
    } }
-- (the hashes of the two files with new XMP depend on exiftool's version)
Known.GOLDEN['dir/d-jxl-jbrd-next/all'] = {
    form = 'upstream-fix', why = Known.WHY_JBRD_EXTXMP,
    edits = {
        ['exit.txt'] = { { ref = { '1' }, test = { '0' } } },
        ['stat.txt'] = {
            { ref = { './XMP.jpg\t9680 runtime <mode>\tae73b63d7154efe4',
                      './XMP.jpg_original\t10314 fixed <mode>\te39a4866441f2a94' },
              test = { './XMP.jpg\t10314 fixed <mode>\te39a4866441f2a94' } },
            { ref = { './lex_JXL_JbrdExtended.jxl\t1384 fixed <mode>\t1e31ab16f8ea895e' },
              test = { './lex_JXL_JbrdExtended.jxl\t3270 runtime <mode>\t6928d9f98e56f259',
                       './lex_JXL_JbrdExtended.jxl_original\t1384 fixed <mode>\t1e31ab16f8ea895e' } } },
        ['stderr.txt'] = { { ref = { 'Error: XMP format error (no closing tag for x:xmpmeta) - lex_JXL_JbrdExtended.jxl' },
                             test = { } } },
        ['stdout.txt'] = { { ref = { '    1 files weren\'t updated due to errors' },
                             test = { '    1 image files unchanged' } } },
    } }

-- Perl's `use warnings` on the undef $7 in the NoteDates ValueConv of
-- Photoshop.pm (a successful time zone match resets the capture variables
-- before `$7 =~ /^Z/`), shown by -v as a ValueConv warning.
Known.WHY_PSD_NOTEDATES = 'Perl reads the variable name in "Use of uninitialized value $7" from its op ' ..
    'tree; the facade warns as Perl does but sees only the value, not the variable name'
for _, image in ipairs({ 'lex_Photoshop_Annotations.psd', 'lex_Photoshop_Annotations.psb' }) do
    Known.GOLDEN['read/psd-anno-v3/' .. image] = { file = 'stdout.txt', form = 'unnamed',
        lines = '^  Warning = ValueConv NoteDates: Use of uninitialized value %$7 in pattern match',
        why = Known.WHY_PSD_NOTEDATES }
end

-- An over-long varint as the size of a FLIF chunk: FLIF.pm's GetVarInt
-- returns undef, which Perl's `use warnings` reports wherever it is used
-- (RandomAccess Read, the comparisons); the port numifies the undef as Perl
-- does, but cannot name the variable or the Perl source line.
Known.WHY_FLIF_UNDEF = 'Perl warns "Use of uninitialized value" for the undefined FLIF chunk size; ' ..
    'the port uses the value as Perl does without that interpreter warning'
for _, c in ipairs({ 'read/default', 'read/a-u-ee-G1', 'read/imageDataHash', 'read/bounds-v3', 'write/w-Subject' }) do
    Known.GOLDEN[c .. '/lex_FLIF_LongChunkSize.flif'] = { file = 'stderr.txt', form = 'missing',
        lines = '^Use of uninitialized value %$[_A-Za-z][_A-Za-z0-9]* in .* at <FILE> line <N>%.\r?$',
        why = Known.WHY_FLIF_UNDEF }
end

-- Bugs of the Perl interpreter the port does not reproduce (form
-- 'perl-bug'). Per bug: `os`, the platform it shows on (Perl's $^O), `perls`,
-- the releases that have it ($^V), and `check(k, ref, test)`, which decides
-- whether one differing line pair has exactly the bug's form for entry `k`.
Known.PERL_BUGS = {}

-- The day of the week (0 = Sunday) of a date of the Gregorian calendar
local function weekday(y, m, d)
    local t = { 0, 3, 2, 5, 0, 3, 5, 1, 4, 6, 2, 4 }
    if m < 3 then y = y - 1 end
    return (y + y // 4 - y // 100 + y // 400 + t[m] + d) % 7
end

-- The day of the month of the n-th (5: last) Sunday of a month
local function sunday(y, m, n)
    local first = 1 + (7 - weekday(y, m, 1)) % 7
    local d = first + (n - 1) * 7
    local len = ({ 31, (y % 4 == 0 and y % 100 ~= 0 or y % 400 == 0) and 29 or 28,
                   31, 30, 31, 30, 31, 31, 30, 31, 30, 31 })[m]
    while d > len do d = d - 7 end
    return d
end

-- Is the date a whole day of DST under the US rules the Windows C runtime
-- applies to every TZ value with a DST name (from 2007: second Sunday of
-- March to first Sunday of November, before: first Sunday of April to last
-- Sunday of October)? The days of the changes themselves are left out.
local function usDstDay(y, m, d)
    local sm, sn, em, en = 4, 1, 10, 5
    if y >= 2007 then sm, sn, em, en = 3, 2, 11, 1 end
    local v, s, e = m * 100 + d, sm * 100 + sunday(y, sm, sn), em * 100 + sunday(y, em, en)
    return v > s and v < e
end

-- POSIX::strftime of Perl 5.42.0 defaults its isdst argument to 0 (Perl
-- GH #22351, fixed in 5.42.1), so on Windows, where Perl has no tm_gmtoff/
-- tm_zone, it calls no mktime: the C runtime's %Z is the standard name for
-- every date. With the fix (isdst -1) mktime decides: the DST name for a
-- date in DST, and for one before 1970, where mktime fails and the C
-- runtime takes the remaining tm_isdst -1 as true. The -d format of the
-- tz-d-*/tz-past-* cases ends in "%z %Z"; %z is exiftool's own
-- (TimeZoneString), so only the name may differ: the reference line ends in
-- the standard name `k.std`, the test line is the same line with the DST
-- name `k.dst` instead (without the space when that is empty, as exiftool
-- trims the value), and its date is before 1969 or a whole day of DST.
Known.PERL_BUGS['strftime-isdst0'] = {
    os = 'MSWin32',
    perls = { ['5.42.0'] = true },
    check = function(k, ref, test)
        local head, y, m, d, name = ref:match('^(.-: (%d%d%d%d):(%d%d):(%d%d) %d%d:%d%d:%d%d [-+]%d%d%d%d) (.*)$')
        if head == nil or name ~= k.std then return false end
        if test ~= ((head .. ' ' .. k.dst):gsub(' +$', '')) then return false end
        y, m, d = tonumber(y), tonumber(m), tonumber(d)
        return y < 1969 or (k.dst ~= '' and usDstDay(y, m, d))
    end,
}

-- The tz-d-*/tz-past-* cases (Cases.TIME_ZONES) in a reference by Perl
-- 5.42.0 on Windows: the standard and DST names the C runtime reads from
-- each TZ value (its first three characters, and the three after the offset
-- if anything follows it), and the images whose dates show the bug -- a
-- summer date in a zone with DST, or any date before 1970 (tz-past-*).
Known.WHY_STRFTIME_ISDST0 = 'POSIX::strftime of Perl 5.42.0 defaults isdst to 0 (Perl GH #22351), so on ' ..
    'Windows %Z is the standard name all year; the port behaves as Perl with the fix'
local CRT_NAMES = {
    est5edt = { 'EST', 'EDT' }, ny = { 'Ame', 'ric' }, berlin = { 'Eur', 'ope' }, p05 = { '<+0', '>-5' },
    plus5 = { '+05', '' }, minus5 = { '-05', '' }, utc = { 'UTC', '' },
}
local function perlBugCases(label, zones, images)
    for _, z in ipairs(zones) do
        for _, img in ipairs(images) do
            Known.GOLDEN['read/' .. label .. z .. '/' .. img] = {
                form = 'perl-bug', bug = 'strftime-isdst0', file = 'stdout.txt',
                std = CRT_NAMES[z][1], dst = CRT_NAMES[z][2], why = Known.WHY_STRFTIME_ISDST0 }
        end
    end
end
perlBugCases('tz-d-', { 'est5edt', 'ny', 'berlin', 'p05' },
             { 'CanonRaw.cr2', 'ExifTool.jpg', 'GPS.jpg', 'Nikon.jpg', 'PDF.pdf', 'Photoshop.psd',
               'QuickTime.mov', 'XMP.xmp' })
perlBugCases('tz-past-', { 'est5edt', 'ny', 'berlin', 'p05', 'plus5', 'minus5', 'utc' },
             { 'Canon.jpg', 'ExifTool.jpg', 'Nikon.jpg', 'QuickTime.mov' })

-- The Perl of a tree (the "perl" line of its run.txt: release and $^O), or
-- nil for a tree that has none
local perlOfTree = {}
local function treePerl(tree)
    if perlOfTree[tree] == nil then
        local text = Util.readFile(tree .. '/run.txt') or ''
        local v, plat = text:match('\nperl: (%S+) (%S+)')
        perlOfTree[tree] = v and { version = v, os = plat } or false
    end
    return perlOfTree[tree] or nil
end

-- Does entry `k` apply to the trees at all? A 'perl-bug' entry only where
-- the reference's Perl runs on the bug's platform; every other form always.
-- (An entry that applies and whose case is identical is reported, so it can
-- go -- for a Perl bug, once the reference's Perl no longer has it.)
function Known.applies(k, o)
    if k.form ~= 'perl-bug' then return true end
    local p = treePerl(o.refTree)
    return p ~= nil and p.os == Known.PERL_BUGS[k.bug].os
end

local function splitLines(text)
    local t = {}
    for line in (text or ''):gmatch('([^\n]*)\n') do t[#t + 1] = line end
    return t
end

-- Every occurrence of the plain string `from` in `text` replaced by `to`.
local function replacePlain(text, from, to)
    local out, pos = {}, 1
    while true do
        local a, b = text:find(from, pos, true)
        if not a then break end
        out[#out + 1] = text:sub(pos, a - 1)
        out[#out + 1] = to
        pos = b + 1
    end
    out[#out + 1] = text:sub(pos)
    return table.concat(out)
end

-- The reference's lines `ref` with every hunk's ref lines (found in this
-- order) replaced by its test lines: equal to `test`, with every hunk found?
local function replayHunks(hunks, ref, test)
    local out, i, h = {}, 1, 1
    while i <= #ref do
        local hunk = hunks[h]
        local at = hunk ~= nil and #hunk.ref > 0
        if at then
            for j = 1, #hunk.ref do
                if ref[i + j - 1] ~= hunk.ref[j] then at = false break end
            end
        end
        if at then
            for _, l in ipairs(hunk.test) do out[#out + 1] = l end
            i, h = i + #hunk.ref, h + 1
        else
            out[#out + 1] = ref[i]
            i = i + 1
        end
    end
    if h <= #hunks or #out ~= #test then return false end
    for j = 1, #out do
        if out[j] ~= test[j] then return false end
    end
    return true
end

-- A stat file's hunks with the placeholder <mode> resolved: the permission
-- number of a stat line is the platform's (644 -> 16 on POSIX, Windows'
-- rw-rw-rw- -> 22), so an entry spells it <mode>, which stands for the one
-- number the reference's lines matching the hunks' ref lines carry there.
-- The hunks unchanged without a placeholder; nil if a ref line with one
-- matches no reference line, or the matches disagree.
local function resolveMode(hunks, ref)
    local mode
    for _, hunk in ipairs(hunks) do
        for _, l in ipairs(hunk.ref) do
            if l:find('<mode>', 1, true) then
                local pat = '^' .. replacePlain(l:gsub('[%^%$%(%)%%%.%[%]%*%+%-%?]', '%%%0'),
                                                '<mode>', '(%d+)') .. '$'
                local found
                for _, line in ipairs(ref) do
                    found = line:match(pat)
                    if found then break end
                end
                if found == nil or (mode ~= nil and found ~= mode) then return nil end
                mode = found
            end
        end
    end
    if mode == nil then return hunks end
    local out = {}
    for i, hunk in ipairs(hunks) do
        local h = { ref = {}, test = {} }
        for _, side in ipairs({ 'ref', 'test' }) do
            for j, l in ipairs(hunk[side]) do h[side][j] = replacePlain(l, '<mode>', mode) end
        end
        out[i] = h
    end
    return out
end

-- Form 'upstream-fix' (see the entry fields above): every differing file is
-- one of `edits`, and each of those turns the reference into the test side.
function Known.matchesUpstreamFix(r, k, o)
    if #r.diffs == 0 then return false end
    for _, f in ipairs(r.diffs) do
        -- (Compare reports a differing stat file per work/ entry,
        --  "stat.txt: work/<path> (...)"; the edits are for the file itself)
        if k.edits[f:match('^(stat[%-a-z]*%.txt): work/') or f] == nil then return false end
    end
    for f, e in pairs(k.edits) do
        local refText = Util.readFile(o.refTree .. '/' .. r.dir .. '/' .. f)
        local testText = Util.readFile(o.testTree .. '/' .. r.dir .. '/' .. f)
        if refText == nil or testText == nil then return false end
        if e.bytes then
            if refText ~= e.bytes.ref or o.imagesDir == nil then return false end
            local img = Util.readFile(o.imagesDir .. '/' .. e.bytes.image)
            if img == nil or testText ~= img:sub(e.bytes.offset + 1, e.bytes.offset + e.bytes.length) then
                return false
            end
        -- (the hunks are recorded without the "\r" that ends every line of
        --  Perl's text-mode output on Windows; both sides lose it alike)
        else
            local ref = splitLines((refText:gsub('\r\n', '\n')))
            local hunks = f:find('^stat[%-a-z]*%.txt$') and resolveMode(e, ref) or e
            if hunks == nil or not replayHunks(hunks, ref, splitLines((testText:gsub('\r\n', '\n')))) then
                return false
            end
        end
    end
    return true
end

-- Form 'upstream-bug' (see the entry fields above).
function Known.matchesUpstreamBug(r, k, o)
    local allowed = { ['stdout.txt'] = true, ['stderr.txt'] = true, ['exit.txt'] = true }
    for _, f in ipairs(r.diffs) do
        if not allowed[f] then return false end
    end
    local refDir = o.refTree .. '/' .. r.dir
    local testDir = o.testTree .. '/' .. r.dir
    local twinDir = o.refTree .. '/' .. r.dir:gsub('[^/]+$', '') .. k.twin
    local function read(dir, f) return Util.readFile(dir .. '/' .. f) end
    -- (the recorded strings end their lines in "\n"; a file whose lines end
    -- in "\r\n" -- Perl's text-mode STDOUT/STDERR on Windows -- gets them
    -- with that line end)
    local function eol(text, s)
        if text:find('\r\n', 1, true) then return (s:gsub('\n', '\r\n')) end
        return s
    end
    -- the expected result: the twin's reference with the recorded replacements
    local expect = {}
    for f in pairs(allowed) do
        local text = read(twinDir, f)
        if text == nil then return false end
        for _, p in ipairs(k.subst) do text = replacePlain(text, eol(text, p[1]), eol(text, p[2])) end
        expect[f] = text
        if read(testDir, f) ~= text then return false end
    end
    -- the reference: exactly exiftool's abort
    local exit = (read(refDir, 'exit.txt') or ''):match('^%s*(%-?%d+)%s*$')
    if exit == nil or exit == '0' then return false end
    local err = read(refDir, 'stderr.txt') or ''
    if err ~= eol(err, table.concat(k.die, '\n') .. '\n') then return false end
    local out = read(refDir, 'stdout.txt')
    if out == nil or expect['stdout.txt']:sub(1, #out) ~= out then return false end
    return true
end

-- Form 'perl-bug' (see the entry fields above): only `file` differs, the
-- line count is the same, and every differing line pair -- at least one --
-- passes the bug's check (with the same line end on both sides).
function Known.matchesPerlBug(r, k, o)
    local bug = Known.PERL_BUGS[k.bug]
    local p = treePerl(o.refTree)
    if bug == nil or p == nil or p.os ~= bug.os or not bug.perls[p.version] then return false end
    if #r.diffs ~= 1 or r.diffs[1] ~= k.file then return false end
    local ref = splitLines(Util.readFile(o.refTree .. '/' .. r.dir .. '/' .. k.file))
    local test = splitLines(Util.readFile(o.testTree .. '/' .. r.dir .. '/' .. k.file))
    if #ref ~= #test then return false end
    local any = false
    for i = 1, #ref do
        if ref[i] ~= test[i] then
            local a, b = (ref[i]:gsub('\r$', '')), (test[i]:gsub('\r$', ''))
            if (#a == #ref[i]) ~= (#b == #test[i]) or not bug.check(k, a, b) then return false end
            any = true
        end
    end
    return any
end

-- Does the difference of result `r` (Compare) have exactly the recorded form
-- `k`? `o.refTree`/`o.testTree` are the two trees.
function Known.matches(r, k, o)
    if k.form == 'upstream-bug' then return Known.matchesUpstreamBug(r, k, o) end
    if k.form == 'upstream-fix' then return Known.matchesUpstreamFix(r, k, o) end
    if k.form == 'perl-bug' then return Known.matchesPerlBug(r, k, o) end
    if #r.diffs ~= 1 or r.diffs[1] ~= k.file then return false end
    local ref = splitLines(Util.readFile(o.refTree .. '/' .. r.dir .. '/' .. k.file))
    local test = splitLines(Util.readFile(o.testTree .. '/' .. r.dir .. '/' .. k.file))
    if k.form == 'missing' then
        local kept = {}
        for _, l in ipairs(ref) do
            if not l:find(k.lines) then kept[#kept + 1] = l end
        end
        if #kept ~= #test then return false end
        for i = 1, #kept do
            if kept[i] ~= test[i] then return false end
        end
        return true
    end
    if k.form == 'hash-order' then return replayHunks(k.hunks, ref, test) end
    if k.form == 'unnamed' then
        if #ref ~= #test then return false end
        local any = false
        for i = 1, #ref do
            if ref[i] ~= test[i] then
                if not ref[i]:find(k.lines) then return false end
                -- (a variable name, or a capture variable such as $7)
                local unnamed, n = ref[i]:gsub('Use of uninitialized value %$[_A-Za-z][_A-Za-z0-9]* in ',
                                               'Use of uninitialized value in ', 1)
                if n == 0 then
                    unnamed = ref[i]:gsub('Use of uninitialized value %$%d+ in ', 'Use of uninitialized value in ', 1)
                end
                if unnamed ~= test[i] then return false end
                any = true
            end
        end
        return any
    end
    -- 'order': same lines, and every line at a changed position is a recorded one
    if #ref ~= #test then return false end
    for i = 1, #ref do
        if ref[i] ~= test[i] and not (ref[i]:find(k.lines) and test[i]:find(k.lines)) then
            return false
        end
    end
    table.sort(ref)
    table.sort(test)
    for i = 1, #ref do
        if ref[i] ~= test[i] then return false end
    end
    return true
end

return Known
