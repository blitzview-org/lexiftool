--------------------------------------------------------------------------------
-- File:         test/test_plist.lua
-- Ported from:  t/PLIST.t
--
-- Description:  Lua port of tests 2-4 of the upstream PLIST.t (the Perl
--               original): extracts information from t/images/PLIST-xml.plist,
--               t/images/PLIST-bin.plist and t/images/PLIST.aae and compares
--               against the vendored standard output (t/PLIST_2.out,
--               t/PLIST_3.out, t/PLIST_4.out).
--
-- Port notes: - tests 5-7 have no upstream counterpart: the limits against
--               damaged input of PLIST.ExtractObject and the dictionary keys
--               of PLIST.FoundTag which are names of the internal table
--               variables (images in test/images/lex_PLIST_Limits).
--------------------------------------------------------------------------------

local lexiftool = require('lexiftool')
local TestLib = require('test.TestLib')
local ok = TestLib.ok
local check = TestLib.check
local done = TestLib.done

local T_DIR = TestLib.T_DIR

-- test 1: Load the module(s)
ok(lexiftool ~= nil and lexiftool.new ~= nil, 'module loaded')

local testname = 'PLIST'

-- tests 2-4: Extract information from PLIST files
local files = { 'PLIST-xml.plist', 'PLIST-bin.plist', 'PLIST.aae' }
for i, file in ipairs(files) do
    local exifTool = lexiftool:new()
    local info = exifTool:ImageInfo(T_DIR .. '/images/' .. file)
    ok(check(exifTool, info, testname, i + 1), 'test ' .. (i + 1) .. ' matches')
end

-- tests 5-7: nesting and object limits, keys which are special tag names
local LEX_DIR = TestLib.TEST_DIR .. '/images/lex_PLIST_Limits/'
do
    local info = lexiftool:new():ImageInfo(LEX_DIR .. 'deep.plist')
    -- (the nesting depth is counted down again: "Shallow" follows "Deep")
    ok(info.Warning == 'Deep recursion in PLIST' and info.Shallow ~= nil, 'deep recursion')

    info = lexiftool:new():ImageInfo(LEX_DIR .. 'objects.plist')
    ok(info.Warning == 'Too many objects in PLIST [x3]' and info.Big ~= nil and info.After == nil,
       'too many objects')

    info = lexiftool:new():ImageInfo(LEX_DIR .. 'keys.plist')
    ok(info.Title == 'value of Title' and info.NOTES == nil and info.GROUPS == nil,
       'special keys')
end

done() -- end
