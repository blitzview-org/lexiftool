--------------------------------------------------------------------------------
-- File:         test/test_util_read.lua
--
-- Description:  The read path helpers of lexiftool.util (src/lexiftool/util.c)
--               against the Lua code they replace, the block in the comment
--               at their call in the library source, read from there:
--               xmpElement (ParseXMPElement's search for the next element
--               and its closing token), xmpAttr (one round of its attribute
--               loop) and groupFind (GroupMatches's loop over the group
--               names of a tag) -- each on many inputs, all results
--               compared. Then reads and writes of a set of t/images files,
--               once with the helpers and once with the library loaded over
--               Lua stand-ins for them, compared byte for byte.
--------------------------------------------------------------------------------

local TestLib = require('test.TestLib')
local is, ok = TestLib.is, TestLib.ok
local util = require('lexiftool.util')
local carray = require('carray')
local perl = require('lexiftool.perl')

local T_DIR = TestLib.T_DIR
math.randomseed(20261215)

-- the Lua code the helpers replace -------------------------------------------
-- (as in test_util_write.lua: the lines are taken from the comment at the
--  call in the library source, so the comment and what the helper is checked
--  against are the same code; only the test reads the source file)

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

-- XMP.lua's ParseXMPElement: the element loop's lines util.xmpElement runs,
-- inside the loop's head (the `pos > end_ - 4` check) and its two labels; a
-- found element returns what the code after the lines goes on with
local xmpElementBlock = assert(load(table.concat({
    'local dataPt, pos, end_, matches, matchesDyn, isMatch, substN, quotemeta, truthy, length = ...',
    'local err',
    'while true do',
    '    if pos > end_ - 4 then break end',
    commentedBlock('lexiftool/XMP.lua', '        -- ',
        '-- find start of next element, skipping over "<![CDATA[xxx]]>" sections',
        '    valEnd = valStart'),
    'end',
    '    do return prop, attrs, valStart, valEnd, wasComment, pos end',
    '    ::nextElement::',
    'end',
    'do return end',
    '::lastElement::',
    'return false, err',
}, '\n'), '=XMP.lua (comment)'))
local function xmpElementLua(dataPt, pos, end_)
    return xmpElementBlock(dataPt, pos, end_, perl.matches, perl.matchesDyn, perl.isMatch, perl.substN,
        perl.quotemeta, perl.truthy, perl.length)
end

-- XMP.lua's ParseXMPElement: the attribute loop's lines util.xmpAttr runs; the
-- loop's `break` leaves the repeat
local xmpAttrBlock = assert(load(table.concat({
    'local attrs, attrsPos, matches, matchesDyn, substr = ...',
    'local attr, quote, val',
    'repeat',
    commentedBlock('lexiftool/XMP.lua', '                -- ',
        [[attr, quote, attrsPos = matches(attrs, [[(\S+?)\s*=\s*(['"])]] .. ']]' .. [[, attrsPos)]],
        'val = substr(attrs, p0, attrsPos-p0-1)'),
    '    do return attr, val, attrsPos end',
    'until true',
}, '\n'), '=XMP.lua (comment)'))
local function xmpAttrLua(attrs, attrsPos)
    return xmpAttrBlock(attrs, attrsPos, perl.matches, perl.matchesDyn, perl.substr)
end

-- lexiftool.lua's GroupMatches: the loop util.groupFind runs
local groupFindBlock = assert(load('local groups, grp, lc = ...\nlocal found\n' ..
    commentedBlock('lexiftool.lua', '                        -- ', 'for i = 0, #groups do', 'end') ..
    '\nreturn found', '=lexiftool.lua (comment)'))
local function groupFindLua(groups, grp, lc)
    return groupFindBlock(groups, grp, lc or perl.lc)
end

-- all results of a call as one string (count, types and values)
local function results(...)
    local n = select('#', ...)
    local out = { n }
    for i = 1, n do
        local v = select(i, ...)
        out[#out + 1] = type(v) .. ':' .. (math.type(v) or '') .. ':' .. tostring(v)
    end
    return table.concat(out, '|')
end

-- xmpElement ---------------------------------------------------------------------

-- the XMP of t/images files as test data
local function slurp(name)
    local f = assert(io.open(T_DIR .. '/images/' .. name, 'rb'))
    local d = f:read('a')
    f:close()
    return d
end
local samples = {}
for _, name in ipairs({ 'XMP.xmp', 'XMP2.xmp', 'XMP3.xmp', 'XMP4.xmp', 'XMP5.xmp', 'XMP6.xmp', 'XMP7.xmp',
                        'XMP8.xmp', 'XMP9.xmp', 'XMP.svg' }) do
    samples[#samples + 1] = slurp(name)
end

-- random XMP-like text: element syntax, near misses, CDATA, comments
local pieces = { '<', '>', '/', '?', '<a>', '</a>', '<a/>', '<a:b x="1">', '</a:b>', '<a:b/>', '<a0>', '</a0>',
    '<ab>', '</ab>', '<a ', '<a\n/>', '<a/\n>', '<!--', '-->', '--', '<!-- c -->', '<!-- c --\n>', '<![CDATA[',
    ']]>', '<![CDATA[x]]>', '<?xpacket begin="x"?>', '</', '<?', ' ', '\n', '\t', 'x', '0', '=', '"', "'",
    'rdf:li', '<rdf:li>', '</rdf:li>', '\x80', '\xff', '<\x80b>', '</\x80b>', '-', '.', ':', '<a:b>', '<!' }
local function randomXMP()
    local t = {}
    for i = 1, math.random(0, 40) do t[i] = pieces[math.random(#pieces)] end
    return table.concat(t)
end
local function mutate(s)
    local n = #s
    if n == 0 then return s end
    local r = math.random(4)
    local a = math.random(n)
    if r == 1 then return s:sub(1, a) end                                     -- cut
    if r == 2 then return s:sub(a) end                                        -- head missing
    local b = math.min(n, a + math.random(0, 200))
    if r == 3 then return s:sub(1, a - 1) .. s:sub(b + 1) end                 -- a piece missing
    return s:sub(1, a - 1) .. pieces[math.random(#pieces)] .. s:sub(a)        -- one more piece
end

do
    local bad, n, found, errors, stops, viaCarray = 0, 0, 0, 0, 0, 0
    local function check(data, pos, end_)
        if pos > end_ - 4 then return end   -- (the loop checks before the lines)
        n = n + 1
        local subj = data
        if math.random(4) == 1 then subj = carray.new('char'):append(data); viaCarray = viaCarray + 1 end
        local want = results(xmpElementLua(subj, pos, end_))
        local got = results(util.xmpElement(subj, pos, end_))
        if got ~= want then
            bad = bad + 1
            if bad <= 3 then
                io.stderr:write(('test_util_read: xmpElement %q %d %d:\n  C   %s\n  Lua %s\n'):format(data, pos, end_, got, want))
            end
        end
        local first = util.xmpElement(subj, pos, end_)
        if first then found = found + 1 elseif first == false then errors = errors + 1 else stops = stops + 1 end
    end
    for _ = 1, 6000 do
        local data = randomXMP()
        local len = #data
        check(data, 0, len)
        check(data, math.random(0, len), len)
        local p = math.random(0, len)
        check(data, p, math.random(p, len))
    end
    for _, s in ipairs(samples) do
        local len = #s
        check(s, 0, len)
        for _ = 1, 60 do
            local m = mutate(s)
            check(m, 0, #m)
            local p = math.random(0, #m)
            check(m, p, #m)
            check(m, p, math.random(p, #m))
        end
        -- every element of the packet, as the recursion of ParseXMPElement walks it
        local pos, steps = 0, 0
        while pos <= len - 4 and steps < 3000 do
            check(s, pos, len)
            local prop, _, valStart, valEnd, _, p = util.xmpElement(s, pos, len)
            if not prop then break end
            if valEnd > valStart then check(s, valStart, valEnd) end
            pos = p
            steps = steps + 1
        end
    end
    is(0, bad, 'xmpElement: ' .. n .. ' calls = the Lua lines (' .. found .. ' elements, ' .. errors ..
        ' errors, ' .. stops .. ' ends; ' .. viaCarray .. ' on a carray)')
    ok(found > 1000 and errors > 100 and stops > 100, 'xmpElement: elements, errors and ends all covered')
end

-- fixed cases: the forms of each alternative
do
    local cases = {
        { '<a:b x="1">v</a:b>', 0 },
        { '<a:b x="1"/>tail', 0 },
        { '<a:b/\n>tail', 0 },                          -- '/' before a final newline of the attributes
        { '<?xpacket begin=""?><a>v</a>', 0 },
        { '<!-- c --><a>v</a>', 0 },
        { '<!-- c --\n><a>v</a>', 0 },                  -- "--$" before a final newline
        { '<!-- c > x --><a>v</a>', 0 },
        { '<!-- c > x <a>v</a>', 0 },                   -- no comment terminator: the end
        { '<![CDATA[ <a> ]]><b>v</b>', 0 },
        { '<![CDATA[ <a> <b>v</b>', 0 },                -- no CDATA terminator: an error
        { '<a><a>x</a></a>', 0 },                       -- nesting
        { '<a><a/>x</a>', 0 },                          -- a nested empty element
        { '<a><ab>x</ab></a>', 0 },                     -- a different name: ignored
        { '<a><a0>x</a0></a>', 0 },                     -- '0' after the name: Perl false, counted
        { '<a><!-- </a> --></a>', 0 },                  -- comment inside: wasComment
        { '<a><![CDATA[</a>]]></a>', 0 },
        { '<a><!-- x', 0 },                             -- missing comment terminator
        { '<a>x</b>', 0 },                              -- no closing tag
        { '<a>x</a', 0 },
        { '<a x="1"', 0 },                              -- no '>' at all
        { '<<<<a>x</a>', 0 },
        { '<\x80\xff>x</\x80\xff>', 0 },
        { '  <a>x</a>', 3 },
    }
    local bad = 0
    for _, c in ipairs(cases) do
        for _, end_ in ipairs({ #c[1], #c[1] - 1, #c[1] - 3 }) do
            if c[2] <= end_ - 4 then
                local want = results(xmpElementLua(c[1], c[2], end_))
                local got = results(util.xmpElement(c[1], c[2], end_))
                if got ~= want then
                    bad = bad + 1
                    io.stderr:write(('test_util_read: xmpElement %q %d:\n  C   %s\n  Lua %s\n'):format(c[1], end_, got, want))
                end
            end
        end
    end
    is(0, bad, 'xmpElement: ' .. #cases .. ' fixed cases (each with three ends) = the Lua lines')
    is(results('a:b', ' x="1"', 11, 18, nil, 24), results(util.xmpElement('<a:b x="1">v<a:b/></a:b>', 0, 24)),
        'xmpElement: prop, attrs, value bounds and position')
    is(results(false, 'XMP format error (no closing tag for a)'), results(util.xmpElement('<a>x</b>', 0, 8)),
        'xmpElement: the error message names the property')
end

-- xmpAttr ----------------------------------------------------------------------

do
    local ap = { 'a', 'x:y', 'rdf:about', '=', ' ', '  ', '\t', '\n', '\v', '\f', '\r', '"', "'", 'v', '\x80',
        '\xff', '/', '==', '="', "='", ' = ', '0' }
    local bad, n, hits = 0, 0, 0
    for _ = 1, 20000 do
        local t = {}
        for i = 1, math.random(0, 16) do t[i] = ap[math.random(#ap)] end
        local attrs = table.concat(t)
        local pos = math.random(0, #attrs + 1)
        if math.random(3) == 1 then pos = 0 end
        n = n + 1
        local want = results(xmpAttrLua(attrs, pos))
        local got = results(util.xmpAttr(attrs, pos))
        if got ~= want then
            bad = bad + 1
            if bad <= 3 then
                io.stderr:write(('test_util_read: xmpAttr %q %d:\n  C   %s\n  Lua %s\n'):format(attrs, pos, got, want))
            end
        end
        if util.xmpAttr(attrs, pos) then hits = hits + 1 end
    end
    -- the attribute lists of the sample packets, attribute by attribute
    for _, s in ipairs(samples) do
        for attrs in s:gmatch('<[^>]*>') do
            local pos = 0
            for _ = 1, 200 do
                n = n + 1
                local want = results(xmpAttrLua(attrs, pos))
                local got = results(util.xmpAttr(attrs, pos))
                if got ~= want then bad = bad + 1 end
                local a, _, p = util.xmpAttr(attrs, pos)
                if not a then break end
                hits = hits + 1
                pos = p
            end
        end
    end
    is(0, bad, 'xmpAttr: ' .. n .. ' calls = the Lua lines (' .. hits .. ' attributes)')
    is(results('x:y', 'v w', 12), results(util.xmpAttr(' x:y = "v w" z', 0)), 'xmpAttr: name, value, position')
    is(results('a=', 'v', 6), results(util.xmpAttr('a=="v"', 0)), 'xmpAttr: the shortest name before =\\s*quote')
    is(results(), results(util.xmpAttr('a="v', 0)), 'xmpAttr: no closing quote ends the loop')
end

-- groupFind --------------------------------------------------------------------

do
    local gp = { 'XMP', 'xmp', 'XMP-dc', 'xmp-DC', 'PDF', 'pdf', 'Main', 'Copy1', '', 'ID-0x0001', 'Doc1',
        'A\xc4', 'a\xc4', 'a\xe4', 0, 1, 1.5, true, false }
    local grps = { 'xmp', 'pdf', 'xmp-dc', '', '0', '1', '1.5', 'main', 'copy1', 'a\xc4', 'a\xe4' }
    local bad, n, hits, calls = 0, 0, 0, 0
    local function lc(v) calls = calls + 1 return perl.lc(v) end
    for _ = 1, 20000 do
        local groups = {}
        for i = 0, math.random(-1, 9) do
            if math.random(6) > 1 then groups[i] = gp[math.random(#gp)] end
        end
        local grp = grps[math.random(#grps)]
        n = n + 1
        local want = not not groupFindLua(groups, grp, lc)
        local got = util.groupFind(groups, grp, lc)
        if got ~= want then bad = bad + 1 end
        if got then hits = hits + 1 end
    end
    is(0, bad, 'groupFind: ' .. n .. ' group lists = the Lua loop (' .. hits .. ' found)')
    ok(calls > 1000, 'groupFind: values that are no strings go through lc')
    local seen = setmetatable({ [0] = 'XMP', 'XMP-pdf' }, {
        __index = function(_, i) if i == 2 then return 'PDF' end end,
        __len = function() return 2 end })
    ok(util.groupFind(seen, 'pdf', perl.lc) and groupFindLua(seen, 'pdf'),
        'groupFind: the groups are read as Lua reads them (__len, __index)')
end

-- GetGroup's prefilters ----------------------------------------------------------
-- The copy number and the tag ID group of GetGroup(tag, -1), which skip
-- their regex for a key without a trailing ')' and an ID without a byte
-- outside [-_A-Za-z0-9], against the upstream lines without the prefilters.

do
    local Lib = require('lexiftool')
    local n, bad, copies, escaped = 0, 0, 0, 0
    for _, file in ipairs({ 'XMP.jpg', 'XMP.xmp', 'XMP5.xmp', 'PDF.pdf', 'PNG.png', 'Font.ttf', 'Canon.jpg',
                            'QuickTime.mov', 'MIE.mie', 'FlashPix.ppt' }) do
        local et = Lib:new()
        et:Options('Duplicates', 1)
        et:Options('Unknown', 2)
        et:ImageInfo(T_DIR .. '/images/' .. file)
        for tag in pairs(et.VALUE) do
            local groups = et:GetGroup(tag, -1)
            local copyNum = perl.matches(perl.str(tag), [[\((\d+)\)$]])
            local want4 = (copyNum and copyNum ~= '0') and ('Copy' .. copyNum) or ''
            local tagInfo = et.TAG_INFO[tag] or {}
            local id = tagInfo.KeysID or tagInfo.TagID
            if id == nil then
                id = ''
            elseif (math.type(id) == 'integer' and id >= 0) or perl.matches(perl.str(id), [[^\d+$]]) then
                id = id
            else
                id = perl.subst(perl.str(id), [[([^-_A-Za-z0-9])]],
                    function(c) return perl.sprintf('%.2x', c:byte()) end, 'g')
            end
            n = n + 1
            if groups[4] ~= want4 or groups[7] ~= 'ID-' .. perl.str(id) then bad = bad + 1 end
            if want4 ~= '' then copies = copies + 1 end
            if perl.str(id) ~= perl.str(tagInfo.KeysID or tagInfo.TagID or '') then escaped = escaped + 1 end
        end
    end
    is(0, bad, 'GetGroup(tag, -1): copy number and ID group of ' .. n .. ' tags as without the prefilters')
    ok(copies > 20 and escaped > 20, 'GetGroup(tag, -1): ' .. copies .. ' copies, ' .. escaped .. ' escaped IDs')
end

-- reads and writes --------------------------------------------------------------
-- The same reads and writes with the helpers and with the library loaded
-- over Lua stand-ins for them (the code they replace), compared byte for byte.

local files = { 'XMP.jpg', 'XMP.xmp', 'XMP2.xmp', 'XMP3.xmp', 'XMP4.xmp', 'XMP5.xmp', 'XMP6.xmp', 'XMP7.xmp',
    'XMP8.xmp', 'XMP9.xmp', 'XMP.svg', 'PDF.pdf', 'ExifTool.jpg', 'Writer.jpg', 'PNG.png', 'DNG.dng',
    'Google.jpg', 'MIE.mie', 'QuickTime.mov', 'Photoshop.psd' }
local writes = { { 'XMP-dc:Title', 'x' }, { 'Title', 'x' }, { 'all', nil } }

-- a tag value as text: lists, structures and binary data by their content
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
    for _, file in ipairs(files) do
        local path = T_DIR .. '/images/' .. file
        -- read: all tags, then a group selection as WritePDF's
        for _, req in ipairs({ { }, { 'XMP', 'PDF:*', 'XMP-dc:all', 'EXIF:*', 'Error', 'Warning' } }) do
            local et = Lib:new()
            et:Options('Duplicates', 1)
            et:Options('Unknown', 1)
            local info = et:ImageInfo(path, table.unpack(req))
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
            out[file .. ' read ' .. #req] = table.concat(t, '\n')
        end
        for wi, nv in ipairs(writes) do
            local et = Lib:new()
            et:SetNewValue(nv[1], nv[2])
            local box = {}
            local rtn = et:WriteInfo(path, box)
            local info = et:GetInfo('Warning', 'Error')
            local msgs = {}
            for k, v in pairs(info) do msgs[#msgs + 1] = k .. '=' .. perl.str(v) end
            table.sort(msgs)
            local data = box.value
            if data ~= nil and type(data) ~= 'string' then data = data:tostring() end
            out[file .. ' write ' .. wi] = tostring(rtn) .. '|' .. table.concat(msgs, ';') .. '|' .. tostring(data)
        end
    end
    return out
end

local function unload()
    for name in pairs(package.loaded) do
        if name == 'lexiftool' or name:match('^lexiftool%.') then package.loaded[name] = nil end
    end
end

unload()
local withC = runAll()

-- the library again, over a lexiftool.util whose read path helpers are the
-- Lua lines they replace
local realUtil = util
unload()
package.loaded['lexiftool.util'] = setmetatable({
    xmpElement = function(dataPt, pos, end_)
        local p = require('lexiftool.perl')
        return xmpElementBlock(dataPt, pos, end_, p.matches, p.matchesDyn, p.isMatch, p.substN, p.quotemeta,
            p.truthy, p.length)
    end,
    xmpAttr = function(attrs, attrsPos)
        local p = require('lexiftool.perl')
        return xmpAttrBlock(attrs, attrsPos, p.matches, p.matchesDyn, p.substr)
    end,
    groupFind = function(groups, grp, lc) return groupFindBlock(groups, grp, lc) end,
}, { __index = realUtil })
local withLua = runAll()
unload()
package.loaded['lexiftool.util'] = realUtil

local nCases, nDiff, nLong = 0, 0, 0
for k, v in pairs(withC) do
    nCases = nCases + 1
    if withLua[k] ~= v then
        nDiff = nDiff + 1
        io.stderr:write('test_util_read: differs: ' .. k .. '\n')
    end
    if #v > 2000 then nLong = nLong + 1 end
end
ok(nLong > 40, 'reads and writes: ' .. nLong .. ' of ' .. nCases .. ' results with content')
is(0, nDiff, 'reads and writes: ' .. nCases .. ' results the same with the Lua lines')

TestLib.done()
