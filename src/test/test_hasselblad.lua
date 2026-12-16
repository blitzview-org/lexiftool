--------------------------------------------------------------------------------
-- File:         test/test_hasselblad.lua
-- Ported from:  t/Hasselblad.t
--
-- Description:  Lua port of the upstream Hasselblad.t (the Perl original):
--               extracts information from t/images/Hasselblad.jpg and
--               compares against the vendored standard output
--               (t/Hasselblad_2.out).
--
-- Port notes:   All tests are ported (test 2 with the same `Unknown => 1`
--               option and `-file:all` argument the upstream test uses).
--------------------------------------------------------------------------------

local lexiftool = require('lexiftool')
local Hasselblad = require('lexiftool.Hasselblad')
local TestLib = require('test.TestLib')
local ok = TestLib.ok
local check = TestLib.check
local done = TestLib.done

local T_DIR = TestLib.T_DIR

-- test 1: Load the module(s)
ok(lexiftool ~= nil and lexiftool.new ~= nil and Hasselblad ~= nil, 'module loaded')

local testname = 'Hasselblad'

-- test 2: Extract information from Hasselblad.jpg
do
    local exifTool = lexiftool:new()
    exifTool:Options('Unknown', 1)
    local info = exifTool:ImageInfo(T_DIR .. '/images/Hasselblad.jpg', '-file:all')
    ok(check(exifTool, info, testname, 2), 'test 2 matches')
end

done() -- end
