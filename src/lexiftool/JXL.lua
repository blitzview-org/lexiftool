--------------------------------------------------------------------------------
-- File:         lexiftool/JXL.lua
-- Ported from:  lib/Image/ExifTool/JXL.pm
--
-- Description:  Read/write JPEG XL meta information
--
-- Revisions:    2026-12-16 - P. Harvey Created
--
-- References:   https://github.com/libjxl/libjxl
--
-- Port notes:   Complete port of JXL.pm.  The data of a bit stream object
--               (DataPt) is a string when it is read and a carray when it is
--               written; GetSel4 and SetSel4 take their selections as `...`.
--               A segment of jbrdInfo.Segment is { type, payOff, payLen,
--               data } with 1-based indices ($$seg[0] is seg[1]).
--               Deviations from upstream, which loses metadata without a
--               message there (doc/differences.md, "JPEG XL files with JPEG
--               reconstruction data"; marked "upstream:" in the code):
--               - Finish_jbrd copies unchanged boxes with a valid header,
--                 turns metadata it can't store into an error when writing,
--                 skips an empty brob box instead of giving up, honours the
--                 groups excluded from -all= and keeps the Adobe segment as
--                 for a JPEG, merges the extended XMP when
--                 the jbrd box is deleted, and creates EXIF and XMP for a
--                 file without them in that case.
--               - A second jbrd box before the main image is an error when
--                 writing.
--------------------------------------------------------------------------------

local JXL = {}

local ExifTool = require('lexiftool')
local Jpeg2000 = require('lexiftool.Jpeg2000')
local carray = require('carray')
local perl = require('lexiftool.perl')
-- (Writer.pl's routines, loaded on first use like upstream's AUTOLOAD)
local function Writer() return require('lexiftool.Writer') end
local Write = ExifTool.Write
local perlTruthy = ExifTool.perlTruthy
local Get8u = ExifTool.Get8u
local SetByteOrder = ExifTool.SetByteOrder
local substr = perl.substr
local length = perl.length
local unpack = perl.unpack
local ord = perl.ord
local isMatch = perl.isMatch
local isMatchDyn = perl.isMatchDyn
local subst = perl.subst
local int = perl.int
local pack = perl.pack
local chr = perl.chr
local sprintf = perl.sprintf
local join = perl.join
local BrotliCompress = Jpeg2000.BrotliCompress
local BrotliUncompress = Jpeg2000.BrotliUncompress
local Set8u = ExifTool.Set8u

-- (upstream's GetTagTable, a plain function there)
local function GetTagTable(tableName) return ExifTool.GetTagTable(tableName) end

-- ExifTool JXL version (mirror of $Image::ExifTool::JXL::VERSION)
JXL.VERSION = '1.02'

-- (upstream's predeclaration; the sub below assigns to this local)
local ProcessJXLCodestream

-- tag names for metadata box types
local tagName = { Exif = 'EXIF', ['xml '] = 'XMP' }

JXL.Main = {
    GROUPS = { [0] = 'Jpeg2000', [1] = 'JXL', [2] = 'Image' },
    NOTES = 'Information extracted from a JPEG XL codestream.',
    VARS = { ID_FMT = 'none' },
    PROCESS_PROC = false, -- predeclaration, see below for implementation
    ImageWidth = { },
    ImageHeight = { },
    Orientation = {
        Name = 'Orientation',
        PrintConv = {
            [1] = 'Horizontal (normal)',
            [2] = 'Mirror horizontal',
            [3] = 'Rotate 180',
            [4] = 'Mirror vertical',
            [5] = 'Mirror horizontal and rotate 270 CW',
            [6] = 'Rotate 90 CW',
            [7] = 'Mirror horizontal and rotate 90 CW',
            [8] = 'Rotate 270 CW',
        },
    },
}

-- tags extracted from the 'jbrd' box
JXL.jbrd = {
    PROCESS_PROC = false, -- predeclaration, see below for implementation
    WRITE_PROC = false, -- predeclaration, see below for implementation
    GROUPS = { [0] = 'Jpeg2000', [1] = 'JXL', [2] = 'Image' },
    NOTES = [[
        Tags extracted from the JXL JPEG Bitstream Reconstruction Data ('jbrd' box).
        Note that the algorithm for storing metadata in a JXL file changes
        completely if the file contains a jbrd box before the main image.  With
        these files, the main EXIF and XMP are stored in the normal Exif/xml or
        compressed brob boxes only until they reach the size limit of a JPEG
        segment.  Beyond this, extended EXIF and XMP are stored in the compressed
        Brotli stream of the jbrd box, along with JPEG Comments and other APP data
        (except ICC Profiles which are stored in the JPEG XL codestream and not
        writable by ExifTool).

        The ExifTool support for a jbrd-JXL file is thus the same as for a JPEG
        file, and any edits made to the JXL by ExifTool will be propagated to the
        JPEG file if converted back using the djxl utility.

        By default the jbrd box is preserved when deleting all metadata (eg
        C<-all=>). However, the jbrd box itself may be deleted while preserving
        EXIF, XMP and ICC by deleting the JPEGReconstructionData tag (eg.
        C<-JPEGReconstructionData=> on the command line). This deletes the JPEG
        reconstruction data and returns the JXL to a "normal" metadata layout rather
        than the insane jbrd-JXL structure.
    ]],
    VARS = { ID_FMT = 'none' },
    -- (for documentation purposes only)
    JPEGData = { SubDirectory = { TagTable = 'lexiftool.JPEG.Main' } },
    JPEGReconstructionData = {
        Writable = 1,
        Protected = 1,
        KeepWhenDeleteAll = 1,
        WriteCheck = function() return 'May only delete this tag' end,
        Notes = [[
            the existence of this tag in a JXL image indicates that the file carries
            JPEG Bitstream Reconstruction Data, ie. a jbrd box.  This data may be
            deleted while preserving EXIF, XMP and ICC by deleting this tag
        ]],
        ValueConvInv = function(self, val) return self:InverseFileName(val) end,
    },
}

-- the tag that reports 'jbrd' existence and allows deletion
local jbrdExistsTag = JXL.jbrd.JPEGReconstructionData

--------------------------------------------------------------------------------
-- Get bits from current position in data block (least-significant bit first)
-- Inputs: 0) Bits object (Pos,DataPt), 1) number of bits to read
-- Returns: value on success, or 0 on failure and sets Error in bits object
local function GetBits(bits, num)
    if not perlTruthy(num) then return 0 end
    local end_ = int((bits.Pos + num - 1) / 8) -- end byte
    if end_ >= length(bits.DataPt) then
        bits.Pos = bits.Pos + num
        bits.Error = 1
        return 0
    end
    local i = int(bits.Pos / 8)   -- index to current byte in data block
    local b = bits.Pos - i * 8   -- position of current bit (0=lsb, 7=msb)
    bits.Pos = bits.Pos + num
    local byte = Get8u(bits.DataPt, i)
    local val, j = 0, 0
    while true do
        local n = num
        if n + b > 8 then n = 8 - b end -- limit to num bits available in this byte
        num = num - n
        local mask = (0xff << b) & (0xff >> (8 - b - n))
        -- (shift must be positive for Perl < 5.24)
        val = val | (j>b and (byte & mask) << (j-b) or (byte & mask) >> (b-j))
        if num == 0 then break end
        j = j + n   -- number of bits written
        i = i + 1
        byte, b = Get8u(bits.DataPt, i), 0  -- step to next byte
    end
    return val
end
JXL.GetBits = GetBits

--------------------------------------------------------------------------------
-- Set bits at current position in data block (least-significant bit first)
-- Inputs: 0) Bits object (Pos,DataPt), 1) number of bits to set, 2) value
-- Returns: true on success and writes the bit stream to DataPt
local function SetBits(bits, num, val)
    if val >= (1 << num) then bits.Error = 1 return 0 end
    if not perlTruthy(num) then return 1 end
    local i = int(bits.Pos / 8)
    local b = bits.Pos - i * 8
    bits.Pos = bits.Pos + num
    local dataPt = bits.DataPt
    local byte = i < length(dataPt) and Get8u(dataPt, i) or 0
    local j = 0    -- number of bits written
    while true do
        local n = num
        if n + b > 8 then n = 8 - b end     -- num bits to write in this byte
        num = num - n                       -- num bits remaining to write
        local mask = (0xff << b) & (0xff >> (8 - b - n)) -- mask for bits to set
        -- add bits to current byte (shift must be positive for Perl < 5.24)
        byte = byte | (j>b and val >> (j-b) & mask or val << (b-j) & mask)
        if i < length(dataPt) then
            Set8u(byte, dataPt, i)
        else
            dataPt:append(chr(byte))
        end
        if num == 0 then break end
        j = j + n
        i = i + 1
        byte, b = 0, 0      -- start a new byte
    end
    return 1
end
JXL.SetBits = SetBits

--------------------------------------------------------------------------------
-- Skip bits in data block
-- Inputs: 0) Bits object (Pos,DataPt), 1) number of bits to skip
-- Returns: new bit position
local function SkipBits(bits, num)
    bits.Pos = bits.Pos + num
    return bits.Pos
end

--------------------------------------------------------------------------------
-- Read bits with a 4-choice bit selector
-- Inputs: 0) Bits object (Pos,DataPt), 1-4) array refs for [n,offset] selections,
-- Returns: value or 0 on error and sets Error flag
local function GetSel4(bits, ...)
    local a = { ... }
    local sel = GetBits(bits, 2)
    if not a[sel+1] then bits.Error = 1 return 0 end
    local num, add = a[sel+1][1], a[sel+1][2]
    return GetBits(bits, num) + add
end
JXL.GetSel4 = GetSel4

--------------------------------------------------------------------------------
-- Set bits with a 4-choice bit selector
-- Inputs: 0) Bits object (Pos,DataPt), 1-4) selections, 5) value
-- Returns: 1 on success and sets bits in bitstream, otherwise sets $$bits{Error}
local function SetSel4(bits, ...)
    local a = { ... }
    for sel = 0, 3 do
        local num, add = a[sel+1][1], a[sel+1][2]
        if a[5] < add or a[5] >= (1 << num) + add then goto next end
        SetBits(bits, 2, sel)
        SetBits(bits, num, a[5] - add)
        do return 1 end
        ::next::
    end
    bits.Error = 1
    return 0
end
JXL.SetSel4 = SetSel4

--------------------------------------------------------------------------------
-- Copy bits from one bitstream to another
-- Inputs: 0) destination bitstream, 1) source bitstream,
--         2) source start bit (default 0), 3) source end bit (default current Pos)
-- Notes: If bit positions are omitted, copies all bits from source up to current Pos
local function CopyBits(dst, src, pos, end_)
    if pos == nil then pos = 0 end
    if end_ == nil then end_ = src.Pos end
    src.Pos = pos
    while pos < end_ do
        local n = end_ - pos
        if n > 32 then n = 32 end -- copy max 32 bits at once
        SetBits(dst, n, GetBits(src, n))
        pos = pos + n
    end
    if src.Error then dst.Error = 1 end -- propagate errors
end

--------------------------------------------------------------------------------
-- Write 'Exif' and 'xml ' metadata boxes, or compressed 'brob' if specified
-- Inputs: 0) ExifTool ref, 1) output buffer ref, 2) box metadata hash ref
-- Returns: 1 on success
local function WriteMetaBoxes(et, outfile, boxMeta)
    for _, type_ in ipairs({ 'Exif', 'xml ' }) do
        local meta = boxMeta[type_]
        if not meta then goto next end
        local pt = meta.DataPt
        if not pt then goto next end
        local hdr = type_ == 'Exif' and '\0\0\0\0' or ''
        local compress = et.OPTIONS.Compress
        if compress == nil then
            -- default is to keep it compressed if it was in a brob box
            if meta.BoxID == 'brob' then compress = 1 end
        end
        if perlTruthy(compress) then
            local dat = BrotliCompress(et, hdr .. pt, type_)
            if dat ~= nil then
                if not Write(outfile, pack('N',length(dat)+12), 'brob', type_, dat) then return 0 end
                et:VPrint(0, '  Writing Brotli-compressed ' .. tagName[type_] .. '\n')
                goto next
            end
        end
        if not Write(outfile, pack('N',length(pt)+length(hdr)+8), type_, hdr, pt) then return 0 end
        et:VPrint(0, '  Writing ' .. tagName[type_] .. '\n')
        ::next::
    end
    return 1
end

--------------------------------------------------------------------------------
-- Write new jbrd box and associated metadata boxes
-- Inputs: 0) ExifTool ref, 1) output buffer ref, 2) source JPEG ref
-- Returns: 1 on success
local function Write_jbrd(et, outfile, dataPt)
    local dataLen = length(dataPt)
    local jbrd = et.jbrdInfo
    if not perlTruthy(jbrd) then return 0 end
    local jbrdDat, appDat, comDat = carray.new('char'), carray.new('char'), carray.new('char')
    local bits = { Pos = 0, DataPt = jbrdDat } -- new jbrd bitstream
    local appBits = { Pos = 0, DataPt = appDat }
    local comBits = { Pos = 0, DataPt = comDat }
    local payload, comments = carray.new('char'), carray.new('char')
    -- scan through the JPG segments and build APP/COM segment
    local pos = 2 -- (skip JPEG SOI)
    local boxMeta = jbrd.BoxMeta or { }
    local marker
--
-- Iterate through the segments of the edited JPEG, creating bit objects for each
-- section of the jbrd bitstream that may change, and generating a new payload
--
    SetBits(bits, 1, jbrd.GreyFlag)
    while pos+1 < dataLen do
        if substr(dataPt, pos, 1) ~= '\xff' then return 0 end
        marker = ord(substr(dataPt, pos+1, 1))
        pos = pos + 2
        if marker == 0xd9 then break end
        if marker == 0xda then pos = pos + 15 goto next end   -- (ignore SOS)
        -- (only markers 0xfe and 0xe0-0xef remain)
        SetBits(bits, 6, marker - 0xc0)
        do
            local n = dataLen - pos
            if n < 2 then return 0 end -- (internal error)
            local tmp = substr(dataPt, pos, n < 32 and n or 32) -- get start of segment
            n = unpack('n', tmp)
            if pos + n > dataLen then return 0 end
            if marker == 0xfe then
                comments:append(substr(dataPt, pos-1, n+1))
                SetBits(comBits, 16, n) -- (length - 1)
            elseif isMatch(tmp, [[(?s)^..Exif\0\0]]) and not
                (boxMeta.Exif and boxMeta.Exif.DataPt) -- (first one is main)
            then
                local dat = substr(dataPt, pos + 8, n - 8) -- main EXIF
                boxMeta.Exif = boxMeta.Exif or { }
                boxMeta.Exif.DataPt = dat
                SetSel4(appBits, {0,0}, {0,1}, {1,2}, {2,4}, 2)
                -- (interesting: length is calculated as if it is stored as an
                -- unknown APP segment, even though it isn't.  Same for XMP)
                -- +9 for APP 0xe1, size word and "Exif\0\0" header (0xff not stored)
                -- -1 because appLens are stored with as the value - 1
                SetBits(appBits, 16, length(dat) + 9 - 1)
            elseif isMatchDyn(tmp, '(?s)^..' .. ExifTool.xmpAPP1hdr) then
                local hlen = length(ExifTool.xmpAPP1hdr)
                local dat = substr(dataPt, pos + 2 + hlen, n - 2 - hlen) -- main XMP
                boxMeta['xml '] = boxMeta['xml '] or { }
                boxMeta['xml '].DataPt = dat
                SetSel4(appBits, {0,0}, {0,1}, {1,2}, {2,4}, 3)
                SetBits(appBits, 16, length(dat) + 3 + hlen - 1)
            else
                -- extended EXIF/XMP and other unknown APP segments
                payload:append(substr(dataPt, pos-1, n+1))
                SetSel4(appBits, {0,0}, {0,1}, {1,2}, {2,4}, 0)
                SetBits(appBits, 16, n) -- (length - 1)
            end
            pos = pos + n
            if pos+2 > dataLen then return 0 end
        end
        ::next::
    end
    -- add back ICC segments (order doesn't matter -- easiest to just put them last)
    for _, seg in ipairs(jbrd.Segment) do
        if seg[1] ~= 1 then goto next end
        SetBits(bits, 6, 0xee - 0xc0) -- ICC segment
        SetSel4(appBits, {0,0}, {0,1}, {1,2}, {2,4}, 1)
        SetBits(appBits, 16, seg[3] - 1)
        ::next::
    end
    -- add comments after APP segments in payload
    payload:append(comments)
    -- write remaining JPEG markers to list
    for _, mk in ipairs(jbrd.Markers) do
        if mk == 0xd8 or mk == 0xfe or (mk & 0xf0) == 0xe0 then goto next end
        SetBits(bits, 6, mk - 0xc0)
        ::next::
    end
    -- add intermarker and trailer data to jbrd payload
    if jbrd.Intermarkers ~= nil then payload:append(jbrd.Intermarkers) end
    local tailLen = dataLen - pos
    if tailLen ~= 0 then payload:append(substr(dataPt, pos)) end
    -- Brotli-compress the completed payload
    payload = BrotliCompress(et, payload:tostring(), 'jbrd')
    if payload == nil then return 0 end
--
-- Combine all edited fields of the bitstream with the sections of the old
-- bitstream that didn't change, then add the Brotli payload and write to file
--
    local srcBits = { Pos = 0, DataPt = jbrd.DataPt } -- original jbrd bitstream
    local bitPos = jbrd.BitPos      -- list of key bit positions in source bitstream
    CopyBits(bits, appBits)         -- add AppMarker table
    CopyBits(bits, comBits)         -- comment lengths
    -- copy unchanged bits up to tail length
    CopyBits(bits, srcBits, bitPos[1], bitPos[2])
    SetSel4(bits, {0,0}, {8,1}, {16,257}, {22,65793}, tailLen) -- set tail length
    CopyBits(bits, srcBits, bitPos[3], bitPos[4]) -- copy remaining bits
    if bits.Error then return 0 end
    jbrdDat:append(payload)         -- add Brotli-compressed payload stream
    if not Write(outfile, pack('N',length(jbrdDat)+8), 'jbrd', jbrdDat) then return 0 end
    et:VPrint(0, et.INDENT .. 'Rewriting JPEGReconstructionData\n')
--
-- Finally, write the main EXIF and XMP, compressing if required
--
    -- (upstream: ignores the return value, and with it a write error)
    return WriteMetaBoxes(et, outfile, boxMeta)
end

--------------------------------------------------------------------------------
-- (port helper: may an APP segment hold metadata to keep when deleting all?  The
--  exclusion of a group, eg. "-all= --EXIF:all", also excludes its APP segment,
--  and "-all=" doesn't delete Adobe, which decides about the colors of the JPEG)
-- Inputs: 0) DEL_GROUP hash, 1) marker, 2) optional segment (starting with "\xff\xee")
-- Returns: true if it may, and must be left to WriteJPEG
local function KeepSegment(del, marker, dat)
    if not del['APP' .. (marker & 0x0f)] then return true end
    return marker == 0xee and not del.Adobe and (dat == nil or isMatch(dat, [[(?s)^\xff\xee..Adobe]]))
end

--------------------------------------------------------------------------------
-- (port helper: assemble the data of extended XMP segments in the order of
--  their offsets, for the deletion of the jbrd box)
-- Inputs: 0) list of extended XMP segments (starting with "\xff\xe1")
-- Returns: extended XMP, or nil if it isn't complete
local function JoinExtendedXMP(segs)
    local guid, size
    local parts = { }
    for _, dat in ipairs(segs) do
        -- header(79) = marker(2) + length(2) + signature(35) + guid(32) + size(4) + offset(4)
        if length(dat) < 79 then return nil end
        local g = substr(dat, 39, 32)
        local sz, off = unpack('x71 N2', dat)
        if guid and (g ~= guid or sz ~= size) or parts[off] then return nil end
        guid, size = g, sz
        parts[off] = substr(dat, 79)
    end
    local ext = carray.new('char')
    for _ = 1, #segs do
        local part = parts[length(ext)]
        if not part then return nil end
        ext:append(part)
    end
    if length(ext) ~= size then return nil end
    return ext:tostring()
end

--------------------------------------------------------------------------------
-- Finish processing jbrd-related metadata by rebuilding the JPEG then processing it
-- Inputs: 0) ExifTool ref, 1) dirInfo ref
-- Returns: 1 on success
function JXL.Finish_jbrd(et, dirInfo)
    local outfile = dirInfo.OutFile
--
-- We have already processed jbrd and EXIF/XMP, and generated an ExifTool
-- jbrdInfo member with the following elements:
--   DataPt - original jbrd box data
--   Markers - list of JPEG markers
--   BitPos - bit positions: 0) end of comLens, 1/2) start/end of tailLen, 3) bitstream end
--   Intermarkers - intermarker data from uncompressed jbrd payload
--   Trailer - tail data from uncompressed jbrd payload
--   Segment - list of APP/COM segments: [type,payOff,payLen,data]
--   BoxMeta - hash for 'xml ' and 'Exif' box DataPt and BoxID (may be compressed 'brob')
--
    local err
    local oldChanged = et.CHANGED
    local jbrd = et.jbrdInfo
    if not perlTruthy(jbrd) then return 0 end
    local verbose = perlTruthy(et.IsWriting) and 0 or perl.num(et.OPTIONS.Verbose or 0)
    local boxList = { { 'jbrd', jbrd.DataPt } } -- list of boxes to write if nothing changes
    local segments = jbrd.Segment or { }
    -- (upstream: only a warning when writing as well, and the metadata is lost)
    local function WarnOrError(msg)
        if outfile then et:Error(msg) else et:Warn(msg) end
    end
--
-- Construct a JPEG file with metadata from the 'Exif' and 'xml ' boxes
-- and the extended EXIF/XMP and COM segments from the 'jbrd' box Brotli data
--
    local del_jbrd = perlTruthy(et.IsWriting) and Writer().GetNewValueHash(et, jbrdExistsTag)
    local jpg = carray.new('char'):append('\xff\xd8')
    local boxMeta = jbrd.BoxMeta or { }
    local del = et.DEL_GROUP or { }
    local emptyExif, addedLen = false, 0 -- (length of the XMP segment upstream doesn't add)
    for _, type_ in ipairs({ 'Exif', 'xml ' }) do
        local meta = boxMeta[type_]
        if not meta then goto nextType end
        -- (upstream: also deletes if $$del{'*'}, which is redundant for "-all=" but
        --  ignores that this group may be excluded, eg. "-all= --EXIF:all")
        if del[tagName[type_]] then
            et:VPrint(0, '  Deleting ' .. tagName[type_] .. '\n')
            boxMeta[type_] = nil
            et.CHANGED = (et.CHANGED or 0) + 1
        else
            local dataPt = meta.DataPt
            meta.DataPt = nil
            boxList[#boxList + 1] = { meta.BoxID, dataPt }
            if meta.BoxID == 'brob' then
                local payload = substr(dataPt, 4)
                local dat = BrotliUncompress(et, payload, type_)
                -- (upstream: leaves the loop if there are no data as well, which
                --  loses the XMP after an empty Exif box)
                if dat == nil and length(payload) > 0 then break end
                if dat == nil or length(dat) == 0 then
                    emptyExif = type_ == 'Exif'
                    goto nextType
                end
                dataPt = dat
                if verbose > 2 then
                    local n = length(dat)
                    et:VPrint(0, et.INDENT .. " Uncompressed Brotli '" .. type_ .. "' box (" .. n .. ' bytes):\n')
                    et:VerboseDump(dat)
                end
            end
            if length(dataPt) > 65533 and not del_jbrd then
                local str = "Box '" .. type_ .. "' too large for recoverable JPG"
                if outfile then et:Error(str) else et:Warn(str) end
                break
            end
            if type_ == 'Exif' then
                if length(dataPt) < 4 then WarnOrError('Short Exif data') goto nextType end
                local n = unpack('N', dataPt) + 4
                if length(dataPt) < n then WarnOrError('Bad Exif header') goto nextType end
                local len = length(dataPt) + 8 - n
                if del_jbrd then
                    -- deleting jbrd box, so assemble full EXIF
                    local buff = substr(dataPt,n)
                    meta.DataPt = buff
                else
                    if len > 65535 then WarnOrError('Exif too large') break end
                    jpg:append('\xff\xe1' .. pack('n',len) .. 'Exif\0\0' .. substr(dataPt,n))
                end
            elseif del_jbrd then
                meta.DataPt = dataPt
                -- (upstream: sets the ForceWrite tag here, which has no effect on this file
                --  because InitWriteDirs was called already, but on the files written after
                --  it; see below)
            else
                local hdr = ExifTool.xmpAPP1hdr
                local len = length(dataPt) + 2 + length(hdr)
                if len > 65535 then WarnOrError('XMP too large') break end
                jpg:append('\xff\xe1' .. pack('n',len) .. hdr .. dataPt)
                if emptyExif then addedLen = len + 2 end
            end
        end
        -- add (or delete) corresponding extended segments
        do
            local extXMP = { }
            for _, seg in ipairs(segments) do
                -- (upstream: skips all segments if $$del{'*'}, see above)
                if not (seg[1] == 0 and seg[4]) or del['*'] and del[tagName[type_]] then goto nextSeg end
                if not (type_ == 'Exif' and isMatch(seg[4], [[(?s)^\xff\xe1..Exif\0\0]]) or
                    type_ == 'xml ' and isMatchDyn(seg[4], '(?s)^\\xff\\xe1..' .. ExifTool.xmpExtAPP1hdr))
                then
                    goto nextSeg
                end
                if del[tagName[type_]] then
                    et:VPrint(0, '  Deleting extended ' .. tagName[type_] .. '\n')
                    et.CHANGED = (et.CHANGED or 0) + 1
                elseif del_jbrd then
                    -- deleting jbrd box, so assemble EXIF/XMP for separate processing
                    if type_ == 'Exif' then
                        -- (another EXIF, not the continuation of the main one: see below)
                        if isMatch(seg[4], [[(?s)^.{10}(MM\0\x2a|II\x2a\0)]]) then goto nextSeg end
                        meta.DataPt = meta.DataPt .. substr(seg[4], 10)
                    else
                        -- (upstream: appends the segments blindly in file order)
                        extXMP[#extXMP + 1] = seg[4]
                    end
                else
                    jpg:append(seg[4])
                end
                seg[1] = -1 -- (don't write later)
                ::nextSeg::
            end
            if #extXMP > 0 then
                local ext = JoinExtendedXMP(extXMP)
                if ext then
                    meta.DataPt = meta.DataPt .. ext
                    -- (to reassemble into a single packet)
                    et.FORCE_WRITE = et.FORCE_WRITE or { }
                    et.FORCE_WRITE.XMP = 1
                    meta.Extended = 1
                else
                    et:Error('Incomplete extended XMP')
                end
            end
        end
        ::nextType::
    end
--
-- We didn't reconstruct the JPEG if we are deleting the 'jbrd' box.
-- Instead we accumulated the EXIF/XMP together with their extended segments.
-- Process these and write them as standalone 'Exif' and 'xml ' boxes.
--
    if del_jbrd then
        et:VPrint(0, '  Deleting JPEGReconstructionData')
        -- (upstream: silently drops EXIF/XMP segments that don't belong to one of the boxes)
        for _, seg in ipairs(segments) do
            if seg[1] ~= 0 or not seg[4] then goto nextSeg end
            for _, type_ in ipairs({ 'Exif', 'xml ' }) do
                if not del[tagName[type_]] and isMatchDyn(seg[4], '(?s)^\\xff\\xe1..' .. (type_ == 'Exif' and
                    'Exif\\0\\0' or '(' .. ExifTool.xmpAPP1hdr .. '|' .. ExifTool.xmpExtAPP1hdr .. ')'))
                then
                    et:Error("Can't preserve additional " .. tagName[type_] .. ' segment of JPEGReconstructionData')
                end
            end
            ::nextSeg::
        end
        local addDirs = et.ADD_DIRS or { }
        -- we are deleting the 'jbrd' box -- process EXIF/XMP and write without segmenting
        for _, type_ in ipairs({ 'Exif', 'xml ' }) do
            local meta = boxMeta[type_]
            if not meta then goto nextType end
            if not meta.DataPt then goto nextType end
            do
                local dirInfo2 = { DirName = tagName[type_], DataPt = meta.DataPt }
                local tbl, proc
                if type_ == 'Exif' then
                    tbl = GetTagTable('lexiftool.Exif.Main')
                    proc = ExifTool.WriteTIFF
                else
                    tbl = GetTagTable('lexiftool.XMP.Main')
                end
                local dat = Writer().WriteDirectory(et, dirInfo2, tbl, proc)
                if dat == nil and meta.Extended then et:Error('Error assembling extended XMP') end
                local pt = dat ~= nil and dat or meta.DataPt
                if length(pt) == 0 then boxMeta[type_] = nil goto nextType end
                meta.DataPt = pt
            end
            ::nextType::
        end
        -- (upstream: ignores the return value, and with it a write error)
        if WriteMetaBoxes(et, outfile, boxMeta) == 0 then et:Error('Write error') end
        -- (upstream: new EXIF/XMP is silently not written if the file has none before the main
        --  image or if it is being replaced; have CreateNewBoxes add it as for any other JXL)
        local addExif = addDirs.IFD0 and not (boxMeta.Exif and boxMeta.Exif.DataPt)
        local addXMP = addDirs.XMP and not (boxMeta['xml '] and boxMeta['xml '].DataPt)
        if addExif or addXMP then
            Writer().InitWriteDirs(et, Jpeg2000.jxlMap)
            et.AddJp2Dirs = { Exif = addExif and 'JP2' or nil, ['xml '] = addXMP and 'JP2' or nil }
        end
        et.CHANGED = (et.CHANGED or 0) + 1
        et.jbrdInfo = 0
        return 1
    end
--
-- Continue rebuilding JPEG
--
    -- add/delete comment segments
    local deleted = { }
    for _, seg in ipairs(segments) do
        if seg[1] ~= 'COM' then goto next end
        -- (upstream: also deletes if $$del{'*'}, see above; same for the trailer below)
        if del.File then deleted.COM = 1 goto next end
        jpg:append(seg[4] or '')
        ::next::
    end
    -- add/delete remaining APP segments
    for _, seg in ipairs(segments) do
        if seg[1] ~= 0 then goto next end
        -- (upstream: deletes all of them if $$del{'*'}; here a segment with an excluded group or
        --  the protected Adobe segment is left to WriteJPEG)
        if del['*'] and not (seg[4] and KeepSegment(del, ord(substr(seg[4], 1, 1)), seg[4])) then
            deleted.APP = 1
            goto next
        end
        jpg:append(seg[4] or '')
        ::next::
    end
    if next(deleted) then
        local str = join(' and ', { perl.reverse(table.unpack(perl.sort(perl.keys(deleted)))) })
        et:VPrint(0, '  Deleting ' .. str .. ' segments\n')
        et.CHANGED = (et.CHANGED or 0) + 1
    end
    -- finish the JPG file (dummy SOS is necessary to trigger scan for trailers)
    jpg:append('\xff\xda\x00\x0c\x03\x01\x00\x02\x11\x03\x11\x00\x3f\x00\xb3\x00\x1f\xff\xd9')
    if jbrd.Trailer ~= nil then -- add trailer
        if del.Trailer then
            et:VPrint(0, '  Deleting Trailer\n')
            et.CHANGED = (et.CHANGED or 0) + 1
        else
            jpg:append(jbrd.Trailer)
        end
        jbrd.Trailer = nil
    end
    jpg = jpg:tostring()
    local dirInfo2 = { DataPt = jpg, DirName = 'jbrd' }
    -- (Perl's `local`, restored below)
    local compact = et.OPTIONS.Compact or { }
    local saveFILE_TYPE, savePROCESSED, saveINDENT = et.FILE_TYPE, et.PROCESSED, et.INDENT
    local savePATH, saveNoPadding = et.PATH, compact.NoPadding
    local saveHash = rawget(et, 'ImageDataHash')
    et.FILE_TYPE = 'JPEG'
    et.PROCESSED = { }
    et.INDENT = '  '

    local success, e = pcall(function()
        if outfile then
            dirInfo2.RAF = require('lexiftool.RandomAccess'):new(jpg)
            local outJpeg = carray.new('char')
            dirInfo2.OutFile = { value = outJpeg }
            -- temporarily set Compact NoPadding flag if this will be Brotli-compressed
            et.OPTIONS.Compact = compact
            if perlTruthy(et.OPTIONS.Compress) or boxMeta['xml '] and boxMeta['xml '].BoxID == 'brob' then
                compact.NoPadding = 1
            end
            et.PATH = { 'JPEG' }
            et:VPrint(0,'---- Reconstructed JPEG ----\n')
            if Writer().WriteJPEG(et, dirInfo2) ~= 1 then err = 1 end
            outJpeg = dirInfo2.OutFile.value
            et:VPrint(0,'----------------------------\n')
            if oldChanged == et.CHANGED then
                -- nothing changed, so copy original jbrd/Exif/xml boxes
                for _, box in ipairs(boxList) do
                    -- (upstream: writes the type before the length, and the length without the 8 bytes
                    --  of the box header, which makes the rest of the file unreadable)
                    if not Write(outfile, pack('N',length(box[2])+8), box[1], box[2]) then err = 1 end
                end
            else
                boxList = nil -- free some memory
                -- generate new jbrd from this JPEG and write jbrd/Exif/xml boxes
                if Write_jbrd(et, outfile, outJpeg) == 0 then et:Error('Error writing jbrd box') end
            end
            if err then et:Error('Write error') end
        elseif length(jpg) > 21 then   -- does JPEG contain any metadata?
            et.jbrdInfo = 0 -- (in case JPEG contains embedded Jpeg2000 information)
            et.PATH = { 'JPEG' }
            -- (ImageDataHash includes the dummy scan of this JPEG; leave it out where upstream
            --  finds no metadata and doesn't build the JPEG, to get the same hash)
            if length(jpg) - addedLen <= 21 then et.ImageDataHash = nil end
            et:VPrint(0,'---- Reconstructed JPEG ----\n')
            et:ProcessJPEG(dirInfo2)
            et:VPrint(0,'----------------------------\n')
        else
            et:VPrint(0,'  | |  (no metadata for reconstructed JPEG)\n')
        end
    end)
    et.FILE_TYPE, et.PROCESSED, et.INDENT = saveFILE_TYPE, savePROCESSED, saveINDENT
    et.PATH, compact.NoPadding = savePATH, saveNoPadding
    et.ImageDataHash = saveHash
    if not success then error(e, 0) end
    et.jbrdInfo = 0    -- process the rest of the file normally
    return 1
end

--------------------------------------------------------------------------------
-- Read JPEG reconstruction data ('jbrd' box)
-- Inputs: 0) ExifTool ref, 1) dirInfo ref, 2) tag table ref (not used)
-- Returns: 1 on success
function JXL.Process_jbrd(et, dirInfo, tagTbl)
    if not et then return 1 end -- (dummy access to load the module)
    local isWriting = perlTruthy(et.IsWriting)
    local jbrd = et.jbrdInfo
    if not perlTruthy(jbrd) then return 0 end
    local bits = { DataPt = dirInfo.DataPt, Pos = 0 }
    local numMarkers = { [0xe0]=0, [0xfe]=0, [0xda]=0, [0xff]=0 }
    local markers, jpgSeg, jbrdBitPos = { }, { }, { }
    local numComp, verbose
--
-- Read the jbrd bitstream
--
    if isWriting then
        verbose = 0
        -- (upstream: the last jbrd box silently replaces the ones before)
        if jbrd.DataPt then et:Error('Multiple jbrd boxes before main image') end
    else
        verbose = perl.num(et.OPTIONS.Verbose or 0)
        et:VerboseDir('JPEGReconstructionData')
        et:HandleTag(tagTbl, 'JPEGReconstructionData', 'Exists')
    end
    jbrd.GreyFlag = GetBits(bits, 1)
    while true do
        local marker = 0xc0 + GetBits(bits, 6)
        perl.push(markers, marker)
        if marker == 0xd9 or bits.Error then break end
        if (marker & 0xf0) == 0xe0 then marker = 0xe0 end
        numMarkers[marker] = (numMarkers[marker] or 0) + 1
    end
    if verbose ~= 0 then
        local names = { [0xff] = '0xff' }
        for i = 1, 15 do names[0xe0 + i] = 'APP' .. i end
        local m = perl.map(function(k) return ExifTool.jpegMarker[k] or names[k] or 'UNK' end, markers)
        et:VPrint(0, et.INDENT .. 'JPEG Markers: ' .. join(' ', m) .. '\n')
    end
    local payLen = 0
    for _ = 1, numMarkers[0xe0] do
        -- type: 0=unknown, 1=ICC, 2=EXIF, 3=XMP
        local type_ = GetSel4(bits, {0,0}, {0,1}, {1,2}, {2,4})
        local len = GetBits(bits, 16) + 1 -- stored data length (0xff not stored)
        -- unknown app segments are stored in jbrd payload
        perl.push(jpgSeg, { type_, payLen, len })
        if verbose ~= 0 then
            local str = ({ [0]='APP', [1]='ICC', [2]='EXIF', [3]='XMP' })[type_] or type_
            local pstr = type_ == 0 and ' pos=' .. payLen or ''
            et:VPrint(1, sprintf('%s%s segment:%s len=%d\n',et.INDENT,str,pstr,len))
        end
        if type_ == 0 then payLen = payLen + len end
    end
    for _ = 1, numMarkers[0xfe] do
        local len = GetBits(bits, 16) + 1    -- comment length(s)
        perl.push(jpgSeg, { 'COM', payLen, len })
        if verbose ~= 0 then et:VPrint(1, sprintf('%sCOM segment: pos=0x%x len=%d\n',et.INDENT,payLen,len)) end
        payLen = payLen + len
    end
    perl.push(jbrdBitPos, bits.Pos)     -- 0) bit position at end of COM lengths
    local numQuant = GetBits(bits, 2) + 1
    SkipBits(bits, 4 * numQuant)        -- skip quantTables
    local compType = GetBits(bits, 2)
    if compType == 3 then
        numComp = GetBits(bits, 2) + 1
        SkipBits(bits, 8 * numComp) -- component ID's
    elseif compType == 0 then
        numComp = 1
    else
        numComp = 3
    end
    SkipBits(bits, 2 * numComp)         -- skip component Q indices
    local numHuff = GetSel4(bits, {0,4}, {3,2}, {4,10}, {6,26})
    for _ = 1, numHuff do
        SkipBits(bits, 4)    -- ac,id,last
        local sum = 0
        for _ = 1, 17 do sum = sum + GetSel4(bits, {0,0}, {0,1}, {3,2}, {8,0}) end --FUCK ME! 17, not 16!!
        for _ = 1, sum do GetSel4(bits, {2,0}, {2,4}, {4,8}, {8,1}) end
    end
    for _ = 1, numMarkers[0xda] do
        local numComps = GetBits(bits, 2) + 1
        SkipBits(bits, 20 + 6 * numComps) -- skip a bunch of crap
        GetSel4(bits, {0,0}, {0,1}, {0,2}, {3,3})
    end
    if numMarkers[0xdd] then SkipBits(bits, 16) end
    for _ = 1, numMarkers[0xda] do
        local numReset = GetSel4(bits, {0,0}, {2,1}, {4,4}, {16,20})
        for _ = 1, numReset do GetSel4(bits, {0,0}, {3,1}, {5,9}, {28,41}) end
        local extraRuns = GetSel4(bits, {0,0}, {2,1}, {4,4}, {16,20})
        for _ = 1, extraRuns do
            GetSel4(bits, {0,1}, {2,2}, {4,5}, {8,20})
            GetSel4(bits, {0,0}, {3,1}, {5,9}, {28,41})
        end
    end
    local interLen = 0
    for _ = 1, numMarkers[0xff] do
        interLen = interLen + GetBits(bits, 16)
    end
    payLen = payLen + interLen
    perl.push(jbrdBitPos, bits.Pos)     -- 1) bit position at start of tailLen
    local tailLen = GetSel4(bits, {0,0}, {8,1}, {16,257}, {22,65793})
    perl.push(jbrdBitPos, bits.Pos)     -- 2) bit position at end of tailLen
    payLen = payLen + tailLen
    if GetBits(bits,1) ~= 0 then SkipBits(bits, GetBits(bits,24)) end -- skip any padding
    perl.push(jbrdBitPos, bits.Pos)     -- 3) bit position at end of bitstream
    local pos = int((bits.Pos + 7) / 8)
    if verbose > 1 then
        et:VPrint(1, et.INDENT .. 'Num quantization tables: ' .. numQuant .. '\n')
        et:VPrint(1, et.INDENT .. 'Num Huffman tables: ' .. numHuff .. '\n')
        et:VPrint(1, et.INDENT .. 'Intermarker data length: ' .. interLen .. '\n')
        et:VPrint(1, et.INDENT .. 'Tail data length: ' .. tailLen .. '\n')
        et:VPrint(1, et.INDENT .. 'Bitstream size: ' .. bits.Pos .. ' bits (' .. pos .. ' bytes)\n')
    end
--
-- Extract data from the Brotli-compressed stream:
--   1) Unknown app markers
--   2) COM segments
--   3) intermarkers
--   4) tail data
--
    local more = length(dirInfo.DataPt) - pos
    if bits.Error or more < 1 or more == 1 and payLen ~= 0 then
        local str = 'Error parsing jbrd bitstream'
        if isWriting then et:Error(str) else et:Warn(str) end
    end
    if verbose > 1 then
        et:VPrint(1, et.INDENT .. 'Compressed jbrd payload (' .. more .. ' bytes):\n')
        et:VerboseDump(dirInfo.DataPt, { Start = pos, Base = dirInfo.Base })
    end
    jbrd.Segment = jpgSeg
    if isWriting then
        -- save necessary information for rewriting this box
        jbrd.DataPt = dirInfo.DataPt
        jbrd.Markers = markers
        jbrd.BitPos = jbrdBitPos
    end
    -- all done here unless we need to uncompress any of the payload
    if not (payLen > interLen or isWriting and interLen ~= 0) then return 1 end
    -- special case: no need to uncompress if no intermarkers and deleting all metadata
    -- (upstream: also if there are segments to keep, which are lost then)
    if isWriting and et.DEL_GROUP['*'] and interLen == 0 then
        local keep = not (et.DEL_GROUP.File and et.DEL_GROUP.Trailer)
        for _, marker in ipairs(markers) do
            keep = keep or (marker & 0xf0) == 0xe0 and KeepSegment(et.DEL_GROUP, marker)
        end
        if not keep then return 1 end
    end

    local dat = BrotliUncompress(et, substr(dirInfo.DataPt, pos), 'jbrd', payLen)
    if dat == nil then et.jbrdInfo = 0 return 0 end
    local len = length(dat)
    if verbose > 1 then
        et:VPrint(1, et.INDENT .. 'Uncompressed jbrd payload (' .. len .. ' bytes):\n')
        et:VerboseDump(dat)
    end
    if len ~= payLen then
        local str = 'Incorrect jbrd payload size (found ' .. len .. ' bytes, expected ' .. payLen .. ')'
        if isWriting then et:Error(str) else et:Warn(str) end
        return 0
    end
    -- extract necessary information from Brotli stream for later processing
    -- (wait until after we have the main EXIF/XMP)
    for _, seg in ipairs(jpgSeg) do
        if not (seg[1] == 0 or seg[1] == 'COM') then goto next end
        -- (contrary to documentation, COM segment data begins with 0xfe)
        seg[4] = '\xff' .. substr(dat, seg[2], seg[3])
        if verbose > 1 then
            local str = seg[1] ~= 0 and 'COM' or 'APP'
            et:VPrint(1, sprintf('%s%s data: pos=0x%x len=%d\n',et.INDENT,str,seg[2],seg[3]))
            et:VerboseDump(seg[4], { Start = 1, Addr = seg[2] })
        end
        ::next::
    end
    if interLen ~= 0 and (isWriting or verbose > 1) then
        local pos2 = payLen - tailLen - interLen
        jbrd.Intermarkers = substr(dat, pos2, interLen)
        if verbose > 1 then
            et:VPrint(1, sprintf('%sIntermarker data: pos=0x%x len=%d\n',et.INDENT,pos2,interLen))
            et:VerboseDump(jbrd.Intermarkers, { Addr = pos2 })
        end
    end
    if tailLen ~= 0 then
        jbrd.Trailer = substr(dat, payLen-tailLen, tailLen)
        if verbose > 1 then
            local pos2 = payLen - tailLen
            et:VPrint(1, sprintf('%sTail data: pos=0x%x len=%d\n',et.INDENT,pos2,tailLen))
            et:VerboseDump(jbrd.Trailer, { Addr = pos2 })
        end
    end
    return 1
end

--------------------------------------------------------------------------------
-- Extract parameters from JPEG XL codestream
-- Inputs: 0) ExifTool ref, 1) dirInfo ref (with DataPt), 2) optional tag table ref
-- Returns: 1 on success
function ProcessJXLCodestream(et, dirInfo, tagTbl)
    local dataPt = dirInfo.DataPt

    if not isMatch(dataPt, [[^(\0\0\0\0)?\xff\x0a]]) then -- validate codestream
        return tagTbl and 1 or 0 -- fail if it was a JXL codestream file
    end
    -- ignore if already extracted (ie. subsequent jxlp boxes)
    if et.ProcessedJXLCodestream then return 1 end
    et.ProcessedJXLCodestream = 1
    et:VerboseDir('JXLCodestream')
    -- work with first 64 bytes of codestream data
    -- (and add padding if necessary to avoid unpacking past end of data)
    local dat
    if length(dataPt) > 64 then
        dat = substr(dataPt, 0, 64)
    elseif length(dataPt) < 18 then
        dat = dataPt .. ('\0'):rep(18) -- (so we'll have a minimum 14 bytes to work with)
    else
        dat = dataPt
    end
    dat = subst(dat, [[(?s)^\0\0\0\0]], '')  -- remove jxlp header word
    local bits = {
        DataPt = dat,
        Pos    = 16, -- (start at bit 16)
    }
    local x, y
    local small = GetBits(bits, 1)
    if small ~= 0 then
        y = (GetBits(bits, 5) + 1) * 8
    else
        y = GetSel4(bits, {9,1}, {13,1}, {18,1}, {30,1})
    end
    local ratio = GetBits(bits, 3)
    if ratio > 0 then
        -- (inner pairs 1-based: $$r[0] is r[1])
        local r = ({ [0] = {1,1},{12,10},{4,3},{3,2},{16,9},{5,4},{2,1} })[ratio-1]
        x = int(y * r[1] / r[2])
    elseif small ~= 0 then
        x = (GetBits(bits, 5) + 1) * 8
    else
        x = GetSel4(bits, {9,1}, {13,1}, {18,1}, {30,1})
    end
    if not tagTbl then tagTbl = GetTagTable('lexiftool.JXL.Main') end
    et:HandleTag(tagTbl, 'ImageWidth', x)
    et:HandleTag(tagTbl, 'ImageHeight', y)
    local orientation = 1
    if GetBits(bits, 1) == 0 and GetBits(bits, 1) ~= 0 then orientation = GetBits(bits, 3) + 1 end
    et:HandleTag(tagTbl, 'Orientation', orientation)
    return 1
end
JXL.ProcessJXLCodestream = ProcessJXLCodestream

--------------------------------------------------------------------------------
-- Read/write meta information in a JPEG XL image
-- Inputs: 0) ExifTool object reference, 1) dirInfo reference
-- Returns: 1 on success, 0 if this wasn't a valid JPEG XL file, -1 on write error
function JXL.ProcessJXL(et, dirInfo)
    local raf = dirInfo.RAF
    local outfile = dirInfo.OutFile
    local n, hdr, buff

    n, hdr = raf:Read(12)
    if n ~= 12 then return 0 end
    if hdr == '\0\0\0\x0cJXL \x0d\x0a\x87\x0a' then
        -- JPEG XL in ISO BMFF container
        et.IsJXL = 1
    elseif isMatch(hdr, [[^\xff\x0a]]) then
        -- JPEG XL codestream
        if outfile then
            if perlTruthy(et.OPTIONS.IgnoreMinorErrors) then
                et:Warn('Wrapped JXL codestream in ISO BMFF container')
            else
                et:Error('Will wrap JXL codestream in ISO BMFF container for writing',1)
                return 0
            end
            et.IsJXL = 2
            local buff2 = '\0\0\0\x0cJXL \x0d\x0a\x87\x0a\0\0\0\x14ftypjxl \0\0\0\0jxl '
            -- add metadata to empty ISO BMFF container
            dirInfo.RAF = require('lexiftool.RandomAccess'):new(buff2)
        else
            et:SetFileType('JXL Codestream','image/jxl', 'jxl')
            -- (rawget: the member, not the method of that name)
            if rawget(et, 'ImageDataHash') and raf:Seek(0,0) then
                et:ImageDataHash(raf, nil, 'JXL')
            end
            return ProcessJXLCodestream(et, { DataPt = hdr })
        end
    else
        return 0
    end
    if not raf:Seek(0,0) then et:Error('Seek error') return 0 end

    -- quickly scan ahead to first jxlc or main jxlp to see if jbrd box exists
    while true do
        n, buff = raf:Read(8)
        if n ~= 8 then break end
        local boxLen = unpack('N', buff) - 8 -- length of box payload
        local boxID = substr(buff, 4, 4)
        if boxID == 'jxlc' then break end
        if boxLen == -7 then
            n, buff = raf:Read(8)
            if n ~= 8 then break end
            local hi, lo = unpack('N2', buff)
            if hi ~= 0 then et:Warn("Can't currently handle JPEG 2000 boxes > 4 GB") break end
            boxLen = lo - 16        -- length of remaining box data
        end
        if boxLen < 0 then break end
        if boxID == 'jbrd' then
            et.jbrdInfo = { }
        elseif boxID == 'jxlp' then
            if boxLen <= 1 then break end
            n, buff = raf:Read(1)
            if n == 0 then break end
            if ord(buff) & 0x80 ~= 0 then break end
            if not raf:Seek(boxLen - 1, 1) then break end
            goto nextBox
        end
        if not raf:Seek(boxLen, 1) then break end -- skip box data
        ::nextBox::
    end
    if not raf:Seek(0,0) then et:Error('Seek error') return 0 end

    local success = Jpeg2000.ProcessJP2(et, dirInfo)

    if outfile and success > 0 and et.IsJXL == 2 then
        -- attach the JXL codestream box to the ISO BMFF file
        if not raf:Seek(0,2) then return -1 end
        local size = raf:Tell()
        if not raf:Seek(0,0) then return -1 end
        SetByteOrder('MM')
        if not Write(outfile, ExifTool.Set32u(size + 8), 'jxlc') then return -1 end
        while true do
            n, buff = raf:Read(65536)
            if n == 0 then break end
            if not Write(outfile, buff) then return -1 end
        end
    end
    return success
end

JXL.Main.PROCESS_PROC = ProcessJXLCodestream
JXL.jbrd.PROCESS_PROC = JXL.Process_jbrd
JXL.jbrd.WRITE_PROC = JXL.Process_jbrd

return JXL
