--------------------------------------------------------------------------------
-- File:         test/test_util_maker.lua
--
-- Description:  Helpers of lexiftool.util (src/lexiftool/util.c) for maker
--               note data against the Lua code they replace: nikonDecrypt
--               (the byte loop of Nikon.pm's Decrypt) against the block in
--               the comment at its call in Nikon.lua, read from there;
--               unpackHex (perl.unpack of a template of 'H' codes alone:
--               Sony's PrintHex of every unknown cipher block, Protobuf's
--               hex values) against the facade's general unpack loop; the
--               comparison of an integer with a UV (Protobuf compares each
--               varint with two) against the values. Then reads (Unknown
--               on, as -a -u) and writes of the t/images files that run
--               these helpers, once with them and once with the library
--               loaded over Lua stand-ins, compared byte for byte.
--------------------------------------------------------------------------------

local TestLib = require('test.TestLib')
local is, ok = TestLib.is, TestLib.ok
local util = require('lexiftool.util')
local carray = require('carray')
local perl = require('lexiftool.perl')

local T_DIR = TestLib.T_DIR
math.randomseed(20261215)

local function rndBytes(n)
    local t = {}
    for i = 1, n do t[i] = string.char(math.random(0, 255)) end
    return table.concat(t)
end

-- nikonDecrypt against the commented lines -----------------------------------
-- (as in test_util_pdf.lua: the lines are taken from the comment at the call
--  in the library source; only the test reads the source file)

-- The lines `first` .. `last` of the comment in src/<file> whose lines start
-- with `prefix` (the code's indentation and '-- '), without it.
local function commentedBlock(file, prefix, first, last)
    local f = assert(io.open(TestLib.REPO_DIR .. '/src/' .. file, 'r'))
    local lines, on = {}, false
    for line in f:lines() do
        local isComment = line:sub(1, #prefix) == prefix
        local code = isComment and line:sub(#prefix + 1)
        if not on and code == first then on = true end
        if on then
            assert(isComment, file .. ': the commented block ends before `' .. last .. '`')
            lines[#lines + 1] = code
            if code == last then break end
        end
    end
    f:close()
    assert(on and lines[#lines] == last, file .. ': commented block `' .. first .. '` not found')
    return table.concat(lines, '\n')
end

-- Nikon.lua's Decrypt: the byte loop util.nikonDecrypt runs, with the return
-- around it; the decrypted block comes back
local decryptBlock = assert(load(table.concat({
    'local dataPt, start, len, ci0, cj, ck, unpack, pack, substr = ...',
    commentedBlock('lexiftool/Nikon.lua', '    -- ', "local data = { unpack('C*', substr(dataPt, start, len)) }",
        "return substr(dataPt, 0, start) .. pack('C*', table.unpack(data)) .. substr(dataPt, start + len)"),
}, '\n'), '=Nikon.lua (comment)'))
local function decryptLua(dataPt, start, len, ci0, cj, ck, p)
    p = p or perl
    return decryptBlock(dataPt, start, len, ci0, cj, ck, p.unpack, p.pack, p.substr)
end
-- (the live line)
local function decryptC(dataPt, start, len, ci0, cj, ck)
    local substr = perl.substr
    return substr(dataPt, 0, start) .. util.nikonDecrypt(substr(dataPt, start, len), ci0, cj, ck) ..
        substr(dataPt, start + len)
end

local dBad = 0
for i = 1, 6000 do
    local n = math.random(1, i <= 20 and 600 or 40)
    local data = rndBytes(n)
    local start = math.random(0, n - 1)
    local len = math.random(1, n - start)
    local ci0, cj, ck = math.random(0, 255), math.random(0, 255), math.random(0, 255)
    if decryptC(data, start, len, ci0, cj, ck) ~= decryptLua(data, start, len, ci0, cj, ck) then dBad = dBad + 1 end
end
is(0, dBad, 'nikonDecrypt: 6000 random blocks = the commented Lua lines')
is(true, util.nikonDecrypt(carray.new('char'):append('\1\2\3\250'), 7, 9, 0x60) ==
    util.nikonDecrypt('\1\2\3\250', 7, 9, 0x60), 'nikonDecrypt: a carray of bytes reads as its string')
is('', util.nikonDecrypt('', 1, 2, 3), 'nikonDecrypt: no bytes')
-- (decrypting twice from the same state is the identity: xor)
local plain = rndBytes(300)
is(true, plain == util.nikonDecrypt(util.nikonDecrypt(plain, 13, 200, 0x60), 13, 200, 0x60),
    'nikonDecrypt: its own inverse')
TestLib.err(function() util.nikonDecrypt('ab', nil, 1, 1) end, 'nikonDecrypt: a missing key is an error')

-- unpackHex: perl.unpack of 'H' templates against the general loop -----------
-- (the same template with 'a0' appended does not take the fast path: the
--  general loop, which yields one more value, '', before the position)

local function packResults(...) return table.pack(...) end
local hBad, hN = 0, 0
local counts = { '*', '0', '2', '4', '8', '16', '100', '' , '3' }
for i = 1, 4000 do
    local t = {}
    for k = 1, math.random(1, i % 50 == 0 and 300 or 6) do
        t[k] = 'H' .. counts[math.random(1, #counts)] .. (math.random(1, 5) == 1 and ' ' or '')
    end
    local fmt = table.concat(t)
    local s = rndBytes(math.random(0, 24))
    local off = math.random(1, 3) == 1 and math.random(0, #s + 3) or nil
    local subject = s
    if math.random(1, 4) == 1 then subject = carray.new('char'):append(s) end
    local fast = packResults(perl.unpack(fmt, subject, off))
    local slow = packResults(perl.unpack(fmt .. 'a0', subject, off))
    hN = hN + 1
    local same = slow[slow.n - (off and 1 or 0)] == '' and fast.n == slow.n - 1
    local j = 1
    for k = 1, slow.n do
        if k ~= slow.n - (off and 1 or 0) then
            same = same and fast[j] == slow[k] and math.type(fast[j]) == math.type(slow[k])
            j = j + 1
        end
    end
    if not same then
        hBad = hBad + 1
        if hBad <= 5 then io.write('# unpackHex: ', fmt, ' ', #s, ' ', tostring(off), '\n') end
    end
end
is(0, hBad, 'unpackHex: ' .. hN .. ' random templates/strings/offsets = the general unpack loop')
is('00 ff 7a', perl.join(' ', { perl.unpack(string.rep('H2', 3), '\0\255z') }), "unpackHex: PrintHex's template")
is(3, select('#', util.unpackHex('abc', 5, { -1, 2, 4 })), 'unpackHex: past the end, one value per code')
TestLib.err(function() util.unpackHex('abc', -1, { 2 }) end, 'unpackHex: a negative position is an error')
TestLib.err(function() util.unpackHex('abc', 0, 2) end, 'unpackHex: counts not a table is an error')

-- integer against UV --------------------------------------------------------

local uBad, uN = 0, 0
local ints = { 0, 1, -1, math.maxinteger, math.mininteger, 4294967296, -4294967296 }
for _ = 1, 200 do ints[#ints + 1] = math.random(math.mininteger, math.maxinteger) end
local uvs = { perl.uv(-1), perl.uv(math.mininteger), perl.uv(-4294967296) }
for _ = 1, 50 do uvs[#uvs + 1] = perl.uv(math.random(math.mininteger, -1)) end
for _, i in ipairs(ints) do
    for _, u in ipairs(uvs) do
        uN = uN + 1
        -- (u is 2^64 + u.iv: above every integer)
        local got = { i < u, i <= u, u < i, u <= i, u > i, u >= i, i > u, i >= u }
        local want = { true, true, false, false, true, true, false, false }
        local same = true
        for k = 1, #want do same = same and got[k] == want[k] end
        if not same then
            uBad = uBad + 1
        end
    end
end
for _, a in ipairs(uvs) do
    for _, b in ipairs(uvs) do
        uN = uN + 1
        local ua, ub = math.ult(a.iv, b.iv), math.ult(b.iv, a.iv)
        if (a < b) ~= ua or (a <= b) ~= not ub then uBad = uBad + 1 end
    end
end
is(0, uBad, 'UV comparisons: ' .. uN .. ' integer/UV and UV/UV pairs')
-- (a float still takes the general comparison)
local fGot = { 2.0 ^ 63 < perl.uv(-1), 2.0 ^ 65 > perl.uv(-1), 2.0 ^ 64 > perl.uv(-1), 0 / 0 < perl.uv(-1),
               perl.uv(math.mininteger) <= 2.0 ^ 63, perl.uv(math.mininteger) < 2.0 ^ 63 }
is('true true false false true false', table.concat({ tostring(fGot[1]), tostring(fGot[2]), tostring(fGot[3]),
    tostring(fGot[4]), tostring(fGot[5]), tostring(fGot[6]) }, ' '), 'UV comparisons: floats against a UV')

-- reads and writes with the helpers and with Lua stand-ins -----------------

local files = { 'NikonD2Hs.jpg', 'Google.jpg', 'ASF.wmv', 'MXF.mxf', 'PostScript.eps', 'ExifTool.jpg', 'XMP.svg',
                'TNEF.tnef', 'Kodak.jpg', 'Nikon.nef', 'Nikon.jpg', 'Sony.jpg', 'CanonVRD.dr4' }

local function serialize(v)
    if type(v) ~= 'table' then return type(v) .. ':' .. perl.str(v) end
    if v.ref == 'SCALAR' then
        local d = v.value
        if type(d) ~= 'string' then d = d:tostring() end
        return 'SCALAR:' .. d
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local t = {}
    for _, k in ipairs(keys) do t[#t + 1] = tostring(k) .. '=' .. serialize(v[k]) end
    return '{' .. table.concat(t, ',') .. '}'
end

local function runAll()
    local Lib = require('lexiftool')
    local out = {}
    for _, name in ipairs(files) do
        local path = T_DIR .. '/images/' .. name
        local et = Lib:new()
        et:Options('Duplicates', 1)
        et:Options('Unknown', 1)
        local info = et:ImageInfo(path)
        local keys = {}
        -- (the file system times may change between the two runs: reading
        --  the file sets its access time on a relatime mount right after a
        --  fresh checkout, and the inode change time follows any metadata
        --  update -- not part of what is compared)
        for k in pairs(info) do
            if not (k:find('^FileAccessDate') or k:find('^FileInodeChangeDate')) then
                keys[#keys + 1] = k
            end
        end
        table.sort(keys)
        local t = {}
        for _, k in ipairs(keys) do t[#t + 1] = k .. '=' .. serialize(info[k]) end
        out[name .. ' read'] = table.concat(t, '\n')
        for wi, nv in ipairs({ { 'Artist', 'x' }, { 'all', nil } }) do
            local et2 = Lib:new()
            et2:SetNewValue(nv[1], nv[2])
            local box = {}
            local rtn = et2:WriteInfo(path, box)
            local winfo = et2:GetInfo('Warning', 'Error')
            local msgs = {}
            for k, v in pairs(winfo) do msgs[#msgs + 1] = k .. '=' .. perl.str(v) end
            table.sort(msgs)
            local data = box.value
            if data ~= nil and type(data) ~= 'string' then data = data:tostring() end
            out[name .. ' write ' .. wi] = tostring(rtn) .. '|' .. table.concat(msgs, ';') .. '|' .. tostring(data)
        end
    end
    return out
end

local function unload()
    for name in pairs(package.loaded) do
        if name == 'lexiftool' or name:match('^lexiftool%.') then package.loaded[name] = nil end
    end
end

-- (count the helpers' calls in the run with them)
local calls = { nikonDecrypt = 0, unpackHex = 0 }
local realUtil = util
unload()
package.loaded['lexiftool.util'] = setmetatable({
    nikonDecrypt = function(...) calls.nikonDecrypt = calls.nikonDecrypt + 1 return realUtil.nikonDecrypt(...) end,
    unpackHex = function(...) calls.unpackHex = calls.unpackHex + 1 return realUtil.unpackHex(...) end,
}, { __index = realUtil })
local withC = runAll()

-- the library again, over a lexiftool.util whose helpers are the Lua lines
-- they replace: nikonDecrypt the commented lines (from a zero start), unpackHex
-- the 'H' branch of the general unpack loop, and the facade fast paths of
-- the measures that came with them (length, int, join) their Lua versions
unload()
local function P() return require('lexiftool.perl') end
package.loaded['lexiftool.util'] = setmetatable({
    nikonDecrypt = function(data, ci0, cj, ck)
        if type(data) ~= 'string' then data = data:tostring() end
        local p = P()
        return decryptLua(data, 0, #data, ci0, cj, ck, p)
    end,
    unpackHex = function(s, pos, list, withOff, base)
        local n, results = #s, {}
        for k = 1, #list do
            local count, len = list[k]
            if count < 0 then
                len = n - pos
            else
                len = math.min(count // 2, n - pos)
            end
            local v = len > 0 and s:sub(pos + 1, pos + len) or ''
            results[#results + 1] = (v:gsub('.', function(c) return ('%02x'):format(c:byte()) end))
            pos = pos + len
        end
        if withOff then results[#results + 1] = pos + base end
        return table.unpack(results)
    end,
    length = function(lua) return lua end,
    int = function(lua) return lua end,
    join = function(lua) return lua end,
}, { __index = realUtil })
local withLua = runAll()
unload()
package.loaded['lexiftool.util'] = realUtil

ok(calls.nikonDecrypt >= 3, 'reads and writes: nikonDecrypt ran (' .. calls.nikonDecrypt .. ' calls)')
ok(calls.unpackHex >= 1000, 'reads and writes: unpackHex ran (' .. calls.unpackHex .. ' calls)')
local nCases, nDiff = 0, 0
for k, v in pairs(withC) do
    nCases = nCases + 1
    if withLua[k] ~= v then
        nDiff = nDiff + 1
        if nDiff <= 5 then io.stderr:write('test_util_maker: differs: ' .. k .. '\n') end
    end
end
ok(withC['NikonD2Hs.jpg read']:find('\nShutterCount=', 1, true) ~= nil, 'NikonD2Hs.jpg: the decrypted ShutterCount')
is(0, nDiff, 'reads and writes: ' .. nCases .. ' results the same with the Lua lines')

TestLib.done()
