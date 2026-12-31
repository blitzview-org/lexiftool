--------------------------------------------------------------------------------
-- File:         test/test_perl_uv_conv.lua
--
-- Description:  conversions of ported modules that hand a value to Perl's
--               abs/int/sqrt/... given a Perl UV: the facade's numeric
--               builtins keep Perl's result where Lua's math library raises
--               ("number expected, got UV"); RandomAccess Read with a UV
--               length and Seek to a UV offset
--
-- Notes:        Every expectation below is the output of the real perl
--               (v5.44.0, x86_64-linux) with the vendored Image::ExifTool:
--               the tag's own conversion evaluated with $val the UV
--               18446744073709551615 (unpack 'Q'), the string
--               "18446744073709551615", or the Composite values listed in
--               ARR (@val, and $val = $val[0]); the result printed with
--               Perl's stringification and its kind from B's flags.
--               File::RandomAccess's Read of 18446744073709551615 bytes from
--               a six-byte scalar returns 6 and the six bytes, and its Seek
--               to that offset in a file fails (the port's Seek in a string
--               fails as well).
--------------------------------------------------------------------------------

local TestLib = require('test.TestLib')
local is, done = TestLib.is, TestLib.done
local perl = require('lexiftool.perl')
local ExifTool = require('lexiftool')
local RandomAccess = require('lexiftool.RandomAccess')

local U = '18446744073709551615'

-- { module, table, tag ID, conversion, argument kind, perl's result }
local CASES = {
    { 'Scalado',      'Main',          'WDTH',                'ValueConv',     'UV',  'UV 18446744073709551615' },
    { 'BMP',          'Main',          0x0008,                'ValueConv',     'UV',  'UV 18446744073709551615' },
    { 'PhaseOne',     'Main',          0x0400,                'ValueConv',     'UV',  'IV 0' },
    { 'Olympus',      'Main',          0x1000,                'ValueConv',     'UV',  'IV 0' },
    { 'Kodak',        'Free',          'StSV',                'ValueConv',     'UV',  'IV 0' },
    { 'CanonRaw',     'ExposureInfo',  0x0001,                'ValueConv',     'UV',  'IV 0' },
    { 'XMP',          'exif',          'ShutterSpeedValue',   'ValueConv',     'STR', 'IV 0' },
    { 'Exif',         'Main',          0x9201,                'ValueConv',     'UV',  'IV 0' },
    { 'Exif',         'Main',          0xa301,                'ValueConvInv',  'UV',  'STR \xff' },
    { 'Exif',         'Main',          0xa301,                'ValueConvInv',  'STR', 'STR \xff' },
    { 'PanasonicRaw', 'CameraIFD',     0x1302,                'ValueConv',     'UV',  'IV 0' },
    { 'GPS',          'Composite',     'GPSAltitude',         'ValueConv',     'ARR', 'NV -1.84467440737096e+19' },
    { 'QuickTime',    'Composite',     'GPSAltitude',         'ValueConv',     'ARR', 'UV 18446744073709551615' },
    { 'QuickTime',    'Composite',     'GPSAltitude2',        'ValueConv',     'ARR', 'NV 1.84467440737096e+19' },
}
-- (the Composite values of the ARR cases, 0-based like @val)
local ARR = {
    GPS = { [0] = nil, [1] = nil, [2] = U, [3] = 1 },
    GPSAltitude = { [0] = '10 20 ' .. U },
    GPSAltitude2 = { [0] = 'Lat=10 Lon=20 Alt=-' .. U },
}

-- the kind and value of a result (a string as its bytes; '\xff' in CASES
-- is the byte perl printed)
local function show(r)
    if r == nil then return 'undef' end
    if perl.isUV(r) then return 'UV ' .. perl.str(r) end
    if math.type(r) == 'integer' then return 'IV ' .. perl.str(r) end
    if math.type(r) == 'float' then return 'NV ' .. perl.str(r) end
    return 'STR ' .. perl.str(r)
end

local et = ExifTool.new()
for _, case in ipairs(CASES) do
    local mod, tbl, tag, conv, kind, want = case[1], case[2], case[3], case[4], case[5], case[6]
    require('lexiftool.' .. mod)
    local ti = ExifTool.GetTagTable('lexiftool.' .. mod .. '.' .. tbl)[tag]
    if type(ti) == 'table' and ti[1] then ti = ti[1] end
    local val
    if kind == 'UV' then
        val = perl.num(U)
    elseif kind == 'STR' then
        val = U
    else
        val = ARR[mod == 'GPS' and 'GPS' or tag]
    end
    local ok, r = pcall(ti[conv], et, val)
    local label = ('%s::%s %s %s of a %s'):format(mod, tbl, perl.str(tag), conv, kind)
    is(want, ok and show(r) or ('error: ' .. tostring(r)), label .. ' as in Perl')
end

-- RandomAccess Read with a UV length reads what is there
local raf = RandomAccess:new({ ref = 'SCALAR', value = 'abcdef' })
local ok, n, buff = pcall(raf.Read, raf, perl.num(U))
is(true, ok, 'RandomAccess Read with a UV length does not raise')
is(6, n, 'RandomAccess Read with a UV length returns the byte count, as in Perl')
is('abcdef', buff, 'RandomAccess Read with a UV length reads the whole data, as in Perl')
is(nil, raf:Seek(perl.num(U), 0), 'RandomAccess Seek to a UV offset in a string fails')

-- RandomAccess Seek in a file: an offset from 2^63 on is negative for Perl's
-- seek and fails, a fraction is dropped
local fh = assert(io.open(TestLib.T_DIR .. '/images/EXE.elf', 'rb'))
raf = RandomAccess:new(fh)
ok, n = pcall(raf.Seek, raf, perl.num(U), 0)
is(true, ok, 'RandomAccess Seek to a UV offset does not raise')
is(nil, n, 'RandomAccess Seek to a UV offset fails, as in Perl')
is(1, raf:Seek(4.75, 0), 'RandomAccess Seek to a fractional offset succeeds')
is(4, raf:Tell(), 'RandomAccess Seek truncates the offset, as in Perl')
fh:close()

done()
