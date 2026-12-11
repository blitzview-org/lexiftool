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
--------------------------------------------------------------------------------

local lexiftool = require('lexiftool')
local TestLib = require('test.TestLib')
local ok = TestLib.ok
local check = TestLib.check
local done = TestLib.done

local T_DIR = TestLib.T_DIR

-- test 1: Load the module(s)
ok(lexiftool ~= nil and lexiftool.new ~= nil and require('lexiftool.Other') ~= nil, 'module loaded')

local testname = 'MISB'
local testnum = 1

-- tests 2/3: Extract information from MISB.ts and MISB2.ts
do
    for _, infile in ipairs({ 'MISB.ts', 'MISB2.ts' }) do
        testnum = testnum + 1
        local exifTool = lexiftool:new()
        exifTool:Options('ExtractEmbedded', 1)
        local info = exifTool:ImageInfo(T_DIR .. '/images/' .. infile)
        ok(check(exifTool, info, testname, testnum), 'test ' .. testnum .. ' matches')
    end
end

done()
