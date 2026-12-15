--------------------------------------------------------------------------------
-- File:         test/test_writer_lazy.lua
--
-- Description:  Writer.lua (upstream's Writer.pl) loads on the first call of
--               one of its routines, as upstream's AUTOLOAD loads Writer.pl:
--               the library and the CLI load without it, and so do plain
--               reads of files whose modules name its routines in their tag
--               tables (WRITE_PROC, CHECK_PROC, WriteProc) or bind them to
--               locals (Write, WriteValue, Tell, Rationalize) -- those hold
--               the AUTOLOAD stand-ins of lexiftool.lua, which load Writer.lua
--               when called and give what its routines give.
--------------------------------------------------------------------------------

local TestLib = require('test.TestLib')
local is, ok, done = TestLib.is, TestLib.ok, TestLib.done

-- (the runner unloads the library before each test file and TestLib loads
--  it afresh, so what is loaded here is what loading the library loads)
local ExifTool = require('lexiftool')
require('lexiftool.main')
is(nil, package.loaded['lexiftool.Writer'], 'loading the library and the CLI leaves Writer.lua unloaded')

-- (maker notes with binary-data tables, PNG/GIF/QuickTime/XMP, and an AFCP
--  trailer: none of them makes upstream load Writer.pl)
for _, file in ipairs({ 'Canon.jpg', 'Nikon.jpg', 'Sony.jpg', 'Pentax.jpg', 'PNG.png', 'GIF.gif',
                        'QuickTime.mov', 'XMP2.xmp', 'AFCP.jpg' }) do
    local et = ExifTool.new()
    et:Options('Unknown', 1)
    et:Options('Duplicates', 1)
    local info = et:ImageInfo(TestLib.T_DIR .. '/images/' .. file)
    ok(info.FileType ~= nil and package.loaded['lexiftool.Writer'] == nil,
       'reading ' .. file .. ' leaves Writer.lua unloaded')
end

-- the tables hold the stand-ins, as upstream's hold \&Image::ExifTool::...
local Canon = require('lexiftool.Canon')
ok(Canon.CameraSettings.WRITE_PROC == ExifTool.WriteBinaryData and
   Canon.CameraSettings.CHECK_PROC == ExifTool.CheckBinaryData,
   'a binary-data table names the WriteBinaryData/CheckBinaryData stand-ins')
ok(ExifTool.JFIF.Main.WRITE_PROC == ExifTool.WriteBinaryData and
   ExifTool.JFIF.Main.CHECK_PROC == ExifTool.CheckBinaryData,
   'the JFIF table names them from the start')
is(nil, package.loaded['lexiftool.Writer'], 'still unloaded')

-- a stand-in loads Writer.lua and gives what its routine gives
local num, den = ExifTool.Rationalize(0.75)
ok(package.loaded['lexiftool.Writer'] ~= nil, 'calling a stand-in loads Writer.lua')
local Writer = require('lexiftool.Writer')
local wnum, wden = Writer.Rationalize(0.75)
ok(num == wnum and den == wden and num == 3 and den == 4, 'ExifTool.Rationalize gives Writer.Rationalize\'s result')
ok(Writer.WriteValue(258, 'int16u') == ExifTool.WriteValue(258, 'int16u') and #ExifTool.WriteValue(258, 'int16u') == 2,
   'ExifTool.WriteValue gives Writer.WriteValue\'s result')
local buff = { value = require('carray').new('char') }
ok(ExifTool.Write(buff, 'ab', 'c') and buff.value:tostring() == 'abc' and ExifTool.Tell(buff) == 3,
   'ExifTool.Write/Tell write to and measure a scalar reference')
local tagInfo = Canon.CameraSettings[1]
local err, newVal = ExifTool.CheckBinaryData(nil, tagInfo, 2)
ok(err == nil and newVal == 2 and Writer.CheckBinaryData(nil, tagInfo, 'x') == ExifTool.CheckBinaryData(nil, tagInfo, 'x')
   and ExifTool.CheckBinaryData(nil, tagInfo, 'x') ~= nil, 'ExifTool.CheckBinaryData gives Writer.CheckBinaryData\'s result')
-- (the dummy call SetNewValue makes before its Writable check)
is(1, ExifTool.WriteTIFF(), 'the WriteTIFF stand-in passes the dummy call on')

-- DoAutoLoad loads a sub once, as Perl defines it on the first call: later
-- calls of the stand-in go straight to it (no split, no require), and a sub
-- that does not exist dies every time
do
    local perl = require('lexiftool.perl')
    local split, nSplit = perl.split, 0
    perl.split = function(...) nSplit = nSplit + 1 return split(...) end
    local box = { value = require('carray').new('char') }
    for _ = 1, 3 do ExifTool.Write(box, 'x') end
    is(3, ExifTool.Tell(box), 'Write/Tell through DoAutoLoad, again and again')
    is(0, nSplit, 'DoAutoLoad: a sub found before is called without loading it again')
    local ok1, e1 = pcall(ExifTool.DoAutoLoad, 'Image::ExifTool::NoSuchSub', 1)
    local ok2, e2 = pcall(ExifTool.DoAutoLoad, 'Image::ExifTool::NoSuchSub', 1)
    ok(not ok1 and not ok2 and perl.isDie(e2) and e2.msg == e1.msg and nSplit == 2,
       'DoAutoLoad: an undefined sub dies on every call')
    is(nil, ExifTool.DoAutoLoad('Image::ExifTool::DESTROY'), 'DoAutoLoad: DESTROY does nothing')
    perl.split = split
end

done()
