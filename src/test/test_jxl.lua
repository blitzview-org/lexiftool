--------------------------------------------------------------------------------
-- File:         test/test_jxl.lua
-- Ported from:  t/JXL.t
--
-- Description:  Lua port of the upstream JXL.t (the Perl original):
--               extracts information from the raw JPEG XL codestream
--               t/images/JXL.jxl (2), writes some new information (3),
--               reads compressed metadata from a partial codestream (4), and
--               reads (5), edits (6, 7) and deletes (8) the JPEG
--               reconstruction data ('jbrd' box) of JXL3.jxl/JXL4.jxl.
--
-- Port notes:   Tests 4 and 7 use the Brotli-compressed ('brob') EXIF/XMP
--               boxes of JXL2.jxl and JXL4.jxl through IO::Uncompress::Brotli, i.e. the
--               required rock compress.brotli. Upstream skips them
--               without the Perl module; here a missing module is a
--               failure, since the test status counts no skips as done.
--               (No version check: upstream's `VERSION >= 0.004` guards
--               against old Perl module releases, which have no Lua
--               counterpart.)
--------------------------------------------------------------------------------

local lexiftool = require('lexiftool')
local JXL = require('lexiftool.JXL')
local perl = require('lexiftool.perl')
local TestLib = require('test.TestLib')
local ok = TestLib.ok
local check = TestLib.check
local writeInfo = TestLib.writeInfo
local done = TestLib.done

local T_DIR = TestLib.T_DIR

-- test 1: Load the module(s)
ok(lexiftool ~= nil and lexiftool.new ~= nil and JXL.ProcessJXL ~= nil, 'module loaded')

local testname = 'JXL'

-- test 2: Extract information from JXL.jxl
do
    local exifTool = lexiftool:new()
    local info = exifTool:ImageInfo(T_DIR .. '/images/JXL.jxl', '-system:all')
    ok(check(exifTool, info, testname, 2), 'test 2 matches')
end

-- test 3: Write some new information
do
    local testnum = 3
    local exifTool = lexiftool:new()
    local testfile = TestLib.TEST_DIR .. '/' .. testname .. '_' .. testnum .. '_failed.jxl'
    os.remove(testfile)
    local writeInfoList = {
        { 'XMP:Subject', 'test subject' },
        { 'EXIF:Artist', 'test artist' },
    }
    exifTool:Options('IgnoreMinorErrors', 1)
    for _, v in ipairs(writeInfoList) do exifTool:SetNewValue(table.unpack(v)) end
    local wrote = writeInfo(exifTool, T_DIR .. '/images/JXL.jxl', testfile, nil, 1)
    local info = exifTool:ImageInfo(testfile, '-system:all')
    if check(exifTool, info, testname, testnum) and wrote then
        os.remove(testfile)
        ok(true, 'test 3 matches')
    else
        ok(false, 'test 3 matches')
    end
end

-- test 4: Read compressed metadata and ImageSize from partial JXL codestream
do
    local testnum = 4
    if perl.evalRequire('IO::Uncompress::Brotli') then
        local exifTool = lexiftool:new()
        local info = exifTool:ImageInfo(T_DIR .. '/images/JXL2.jxl', 'imagesize', 'exif:all', 'xmp:all')
        ok(check(exifTool, info, testname, testnum), 'test 4 matches')
    else
        ok(false, 'test 4 matches (needs compress.brotli, see the port notes)')
    end
end

-- test 5: Read jbrd-JXL file
do
    local testnum = 5
    local exifTool = lexiftool:new()
    local info = exifTool:ImageInfo(T_DIR .. '/images/JXL3.jxl', '-system:all')
    ok(check(exifTool, info, testname, testnum), 'test 5 matches')
end

-- test 6: Write jbrd-JXL
do
    local testnum = 6
    local exifTool = lexiftool:new()
    local testfile = TestLib.TEST_DIR .. '/' .. testname .. '_' .. testnum .. '_failed.jxl'
    os.remove(testfile)
    local writeInfoList = {
        { 'XMP:Subject', 'test subject' },
        { 'EXIF:Artist', 'test artist' },
        { 'Comment', 'test comment' },
    }
    for _, v in ipairs(writeInfoList) do exifTool:SetNewValue(table.unpack(v)) end
    local wrote = writeInfo(exifTool, T_DIR .. '/images/JXL3.jxl', testfile, nil, 1)
    local info = exifTool:ImageInfo(testfile, '-system:all')
    if check(exifTool, info, testname, testnum) and wrote then
        os.remove(testfile)
        ok(true, 'test 6 matches')
    else
        ok(false, 'test 6 matches')
    end
end

-- test 7: Write Brotli-compressed jbrd JXL file
do
    local testnum = 7
    if perl.evalRequire('IO::Uncompress::Brotli') then
        local exifTool = lexiftool:new()
        local testfile = TestLib.TEST_DIR .. '/' .. testname .. '_' .. testnum .. '_failed.jxl'
        local txtfile = TestLib.TEST_DIR .. '/' .. testname .. '_' .. testnum .. '.failed'
        os.remove(testfile)
        os.remove(txtfile)
        local writeInfoList = {
            { 'XMP:Subject', 'test subject' },
            { 'EXIF:Artist', 'test artist' },
            { 'Comment', 'test comment' },
        }
        for _, v in ipairs(writeInfoList) do exifTool:SetNewValue(table.unpack(v)) end
        local wrote = writeInfo(exifTool, T_DIR .. '/images/JXL4.jxl', testfile, nil, 1)
        if wrote then
            local fp = assert(io.open(txtfile, 'wb'))
            exifTool:Options('Verbose', 2)
            exifTool:Options('TextOut', fp)
            exifTool:ExtractInfo(testfile)
            fp:close()
            wrote = TestLib.testCompare(T_DIR .. '/JXL_7.out', txtfile, testnum)
        end
        if wrote then
            os.remove(testfile)
            os.remove(txtfile)
        end
        ok(wrote, 'test 7 matches')
    else
        ok(false, 'test 7 matches (needs compress.brotli, see the port notes)')
    end
end

-- test 8: Delete jbrd information (preserving EXIF and editing XMP)
do
    local testnum = 8
    local exifTool = lexiftool:new()
    local testfile = TestLib.TEST_DIR .. '/' .. testname .. '_' .. testnum .. '_failed.jxl'
    os.remove(testfile)
    exifTool:SetNewValue('JpegReconstructionData', nil, { Protected = 1 })
    exifTool:SetNewValue('Title', 'new title')
    local wrote = writeInfo(exifTool, T_DIR .. '/images/JXL3.jxl', testfile, nil, 1)
    local info = exifTool:ImageInfo(testfile, '-system:all')
    if check(exifTool, info, testname, testnum) and wrote then
        os.remove(testfile)
        ok(true, 'test 8 matches')
    else
        ok(false, 'test 8 matches')
    end
end

done()
