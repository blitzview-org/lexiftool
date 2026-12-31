--------------------------------------------------------------------------------
-- File:         lexiftool/PLIST.lua
-- Ported from:  lib/Image/ExifTool/PLIST.pm
--
-- Description:  Read Apple PLIST information
--
-- Revisions:    2013-02-01 - P. Harvey Created
--
-- References:   1) http://www.apple.com/DTDs/PropertyList-1.0.dtd
--               2) http://opensource.apple.com/source/CF/CF-550/CFBinaryPList.c
--
-- Notes:      - Sony MODD files also use XML PLIST format, but with a few quirks
--
--             - Decodes both the binary and XML-based PLIST formats
--
-- Port notes: - the CompressedPLIST path (raw-deflated adjustmentData of an
--               AAE file) inflates through ExifTool.rawinflate, the
--               IO::Uncompress::RawInflate equivalent.
--             - ExtractObject returns a binary-PLIST dict as a Lua table
--               that a weak-keyed lookup marks (Perl tells it from an
--               array by `ref $val eq 'HASH'`; PLIST.isDict answers that
--               for other modules), binary data as the box
--               `{ ref = 'SCALAR', value = ... }`.  The tag IDs built
--               from dict keys are strings, as Perl hash keys are.
--------------------------------------------------------------------------------

local ExifTool = require('lexiftool')
local perlTruthy = require('lexiftool.perl').truthy
local perlNum = require('lexiftool.perl').num
local XMP = require('lexiftool.XMP')
local substr = require('lexiftool.perl').substr
local length = require('lexiftool.perl').length
local uc = require('lexiftool.perl').uc
local ucfirst = require('lexiftool.perl').ucfirst
local isMatch = require('lexiftool.perl').isMatch
local pack = require('lexiftool.perl').pack
local perl = require('lexiftool.perl')
local ord, unpack, tr, subst = perl.ord, perl.unpack, perl.tr, perl.subst
local at, push, perlStr = perl.at, perl.push, perl.str
local AddTagToTable = ExifTool.AddTagToTable

local PLIST = {}

local ExtractObject, Get24u -- (predeclarations, see below for implementation)

-- access routines to read various-sized integer/real values (add 0x100 to size for reals)
local readProc = {
    [1] = ExifTool.Get8u,
    [2] = ExifTool.Get16u,
    [3] = false, -- predeclaration, see below for implementation
    [4] = ExifTool.Get32u,
    [8] = ExifTool.Get64u,
    [0x104] = ExifTool.GetFloat,
    [0x108] = ExifTool.GetDouble,
}

-- recognize different types of PLIST files based on certain tags
local plistType = {
    adjustmentBaseVersion = 'AAE',
}

-- PLIST tags (generated on-the-fly for most tags)
PLIST.Main = {
    GROUPS = { [0] = 'PLIST', [1] = 'XML', [2] = 'Document' },
    VARS = { LONG_TAGS = 18 },
    NOTES = [[
        Apple Property List tags.  ExifTool reads both XML and binary-format PLIST
        files, and will extract any existing tags even if they aren't listed below.
        These tags belong to the family 0 "PLIST" group, but family 1 group may be
        either "XML" or "PLIST" depending on whether the format is XML or binary.
    ]],
    --
    -- tags found in PLIST information of QuickTime iTunesInfo iTunMOVI atom (ref PH)
    --
    ['cast//name'] = { Name = 'Cast', List = 1 },
    ['directors//name'] = { Name = 'Directors', List = 1 },
    ['producers//name'] = { Name = 'Producers', List = 1 },
    ['screenwriters//name'] = { Name = 'Screenwriters', List = 1 },
    ['codirectors//name'] = { Name = 'Codirectors', List = 1 },
    ['studio//name'] = { Name = 'Studio', List = 1 },
    --
    -- tags found in MODD files (ref PH)
    --
    ['MetaDataList//DateTimeOriginal'] = {
        Name = 'DateTimeOriginal',
        Description = 'Date/Time Original',
        Groups = { [2] = 'Time' },
        -- Sony uses a "real" here -- number of days since Dec 31, 1899
        ValueConv = function(_self, val) if ExifTool.IsFloat(val) then return ExifTool.ConvertUnixTime((val - 25569) * 24 * 3600) end return val end,
        PrintConv = function(self, val) return self:ConvertDateTime(val) end,
    },
    ['MetaDataList//Duration'] = {
        Name = 'Duration',
        Groups = { [2] = 'Video' },
        PrintConv = function(_self, val) return ExifTool.ConvertDuration(val) end,
    },
    ['MetaDataList//Geolocation/Latitude'] = {
        Name = 'GPSLatitude',
        Groups = { [2] = 'Location' },
        PrintConv = function(self, val) return require('lexiftool.GPS').ToDMS(self, val, 1, 'N') end,
    },
    ['MetaDataList//Geolocation/Longitude'] = {
        Name = 'GPSLongitude',
        Groups = { [2] = 'Location' },
        PrintConv = function(self, val) return require('lexiftool.GPS').ToDMS(self, val, 1, 'E') end,
    },
    ['MetaDataList//Geolocation/MapDatum'] = {
        Name = 'GPSMapDatum',
        Groups = { [2] = 'Location' },
    },
    -- slow motion stuff found in AAE files
    ['slowMotion/regions/timeRange/start/flags'] = {
        Name = 'SlowMotionRegionsStartTimeFlags',
        PrintConv = { BITMASK = {
            [0] = 'Valid',
            [1] = 'Has been rounded',
            [2] = 'Positive infinity',
            [3] = 'Negative infinity',
            [4] = 'Indefinite',
        } },
    },
    ['slowMotion/regions/timeRange/start/value'] = 'SlowMotionRegionsStartTimeValue',
    ['slowMotion/regions/timeRange/start/timescale'] = 'SlowMotionRegionsStartTimeScale',
    ['slowMotion/regions/timeRange/start/epoch'] = 'SlowMotionRegionsStartTimeEpoch',
    ['slowMotion/regions/timeRange/duration/flags'] = {
        Name = 'SlowMotionRegionsDurationFlags',
        PrintConv = { BITMASK = {
            [0] = 'Valid',
            [1] = 'Has been rounded',
            [2] = 'Positive infinity',
            [3] = 'Negative infinity',
            [4] = 'Indefinite',
        } },
    },
    ['slowMotion/regions/timeRange/duration/value'] = 'SlowMotionRegionsDurationValue',
    ['slowMotion/regions/timeRange/duration/timescale'] = 'SlowMotionRegionsDurationTimeScale',
    ['slowMotion/regions/timeRange/duration/epoch'] = 'SlowMotionRegionsDurationEpoch',
    ['slowMotion/regions'] = 'SlowMotionRegions',
    ['slowMotion/rate'] = 'SlowMotionRate',
    -- buried deep in live photo .mov file
    LivePhotoMetadataSetupDataVersion = {},
    ['SystemVersion/ProductBuildVersion'] = 'ProductBuildVersion',
    ['SystemVersion/ProductName'] = 'ProductName',
    ['SystemVersion/ProductVersion'] = 'ProductVersion',
    ['FrameworkVersions/CoreMotion'] = 'CoreMotionVersion',
    ['FrameworkVersions/CMCaptureCore'] = 'CMCaptureCoreVersion',
    ['FrameworkVersions/H16ISPServices'] = 'H16ISPServicesVersion',
    ['FrameworkVersions/CoreMedia'] = 'CoreMediaVersion',
    XMLFileType = {
        -- recognize MODD files by their content
        RawConv = function(self, val)
            if val == 'ModdXML' and self.FILE_TYPE == 'XMP' then
                self:OverrideFileType('MODD')
            end
            return val
        end,
    },
    adjustmentData = { -- AAE file
        Name = 'AdjustmentData',
        CompressedPLIST = 1,
        SubDirectory = { TagTable = 'lexiftool.PLIST.Main' },
    },
}

--------------------------------------------------------------------------------
-- We found a PLIST XML property name/value
-- Inputs: 0) ExifTool object ref, 1) tag table ref
--         2) array of XML property names (last is current property)
--         3) property value, 4) attribute table (not used here)
-- Returns: 1 if valid tag was found
--------------------------------------------------------------------------------
function PLIST.FoundTag(et, tagTablePtr, props, val, _attrs)
    if #props == 0 then return 0 end
    local verbose = et:Options('Verbose')
    local keys = et.PListKeys
    if not keys then
        keys = {}
        et.PListKeys = keys
    end

    local prop = props[#props]
    if perlNum(verbose) > 1 then
        et:VPrint(0, et.INDENT, '[', table.concat(props, '/'), ' = ',
                  et:Printable(val), ']\n')
    end
    -- un-escape XML character entities
    val = XMP.UnescapeXML(val)

    -- handle the various PLIST properties
    if prop == 'data' then
        if isMatch(val, [[^[0-9a-f]+$]]) and (length(val) & 0x01) == 0 then
            -- MODD files use ASCII-hex encoded "data"...
            local buff = pack('H*', val)
            val = { ref = 'SCALAR', value = buff }
        else
            -- ...but the PLIST DTD specifies Base64 encoding
            val = { ref = 'SCALAR', value = XMP.DecodeBase64(val) }
        end
    elseif prop == 'date' then
        val = XMP.ConvertXMPDate(val)
    elseif prop == 'true' or prop == 'false' then
        val = ucfirst(prop)
    else
        -- convert from UTF8 to ExifTool Charset
        val = et:Decode(val, 'UTF8')
        if prop == 'key' then
            if #props <= 3 then -- top-level key should be plist/dict/key
                keys = { val }
                et.PListKeys = keys
            else
                -- save key names to be used in tag name
                while #keys < #props - 3 do keys[#keys + 1] = '' end
                while #keys > #props - 2 do table.remove(keys) end
                keys[#props - 2] = val
            end
            return 0
        end
    end

    if #keys == 0 then return 0 end -- can't store value if no associated key

    local tag = table.concat(keys, '/') -- generate tag ID from 'key' values
    local tagInfo
    if not ExifTool.specialTags[tag] then tagInfo = tagTablePtr[tag] end
    if not tagInfo then
        if perlTruthy(verbose) then et:VPrint(0, et.INDENT, '[adding ' .. tag .. ']\n') end
        -- generate tag name from ID
        local name = tag
        name = name:gsub('^MetaDataList//', '') -- shorten long MODD metadata tag names
        name = name:gsub('//name$', '') -- remove unnecessary MODD "name" property
        name = name:gsub('([^A-Za-z])([a-z])', function(a, b) return a .. uc(b) end) -- capitalize words
        name = name:gsub('[^%-_a-zA-Z0-9]', '') -- remove illegal characters
        tagInfo = { Name = ucfirst(name), List = 1 }
        if prop == 'date' then
            tagInfo.Groups = { [2] = 'Time' }
            tagInfo.PrintConv = function(self, v) return self:ConvertDateTime(v) end
        end
        ExifTool.AddTagToTable(tagTablePtr, tag, tagInfo)
    end
    -- allow list-behaviour only for consecutive tags with the same ID
    if et.LastPListTag and et.LastPListTag ~= tagInfo then
        et.LIST_TAGS[et.LastPListTag] = nil
    end
    et.LastPListTag = tagInfo
    -- override file type if applicable
    if plistType[tag] and et.FILE_TYPE == 'XMP' then et:OverrideFileType(plistType[tag]) end
    -- handle compressed PLIST/JSON data
    if tagInfo.CompressedPLIST and type(val) == 'table' and val.ref == 'SCALAR' and not val.value:find('^bplist00') then
        if ExifTool.hasZlib() then   -- (`eval { require IO::Uncompress::RawInflate }`)
            local inflated, ok = ExifTool.rawinflate(nil, val.value)
            if ok then
                val = { ref = 'SCALAR', value = inflated }
            else
                et:Warn('Error inflating PLIST::' .. tagInfo.Name)
            end
        else
            et:Warn('Install IO::Uncompress to decode compressed PLIST data')
        end
    end
    -- save the tag
    et:HandleTag(tagTablePtr, tag, val)

    return 1
end

-- Marks Lua tables returned by ExtractObject() for a binary-PLIST "dict"
-- object (upstream distinguishes these from "array"/"set" objects by Perl
-- ref type, HASH vs ARRAY; both are plain Lua tables here, so a weak-keyed
-- side table is used instead of tagging the table's own keys)
local isDictResult = setmetatable({}, { __mode = 'k' })

-- Externally-callable check for whether a value returned via
-- ProcessBinaryPLIST's dirInfo.Value came from a top-level "dict" object
-- (upstream's `ref $dirInfo{Value} eq 'HASH'`; used by e.g. MacOS.lua's
-- ReadXAttrValue, which must skip a decoded value that's a dict)
function PLIST.isDict(val)
    return isDictResult[val] == true
end

--------------------------------------------------------------------------------
-- Get big-endian 24-bit integer
-- Inputs: 0) data ref, 1) offset
-- Returns: integer value
function Get24u(dataPt, off)
    return unpack('N', "\0" .. substr(dataPt, off, 3))
end
readProc[3] = Get24u

--------------------------------------------------------------------------------
-- Extract object from binary PLIST file at the current file position (ref 2)
-- Inputs: 0) ExifTool ref, 1) PLIST info ref, 2) parent tag ID (undef for top)
-- Returns: the object, or undef on error
function ExtractObject(et, plistInfo, parent)
    local raf = plistInfo.RAF
    local buff, val
    local n     -- (byte count of each raf:Read -- Perl's Read returns it and fills the buffer)

    plistInfo.NumObjects = (plistInfo.NumObjects or 0) + 1
    if plistInfo.NumObjects > 1000000 then
        et:Warn('Too many objects in PLIST')
        return nil
    end
    n, buff = raf:Read(1); if n ~= 1 then return nil end
    local type_ = ord(buff) >> 4
    local size = ord(buff) & 0x0f
    if type_ == 0 then       -- null/bool/fill
        val = ({ [0x00]='<null>', [0x08]='True', [0x09]='False', [0x0f]='<fill>' })[size]
    elseif type_ == 1 or type_ == 2 or type_ == 3 then -- int, float or date
        size = 1 << size
        local proc; if type_ == 1 then proc = readProc[size] else proc = readProc[size + 0x100] end
        if not proc then return nil end
        n, buff = raf:Read(size); if n == size then val = proc(buff, 0) end
        if type_ == 3 and val ~= nil then   -- date
            -- dates are referenced to Jan 1, 2001 (11323 days from Unix time zero)
            val = ExifTool.ConvertUnixTime(val + 11323 * 24 * 3600, 1)
            plistInfo.DateFormat = 1
        end
    elseif type_ == 8 then  -- UID
        size = size + 1
        n, buff = raf:Read(size); if n ~= size then return nil end
        local proc = readProc[size]
        if proc then
            val = proc(buff, 0)
        elseif size == 16 then
            local ASF = require('lexiftool.ASF')
            val = ASF.GetGUID(buff)
        else
            val = "0x" .. unpack('H*', buff)
        end
    else
        -- $size is the size of the remaining types
        if size == 0x0f then
            -- size is stored in extra integer object
            size = ExtractObject(et, plistInfo)
            if not (size ~= nil and isMatch(size, [[^\d+$]])) then return nil end
        end
        if type_ == 4 then  -- data
            if size < 1000000 or perlTruthy(et:Options('Binary')) then
                n, buff = raf:Read(size); if n ~= size then return nil end
            else
                buff = "Binary data " .. size .. " bytes"
            end
            val = { ref = 'SCALAR', value = buff }  -- (return reference for binary data)
        elseif type_ == 5 then  -- ASCII string
            n, val = raf:Read(size); if n ~= size then return nil end
        elseif type_ == 6 then  -- UCS-2BE string
            size = size * 2
            n, buff = raf:Read(size); if n ~= size then return nil end
            val = et:Decode(buff, 'UTF16') -- (might as well support surrogates too)
        elseif type_ == 10 or type_ == 12 or type_ == 13 then -- array, set or dict
            -- (port: `local $$plistInfo{Depth}` -- restored at every way out)
            local depth = plistInfo.Depth
            plistInfo.Depth = (depth or 0) + 1
            if plistInfo.Depth > 100 then et:Warn('Deep recursion in PLIST'); plistInfo.Depth = depth; return nil end
            -- the remaining types store a list of references
            local refSize = plistInfo.RefSize
            local refProc = plistInfo.RefProc
            local num = type_ == 13 and size * 2 or size
            local len = num * refSize
            n, buff = raf:Read(len); if n ~= len then plistInfo.Depth = depth; return nil end
            local table_ = plistInfo.Table
            local refs, array = {}, {}
            for i = 0, num - 1 do
                local ref = refProc(buff, i * refSize)
                if ref >= #table_ then plistInfo.Depth = depth; return 0 end
                push(refs, ref)
            end
            if type_ == 13 then -- dict
                -- prevent infinite recursion
                if parent ~= nil and length(parent) > 1000 then
                    et:Warn('Possible deep recursion while parsing PLIST')
                    plistInfo.Depth = depth
                    return nil
                end
                local tagTablePtr = plistInfo.TagTablePtr
                local verbose = et:Options('Verbose')
                val = { } -- initialize return dictionary (will stay empty if tags are saved)
                isDictResult[val] = true
                for i = 0, size - 1 do
                    -- get the entry key
                    if not raf:Seek(at(table_, at(refs, i)), 0) then plistInfo.Depth = depth; return nil end
                    local key = ExtractObject(et, plistInfo)
                    if not (key ~= nil and perlTruthy(length(key))) then goto next end -- silently ignore bad dict entries
                    -- get the entry value
                    if not raf:Seek(at(table_, at(refs, i+size)), 0) then plistInfo.Depth = depth; return nil end
                    do
                        -- generate an ID for this tag
                        local tag = parent ~= nil and parent .. "/" .. perlStr(key) or perlStr(key)
                        plistInfo.DateFormat = nil
                        local obj = ExtractObject(et, plistInfo, tag)
                        if obj == nil then goto next end
                        if not tagTablePtr then
                            -- make sure this is a valid structure field name
                            if key == nil or not isMatch(key, [[^[-_a-zA-Z0-9]+$]]) then
                                key = "Tag" .. i -- (generate fake tag name if it had illegal characters)
                            elseif not isMatch(key, [=[^[_a-zA-Z]]=]) then
                                key = "_" .. perlStr(key) -- (must begin with alpha or underline)
                            end
                            if obj ~= nil then val[key] = obj end
                            goto next
                        end
                        if isDictResult[obj] then goto next end   -- (ref($obj) eq 'HASH')
                        local tagInfo = et:GetTagInfo(tagTablePtr, tag)
                        if not tagInfo then
                            if perlTruthy(verbose) then et:VPrint(0, et.INDENT, "[adding " .. tag .. "]\n") end
                            local name = tag
                            name = subst(name, [[([^A-Za-z])([a-z])]], function(c1, c2) return c1 .. uc(c2) end, 'g') -- capitalize words
                            name = tr(name, '-_a-zA-Z0-9', '', 'dc') -- remove illegal characters
                            if length(name) < 2 or isMatch(name, [=[^[-0-9]]=]) then name = 'Tag' .. ucfirst(name) end
                            tagInfo = { Name = ucfirst(name), List = 1 }
                            if perlTruthy(plistInfo.DateFormat) then
                                tagInfo.Groups = { [2] = 'Time' }
                                tagInfo.PrintConv = function(self, v) return self:ConvertDateTime(v) end
                            end
                            AddTagToTable(tagTablePtr, tag, tagInfo)
                        end
                        -- allow list-behaviour only for consecutive tags with the same ID
                        if et.LastPListTag and et.LastPListTag ~= tagInfo then
                            et.LIST_TAGS[et.LastPListTag] = nil
                        end
                        et.LastPListTag = tagInfo
                        et:HandleTag(tagTablePtr, tag, obj)
                    end
                    ::next::
                end
            else
                -- extract the referenced objects
                for _, ref in ipairs(refs) do
                    if not raf:Seek(at(table_, ref), 0) then plistInfo.Depth = depth; return nil end   -- seek to this object
                    val = ExtractObject(et, plistInfo, parent)
                    if not (val ~= nil and not isDictResult[val]) then goto next end
                    push(array, val)
                    ::next::
                end
                val = array
            end
            plistInfo.Depth = depth
        end
    end
    return val
end

--------------------------------------------------------------------------------
-- Process binary PLIST data (ref 2)
-- Inputs: 0) ExifTool ref, 1) DirInfo ref, 2) tag table ref
-- Returns: 1 on success (and returns plist value as dirInfo.Value)
--------------------------------------------------------------------------------
function PLIST.ProcessBinaryPLIST(et, dirInfo, tagTablePtr)
    local dataPt = dirInfo.DataPt

    if not dirInfo.NoVerboseDir then et:VerboseDir('Binary PLIST') end
    ExifTool.SetByteOrder('MM')

    if dataPt then
        local start = dirInfo.DirStart or 0
        if start ~= 0 or (dirInfo.DirLen and dirInfo.DirLen ~= length(dataPt)) then
            local buf2 = substr(dataPt, start, dirInfo.DirLen or (length(dataPt) - start))
            dirInfo.RAF = require('lexiftool.RandomAccess'):new(buf2)
        else
            dirInfo.RAF = require('lexiftool.RandomAccess'):new(dataPt)
        end
    end
    -- read and parse the trailer
    local raf = dirInfo.RAF
    if not raf then return 0 end
    if not raf:Seek(-32, 2) then return 0 end
    local n, buff = raf:Read(32)
    if n ~= 32 then return 0 end
    local intSize = ExifTool.Get8u(buff, 6)
    local refSize = ExifTool.Get8u(buff, 7)
    local numObj = ExifTool.Get64u(buff, 8)
    local topObj = ExifTool.Get64u(buff, 16)
    local tableOff = ExifTool.Get64u(buff, 24)

    if topObj >= numObj then return 0 end
    local intProc = readProc[intSize]
    local refProc = readProc[refSize]
    if not (intProc and refProc) then return 0 end

    -- read and parse the offset table
    local tableSize = intSize * numObj
    if not raf:Seek(tableOff, 0) then return 0 end
    local n2, tbuff = raf:Read(tableSize)
    if n2 ~= tableSize then return 0 end
    local table_ = {}
    for i = 0, numObj - 1 do
        table_[i + 1] = intProc(tbuff, i * intSize)
    end
    local plistInfo = {
        RAF = raf,
        RefSize = refSize,
        RefProc = refProc,
        Table = table_,
        TagTablePtr = tagTablePtr,
        NumObjects = 0,
    }
    -- position file pointer at the top object, and extract it
    if not raf:Seek(table_[topObj + 1], 0) then return 0 end
    dirInfo.Value = ExtractObject(et, plistInfo)
    return dirInfo.Value ~= nil and 1 or 0
end

--------------------------------------------------------------------------------
-- Extract information from a PLIST file (binary, XML or JSON format)
-- Inputs: 0) ExifTool ref, 1) dirInfo ref, 2) tag table ref
-- Returns: 1 on success, 0 if this wasn't valid PLIST
--------------------------------------------------------------------------------
function PLIST.ProcessPLIST(et, dirInfo, tagTablePtr)
    local dataPt = dirInfo.DataPt
    local start = dirInfo.DirStart or 0
    local result, notXML

    if dataPt then
        -- (`pos($$dataPt) = $start` and `/\G</g`: \G anchors at the offset)
        if not isMatch(dataPt, [[\G<]], start) then notXML = 1 end
    end
    if not notXML then
        -- process XML PLIST data using the XMP module
        dirInfo.XMPParseOpts = dirInfo.XMPParseOpts or {}
        dirInfo.XMPParseOpts.FoundProc = PLIST.FoundTag
        result = XMP.ProcessXMP(et, dirInfo, tagTablePtr)
        dirInfo.XMPParseOpts = nil
        if perlTruthy(result) then return result end
    end
    local buff
    local raf = dirInfo.RAF
    if raf then
        local n
        if raf:Seek(0, 0) then n, buff = raf:Read(64) end
        if not perlTruthy(n) then return 0 end
        dataPt = buff
    else
        if not dataPt then return 0 end
    end
    if isMatch(dataPt, [[\Gbplist0]], start) then -- binary PLIST
        -- binary PLIST file
        local tagTablePtr = ExifTool.GetTagTable('lexiftool.PLIST.Main') -- luacheck: ignore 422
        et:SetFileType('PLIST', 'application/x-plist')
        et.SET_GROUP1 = 'PLIST'
        if not perlTruthy(PLIST.ProcessBinaryPLIST(et, dirInfo, tagTablePtr)) then
            et:Error('Error reading binary PLIST file')
        end
        et.SET_GROUP1 = nil
        result = 1
    elseif isMatch(dataPt, [[^\{"]]) then -- JSON PLIST
        if raf then raf:Seek(0) end
        local JSON = require('lexiftool.JSON')
        result = JSON.ProcessJSON(et, dirInfo)
    elseif et.FILE_EXT and et.FILE_EXT == 'PLIST' and
        isMatch(dataPt, [[^\xfe\xff\x00]])
    then
        -- (have seen very old PLIST files encoded as UCS-2BE with leading BOM)
        et:Error('Old PLIST format currently not supported')
        result = 1
    end
    return result
end

PLIST.Main.PROCESS_PROC = PLIST.ProcessPLIST

return PLIST
