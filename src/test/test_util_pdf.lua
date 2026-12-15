--------------------------------------------------------------------------------
-- File:         test/test_util_pdf.lua
--
-- Description:  The PDF path helpers of lexiftool.util (src/lexiftool/util.c)
--               against the Lua code they replace, the block in the comment
--               at their call in the library source, read from there:
--               pdfUnpredict (DecodeStream's anti-predictor), pdfNested
--               (ReadToNested's scan, the whole function against its former
--               body), pdfArray and pdfDict (ExtractObject's loops over the
--               values of an array and the entries of a dictionary) and
--               tagKeyGrep (SetFoundTags's loop over the tag keys) -- each
--               on many inputs, all results compared -- and freadline
--               (RandomAccess's direct ReadLine) against the lines of the
--               file. Then ExtractObject on random objects, and reads and
--               writes of the PDF and PostScript files of t/images and of
--               PDFs made here (an xref stream with the 'up' predictor, an
--               xref table with "\n", "\r" and "\r\n" line ends), once with
--               the helpers and once with the library loaded over Lua
--               stand-ins for them, compared byte for byte.
--------------------------------------------------------------------------------

local TestLib = require('test.TestLib')
local is, ok = TestLib.is, TestLib.ok
local util = require('lexiftool.util')
local carray = require('carray')
local perl = require('lexiftool.perl')

local T_DIR = TestLib.T_DIR
math.randomseed(20261215)

-- the Lua code the helpers replace -------------------------------------------
-- (as in test_util_read.lua: the lines are taken from the comment at the call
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
-- (text with exactly one occurrence of `from` replaced by `to`)
local function replaceOnce(text, from, to)
    local a, b = text:find(from, 1, true)
    assert(a and not text:find(from, b + 1, true), 'not exactly once: ' .. from)
    return text:sub(1, a - 1) .. to .. text:sub(b + 1)
end

-- PDF.lua's DecodeStream: the anti-predictor lines util.pdfUnpredict runs;
-- the stream (or nil and the warning) comes back
local unpredictBlock = assert(load(table.concat({
    'local dict, cols, et, unpack, pack, perl = ...',
    'do',
    commentedBlock('lexiftool/PDF.lua', '            -- ', "local bytes = { unpack('C*', dict._stream) }",
        'dict._stream = table.concat(buff)'),
    'end',
    'return 1',
}, '\n'), '=PDF.lua (comment)'))
local function unpredictLua(stream, cols, p)
    p = p or perl
    local et = { Warn = function(self, msg) self.msg = msg end }
    local dict = { _stream = stream }
    if unpredictBlock(dict, cols, et, p.unpack, p.pack, p) == 0 then return nil, et.msg end
    return dict._stream
end
local function unpredictC(stream, cols)
    local buff, v = util.pdfUnpredict(stream, cols)
    if not buff then return nil, 'Unsupported PNG filter ' .. perl.str(v) end
    return buff
end

-- PDF.lua's ReadToNested: its former body, run against the function
local closingDelim = { ['('] = ')', ['['] = ']', ['<'] = '>', ['<<'] = '>>' }
local nestedBody = commentedBlock('lexiftool/PDF.lua', '    -- ',
    "local delim = { '' }   -- closing delimiter list, most deeply nested first",
    "return nil   -- didn't find matching delimiter")
local nestedBlock = assert(load('local dataPt, raf, matches, length, substr, truthy, closingDelim, RS = ...\n' ..
    nestedBody, '=PDF.lua (comment)'))
local function readToNestedLua(dataPt, raf, p)
    p = p or perl
    return nestedBlock(dataPt, raf, p.matches, p.length, p.substr, p.truthy, closingDelim, '\n')
end
-- the same lines as a stand-in for util.pdfNested: its three exits (more
-- data needed, a comment, the end) return what the helper returns
local nestedScan = replaceOnce(nestedBody, [[
    if not c1 then
        -- must read some more data
        if not raf then break end
        local nRead, buff = raf:ReadLine(RS)
        if nRead == 0 then break end
        dataPt.value:append(buff)
        pos = length(dataPt.value) - length(buff)
        goto continue
    end]], '    if not c1 then return nil end')
nestedScan = replaceOnce(nestedScan, [[
        -- ignore the comment
        local pos2 = pos - 1
        -- remove everything from '%' up to but not including newline
        local _, end_ = matches(dataPt.value, '.*', pos)
        substr(dataPt.value, pos2, end_ - pos2, '')
        pos = pos2
        goto continue]], '        do return false, pos end')
nestedScan = replaceOnce(nestedScan, [[
    do
        local buff = substr(dataPt.value, 0, pos)
        substr(dataPt.value, 0, pos, '')
        return buff   -- success!
    end]], '    do return pos end')
nestedScan = replaceOnce(nestedScan, "local delim = { '' }   -- closing delimiter list, most deeply nested first\n" ..
    "local pos = 0          -- begin at start of data", '')
local nestedScanBlock = assert(load('local dataPt, pos, delim, matches, length, truthy, closingDelim = ...\n' ..
    nestedScan, '=PDF.lua (comment, scan)'))

-- PDF.lua's ExtractObject: the array loop's lines util.pdfArray runs
local arrayBlock = assert(load(table.concat({
    'local data, pos, list, matches, isMatch = ...',
    'while true do',
    commentedBlock('lexiftool/PDF.lua', '            -- ', 'local val, en = matches(data, [[(?s)\\s*(\\S[^[(/<>\\s]*)]], pos)',
        'list[#list + 1] = val'),
    'end',
    'return nil',
}, '\n'), '=PDF.lua (comment)'))
local function arrayLua(data, pos, list, p)
    p = p or perl
    return arrayBlock(data, pos, list, p.matches, p.isMatch)
end

-- PDF.lua's ExtractObject: the dictionary loop -- its match from the comment,
-- the rest of the body (below the call) for an entry the helper saves
local dictMatch = commentedBlock('lexiftool/PDF.lua', '        -- ',
    'local _, tag, val, en = matches(objData, [[(?s)(\\s*)/([^/[\\]()<>{}\\s]+)\\s*(\\S[^[(/<>\\s]*)]], pos)',
    'local _, tag, val, en = matches(objData, [[(?s)(\\s*)/([^/[\\]()<>{}\\s]+)\\s*(\\S[^[(/<>\\s]*)]], pos)')
local dictBlock = assert(load(table.concat({
    'local objData, pos, dict, tags, matches, isMatch, truthy = ...',
    'while true do',
    dictMatch,
    '    if not tag then return nil end',
    '    if isMatch(val, [[^(<{1,2}|\\[|\\()]]) or truthy(dict[tag]) then return tag, val, en end',
    '    pos = en',
    '    if isMatch(val, [[^\\d]]) then',
    '        local d, en2 = matches(objData, [[(?s)\\G\\s+(\\d+)\\s+R]], pos)',
    '        if d then',
    "            val = { ref = 'SCALAR', value = val .. ' ' .. d .. ' R' }",
    '            pos = en2',
    '        end',
    '    end',
    '    tags[#tags + 1] = tag',
    '    dict[tag] = val',
    'end',
}, '\n'), '=PDF.lua (comment)'))
local function dictLua(data, pos, dict, tags, p)
    p = p or perl
    return dictBlock(data, pos, dict, tags, p.matches, p.isMatch, p.truthy)
end

-- lexiftool.lua's SetFoundTags: the loop util.tagKeyGrep runs
local grepBlock = assert(load(table.concat({
    'local tagHash, tag, matches, perl = ...',
    commentedBlock('lexiftool.lua', '                -- ', 'for k in pairs(tagHash) do', 'end'),
    'return true',
}, '\n'), '=lexiftool.lua (comment)'))
local function tagKeyGrepLua(tagHash, tag, matches, p)
    return grepBlock(tagHash, tag, matches, p or perl)
end

-- all results of a call as one string (count, types and values; tables by
-- their content)
local function ser(v)
    if type(v) ~= 'table' then
        if type(v) == 'userdata' and getmetatable(v) == 'carray' then return 'carray:' .. v:tostring() end
        return type(v) .. ':' .. (math.type(v) or '') .. ':' .. tostring(v)
    end
    local keys = {}
    for k in pairs(v) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    local t = {}
    for _, k in ipairs(keys) do t[#t + 1] = tostring(k) .. '=' .. ser(v[k]) end
    return '{' .. table.concat(t, ',') .. '}'
end
local function results(...)
    local n = select('#', ...)
    local out = { n }
    for i = 1, n do out[#out + 1] = ser((select(i, ...))) end
    return table.concat(out, '|')
end
local function rnd(list) return list[math.random(1, #list)] end
local function rndBytes(n)
    local t = {}
    for i = 1, n do t[i] = string.char(math.random(0, 255)) end
    return table.concat(t)
end

-- pdfUnpredict -------------------------------------------------------------------

local uBad, uWarn, uRows = 0, 0, 0
local colsList = { 0, 1, 2, 3, 4, 5, 7, 10, -1, -3, 0.5, 2.5, 4.0, 1.0, 0 / 0, -0.5 }
for _ = 1, 6000 do
    local cols = rnd(colsList)
    local w = (cols == cols and cols >= 1) and math.floor(cols) or 0
    local t = {}
    for _ = 1, math.random(0, 12) do
        t[#t + 1] = string.char(math.random(1, 20) == 1 and math.random(0, 255) or 2) .. rndBytes(w)
    end
    local s = table.concat(t) .. rndBytes(math.random(0, w + 1))
    local want = results(unpredictLua(s, cols))
    if want:find('Unsupported', 1, true) then uWarn = uWarn + 1 elseif #s > w then uRows = uRows + 1 end
    if results(unpredictC(s, cols)) ~= want or results(unpredictC(carray.new('char'):append(s), cols)) ~= want then
        uBad = uBad + 1
        if uBad <= 3 then io.write(('# pdfUnpredict %q %s: C %s, Lua %s\n'):format(s, tostring(cols),
            results(unpredictC(s, cols)), want)) end
    end
end
is(0, uBad, 'pdfUnpredict: 6000 random streams (string and carray) = the Lua lines')
ok(uWarn > 500 and uRows > 1000, 'pdfUnpredict: ' .. uWarn .. ' with a warning, ' .. uRows .. ' decoded')
-- fixed cases: two rows of 4, the bytes left over, a bad filter byte, a
-- negative column count (the loop reaches the end: no byte, an empty value)
is(results('\1\2\3\4\2\4\6\8'), results(unpredictC('\2\1\2\3\4\2\1\2\3\4\9', 4)), 'pdfUnpredict: two rows')
is(results(nil, 'Unsupported PNG filter 3'), results(unpredictC('\2\1\2\3\4\3\1\2\3\4', 4)),
    'pdfUnpredict: filter byte 3')
is(results(nil, 'Unsupported PNG filter '), results(unpredictC('\2\2', -1)), 'pdfUnpredict: cols -1')
is(results(unpredictLua('\2\2', -1)), results(unpredictC('\2\2', -1)), 'pdfUnpredict: cols -1 = the Lua lines')
is(results(''), results(unpredictC('\2\1\2\3\4', 0 / 0)), 'pdfUnpredict: cols NaN')

-- ReadToNested (pdfNested) -------------------------------------------------------

-- a RandomAccess stand-in: ReadLine hands out the given lines
local function fakeRaf(lines)
    local i = 0
    return { ReadLine = function()
        i = i + 1
        local l = lines[i]
        if l == nil then return 0, '' end
        return #l, l
    end, pos = function() return i end }
end
local nestedTokens = { '<<', '>>', '<', '>', '[', ']', '(', ')', '\\', '\\\\', '\\(', '\\)', '%', '% c\n', '\n',
                       '\r', ' ', 'a', '/N', '12', '>>>', '<<<', '(\\()', '%c', '0 R', '\t', '{', '}' }
local function nestedText(n)
    local t = { rnd({ '<<', '[', '(', '<', ' <<', '%x\n<<' }) }
    for i = 2, n do t[i] = rnd(nestedTokens) end
    return table.concat(t)
end
local PDF = require('lexiftool.PDF')
local nBad, nFound, nRead, nCount = 0, 0, 0, 0
for _ = 1, 8000 do
    local text = nestedText(math.random(1, 30))
    local cut = math.random(0, #text)
    local useRaf = math.random(1, 3) > 1
    local rest = {}
    if useRaf then
        for line in text:sub(cut + 1):gmatch('[^\n]*\n?') do if line ~= '' then rest[#rest + 1] = line end end
    end
    local first = useRaf and text:sub(1, cut) or text
    local d1, d2 = { value = carray.new('char'):append(first) }, { value = carray.new('char'):append(first) }
    local r1, r2 = useRaf and fakeRaf(rest) or nil, useRaf and fakeRaf(rest) or nil
    local got = results(PDF.ReadToNested(d1, r1)) .. '|' .. d1.value:tostring() .. '|' .. (r1 and r1.pos() or '')
    local want = results(readToNestedLua(d2, r2)) .. '|' .. d2.value:tostring() .. '|' .. (r2 and r2.pos() or '')
    nCount = nCount + 1
    if not want:find('^1|nil') then nFound = nFound + 1 end
    if r2 and r2.pos() > 0 then nRead = nRead + 1 end
    if got ~= want then
        nBad = nBad + 1
        if nBad <= 3 then io.write(('# ReadToNested %q: got %q, want %q\n'):format(text, got, want)) end
    end
end
is(0, nBad, 'ReadToNested: ' .. nCount .. ' random texts (with and without more lines) = its former body')
ok(nFound > 2000 and nRead > 2000, 'ReadToNested: ' .. nFound .. ' found the end, ' .. nRead .. ' read lines')
-- the scan alone: util.pdfNested against the lines as a stand-in
local sBad = 0
for _ = 1, 4000 do
    local text = nestedText(math.random(1, 25))
    local pos = math.random(0, #text)
    local delim = { '' }
    for _ = 1, math.random(0, 3) do table.insert(delim, 1, rnd({ ')', ']', '>', '>>' })) end
    local delim2 = { table.unpack(delim) }
    local data = carray.new('char'):append(text)
    local got = results(util.pdfNested(math.random(1, 2) == 1 and text or data, pos, delim)) .. ser(delim)
    local want = results(nestedScanBlock({ value = data }, pos, delim2, perl.matches, perl.length, perl.truthy,
        closingDelim)) .. ser(delim2)
    if got ~= want then
        sBad = sBad + 1
        if sBad <= 3 then io.write(('# pdfNested %q %d: got %s, want %s\n'):format(text, pos, got, want)) end
    end
end
is(0, sBad, 'pdfNested: 4000 random scans (string and carray, nested lists) = the lines as a stand-in')

-- pdfArray, pdfDict --------------------------------------------------------------

local valueTokens = { ' ', '  ', '\t', '\r\n', '\f', '\v', '\0', '1', '12', '0', '-3.5', '12 0 R', '7 1 R', '3 R',
                      '12  0  RR', '/Name', '/A#20B', '/', 'true', 'null', '(str)', '(a\\)b)', '<41 42>', '<<',
                      '>>', '[', ']', '[1 2]', '<</X 1>>', '{', '}', ')', 'R', '\128\255', '/N/M', '1 0', '%' }
local function valueText(n)
    local t = {}
    for i = 1, n do t[i] = rnd(valueTokens) end
    return table.concat(t)
end
local aBad, aNested, aValues = 0, 0, 0
for _ = 1, 6000 do
    local text = valueText(math.random(0, 16))
    local pos = math.random(0, #text)
    local l1, l2 = { 'x' }, { 'x' }
    local got = results(util.pdfArray(text, pos, l1)) .. ser(l1)
    local want = results(arrayLua(text, pos, l2)) .. ser(l2)
    if want:find('^2|') then aNested = aNested + 1 end
    aValues = aValues + #l2 - 1
    if got ~= want then
        aBad = aBad + 1
        if aBad <= 3 then io.write(('# pdfArray %q %d: got %s, want %s\n'):format(text, pos, got, want)) end
    end
end
is(0, aBad, 'pdfArray: 6000 random value lists = the Lua lines')
ok(aNested > 1000 and aValues > 10000, 'pdfArray: ' .. aNested .. ' stopped at a nested value, ' .. aValues .. ' values')
local dictTokens = { '/Type', '/Type', '/N', '/A#20B', '/Count', '/x', '/', '//', '/[', '/a]', '/b)', '/c{', ' ', '\n',
                     '\t', '1', '0', '12 0 R', '(s)', '<41>', '<<', '>>', '[1]', '/Val', 'true', '\128', '%', '}' }
local dBad, dSaved, dBack = 0, 0, 0
for _ = 1, 6000 do
    local t = {}
    for i = 1, math.random(0, 14) do t[i] = rnd(dictTokens) end
    local text = table.concat(t)
    local pos = math.random(0, #text)
    local dict1, tags1, dict2, tags2 = { N = '0', Count = 'x' }, { 'N', 'Count' }, { N = '0', Count = 'x' }, { 'N', 'Count' }
    local got = results(util.pdfDict(text, pos, dict1, tags1)) .. ser(dict1) .. ser(tags1)
    local want = results(dictLua(text, pos, dict2, tags2)) .. ser(dict2) .. ser(tags2)
    dSaved = dSaved + #tags2 - 2
    if want:find('^3|') then dBack = dBack + 1 end
    if got ~= want then
        dBad = dBad + 1
        if dBad <= 3 then io.write(('# pdfDict %q %d: got %s, want %s\n'):format(text, pos, got, want)) end
    end
end
is(0, dBad, 'pdfDict: 6000 random dictionaries = the Lua lines')
ok(dSaved > 3000 and dBack > 600, 'pdfDict: ' .. dSaved .. ' entries saved, ' .. dBack .. ' handed back')
-- fixed cases: a name with only white space after it gives its last byte
-- to the value; a one-byte name there is no match
local nd, nt = {}, {}
is(results(nil), results(util.pdfDict('/Name  ', 0, nd, nt)), 'pdfDict: /Name at the end')
is('{1=string::Nam}' .. '{Nam=string::e}', ser(nt) .. ser(nd), 'pdfDict: ... saved as Nam = e')
nd, nt = {}, {}
is(results(nil), results(util.pdfDict('/N  ', 0, nd, nt)), 'pdfDict: /N at the end')
is('{}{}', ser(nt) .. ser(nd), 'pdfDict: ... nothing saved')
local fd, ft = {}, {}
is(results(nil), results(util.pdfDict('/Type/Page /Count 3 /P 4 0 R', 0, fd, ft)), 'pdfDict: entries saved')
is('{1=string::Type,2=string::Count,3=string::P}', ser(ft), 'pdfDict: ... the tags in order')
is('{Count=string::3,P={ref=string::SCALAR,value=string::4 0 R},Type=string::/Page}', ser(fd),
    'pdfDict: ... the values, a reference')
is(results('Kids', '[1', 19), results(util.pdfDict('/Type/Page /Kids [1 0 R]', 0, {}, {})),
    'pdfDict: a nested value handed back')

-- tagKeyGrep ---------------------------------------------------------------------

local keyParts = { 'Title', 'title', 'TITLE', 'Tit', 'Titles', 'XMP', 'xmp', 'Error', 'Warning', 'A-B', 'a_b',
                   'Make', '' }
local keySuffix = { '', ' (1)', ' (12)', ' ', ' x', '(1)', ' #', '#', '\n', '\n\n', ' (', '\128' }
local gBad, gHits = 0, 0
for _ = 1, 3000 do
    local h = {}
    for _ = 1, math.random(0, 20) do h[rnd(keyParts) .. rnd(keySuffix)] = 1 end
    local tag = rnd({ 'Title', 'XMP', 'error', 'A-B', 'a_b', '', 'Tit', 'MAKE' })
    local m1, m2 = {}, {}
    local got = results(util.tagKeyGrep(h, tag, m1)) .. ser(m1)
    local want = results(tagKeyGrepLua(h, tag, m2)) .. ser(m2)
    gHits = gHits + #m2
    if got ~= want then gBad = gBad + 1 end
end
is(0, gBad, 'tagKeyGrep: 3000 random tag hashes = the Lua lines (same order)')
ok(gHits > 800, 'tagKeyGrep: ' .. gHits .. ' keys found')
local gm = { 'kept' }
is(results(false), results(util.tagKeyGrep({ Title = 1, [1] = 2, ['Title (1)'] = 3 }, 'Title', gm)),
    'tagKeyGrep: a key that is not a string -> false')
is('{1=string::kept}', ser(gm), 'tagKeyGrep: ... and the list as it was')

-- freadline ----------------------------------------------------------------------

local tmp = os.tmpname()
local fBad, fLines = 0, 0
for _, rs in ipairs({ '\n', '\r', '\r\n', 'ab', '\0' }) do
    for _ = 1, 40 do
        local t = {}
        for i = 1, math.random(0, 60) do
            t[i] = rnd({ rs, rs, 'a', 'b', '\r', '\n', 'xyz', rndBytes(math.random(0, 200)), ('q'):rep(9000) })
        end
        local content = table.concat(t)
        local f = assert(io.open(tmp, 'wb'))
        f:write(content)
        f:close()
        f = assert(io.open(tmp, 'rb'))
        local pos = 0
        while true do
            -- now and then a read or a seek in between
            local r = math.random(1, 10)
            if r == 1 then
                local n = math.random(1, 50)
                local d = f:read(n)
                if d then pos = pos + #d end
            elseif r == 2 then
                pos = math.random(0, #content)
                f:seek('set', pos)
            end
            local line = util.freadline(f, rs)
            local e = select(2, content:find(rs, pos + 1, true))
            local want = content:sub(pos + 1, e or #content)
            fLines = fLines + 1
            if line ~= want or f:seek() ~= pos + #want then fBad = fBad + 1 break end
            pos = pos + #want
            if want == '' then break end
        end
        f:close()
    end
end
os.remove(tmp)
is(0, fBad, 'freadline: ' .. fLines .. ' lines of random files (5 separators, reads and seeks between)')
is(false, util.freadline(io.stdout, ''), 'freadline: an empty separator -> false')
is(false, util.freadline({}, '\n'), 'freadline: not a file handle -> false')

-- reads and writes ---------------------------------------------------------------
-- ExtractObject on random objects, and reads and writes of PDF files, with
-- the helpers and with the library loaded over Lua stand-ins for them

-- PDFs made here (written to files, read from there and from memory)
local function pdfObjects(nl)
    return {
        '1 0 obj' .. nl .. '<< /Type /Catalog /Pages 2 0 R >>' .. nl .. 'endobj' .. nl,
        '2 0 obj' .. nl .. '<< /Type /Pages /Kids [3 0 R] /Count 1 >>' .. nl .. 'endobj' .. nl,
        '3 0 obj' .. nl .. '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 612 792] /Annots [<< /A (x\\)y) >> ' ..
            '[1 [2 (3)]] 4 0 R] >>' .. nl .. 'endobj' .. nl,
        '4 0 obj' .. nl .. '<< /Title (Hello \\(World\\) % no comment) /Author <48656C6C6F> % a comment' .. nl ..
            '/Keywords (a, b; c)/Subject (x) /Subject (dup) /Producer/Some#20Name /Creator [/A /B 1 0 R]' .. nl ..
            "/CreationDate (D:20200101120000+01'00') /ModDate(D:20210101)/Trapped /True /Count 0 /Count 5" ..
            ' /Custom <</X 1>>>>' .. nl .. 'endobj' .. nl,
    }
end
local function xrefStreamPDF(cols, badFilter)
    local nl = '\n'
    local out = { '%PDF-1.5' .. nl }
    local offs = {}
    local pos = #out[1]
    for i, o in ipairs(pdfObjects(nl)) do
        offs[i] = pos
        out[#out + 1] = o
        pos = pos + #o
    end
    offs[5] = pos
    local rows, prev = {}, { 0, 0, 0, 0 }
    local entries = { { 0, 0, 0, 255 } }
    for i = 1, 5 do entries[#entries + 1] = { 1, offs[i] >> 8, offs[i] & 0xff, 0 } end
    for r, e in ipairs(entries) do
        local t = { (badFilter and r == 3) and 3 or 2 }
        for k = 1, 4 do
            t[#t + 1] = (e[k] - prev[k]) & 0xff
            prev[k] = e[k]
        end
        rows[#rows + 1] = string.char(table.unpack(t))
    end
    local data = require('lexiftool').deflate(nil, table.concat(rows))
    out[#out + 1] = '5 0 obj' .. nl .. '<< /Type /XRef /Size 6 /W [1 2 1] /Root 1 0 R /Info 4 0 R ' ..
        '/Filter /FlateDecode /DecodeParms << /Columns ' .. cols .. ' /Predictor 12 >> /Length ' .. #data ..
        ' >>' .. nl .. 'stream' .. nl .. data .. nl .. 'endstream' .. nl .. 'endobj' .. nl
    out[#out + 1] = 'startxref' .. nl .. offs[5] .. nl .. '%%EOF' .. nl
    return table.concat(out)
end
local function xrefTablePDF(nl)
    local out = { '%PDF-1.4' .. nl }
    local offs = {}
    local pos = #out[1]
    for i, o in ipairs(pdfObjects(nl)) do
        offs[i] = pos
        out[#out + 1] = o
        pos = pos + #o
    end
    local eol = nl == '\r\n' and '\r\n' or ' ' .. nl
    local x = { 'xref' .. nl .. '0 5' .. nl, '0000000000 65535 f' .. eol }
    for i = 1, 4 do x[#x + 1] = ('%010d 00000 n'):format(offs[i]) .. eol end
    x[#x + 1] = 'trailer' .. nl .. '<< /Size 5 /Root 1 0 R /Info 4 0 R >>' .. nl .. 'startxref' .. nl .. pos .. nl ..
        '%%EOF' .. nl
    out[#out + 1] = table.concat(x)
    return table.concat(out)
end
local made = {
    xrefStream = xrefStreamPDF('4'), xrefStreamFloat = xrefStreamPDF('4.0'), xrefStreamBad = xrefStreamPDF('4', true),
    tableLF = xrefTablePDF('\n'), tableCR = xrefTablePDF('\r'), tableCRLF = xrefTablePDF('\r\n'),
}
local tmpDir = os.tmpname()
os.remove(tmpDir)
local madeFiles = {}
local madeNames = {}
for name in pairs(made) do madeNames[#madeNames + 1] = name end
table.sort(madeNames)
for _, name in ipairs(madeNames) do
    local path = tmpDir .. '-' .. name .. '.pdf'
    local f = assert(io.open(path, 'wb'))
    f:write(made[name])
    f:close()
    madeFiles[#madeFiles + 1] = { name, path }
end

local files = {}
for _, file in ipairs({ 'PDF.pdf', 'PDF2.pdf', 'PostScript.eps' }) do
    files[#files + 1] = { file, T_DIR .. '/images/' .. file }
end
for _, m in ipairs(madeFiles) do files[#files + 1] = m end
for _, name in ipairs(madeNames) do files[#files + 1] = { name .. ' (memory)', { ref = 'SCALAR', value = made[name] } } end
local writes = { { 'Title', 'x' }, { 'XMP-dc:Title', 'x' }, { 'all', nil } }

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
    local Pdf = require('lexiftool.PDF')
    local out = {}
    -- ExtractObject on random objects (the same ones both times)
    math.randomseed(1215)
    for i = 1, 1500 do
        local t = { rnd({ '<<', '[', '<<', ' << ', '<</A', '[ ', '<</A 1 /A 2', '<< /Type /X /Type ' }) }
        for j = 2, math.random(1, 25) do t[j] = rnd(rnd({ valueTokens, dictTokens, nestedTokens })) end
        local text = table.concat(t)
        local dataPt = { value = carray.new('char'):append(text) }
        local et = Lib:new()
        local r = Pdf.ExtractObject(et, dataPt)
        out['object ' .. i] = text .. '|' .. serialize(r) .. '|' .. dataPt.value:tostring() .. '|' ..
            serialize(et.VALUE)
    end
    for _, file in ipairs(files) do
        local name, path = file[1], file[2]
        for _, req in ipairs({ { }, { 'XMP', 'PDF:*', 'Error', 'Warning' } }) do
            local et2 = Lib:new()
            et2:Options('Duplicates', 1)
            et2:Options('Unknown', 1)
            local info = et2:ImageInfo(path, table.unpack(req))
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
            out[name .. ' read ' .. #req] = table.concat(t, '\n')
        end
        for wi, nv in ipairs(writes) do
            local et2 = Lib:new()
            et2:SetNewValue(nv[1], nv[2])
            local box = {}
            local rtn = et2:WriteInfo(path, box)
            local info = et2:GetInfo('Warning', 'Error')
            local msgs = {}
            for k, v in pairs(info) do msgs[#msgs + 1] = k .. '=' .. perl.str(v) end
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

unload()
local withC = runAll()

-- the library again, over a lexiftool.util whose PDF path helpers are the
-- Lua lines they replace
local realUtil = util
unload()
local function P() return require('lexiftool.perl') end
package.loaded['lexiftool.util'] = setmetatable({
    pdfUnpredict = function(stream, cols)
        local buff, msg = unpredictLua(stream, cols, P())
        if buff then return buff end
        return nil, msg:match('^Unsupported PNG filter (.*)$')
    end,
    pdfNested = function(data, pos, delim)
        local p = P()
        return nestedScanBlock({ value = data }, pos, delim, p.matches, p.length, p.truthy, closingDelim)
    end,
    pdfArray = function(data, pos, list) return arrayLua(data, pos, list, P()) end,
    pdfDict = function(data, pos, dict, tags) return dictLua(data, pos, dict, tags, P()) end,
    tagKeyGrep = function(tagHash, tag, matches) return tagKeyGrepLua(tagHash, tag, matches, P()) end,
    freadline = function() return false end,
}, { __index = realUtil })
local withLua = runAll()
unload()
package.loaded['lexiftool.util'] = realUtil
for _, m in ipairs(madeFiles) do os.remove(m[2]) end

local nCases, nDiff, nPDF, nWarn = 0, 0, 0, 0
for k, v in pairs(withC) do
    nCases = nCases + 1
    if withLua[k] ~= v then
        nDiff = nDiff + 1
        if nDiff <= 5 then io.stderr:write('test_util_pdf: differs: ' .. k .. '\n') end
    end
    if k:find(' read 0$') and v:find('\nTitle=string:', 1, true) then nPDF = nPDF + 1 end
    if k:find('^object') and not v:find('|{}', -3, true) then nWarn = nWarn + 1 end
end
ok(nPDF >= 8, 'reads: ' .. nPDF .. ' PDFs with a Title')
ok(nWarn > 50, 'ExtractObject: ' .. nWarn .. ' random objects with a warning')
is(0, nDiff, 'ExtractObject, reads and writes: ' .. nCases .. ' results the same with the Lua lines')
-- the PDFs made here read as intended (the predictor, its warning)
is('Hello (World) % no comment', withC['xrefStream read 0']:match('\nTitle=string:([^\n]*)'),
    'xref stream with the up predictor: Title read')
is('Hello (World) % no comment', withC['xrefStreamFloat read 0']:match('\nTitle=string:([^\n]*)'),
    'xref stream, Columns 4.0: Title read')
ok(withC['xrefStreamBad read 0']:find('Unsupported PNG filter 3', 1, true) ~= nil,
    'xref stream with filter byte 3: the warning')
for _, nl in ipairs({ 'LF', 'CR', 'CRLF' }) do
    is('Hello (World) % no comment', withC['table' .. nl .. ' read 0']:match('\nTitle=string:([^\n]*)'),
        'xref table with ' .. nl .. ' line ends: Title read')
end

TestLib.done()
