--------------------------------------------------------------------------------
-- File:         test/test_start_lazy.lua
--
-- Description:  Modules upstream loads only when it needs them stay unloaded
--               here until then, too: JPEG.pm (its two package hashes
--               %Image::ExifTool::JPEG::yCbCrSubSampling and ::SOF are
--               defined in ExifTool.pm -- lexiftool.lua's ExifTool.JPEG),
--               Charset.pm (Decode requires it), Shift.pl (Writer.pl requires
--               it where a shift is checked or applied), and InitWriteDirs
--               loads no tag table of its own (deleting all tags of a JPEG
--               without GPS leaves GPS.pm unloaded).
--------------------------------------------------------------------------------

local TestLib = require('test.TestLib')
local is, ok, done = TestLib.is, TestLib.ok, TestLib.done

-- (the runner unloads the library before each test file and TestLib loads
--  it afresh, so what is loaded here is what loading the library loads)
local ExifTool = require('lexiftool')
require('lexiftool.main')
for _, m in ipairs({ 'JPEG', 'Charset', 'Shift', 'GPS' }) do
    is(nil, package.loaded['lexiftool.' .. m], 'loading the library and the CLI leaves ' .. m .. '.lua unloaded')
end
local canon = TestLib.T_DIR .. '/images/Canon.jpg'

-- deleting all tags: no GPS table (Canon.jpg has no GPS), no Shift.pl
do
    local et = ExifTool.new()
    et:SetNewValue('all', nil)
    local image = { ref = 'SCALAR' }
    ok(et:WriteInfo(canon, image) == 1, 'deleting all tags of Canon.jpg')
    is(nil, package.loaded['lexiftool.GPS'], '... leaves GPS.lua unloaded')
    is(nil, package.loaded['lexiftool.Shift'], '... and Shift.lua')
    is(nil, package.loaded['lexiftool.JPEG'], '... and JPEG.lua')
end

-- the two JPEG package hashes of ExifTool.pm, without JPEG.lua
local Exif = require('lexiftool.Exif')
ok(type(ExifTool.JPEG.SOF) == 'table' and type(ExifTool.JPEG.yCbCrSubSampling) == 'table',
   'ExifTool.JPEG holds SOF and yCbCrSubSampling')
ok(Exif.Main[0x212].PrintConv == ExifTool.JPEG.yCbCrSubSampling and
   ExifTool.JPEG.SOF.YCbCrSubSampling.PrintConv == ExifTool.JPEG.yCbCrSubSampling,
   'Exif YCbCrSubSampling and the SOF tag print through the same hash')
ok(ExifTool.GetTagTable('lexiftool.JPEG.SOF') == ExifTool.JPEG.SOF and package.loaded['lexiftool.JPEG'] == nil,
   'GetTagTable finds JPEG::SOF without loading JPEG.lua')
do
    local et = ExifTool.new()
    local info = et:ImageInfo(canon, 'EncodingProcess', 'YCbCrSubSampling')
    is('Baseline DCT, Huffman coding', info.EncodingProcess, 'reading Canon.jpg: EncodingProcess from the SOF table')
    is('YCbCr4:2:0 (2 2)', info.YCbCrSubSampling, 'reading Canon.jpg: YCbCrSubSampling printed')
    is(nil, package.loaded['lexiftool.JPEG'], 'reading Canon.jpg leaves JPEG.lua unloaded')
end
do
    local JPEG = require('lexiftool.JPEG')
    ok(JPEG.SOF == ExifTool.JPEG.SOF and JPEG.yCbCrSubSampling == ExifTool.JPEG.yCbCrSubSampling,
       'JPEG.lua carries the same two hashes')
    ok(ExifTool.GetTagTable('lexiftool.JPEG.SOF') == JPEG.SOF and
       ExifTool.GetTagTable('lexiftool.JPEG.Main') == JPEG.Main,
       'GetTagTable gives the same SOF table after JPEG.lua is loaded')
end

-- Charset.pm: loaded by the first Decode between two different character sets
do
    is(nil, package.loaded['lexiftool.Charset'], 'Charset.lua not loaded yet')
    local et = ExifTool.new()
    is('abc', ExifTool.Decode(et, 'abc', 'UTF8', nil, 'UTF8'), 'Decode within one character set')
    is(nil, package.loaded['lexiftool.Charset'], '... does not load Charset.lua')
    is('caf\195\169', ExifTool.Decode(et, 'caf\233', 'Latin', nil, 'UTF8'), 'Decode Latin -> UTF8')
    ok(package.loaded['lexiftool.Charset'] ~= nil, '... loads Charset.lua')
end

-- Shift.pl: loaded by the first shifted value
do
    local et = ExifTool.new()
    et:SetNewValue('Artist', 'x')
    is(nil, package.loaded['lexiftool.Shift'], 'setting a value does not load Shift.lua')
    local _, err = et:SetNewValue('DateTimeOriginal', '1:2', { Shift = 1 })
    is(nil, err, 'setting a shift')
    ok(package.loaded['lexiftool.Shift'] ~= nil, '... loads Shift.lua')
    local image = { ref = 'SCALAR' }
    ok(et:WriteInfo(canon, image) == 1, 'writing the shift')
    local info = ExifTool.new():ImageInfo(image, 'DateTimeOriginal', 'Artist')
    is('2003:12:04 07:48:52', info.DateTimeOriginal, '... shifts DateTimeOriginal by 1:02')
    is('x', info.Artist, '... and sets Artist')
end

done()
