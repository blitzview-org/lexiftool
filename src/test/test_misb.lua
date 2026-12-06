--------------------------------------------------------------------------------
-- File:         test/test_misb.lua
-- Ported from:  t/MISB.t
--
-- Description:  Lua port of the upstream MISB.t (the Perl original):
--               extracts the STANAG-4609 MISB KLV metadata of
--               t/images/MISB.ts and t/images/MISB2.ts (M2TS with a UAS
--               Datalink local set in transport packets, BER-OID tag IDs)
--               with the ExtractEmbedded option on, comparing against the
--               vendored standard output.
--
--               MISB.pm takes its coordinates' print conversion from
--               GPS.pm (`Image::ExifTool::GPS::ToDMS`) without loading it,
--               so unless something else in the process has loaded GPS.pm,
--               exiftool drops every MISB latitude/longitude ("Undefined
--               subroutine" in the PrintConv) and has no GPS Composite
--               tags -- which is what the vendored .out files show.
--               lexiftool does not reproduce that upstream bug
--               (doc/differences.md, "Upstream bugs the port does not
--               reproduce"); the tags it adds are taken out before the
--               comparison (fixUpstream below), everything else is
--               compared as is.
--------------------------------------------------------------------------------

local lexiftool = require('lexiftool')
local perl = require('lexiftool.perl')
local TestLib = require('test.TestLib')
local ok = TestLib.ok
local check = TestLib.check
local done = TestLib.done

local T_DIR = TestLib.T_DIR

-- test 1: Load the module(s)
ok(lexiftool ~= nil and lexiftool.new ~= nil and require('lexiftool.Other') ~= nil, 'module loaded')

local MISB = require('lexiftool.MISB')

-- remove what lexiftool extracts where it fixes the upstream bug above:
-- the MISB coordinates printed through GPS.ToDMS, and GPSPosition from
-- GPS's Composite table
local function fixUpstream(et, info)
    local drop = {}
    for key in pairs(info) do
        local tagInfo = et.TAG_INFO[key]
        if tagInfo then
            local name = tagInfo.Name
            if tagInfo.Table == MISB.UASDatalink and perl.isMatch(name, [[^(?!OffsetCorner).*(Latitude|Longitude)\d?$]]) then
                drop[#drop + 1] = key
            elseif name == 'GPSPosition' and et:GetGroup(key, 0) == 'Composite' then
                drop[#drop + 1] = key
            end
        end
    end
    for _, key in ipairs(drop) do info[key] = nil end
    return info
end

local testname = 'MISB'
local testnum = 1

-- tests 2/3: Extract information from MISB.ts and MISB2.ts
do
    for _, infile in ipairs({ 'MISB.ts', 'MISB2.ts' }) do
        testnum = testnum + 1
        local exifTool = lexiftool:new()
        exifTool:Options('ExtractEmbedded', 1)
        local info = fixUpstream(exifTool, exifTool:ImageInfo(T_DIR .. '/images/' .. infile))
        ok(check(exifTool, info, testname, testnum), 'test ' .. testnum .. ' matches')
    end
end

done()
