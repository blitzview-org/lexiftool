--------------------------------------------------------------------------------
-- File:         lexiftool/perl/pack.lua
--
-- Description:  Perl facade (lexiftool/perl.lua), pack part: pack and unpack.
--------------------------------------------------------------------------------

-- Frequently used library functions as local aliases (see lexiftool/perl.lua).
local sbyte = string.byte
local schar = string.char
local srep = string.rep
local spack = string.pack
local sformat = string.format
local ssub = string.sub
local sunpack = string.unpack
local tconcat = table.concat
local tremove = table.remove
local tunpack = table.unpack
local mmin = math.min
local mfloor = math.floor
local mtype = math.type
local mtointeger = math.tointeger

local core = require('lexiftool.perl.core')
local numeric = require('lexiftool.perl.numeric')
local perl = core.perl
local perlStr = numeric.perlStr
local packU = require('lexiftool.util').packU
local unpackInts = require('lexiftool.util').unpackInts
local unpackHex = require('lexiftool.util').unpackHex

-- Cache of parsed unpack format strings (template codes are static).
local FMT_CACHE = {}

-- Mapping of Perl unpack codes to Lua format letters. Perl's l/L are always
-- 32 bits and q/Q always 64 (unlike Lua's 'l'/'L', which are C longs), so
-- they map to Lua's explicitly sized native-endian codes.
local LUAFMT = {
  c = 'b', C = 'B', s = 'h', S = 'H', n = '>H', v = '<H',
  i = 'i', I = 'I', l = 'i4', L = 'I4', N = '>I', V = '<I',
  q = 'i8', Q = 'I8',
  f = 'f', d = 'd',
}

-- Size in bytes of each fixed-size Perl unpack code.
local SIZE = {
  c = 1, C = 1, s = 2, S = 2, n = 2, v = 2,
  i = 4, I = 4, N = 4, V = 4, l = 4, L = 4,
  q = 8, Q = 8,
  f = 4, d = 8,
}

-- Hex lookup table for unpack 'H' templates. (Perl's 'H*' produces lowercase
-- hex digits, e.g. the JUMBF JUMDType value "800000aa00389b71".)
local HEX = '0123456789abcdef'

-- Convert a byte string to its hex representation (Perl `unpack 'H*'`).
-- Inputs: 0) byte string; Returns: hex string
local function hexstr(s)
    local out = {}
    for i = 1, #s do
        local b = sbyte(s, i)
        out[#out + 1] = ssub(HEX, (b // 16) + 1, (b // 16) + 1)
        out[#out + 1] = ssub(HEX, (b % 16) + 1, (b % 16) + 1)
    end
    return tconcat(out)
end

-- Strip trailing NULs and whitespace (Perl `unpack 'A*'` semantics:
-- pp_pack.c strips while the byte is NUL or isSPACE, i.e. also \t \n \v
-- \f \r -- perl: unpack('A4', "ab\t\n") is "ab").
local function stripTrail(s)
    return (s:gsub('[\0 \t\n\r\f\v]+$', ''))
end

-- Parse an unpack format string into a token list (cached per format).
-- Supports the codes in LUAFMT plus a/A/Z/H and the position codes @/x/X
-- with explicit counts or '*'.
local function tokenize(fmt)
    local tokens = FMT_CACHE[fmt]
    if tokens then return tokens end
    tokens = {}
    local i = 1
    while i <= #fmt do
        local c = ssub(fmt, i, i)
        if c == '(' then
            -- group: `(TEMPLATE)COUNT` stands for the template COUNT times,
            -- `(TEMPLATE)*` repeats it as long as data is left (one token
            -- the unpack loop expands at run time); no count is once
            local depth, j = 1, i + 1
            while j <= #fmt and depth > 0 do
                local cj = ssub(fmt, j, j)
                if cj == '(' then depth = depth + 1 elseif cj == ')' then depth = depth - 1 end
                j = j + 1
            end
            local inner = ssub(fmt, i + 1, j - 2)
            local start = j
            while ssub(fmt, j, j):match('[0-9]') do j = j + 1 end
            if ssub(fmt, j, j) == '*' and j == start then
                tokens[#tokens + 1] = { code = '(', group = inner, count = '*' }
                j = j + 1
            else
                local reps = j > start and tonumber(ssub(fmt, start, j - 1)) or 1
                local innerTokens = tokenize(inner)
                for _ = 1, reps do
                    for _, t in ipairs(innerTokens) do tokens[#tokens + 1] = t end
                end
            end
            i = j
        elseif c == ' ' or c == ')' then
            i = i + 1
        elseif c:match('%d') then
            error('perl.unpack: unexpected number in format: ' .. fmt, 2)
        else
            local code = c
            local count
            local j = i + 1
            local cj = ssub(fmt, j, j)
            if cj == '*' then
                count = '*'
                j = j + 1
            else
                local start = j
                while ssub(fmt, j, j):match('%d') do
                    j = j + 1
                end
                if j > start then
                    count = tonumber(ssub(fmt, start, j - 1))
                end
            end
            tokens[#tokens + 1] = { code = code, count = count }
            i = j
        end
    end
    FMT_CACHE[fmt] = tokens
    return tokens
end

-- Number of bytes a template reads from its start, or nil when that depends
-- on the data ('*' counts, 'Z', bit strings, absolute '@'/back-up 'X').
local SPAN_CACHE = {}
local function fixedSpan(fmt)
    local span = SPAN_CACHE[fmt]
    if span ~= nil then return span or nil end
    span = 0
    for _, tok in ipairs(tokenize(fmt)) do
        local code, count = tok.code, tok.count or 1
        if count == '*' then span = false break end
        if SIZE[code] then
            span = span + SIZE[code] * count
        elseif code == 'x' or code == 'a' or code == 'A' then
            span = span + count
        elseif code == 'H' then
            span = span + (count + 1) // 2
        else
            span = false
            break
        end
    end
    SPAN_CACHE[fmt] = span
    return span or nil
end

-- Fast path for the templates that make up nearly every unpack call (the
-- Get8u/Get16u/Get32u family, ReadValue's "$fmt$count"/"$fmt*", `x4N`):
-- an optional leading skip ('x' with a count) followed by one fixed-size
-- numeric code, or a run of the same code ('NN' reads like 'N2' -- a short
-- string loses the trailing values either way) -- or of 'H' codes alone,
-- each with an even count or '*' (util.unpackHex).  The template is compiled
-- once into a reader closure (cached per template string, false for every
-- other template, which takes the general token loop below); the closure
-- implements exactly the general loop's semantics for that shape, without
-- a result table for a single value.
-- Reader: (s, pos, withOff, base) with s a Lua string and pos 0-based;
-- returns the values, plus the end position (+ base, the offset of s in a
-- carray it was copied from) when withOff is set.
local UNPACK_FAST = {}
-- (the codes the reader of a 'n*'-like template hands to util.unpackInts,
--  which reads the values in C instead of string.unpack with a repeated
--  format, a result table and table.unpack -- XMP's unpack('n*', $buff) of
--  a UTF-16 packet, one value per character: true for big-endian; up to
--  UNPACK_INTS_MAX values, so that a larger count meets the Lua stack limit
--  on the string.unpack path, as before)
local UNPACK_INTS_BIG = { n = true, N = true, v = false, V = false }
local UNPACK_INTS_MAX = 100000
-- (Perl's unpack dies when 'x' skips past the end of the string, or 'X'
--  backs up past its start: "'x' outside of string in unpack")
local function compileUnpackFast(fmt)
    local tokens = tokenize(fmt)
    -- 'H' codes alone, each with an even count or '*' (PrintHex's 'H2' x
    -- length, Protobuf's 'H*' and 'H8'): the general loop's 'H' lines in C,
    -- util.unpackHex, with the counts (-1 for '*') listed once here; up to
    -- UNPACK_INTS_MAX codes, as for unpackInts below
    local hexCounts = #tokens > 0 and #tokens <= UNPACK_INTS_MAX and {} or nil
    for k, t in ipairs(tokens) do
        local c = t.count
        if t.code ~= 'H' or not (c == '*' or (c and c % 2 == 0)) then hexCounts = nil break end
        hexCounts[k] = c == '*' and -1 or c
    end
    if hexCounts then
        return function(s, pos, withOff, base)
            return unpackHex(s, pos, hexCounts, withOff, base)
        end
    end
    local i, skip = 1, 0
    local first = tokens[1]
    if first and first.code == 'x' then
        if first.count == '*' then return false end
        skip = first.count or 1
        i = 2
    end
    local tok = tokens[i]
    if not tok then return false end
    local code = tok.code
    local lf, size = LUAFMT[code], SIZE[code]
    if not lf then return false end
    local count = tok.count or 1
    for j = i + 1, #tokens do
        local t = tokens[j]
        if t.code ~= code or t.count == '*' or count == '*' then return false end
        count = count + (t.count or 1)
    end
    if count == 1 then
        return function(s, pos, withOff, base)
            pos = pos + skip
            if pos > #s then perl.die("'x' outside of string in unpack at (eval) line 1.\n") end
            if pos + size > #s then
                if withOff then return pos + base end
                return
            end
            if withOff then return (sunpack(lf, s, pos + 1)), pos + size + base end
            return (sunpack(lf, s, pos + 1))
        end
    end
    if count == '*' then
        return function(s, pos, withOff, base)
            pos = pos + skip
            local n = #s
            if pos > n then perl.die("'x' outside of string in unpack at (eval) line 1.\n") end
            local c = pos < n and (n - pos) // size or 0
            if c == 0 then
                if withOff then return pos + base end
                return
            end
            if code == 'C' and not withOff then return sbyte(s, pos + 1, pos + c) end
            local big = UNPACK_INTS_BIG[code]
            if big ~= nil and not withOff and c <= UNPACK_INTS_MAX then
                return unpackInts(s, pos, c, size, big)
            end
            local vals = { sunpack(srep(lf, c), s, pos + 1) }
            if withOff then
                vals[c + 1] = pos + c * size + base
                return tunpack(vals, 1, c + 1)
            end
            return tunpack(vals, 1, c)
        end
    end
    local rep, span = srep(lf, count), count * size
    return function(s, pos, withOff, base)
        pos = pos + skip
        local n = #s
        if pos > n then perl.die("'x' outside of string in unpack at (eval) line 1.\n") end
        local c, f = count, rep
        if pos + span > n then
            c = pos < n and (n - pos) // size or 0
            if c == 0 then
                if withOff then return pos + base end
                return
            end
            f = srep(lf, c)
        end
        local vals = { sunpack(f, s, pos + 1) }
        if withOff then
            vals[c + 1] = pos + c * size + base
            return tunpack(vals, 1, c + 1)
        end
        return tunpack(vals, 1, c)
    end
end

-- One character of unpack's 'U' in C0 mode: Perl's lax UTF-8 decoder
-- (utf8n_to_uvchr) over the bytes of s from 0-based position pos (n = #s).
-- Surrogates, non-characters and code points above 0x10ffff (5- to 13-byte
-- sequences) are accepted; a malformed sequence -- a stray continuation byte,
-- too few bytes left, a non-continuation byte inside, an overlong encoding --
-- yields 0 and Perl's "Malformed UTF-8 character" warning(s), text for text
-- as perl 5.42 words them, through perl.warn (so a __WARN__ handler sees
-- them).  The sequence consumed is the start byte plus the continuation
-- bytes that follow it.
-- Returns: code point, new position
do
local UTF8_SKIP_MIN = { [2] = 0x80, [3] = 0x800, [4] = 0x10000, [5] = 0x200000,
                        [6] = 0x4000000, [7] = 0x80000000, [13] = 1 << 36 }
local function byteDump(s, from, to)
    local out = {}
    for k = from, to do out[#out + 1] = sformat('\\x%02x', sbyte(s, k)) end
    return tconcat(out)
end
-- (Perl's is_utf8_overlong on the first len bytes at 1-based index i: true
--  if every sequence starting with them is overlong)
local function utf8PrefixOverlong(s, i, len)
    local s0 = sbyte(s, i)
    if s0 < 0xc2 then return true end
    if len < 2 then return false end
    local s1 = sbyte(s, i + 1)
    if (s0 == 0xe0 and s1 < 0xa0) or (s0 == 0xf0 and s1 < 0x90) or
       (s0 == 0xf8 and s1 < 0x88) or (s0 == 0xfc and s1 < 0x84) or
       (s0 == 0xfe and s1 < 0x82) then
        return true
    end
    -- (the FF overlong: "\xff\x80\x80\x80\x80\x80\x80" and anything after)
    return s0 == 0xff and len >= 7 and ssub(s, i, i + 6) == '\xff\x80\x80\x80\x80\x80\x80'
end
local function malformedUTF8(dump, what)
    perl.warn('Malformed UTF-8 character: ' .. dump .. ' (' .. what .. ') in unpack')
end
local function unpackUTF8Char(s, pos, n)
    local i = pos + 1
    local c = sbyte(s, i)
    if c < 0x80 then return c, pos + 1 end
    if c < 0xc0 then
        malformedUTF8(sformat('\\x%02x', c), sformat('unexpected continuation byte 0x%02x, with no preceding start byte', c))
        return 0, pos + 1
    end
    local expect, cp
    if     c < 0xe0 then expect, cp = 2, c & 0x1f
    elseif c < 0xf0 then expect, cp = 3, c & 0x0f
    elseif c < 0xf8 then expect, cp = 4, c & 0x07
    elseif c < 0xfc then expect, cp = 5, c & 0x03
    elseif c < 0xfe then expect, cp = 6, c & 0x01
    elseif c == 0xfe then expect, cp = 7, 0
    else                  expect, cp = 13, 0
    end
    local avail = mmin(expect, n - pos)
    local got = 1
    while got < avail do
        local b = sbyte(s, i + got)
        if b & 0xc0 ~= 0x80 then break end
        cp = (cp << 6) | (b & 0x3f)
        got = got + 1
    end
    local dump = byteDump(s, i, i + avail - 1)
    if got == expect then
        if cp < UTF8_SKIP_MIN[expect] then
            local short = utf8.char(cp)
            local rep
            if cp > 0x10ffff then
                rep = sformat('0x%X', cp)
            else
                rep = sformat(cp < 0x100 and 'U+%02X' or 'U+%04X', cp)
            end
            malformedUTF8(dump, 'overlong; instead use ' .. byteDump(short, 1, #short) .. ' to represent ' .. rep)
            return 0, pos + got
        end
        return cp, pos + got
    end
    if avail < expect then
        malformedUTF8(dump, sformat('too short; %d byte%s available, need %d', avail, avail == 1 and '' or 's', expect))
    end
    if got < avail then
        malformedUTF8(dump, sformat('unexpected non-continuation byte 0x%02x, %s after start byte 0x%02x; need %d bytes, got %d',
            sbyte(s, i + got), got == 1 and 'immediately' or sformat('%d bytes', got), c, expect, got))
    end
    if utf8PrefixOverlong(s, i, got) then
        malformedUTF8(dump, 'any UTF-8 sequence that starts with "' .. byteDump(s, i, i + got - 1) ..
            '" is overlong which can and should be represented with a different, shorter sequence')
    end
    return 0, pos + got
end

-- Perl unpack() - decode a string per a Perl template.
-- 'U' reads a character: in C0 mode (the default, or after 'C0') a UTF-8
-- sequence of the bytes (unpackUTF8Char), in U0 mode (a template starting
-- with 'U', or after 'U0') one byte -- a byte string upgraded to Perl's
-- internal UTF-8 reads back its bytes.
-- Inputs: 0) format string, 1) byte string, 2) optional 0-based offset
-- Returns: one value per template element; when `off` is given the final
--          position is returned as the last value.
function perl.unpack(fmt, s, off)
    -- (a negative offset is an error in Perl -- "'x' outside of string";
    --  the facade returns no values, which reads as undef)
    if off ~= nil and off < 0 then
        return
    end
    if type(s) == 'string' then
        local fast = UNPACK_FAST[fmt]
        if fast == nil then
            fast = compileUnpackFast(fmt)
            UNPACK_FAST[fmt] = fast
        end
        if fast then
            if off == nil then return fast(s, 0) end
            return fast(s, off, true, 0)
        end
    end
    if type(s) == 'userdata' then
        -- carray (a mutable buffer, Perl's scalar behind a reference): copy
        -- out only the bytes a fixed-size template can read rather than the
        -- whole buffer -- Get16u & Co. read single values from large ones
        local span = fixedSpan(fmt)
        local base = off or 0
        if span then
            local len = s:len()
            local last = base + span
            if last > len then last = len end
            local piece = base < last and s:tostring(base + 1, last) or ''
            if off == nil then return perl.unpack(fmt, piece) end
            local fast = UNPACK_FAST[fmt]
            if fast then return fast(piece, 0, true, base) end
            local res = { perl.unpack(fmt, piece, 0) }
            res[#res] = res[#res] + base
            return tunpack(res)
        end
        s = s:tostring()
    end
    -- (Perl stringifies the data argument: unpack('N', 100) unpacks "100")
    if type(s) ~= 'string' then s = perlStr(s) end
    local pos = off or 0
    local n = #s
    local results = {}
    local tokens = tokenize(fmt)
    local u0 = tokens[1] ~= nil and tokens[1].code == 'U'  -- (U0 mode)
    for _, tok in ipairs(tokens) do
        local code = tok.code
        local count = tok.count or 1
        if code == 'U' or (code == 'C' and count == 0) then
            if count == 0 then
                u0 = code == 'U'
            else
                if count == '*' then count = n - pos end
                while count > 0 and pos < n do
                    local cp
                    if u0 then
                        cp, pos = sbyte(s, pos + 1), pos + 1
                    else
                        cp, pos = unpackUTF8Char(s, pos, n)
                    end
                    results[#results + 1] = cp
                    count = count - 1
                end
            end
        elseif u0 then
            error('perl.unpack: unsupported format code ' .. code .. ' in U0 mode in ' .. fmt, 2)
        elseif code == '(' then
            -- `(TEMPLATE)*`: the group again while data is left
            while pos < n do
                local vals = { perl.unpack(tok.group, s, pos) }
                local newPos = tremove(vals)
                for i = 1, #vals do results[#results + 1] = vals[i] end
                if newPos <= pos then break end
                pos = newPos
            end
        elseif code == '@' then
            pos = count
        elseif code == 'x' then
            if count ~= '*' then
                if pos + count > n then perl.die("'x' outside of string in unpack at (eval) line 1.\n") end
                pos = pos + count
            end
        elseif code == 'X' then
            if count ~= '*' then
                if count > pos then perl.die("'X' outside of string in unpack at (eval) line 1.\n") end
                pos = pos - count
            end
        else
            local lf = LUAFMT[code]
            if lf then
                local size = SIZE[code]
                if count == 1 and pos + size <= n then
                    -- (one value: no result table for string.unpack)
                    results[#results + 1] = sunpack(lf, s, pos + 1)
                    pos = pos + size
                    goto nextToken
                end
                if count == '*' then
                    if pos >= n then
                        count = 0
                    else
                        count = (n - pos) // size
                    end
                elseif pos + count * size > n then
                    -- Perl returns only the values the data holds (unpack('N3',
                    -- 8 bytes) is 2 values, unpack('N', "100") none) where
                    -- string.unpack would raise "data string too short"
                    count = pos >= n and 0 or (n - pos) // size
                end
                if count > 0 then
                    local vals = { sunpack(srep(lf, count), s, pos + 1) }
                    local lastpos = tremove(vals)
                    for i = 1, #vals do
                        results[#results + 1] = vals[i]
                    end
                    pos = lastpos - 1
                end
            elseif code == 'a' or code == 'A' then
                local len
                if count == '*' then
                    len = n - pos
                else
                    len = mmin(count, n - pos)
                end
                local v = len > 0 and ssub(s, pos + 1, pos + len) or ''
                results[#results + 1] = code == 'A' and stripTrail(v) or v
                pos = pos + len
            elseif code == 'Z' then
                local nullpos = s:find('\0', pos + 1, true)
                local star = (count == '*')
                local lim = star and (n - pos) or (count or 1)
                lim = mmin(lim, n - pos)
                local terminated = nullpos and nullpos - pos <= lim
                if terminated then
                    results[#results + 1] = ssub(s, pos + 1, nullpos - 1)
                else
                    results[#results + 1] = ssub(s, pos + 1, pos + lim)
                end
                -- 'Z*' consumes up to and including the NUL, but 'Zn' always
                -- consumes exactly n bytes -- the number is the field width,
                -- not a maximum (perl: unpack('NZ64N', ...) reads 72 bytes)
                if star and terminated then
                    pos = nullpos
                else
                    pos = pos + lim
                end
            elseif code == 'H' then
                local len
                if count == '*' then
                    len = n - pos
                else
                    len = mmin(count // 2, n - pos)
                end
                local v = len > 0 and ssub(s, pos + 1, pos + len) or ''
                results[#results + 1] = hexstr(v)
                pos = pos + len
            elseif code == 'b' or code == 'B' then
                -- bit string: 'b' takes the bits of each byte in ascending
                -- order (lsb first), 'B' in descending order; the count is in
                -- bits, '*' takes all remaining bytes
                local bits
                if count == '*' then
                    bits = (n - pos) * 8
                else
                    bits = mmin(count, (n - pos) * 8)
                end
                local out = {}
                for i = 0, bits - 1 do
                    local byte = sbyte(s, pos + 1 + i // 8)
                    local bit = i % 8
                    if code == 'B' then bit = 7 - bit end
                    out[#out + 1] = ((byte >> bit) & 1 == 1) and '1' or '0'
                end
                results[#results + 1] = table.concat(out)
                pos = pos + (bits + 7) // 8
            elseif code == 'u' then
                -- uudecode (pp_unpack 'u'): lines of a length character
                -- then groups of 4 characters for 3 bytes; a character
                -- outside ' '..'`' or past the end counts as 0, so a short
                -- line still yields the bytes its length character claims
                local out = {}
                local function uu(c) return (c - 32) & 63 end  -- (PL_uudmap)
                local function isuu(c) return c and c >= 32 and c < 97 end  -- (ISUUCHAR)
                while pos < n and sbyte(s, pos + 1) ~= 32 and isuu(sbyte(s, pos + 1)) do
                    local len = uu(sbyte(s, pos + 1))
                    pos = pos + 1
                    while len > 0 do
                        local q = {}
                        for k = 1, 4 do
                            local c = pos < n and sbyte(s, pos + 1) or nil
                            if isuu(c) then q[k] = uu(c); pos = pos + 1 else q[k] = 0 end
                        end
                        local hunk = schar(((q[1] << 2) | (q[2] >> 4)) & 255,
                            ((q[2] << 4) | (q[3] >> 2)) & 255, ((q[3] << 6) | q[4]) & 255)
                        out[#out + 1] = len > 3 and hunk or ssub(hunk, 1, len)
                        len = len - 3
                    end
                    if sbyte(s, pos + 1) == 10 then
                        pos = pos + 1
                    elseif pos + 1 < n and sbyte(s, pos + 2) == 10 then
                        pos = pos + 2   -- (possible checksum byte)
                    end
                end
                results[#results + 1] = tconcat(out)
            else
                error('perl.unpack: unsupported format code ' .. code .. ' in ' .. fmt, 2)
            end
        end
        ::nextToken::
    end
    if off ~= nil then
        results[#results + 1] = pos
    end
    return tunpack(results)
end
end -- (do: unpackUTF8Char and its helpers)

-- Perl packs an integer code the way C casts: a float is truncated toward
-- zero, and a value outside the code's range wraps around modulo its size
-- (with a "Character in 'n' format wrapped" warning) -- Lua's string.pack
-- raises an error for both.  Recompose relies on it: Charset.pm packs code
-- points above 0xffff with 'n*'.  f/d pass through untouched.
local function packInt(code, v)
    local size = SIZE[code]
    if not size then return v end
    -- (Perl numifies a string by its numeric prefix: "0x10" is 0, not 16,
    --  and warns "Argument "abc" isn't numeric in pack" like any operator)
    if type(v) ~= 'number' then v = perl.num(v, 'pack') end
    if code == 'd' then return v end
    if code == 'f' then
        -- (pp_pack: a simple cast to float is undefined outside its range,
        --  so Perl packs a value beyond FLT_MAX as +-Inf -- the C cast would
        --  round 3.40282346638529e+38 down to FLT_MAX)
        if v > 3.4028234663852886e+38 then return math.huge end
        if v < -3.4028234663852886e+38 then return -math.huge end
        return v
    end
    if mtype(v) == 'float' then
        if v ~= v or v == math.huge or v == -math.huge then return 0 end
        v = mtointeger(v < 0 and math.ceil(v) or mfloor(v)) or 0
    end
    if size < 8 then
        local bits = size * 8
        -- (Perl warns when a 'C' or 'c' value does not fit its byte)
        if (code == 'C' and (v < 0 or v > 255)) or (code == 'c' and (v < -128 or v > 127)) then
            perl.warn("Character in '" .. code .. "' format wrapped in pack")
        end
        v = v & ((1 << bits) - 1)
        -- signed codes take the two's-complement value
        if code == 'c' or code == 's' or code == 'i' or code == 'l' then
            if v >= (1 << (bits - 1)) then v = v - (1 << bits) end
        end
    end
    return v
end

-- Perl pack() - the numeric fixed-size codes perl.unpack maps through LUAFMT,
-- plus the 'a'/'A' string codes (NUL- resp. space-padded to the given width,
-- truncated when longer; 'a*'/'A*' take the string as it is) and the 'H' hex
-- string code.  'Z' is not needed yet.
-- Inputs: 0) format, 1..n) values
-- Returns: packed binary string
--
-- Fast path (as UNPACK_FAST): a template that is one fixed-size numeric code
-- without a count (DoPackStd's 'n'/'N'/'v'/'V'/'C', Set16u & Co.) packs its
-- first argument directly; an integer within the code's range needs no
-- packInt (whose wrap/truncation it would leave unchanged anyway).
local PACK_FAST = {}
local function compilePackFast(fmt)
    local tokens = tokenize(fmt)
    local tok = tokens[1]
    if #tokens ~= 1 or tok.count ~= nil then return false end
    local code = tok.code
    local lf, size = LUAFMT[code], SIZE[code]
    if not lf then return false end
    if code == 'f' or code == 'd' then
        return function(v) return spack(lf, packInt(code, v or 0)) end
    end
    local lo, hi = math.mininteger, math.maxinteger
    if size < 8 then
        local bits = size * 8
        if code == 'c' or code == 's' or code == 'i' or code == 'l' then
            lo, hi = -(1 << (bits - 1)), (1 << (bits - 1)) - 1
        else
            lo, hi = 0, (1 << bits) - 1
        end
    end
    return function(v)
        if mtype(v) == 'integer' and v >= lo and v <= hi then return spack(lf, v) end
        return spack(lf, packInt(code, v))
    end
end

-- Perl warns for an undef value in pack ("Use of uninitialized value in
-- pack") -- but not for a value missing because the list ran out, which
-- packs as 0/'' silently
local function packUndef(v, present)
    if v == nil and present then perl.warn('Use of uninitialized value in pack') end
end

-- 'U*' / 'C0U*' of integers only (XMP's pack('C0U*', unpack('n*', ...)) of a
-- whole UTF-16 packet) is util.packU of lexiftool.util (src/lexiftool/util.c):
-- one string straight from the arguments; it returns nil for any other value,
-- which then takes the generic path below
function perl.pack(fmt, ...)
    if fmt == 'C0U*' or fmt == 'U*' then
        local s = packU(...)
        if s then return s end
    end
    local fast = PACK_FAST[fmt]
    if fast == nil then
        fast = compilePackFast(fmt)
        PACK_FAST[fmt] = fast
    end
    if fast then
        if (...) == nil then packUndef(nil, select('#', ...) > 0) end
        return (fast(...))
    end
    local vals = { ... }
    local nvals = select('#', ...)
    local vi = 1 -- index of the next value to consume (Perl consumes @_)
    local out = {}
    for _, tok in ipairs(tokenize(fmt)) do
        local code = tok.code
        local count = tok.count or 1
        if code == '@' or code == 'x' or code == 'X' then
            error('perl.pack: unsupported format code ' .. code .. ' in ' .. fmt, 2)
        else
            local lf = LUAFMT[code]
            if lf then
                -- (vi is 1-based, so the remaining count includes vals[vi]
                --  itself -- without the +1 a '*' repeat dropped the last
                --  value, e.g. pack('C*',65,66,67) gave "AB")
                if count == '*' then count = nvals - vi + 1 end
                for _ = 1, count do
                    packUndef(vals[vi], vi <= nvals)
                    out[#out + 1] = spack(lf, packInt(code, vals[vi]))
                    vi = vi + 1
                end
            elseif code == 'H' then
                -- hex string, high nybble first; the count is in nybbles
                -- ('*' = the whole string), an odd count pads the last low
                -- nybble with 0; a letter maps like Perl's ((c & 15) + 9) & 15
                local v = perlStr(vals[vi])
                vi = vi + 1
                local n = count == '*' and #v or count
                local bytes = {}
                local function nyb(b)
                    if (b >= 65 and b <= 90) or (b >= 97 and b <= 122) then return ((b & 15) + 9) & 15 end
                    return b & 15
                end
                for k = 1, n, 2 do
                    local hi, lo = sbyte(v, k) or 48, sbyte(v, k + 1) or 48
                    if k + 1 > n then lo = 48 end
                    bytes[#bytes + 1] = schar(nyb(hi) << 4 | nyb(lo))
                end
                out[#out + 1] = tconcat(bytes)
            elseif code == 'B' or code == 'b' then
                -- bit string: the low bit of each character ('0'/'1') is one
                -- bit, high bit first within a byte for 'B' (low bit first
                -- for 'b'); the count is in bits ('*' = the whole string),
                -- bits past the end of the string are 0
                local v = perlStr(vals[vi])
                vi = vi + 1
                local n = count == '*' and #v or count
                local bytes = {}
                for k = 0, n - 1, 8 do
                    local byte = 0
                    for j = 0, 7 do
                        local c = k + j < n and sbyte(v, k + j + 1)
                        if c and (c & 1) == 1 then
                            byte = byte | (code == 'B' and (0x80 >> j) or (1 << j))
                        end
                    end
                    bytes[#bytes + 1] = schar(byte)
                end
                out[#out + 1] = tconcat(bytes)
            elseif code == 'U' then
                -- a character number per value, stored as its UTF-8 bytes
                -- (strings are bytes throughout the port, so Perl's C0 and
                --  U0 modes come out the same here)
                if count == '*' then count = nvals - vi + 1 end
                for _ = 1, count do
                    out[#out + 1] = utf8.char(perl.int(vals[vi] or 0))
                    vi = vi + 1
                end
            elseif code == 'a' or code == 'A' then
                local v = perlStr(vals[vi])
                vi = vi + 1
                if count ~= '*' then
                    if #v > count then
                        v = ssub(v, 1, count)
                    else
                        v = v .. srep(code == 'A' and ' ' or '\0', count - #v)
                    end
                end
                out[#out + 1] = v
            elseif code == 'u' then
                -- uuencoded string: lines of up to 45 bytes (a count of 3 or
                -- more sets the line length, rounded down to a multiple of
                -- 3), each a length character plus 4 characters per 3 bytes
                -- and a newline; Perl's map writes 0 as '`', not ' '
                local v = perlStr(vals[vi])
                vi = vi + 1
                local lineLen = 45
                if count ~= '*' and count > 2 then lineLen = count - count % 3 end
                local function uu(n) return n == 0 and '`' or schar(32 + n) end
                for i = 1, #v, lineLen do
                    local chunk = ssub(v, i, i + lineLen - 1)
                    local line = { uu(#chunk) }
                    for j = 1, #chunk, 3 do
                        local a, b, c = sbyte(chunk, j, j + 2)
                        b, c = b or 0, c or 0
                        line[#line + 1] = uu(a >> 2) .. uu(((a & 3) << 4) | (b >> 4)) ..
                                          uu(((b & 15) << 2) | (c >> 6)) .. uu(c & 63)
                    end
                    out[#out + 1] = tconcat(line) .. '\n'
                end
            else
                error('perl.pack: unsupported format code ' .. code .. ' in ' .. fmt, 2)
            end
        end
    end
    return tconcat(out)
end
