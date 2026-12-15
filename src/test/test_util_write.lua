--------------------------------------------------------------------------------
-- File:         test/test_util_write.lua
--
-- Description:  The write path helpers of lexiftool.util (src/lexiftool/util.c)
--               against the Lua code they replace (for keysCopy, dropKeys
--               and addDirScan the block in the comment at their call in the
--               library source, read from there): keysCopy (the check of
--               perl.keys's key cache), sortedKeys (perl.keys's sort, against
--               its Lua sort), dropKeys (TagTableKeys's loop),
--               addDirScan (GetAddDirHash's loop), getIntFn/setIntFn
--               (Get8s .. Get32u, Set16u/Set32u over their upstream lines),
--               fread (RandomAccess's read of a file handle) and fixupShift
--               (Fixup::ApplyFixup's pointer loop) -- each on many inputs,
--               results and side effects compared. Then writes of a set of
--               t/images files, once with the helpers and once with the
--               library loaded over Lua stand-ins for all of them, compared
--               byte for byte.
--------------------------------------------------------------------------------

local TestLib = require('test.TestLib')
local is, ok = TestLib.is, TestLib.ok
local util = require('lexiftool.util')
local carray = require('carray')
local ExifTool = require('lexiftool')
local perl = require('lexiftool.perl')

local T_DIR = TestLib.T_DIR
math.randomseed(20261214)

local function bytesOf(c) return c:tostring() end
local function newBytes(s) return carray.new('char'):append(s) end

-- the Lua code the helpers replace -----------------------------------------
-- keysCopy, dropKeys and addDirScan replace a whole Lua block, which stays
-- as a comment at the call in the library source: the test takes those
-- lines from there and runs them, so the comment and what the helper is
-- checked against are the same code.  (The test reads the source file; the
-- library itself never does.)

-- The lines `first` .. `last` of the comment in src/<file> whose lines
-- start with `prefix` (the code's indentation and '-- '), without it.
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

-- A function of the commented block, its free names the chunk's arguments.
local function blockFunction(file, prefix, first, last, names)
    local src = 'local ' .. names .. ' = ...\n' .. commentedBlock(file, prefix, first, last)
    return assert(load(src, '=' .. file .. ' (comment)'))
end

-- perl/core.lua's cachedKeys, the lines util.keysCopy runs
local keysCopyBlock = blockFunction('lexiftool/perl/core.lua', '        -- ',
    'local n, m = 0, #list', 'return tmove(list, 1, m, 1, {})', 'h, list, tmove')
local function keysCopyLua(h, list)
    return keysCopyBlock(h, list, table.move)
end

-- lexiftool.lua's TagTableKeys, the lines util.dropKeys runs
local dropKeysBlock = blockFunction('lexiftool.lua', '    -- ',
    'local keyList = { }', 'return keyList', 'perl, specialTags, tagTablePtr')
local function dropKeysLua(list, skip)
    return dropKeysBlock({ keys = function() return list end }, skip, nil)
end

-- Writer.lua's GetAddDirHash, the loop util.addDirScan runs
local addDirScanBlock = blockFunction('lexiftool/Writer.lua', '    -- ',
    'for _, tagID in ipairs(ExifTool.TagTableKeys(tagTablePtr)) do', 'end',
    'ExifTool, perlTruthy, tagTablePtr, editDirs, addDirs, parent, addDirHash, editDirHash')
local function addDirScanLua(keys, tagTablePtr, editDirs, addDirs, parent, addDirHash, editDirHash, getList)
    local et = { TagTableKeys = function() return keys end, GetTagInfoList = getList }
    addDirScanBlock(et, ExifTool.perlTruthy, tagTablePtr, editDirs, addDirs, parent, addDirHash, editDirHash)
end

-- Fixup::ApplyFixup's pointer loop from pointer i0 on (a copy of the live
-- loop in Fixup.lua, which goes on from util.fixupShift's index), with the
-- upstream lines of Get16s/Get32s and Set16u/Set32u
local function fixupLoopLua(i0, pointers, start, shift, dataPt, size)
    local get = size == 2 and function(d, p) return ExifTool.DoUnpack(2, 's', d, p) end
                           or function(d, p) return ExifTool.DoUnpack(4, 'l', d, p) end
    local set = size == 2 and function(v, d, p) return ExifTool.DoPackStd('S', v, d, p) end
                           or function(v, d, p) return ExifTool.DoPackStd('L', v, d, p) end
    for i = i0, #pointers do
        local ptr = pointers[i]
        ptr = ptr + start
        pointers[i] = ptr
        if shift ~= 0 then
            set(get(dataPt, ptr) + shift, dataPt, ptr)
        end
    end
end

-- keysCopy -------------------------------------------------------------------

local function sameList(a, b)
    if a == nil or b == nil then return a == b end
    if #a ~= #b then return false end
    for i = 1, #a do
        if a[i] ~= b[i] and not (a[i] ~= a[i] and b[i] ~= b[i]) then return false end
    end
    return true
end

do
    local bad, fresh = 0, true
    local keyPool = { 'a', 'b', 'GROUPS', '', '0', 0, 1, 2, 7, 1.5, -3, 2^53, true, false }
    for _ = 1, 3000 do
        local h, list = {}, {}
        for _ = 1, math.random(0, 12) do
            local k = keyPool[math.random(#keyPool)]
            if h[k] == nil then h[k] = math.random(3) == 1 and false or k; list[#list + 1] = k end
        end
        local r = math.random(6)
        if r == 1 then list[#list + 1] = 'zz'                          -- one more in the list
        elseif r == 2 and #list > 0 then table.remove(list, 1)        -- one key missing
        elseif r == 3 and #list > 0 then list[1] = 'zz'                -- one key changed
        elseif r == 4 then list = {} end
        local a, b = util.keysCopy(h, list), keysCopyLua(h, list)
        if not sameList(a, b) then bad = bad + 1 end
        if a and a == list then fresh = false end
    end
    is(0, bad, 'keysCopy: 3000 random tables and lists = the Lua check')
    ok(fresh, 'keysCopy: the copy is a new table')
    local big = {}
    for i = 1, 600 do big[i] = 'k' .. i end
    local h = {}
    for _, k in ipairs(big) do h[k] = 1 end
    ok(sameList(util.keysCopy(h, big), big), 'keysCopy: 600 keys')
    h.k1 = nil
    h.extra = 1
    is(nil, util.keysCopy(h, big), 'keysCopy: same count, one key replaced -> nil')
    -- a table with a metatable is read raw, as next/rawget
    local mt = setmetatable({ x = 1 }, { __index = function() return 1 end })
    is(nil, util.keysCopy(mt, { 'x', 'y' }), 'keysCopy: __index does not count')
end

-- sortedKeys -------------------------------------------------------------------
-- perl.keys's order (names bytewise, an integer before the string of the same
-- name), from perl.keys's own Lua sort: a table with __pairs is never handed
-- to util.sortedKeys or the key cache, so perl.keys sorts its keys in Lua

local function luaKeys(h)
    local p = setmetatable({}, { __pairs = function(t) return next, t, nil end })
    for k, v in next, h do p[k] = v end
    return perl.keys(p)
end

do
    local bad = 0
    local function randKey()
        local r = math.random(6)
        if r == 1 then return math.random(-1000, 1000) end
        if r == 2 then return tostring(math.random(-1000, 1000)) end
        if r == 3 then return math.random(math.mininteger, math.maxinteger) end
        if r == 4 then return ('x'):rep(math.random(0, 50)) .. math.random(9) end
        local b = {}
        for j = 1, math.random(0, 6) do b[j] = string.char(math.random(0, 255)) end
        return table.concat(b)
    end
    for _ = 1, 3000 do
        local h = {}
        for _ = 1, math.random(0, 40) do h[randKey()] = true end
        local a, b = util.sortedKeys(h), luaKeys(h)
        local same = sameList(a, b)
        if same then
            for i = 1, #a do
                if math.type(a[i]) ~= math.type(b[i]) then same = false end
            end
        end
        if not same then bad = bad + 1 end
    end
    is(0, bad, 'sortedKeys: 3000 random tables of strings and integers = perl.keys\'s Lua sort')
    ok(sameList({ '\0', -1, '-1', -10, 1, '1', 10, 2, 'a', 'a\0', 'a\0b', 'ab', '\128', '\255' },
                util.sortedKeys({ ['a\0b'] = 1, [10] = 1, ab = 1, [-1] = 1, ['\255'] = 1, ['1'] = 1,
                                  a = 1, [2] = 1, ['-1'] = 1, [1] = 1, ['a\0'] = 1, [-10] = 1,
                                  ['\0'] = 1, ['\128'] = 1 })),
       'sortedKeys: bytewise names, an integer before its digits as a string')
    local exifMain = ExifTool.GetTagTable('lexiftool.Exif.Main')
    ok(sameList(util.sortedKeys(exifMain), luaKeys(exifMain)), 'sortedKeys: Exif::Main')
    is(nil, util.sortedKeys({ a = 1, [1.5] = 1 }), 'sortedKeys: a float key -> nil (the Lua sort names it)')
    is(nil, util.sortedKeys({ a = 1, [true] = 1 }), 'sortedKeys: a boolean key -> nil')
    is(nil, util.sortedKeys({ a = 1, [{}] = 1 }), 'sortedKeys: a table key -> nil')
    ok(sameList({}, util.sortedKeys({})), 'sortedKeys: no keys')
    ok(sameList({ 'x' }, util.sortedKeys({ x = 1 })), 'sortedKeys: one key')
    -- (raw keys, as next)
    local mt = setmetatable({ b = 1, a = 1 }, { __index = function() return 1 end })
    ok(sameList({ 'a', 'b' }, util.sortedKeys(mt)), 'sortedKeys: raw keys of a table with a metatable')
end

-- dropKeys ---------------------------------------------------------------------

do
    local bad = 0
    local skipPool = { true, false, 0, '', 'x', 1 }
    for _ = 1, 2000 do
        local list, skip = {}, {}
        for i = 1, math.random(0, 20) do
            list[i] = math.random(2) == 1 and ('k' .. math.random(8)) or math.random(8)
        end
        for _ = 1, math.random(0, 6) do
            local k = math.random(2) == 1 and ('k' .. math.random(8)) or math.random(8)
            skip[k] = skipPool[math.random(#skipPool)]
        end
        local want = dropKeysLua(list, skip)
        local got = util.dropKeys(list, skip)
        if got ~= list or not sameList(got, want) or rawlen(got) ~= #want then bad = bad + 1 end
    end
    is(0, bad, 'dropKeys: 2000 random lists = the Lua loop, in place')
    local skip = setmetatable({}, { __index = function(_, k) return k == 'b' end })
    ok(sameList(util.dropKeys({ 'a', 'b', 'c' }, skip), { 'a', 'c' }), 'dropKeys: skip read with __index')
    local exifMain = ExifTool.GetTagTable('lexiftool.Exif.Main')
    ok(sameList(ExifTool.TagTableKeys(exifMain), dropKeysLua(perl.keys(exifMain), ExifTool.specialTags)),
        'TagTableKeys of Exif::Main = the Lua loop over perl.keys')
end

-- addDirScan -------------------------------------------------------------------

-- A deep copy that keeps shared tables shared.
local function deepCopy(v, seen)
    if type(v) ~= 'table' then return v end
    seen = seen or {}
    if seen[v] then return seen[v] end
    local c = {}
    seen[v] = c
    for k, x in pairs(v) do c[deepCopy(k, seen)] = deepCopy(x, seen) end
    return setmetatable(c, getmetatable(v))
end

-- A description of a value: tables by their structure (an Id field names a
-- tag info, a table seen before is named by its first path), so that two
-- copies run through the two scans can be compared.
local function describe(v, seen, path)
    if type(v) ~= 'table' then return type(v) .. ':' .. tostring(v) end
    seen = seen or {}
    if seen[v] then return '<' .. seen[v] .. '>' end
    path = path or '$'
    seen[v] = path
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) .. type(a) < tostring(b) .. type(b) end)
    local parts = {}
    for _, k in ipairs(keys) do
        parts[#parts + 1] = tostring(k) .. '=' .. describe(v[k], seen, path .. '.' .. tostring(k))
    end
    return '{' .. table.concat(parts, ',') .. '}'
end

local function randomTagTable()
    local t, id = { GROUPS = { [0] = 'Test' } }, 0
    local dirNames = { 'IFD0', 'ExifIFD', 'GPS', 'Sub1', 'Sub2' }
    local shared = { TagTable = 'Shared' }      -- (one SubDirectory under two tags)
    local function info()
        id = id + 1
        local ti = { Name = dirNames[math.random(#dirNames)], Id = id }
        local r = math.random(7)
        if r <= 2 then ti.SubDirectory = { TagTable = 'X', DirName = dirNames[math.random(#dirNames)] }
        elseif r == 3 then ti.SubDirectory = { TagTable = 'X' }
        elseif r == 4 then ti.SubDirectory = { TagTable = 'X', DirName = ({ '', '0', 0, false })[math.random(4)] }
        elseif r == 5 then ti.SubDirectory = shared end
        return ti
    end
    for k = 1, math.random(0, 30) do
        local key = math.random(2) == 1 and k or ('t' .. k)
        local r = math.random(6)
        if r == 1 then t[key] = 'PlainName' .. k            -- converted by GetTagInfoList
        elseif r == 2 then t[key] = { info(), info(), info() }
        else t[key] = info() end
    end
    return t
end

do
    local bad, badEffects = 0, 0
    local values = { 'IFD0', 'ExifIFD', '0', '', 1, 0, nil }
    for _ = 1, 1500 do
        local t = randomTagTable()
        local editDirs, addDirs = {}, {}
        for _, d in ipairs({ 'IFD0', 'ExifIFD', 'GPS', 'Sub1', 'Sub2' }) do
            editDirs[d] = values[math.random(#values)]
            addDirs[d] = values[math.random(#values)]
        end
        local parent = ({ 'IFD0', 'ExifIFD', 1 })[math.random(3)]
        local t1, t2 = deepCopy(t), deepCopy(t)
        local keys = ExifTool.TagTableKeys(t)
        local a1, e1, a2, e2 = {}, {}, {}, {}
        addDirScanLua(keys, t1, editDirs, addDirs, parent, a1, e1, ExifTool.GetTagInfoList)
        util.addDirScan(keys, t2, editDirs, addDirs, parent, a2, e2, ExifTool.GetTagInfoList)
        if describe(a1) ~= describe(a2) or describe(e1) ~= describe(e2) then bad = bad + 1 end
        if describe(t1) ~= describe(t2) then badEffects = badEffects + 1 end
    end
    is(0, bad, 'addDirScan: 1500 random tag tables, the two hashes = the Lua loop')
    is(0, badEffects, 'addDirScan: the same DirName names and converted tag infos in the table')

    -- the real tables, as GetAddDirHash sees them
    local et = ExifTool.new()
    local cases = {
        { 'lexiftool.Exif.Main', 'IFD0', { ExifIFD = 'IFD0', GPS = 'IFD0', IFD1 = 'IFD0', SubIFD = 'IFD0' }, { GPS = 'IFD0' } },
        { 'lexiftool.Exif.Main', 'ExifIFD', { InteropIFD = 'ExifIFD', MakerNotes = 'ExifIFD' }, { InteropIFD = 'ExifIFD' } },
        { 'lexiftool.QuickTime.Main', 'MOV', { Movie = 'MOV', Meta = 'MOV' }, { Meta = 'MOV' } },
        { 'lexiftool.QuickTime.UserData', 'UserData', { Meta = 'UserData', XMP = 'UserData' }, {} },
    }
    for _, c in ipairs(cases) do
        local t = ExifTool.GetTagTable(c[1])
        local a1, e1 = {}, {}
        addDirScanLua(ExifTool.TagTableKeys(t), t, c[3], c[4], c[2], a1, e1, ExifTool.GetTagInfoList)
        et.EDIT_DIRS, et.ADD_DIRS = c[3], c[4]
        local a2, e2 = require('lexiftool.Writer').GetAddDirHash(et, t, c[2])
        local same = true
        for _, pair in ipairs({ { a1, a2 }, { e1, e2 } }) do
            local n1, n2 = 0, 0
            for k, v in pairs(pair[1]) do n1 = n1 + 1; if pair[2][k] ~= v then same = false end end
            for _ in pairs(pair[2]) do n2 = n2 + 1 end
            if n1 ~= n2 then same = false end
        end
        ok(same and next(e2) ~= nil, 'GetAddDirHash of ' .. c[1] .. ' under ' .. c[2] .. ' = the Lua loop')
    end
end

-- Get8s .. Get32u, Set16u/Set32u ------------------------------------------------

do
    local getters = {
        { 'Get8s', function(d, p) return ExifTool.DoUnpackStd('c', d, p) end },
        { 'Get8u', function(d, p) return ExifTool.DoUnpackStd('C', d, p) end },
        { 'Get16s', function(d, p) return ExifTool.DoUnpack(2, 's', d, p) end },
        { 'Get16u', function(d, p) return ExifTool.DoUnpackStd('S', d, p) end },
        { 'Get32s', function(d, p) return ExifTool.DoUnpack(4, 'l', d, p) end },
        { 'Get32u', function(d, p) return ExifTool.DoUnpackStd('L', d, p) end },
    }
    local positions = { 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, -1, -4, 1.0, 2.5, '3' }
    local saveOrder = ExifTool.GetByteOrder()
    local bad, n = 0, 0
    for _, order in ipairs({ 'MM', 'II' }) do
        ExifTool.SetByteOrder(order)
        for _ = 1, 150 do
            local t = {}
            for i = 1, math.random(0, 9) do t[i] = string.char(math.random(0, 255)) end
            local s = table.concat(t)
            for _, g in ipairs(getters) do
                for _, pos in ipairs(positions) do
                    for _, asCarray in ipairs({ false, true }) do
                        local d1 = asCarray and newBytes(s) or s
                        local d2 = asCarray and newBytes(s) or s
                        local w1, w2 = {}, {}
                        local old = perl.SIG.__WARN__
                        perl.SIG.__WARN__ = function(m) w1[#w1 + 1] = m end
                        local r1 = table.pack(pcall(ExifTool[g[1]], d1, pos))
                        perl.SIG.__WARN__ = function(m) w2[#w2 + 1] = m end
                        local r2 = table.pack(pcall(g[2], d2, pos))
                        perl.SIG.__WARN__ = old
                        n = n + 1
                        -- (an error is a fresh die object each time: compared
                        --  by its message)
                        if r1.n ~= r2.n or r1[1] ~= r2[1] or math.type(r1[2]) ~= math.type(r2[2])
                            or (r1[1] and r1[2] ~= r2[2]) or (not r1[1] and tostring(r1[2]) ~= tostring(r2[2]))
                            or #w1 ~= #w2 or w1[1] ~= w2[1] then
                            bad = bad + 1
                        end
                    end
                end
            end
        end
    end
    is(0, bad, 'Get8s .. Get32u: ' .. n .. ' calls (strings, carrays, both byte orders) = the upstream lines')

    local setters = {
        { 'Set16u', function(v, d, p) return ExifTool.DoPackStd('S', v, d, p) end },
        { 'Set32u', function(v, d, p) return ExifTool.DoPackStd('L', v, d, p) end },
    }
    local vals = { 0, 1, 0x1234, 0xffff, 0x10000, 0xffffffff, 0x100000000, -1, -0x8000, 5.0, 2.5, '7', 'x', true }
    local poss = { 0, 1, 2, 4, 6, 7, 8, -1, 2.0, '1', nil }
    bad, n = 0, 0
    for _, order in ipairs({ 'MM', 'II' }) do
        ExifTool.SetByteOrder(order)
        for _, st in ipairs(setters) do
            for _, v in ipairs(vals) do
                for withData = 0, 2 do
                    for _, pos in ipairs(poss) do
                        local d1 = withData == 1 and newBytes('abcdefgh') or nil
                        local d2 = withData == 1 and newBytes('abcdefgh') or nil
                        local p = withData > 0 and pos or nil
                        local w1, w2 = {}, {}
                        local old = perl.SIG.__WARN__
                        perl.SIG.__WARN__ = function(m) w1[#w1 + 1] = m end
                        local r1 = table.pack(pcall(ExifTool[st[1]], v, d1, p))
                        perl.SIG.__WARN__ = function(m) w2[#w2 + 1] = m end
                        local r2 = table.pack(pcall(st[2], v, d2, p))
                        perl.SIG.__WARN__ = old
                        n = n + 1
                        local same = r1.n == r2.n and r1[1] == r2[1] and #w1 == #w2 and w1[1] == w2[1]
                            and tostring(r1[2]) == tostring(r2[2])
                            and (d1 == nil or bytesOf(d1) == bytesOf(d2))
                        if not same then bad = bad + 1 end
                    end
                end
            end
        end
    end
    is(0, bad, 'Set16u/Set32u: ' .. n .. ' calls (values, no data, carray at and past the end) = DoPackStd')
    ExifTool.SetByteOrder(saveOrder)
end

-- fread -----------------------------------------------------------------------

do
    local path = os.tmpname()
    local function luaRead(fp, len)
        local okR, data = pcall(fp.read, fp, len)
        if not okR then return 'error' end
        return data
    end
    local bad, n = 0, 0
    for _, size in ipairs({ 0, 1, 100, 8191, 8192, 8193, 20000, 70000 }) do
        local t = {}
        for i = 1, size do t[i] = string.char(math.random(0, 255)) end
        local f = assert(io.open(path, 'wb'))
        f:write(table.concat(t))
        f:close()
        for _, pos in ipairs({ 0, 1, size // 2, size - 1, size, size + 5 }) do
            for _, len in ipairs({ 1, 7, 100, 8191, 8192, 8193, 65536, 100000 }) do
                local f1, f2 = assert(io.open(path, 'rb')), assert(io.open(path, 'rb'))
                f1:seek('set', pos)
                f2:seek('set', pos)
                local a, b = util.fread(f1, len), luaRead(f2, len)
                n = n + 1
                if a ~= b or f1:seek('cur') ~= f2:seek('cur') or f1:read(3) ~= f2:read(3) then bad = bad + 1 end
                f1:close()
                f2:close()
            end
        end
    end
    os.remove(path)
    is(0, bad, 'fread: ' .. n .. ' reads (sizes, positions, lengths around 8 KB) = fp:read, the position too')
    local f = assert(io.open(T_DIR .. '/images/Canon.jpg', 'rb'))
    is(false, util.fread(f, 0), 'fread: length 0 -> false (fp:read takes it)')
    is(false, util.fread(f, -1), 'fread: negative length -> false')
    is(false, util.fread(f, 2.5), 'fread: a float length -> false')
    f:close()
    is(false, util.fread(f, 10), 'fread: a closed file -> false')
    is(false, util.fread({}, 10), 'fread: not a file handle -> false')
end

-- fixupShift --------------------------------------------------------------------

do
    local bad, n, midway = 0, 0, 0
    for _ = 1, 4000 do
        local size = math.random(2) == 1 and 2 or 4
        local big = math.random(2) == 1
        local len = math.random(0, 40)
        local t = {}
        for i = 1, len do t[i] = string.char(math.random(0, 255)) end
        local s = table.concat(t)
        local pointers = {}
        for i = 1, math.random(0, 8) do
            local r = math.random(12)
            if r == 1 then pointers[i] = 1.5
            elseif r == 2 then pointers[i] = len + math.random(0, 3) - size     -- at or past the end
            elseif r == 3 and i > 1 then pointers[i] = pointers[i - 1]           -- the same pointer again
            else pointers[i] = math.random(-2, math.max(-2, len - size)) end
        end
        local start = ({ 0, 0, 1, 4, -2, 1.0 })[math.random(6)]
        local shift = ({ 0, 1, -1, 100, -100000, 0x7fffffff, 2.5 })[math.random(7)]
        local p1, p2 = { table.unpack(pointers) }, { table.unpack(pointers) }
        local d1, d2 = newBytes(s), newBytes(s)
        ExifTool.SetByteOrder(big and 'MM' or 'II')
        local w1, w2 = {}, {}
        local old = perl.SIG.__WARN__
        perl.SIG.__WARN__ = function(m) w1[#w1 + 1] = m end
        local i0 = util.fixupShift(p1, start, shift, d1, size, big)
        if i0 > 1 and i0 <= #p1 then midway = midway + 1 end
        local okC = pcall(fixupLoopLua, i0, p1, start, shift, d1, size)
        perl.SIG.__WARN__ = function(m) w2[#w2 + 1] = m end
        local okL = pcall(fixupLoopLua, 1, p2, start, shift, d2, size)
        perl.SIG.__WARN__ = old
        n = n + 1
        if okC ~= okL or bytesOf(d1) ~= bytesOf(d2) or not sameList(p1, p2) or #w1 ~= #w2 then
            bad = bad + 1
        end
    end
    ExifTool.SetByteOrder('MM')
    is(0, bad, 'fixupShift + the Lua loop from its index: ' .. n .. ' random cases = the Lua loop alone')
    ok(midway > 100, 'fixupShift: ' .. midway .. ' random cases stop midway, the Lua loop takes the rest')
    -- as in the maker notes of some cameras: a value plus the shift below 0
    -- (written as pack does, modulo 2^32) stops C at the second pointer, the
    -- Lua loop of ApplyFixup takes it and the third
    for _, order in ipairs({ 'MM', 'II' }) do
        ExifTool.SetByteOrder(order)
        local big = order == 'MM'
        local d = newBytes(('\0'):rep(12))
        ExifTool.Set32u(100, d, 0)
        ExifTool.Set32u(0xfffffff6, d, 4)       -- -10 as a signed value
        ExifTool.Set32u(200, d, 8)
        local p = { 0, 4, 8 }
        local i0 = util.fixupShift(p, 0, 8, d, 4, big)
        is(2, i0, 'fixupShift ' .. order .. ': stops at the pointer whose sum is below 0')
        fixupLoopLua(i0, p, 0, 8, d, 4)
        ok(ExifTool.Get32u(d, 0) == 108 and ExifTool.Get32u(d, 4) == 0xfffffffe
            and ExifTool.Get32u(d, 8) == 208, 'fixupShift ' .. order .. ': the Lua loop writes the rest')
        local fx = require('lexiftool.Fixup').new()
        d = newBytes(('\0'):rep(12))
        ExifTool.Set32u(100, d, 0)
        ExifTool.Set32u(0xfffffff6, d, 4)
        ExifTool.Set32u(200, d, 8)
        for _, ptr in ipairs({ 0, 4, 8 }) do fx:AddFixup(ptr) end
        fx.Shift = 8
        d = fx:ApplyFixup(d)
        ok(ExifTool.Get32u(d, 0) == 108 and ExifTool.Get32u(d, 4) == 0xfffffffe
            and ExifTool.Get32u(d, 8) == 208, 'ApplyFixup ' .. order .. ': C and the Lua loop together')
    end
    local p = { 0, 2 }
    is(3, util.fixupShift(p, 2, 0, nil, 2, true), 'fixupShift: no shift, no data needed')
    ok(p[1] == 2 and p[2] == 4, 'fixupShift: pointers moved by start')
    is(1, util.fixupShift({ 0 }, 0, 1, 'abcd', 4, true), 'fixupShift: a string is left to the Lua loop')
end

-- write round trips --------------------------------------------------------------
-- The same writes with the helpers and with the library loaded over Lua
-- stand-ins for all of them (the code they replace), compared byte for byte.

local files = { 'Canon.jpg', 'Canon1DmkIII.jpg', 'Nikon.jpg', 'NikonD70.jpg', 'Sony.jpg', 'Pentax.jpg',
    'Olympus.jpg', 'Panasonic.jpg', 'FujiFilm.jpg', 'Writer.jpg', 'ExifTool.jpg', 'XMP.jpg', 'DNG.dng',
    'Nikon.nef', 'CanonRaw.cr2', 'ExifTool.tif', 'Panasonic.rw2', 'QuickTime.mov', 'QuickTime.heic',
    'PDF.pdf', 'PNG.png' }
local sets = {
    { { 'Artist', 'x' } },
    { { 'XMP-dc:Title', 'x' } },
    { { 'all', nil } },
    { { 'Title', 'x' } },
    { { 'all', nil }, { 'Artist', 'y' } },
}

local function writeAll()
    local Lib = require('lexiftool')
    local out = {}
    for _, file in ipairs(files) do
        for si, set in ipairs(sets) do
            local et = Lib:new()
            for _, nv in ipairs(set) do et:SetNewValue(nv[1], nv[2]) end
            local box = {}
            local rtn = et:WriteInfo(T_DIR .. '/images/' .. file, box)
            local info = et:GetInfo('Warning', 'Error')
            local msgs = {}
            for k, v in pairs(info) do msgs[#msgs + 1] = k .. '=' .. perl.str(v) end
            table.sort(msgs)
            local data = box.value
            if data ~= nil and type(data) ~= 'string' then data = data:tostring() end
            out[file .. ' #' .. si] = tostring(rtn) .. '|' .. table.concat(msgs, ';') .. '|' .. tostring(data)
        end
    end
    return out
end

local function unload()
    for name in pairs(package.loaded) do
        if name == 'lexiftool' or name:match('^lexiftool%.') then package.loaded[name] = nil end
    end
end

local withC = writeAll()
local whatC = debug.getinfo(require('lexiftool').Get16u, 'S').what

-- the library again, over a lexiftool.util whose write path helpers are the
-- Lua code they replace (getIntFn/setIntFn hand back the upstream line)
local realUtil = util
unload()
package.loaded['lexiftool.util'] = setmetatable({
    keysCopy = keysCopyLua,
    dropKeys = dropKeysLua,
    addDirScan = addDirScanLua,
    getIntFn = function(lua) return lua end,
    setIntFn = function(lua) return lua end,
    fread = function() return false end,
    fixupShift = function() return 1 end,
}, { __index = realUtil })
local withLua = writeAll()
local whatLua = debug.getinfo(require('lexiftool').Get16u, 'S').what
unload()
package.loaded['lexiftool.util'] = realUtil

local nCases, nDiff, nWritten = 0, 0, 0
for k, v in pairs(withC) do
    nCases = nCases + 1
    if withLua[k] ~= v then
        nDiff = nDiff + 1
        io.stderr:write('test_util_write: differs: ' .. k .. '\n')
    end
    if not v:find('|nil$') then nWritten = nWritten + 1 end
end
is('C Lua', whatC .. ' ' .. whatLua, 'write round trips: Get16u in C, then the upstream line')
ok(nWritten > 60, 'write round trips: ' .. nWritten .. ' of ' .. nCases .. ' writes produced a file')
is(0, nDiff, 'write round trips: ' .. nCases .. ' writes, output, return value and messages the same with the Lua code')

TestLib.done()
