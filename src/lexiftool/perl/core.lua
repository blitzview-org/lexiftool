--------------------------------------------------------------------------------
-- File:         lexiftool/perl/core.lua
--
-- Description:  Perl facade (lexiftool/perl.lua), core part: the state and
--               helpers the other parts share -- the reference shapes of
--               perl.eval, the locale reads (decimal point, collation, case
--               mapping), isCarray, the backend -- and length, substr, join,
--               index, hash order, sort, cmp, hget. Returns its internals for
--               the other parts; core.perl is the facade table they fill.
--------------------------------------------------------------------------------

-- Frequently used library functions as local aliases (see lexiftool/perl.lua).
local sbyte = string.byte
local schar = string.char
local sfind = string.find
local sformat = string.format
local ssub = string.sub
local slower = string.lower
local supper = string.upper
local sgsub = string.gsub
local tconcat = table.concat
local tsort = table.sort
local tunpack = table.unpack
local mtype = math.type
local mtointeger = math.tointeger

-- The port's own C module for the Perl builtins standard Lua lacks ($^O,
-- time zones, chmod, truncate, %SIG, Term::ReadKey); mandatory
-- (src/lexiftool/sys.c, built by `make sys`).
local sys = require('lexiftool.sys')

local perl = {}

-- The reference values perl.eval makes (see there, in perl/eval.lua): an
-- array reference is { arr = ARRAY } with the metatable ARef (ARRAY: the
-- array itself), a hash the code builds ({...}, `my %h`) carries the
-- metatable PerlHash, so that an empty one is still a HASH for perl.ref.
local ARef = {}
local PerlHash = {}
-- (a reference to an array or hash element, `\$h{key}`: the port's SCALAR
--  reference box { ref = 'SCALAR', value = ... }, whose value is the
--  element's -- read and written through c[k])
local ElemRef = {
    __index = function(t, key)
        if key == 'value' then return rawget(t, 'c')[rawget(t, 'k')] end
        return nil
    end,
    __newindex = function(t, key, v)
        if key ~= 'value' then return rawset(t, key, v) end
        local c, k = rawget(t, 'c'), rawget(t, 'k')
        c[k] = v
        if math.type(k) == 'integer' and type(rawget(c, 'n')) == 'number' and k > c.n then c.n = k end
    end,
}

-- Numbers print with '.' (Perl's LC_NUMERIC=C). Perl keeps LC_NUMERIC at "C"
-- outside `use locale`, which upstream never uses, so its numbers always
-- print with '.'. Lua's string.format/tostring follow the process's global
-- C locale, which an embedding host may have set (e.g. de_DE: "1,5"). The
-- facade never sets a locale: it reads the decimal point the C library
-- currently uses (DECPT) and, where it is not '.', replaces it with '.' in
-- the formatted number -- in perlStr, in perl.sprintf's float conversions
-- and in the other float-to-string paths below. With the usual '.' this
-- costs one comparison. DECPT is read when this module loads and again by
-- perl.localeRefresh() (called by ExifTool.new and by the C API for each
-- command); a host that changes its locale between two calls without one
-- of those formats with the stale value.
local DECPT = sys.decimal_point()

-- Strings sort and compare as unsigned bytes (Perl's sort/cmp/lt outside
-- `use locale`). Lua's `<` on two strings goes through strcoll, i.e. the
-- LC_COLLATE order of the process's global C locale, which an embedding host
-- may have set (de_DE: "a A b B", Perl: "A B a b"). Under "C"/"POSIX" and
-- the codepoint-ordered "C.UTF-8" (glibc, musl) strcoll is strcmp and the
-- native `<` is already Perl's order (BYTE_ORDER);
-- otherwise perl.sort/perl.tsort/perl.lt/perl.cmp compare through
-- sys.strless/sys.strcmp. Like DECPT, the facade only reads the locale
-- (os.setlocale with a nil locale queries it), at module load and in
-- perl.localeRefresh().
local function collateIsBytes()
    local c = os.setlocale(nil, 'collate')
    return c == 'C' or c == 'POSIX' or c == 'C.UTF-8' or c == 'C.utf8'
end
local BYTE_ORDER = collateIsBytes()
local strless, strcmp = sys.strless, sys.strcmp

-- Case changes touch ASCII letters only (Perl's lc/uc/ucfirst/lcfirst
-- outside `use locale` on a byte string). Lua's string.lower/upper go
-- through tolower/toupper, i.e. the LC_CTYPE of the process's global C
-- locale: a single-byte locale (de_DE ISO-8859-15, Windows cp1252) also
-- maps bytes >= 0x80 ("\xc4" -> "\xe4"), a Turkish one maps 'I' to a
-- dotless i. CASE_ASCII says whether string.lower/upper change exactly
-- A-Z/a-z under the current LC_CTYPE (always so under "C" and the UTF-8
-- locales); then they are used as they are, otherwise the facade maps the
-- ASCII letters through the tables below. Like DECPT, read at module load
-- and in perl.localeRefresh().
local TO_LOWER, TO_UPPER = {}, {}
for c = 65, 90 do
    TO_LOWER[schar(c)] = schar(c + 32)
    TO_UPPER[schar(c + 32)] = schar(c)
end
local ALL_BYTES
do
    local t = {}
    for c = 0, 255 do t[c + 1] = schar(c) end
    ALL_BYTES = table.concat(t)
end
local ALL_LOWER = sgsub(ALL_BYTES, '[A-Z]', TO_LOWER)
local ALL_UPPER = sgsub(ALL_BYTES, '[a-z]', TO_UPPER)
local function caseIsAscii()
    return slower(ALL_BYTES) == ALL_LOWER and supper(ALL_BYTES) == ALL_UPPER
end
local CASE_ASCII = caseIsAscii()
local function asciiLower(s)
    if CASE_ASCII then return slower(s) end
    return (sgsub(s, '[A-Z]', TO_LOWER))
end
local function asciiUpper(s)
    if CASE_ASCII then return supper(s) end
    return (sgsub(s, '[a-z]', TO_UPPER))
end

-- A number formatted by the C library with '.' as its decimal point (only
-- called when DECPT ~= '.'; DECPT may be more than one byte)
local function fixDec(s)
    local i = sfind(s, DECPT, 1, true)
    if not i then return s end
    return ssub(s, 1, i - 1) .. '.' .. ssub(s, i + #DECPT)
end

-- A carray is Perl's mutable string scalar (doc/perl-facade.md §4).  Its
-- metatable is protected, so getmetatable() answers with the name.
local function isCarray(x)
    return type(x) == 'userdata' and getmetatable(x) == 'carray'
end
perl.isCarray = isCarray

local backend = 'lua'

-- Return the name of the active backend.
function perl.backend()
    return backend
end

-- Backend selection from the caller-set global LEXIFTOOL_BACKEND. This runs
-- once, at module load, before any ported module binds facade functions to
-- local aliases; the backend can no longer be changed afterwards.
if _G.LEXIFTOOL_BACKEND then
    backend = _G.LEXIFTOOL_BACKEND
    if backend ~= 'lua' then
        error('perl: unknown backend: ' .. tostring(backend))
    end
end

-- Perl truthiness: undef, 0, '0' and '' are all false, everything else is
-- true. Lua disagrees on three of those four (only nil and false are falsy
-- there), so every ported boolean test on a Perl value goes through this.
-- A carray (Perl's mutable scalar, doc/perl-facade.md §4) is tested by its bytes,
-- like the scalar it stands for: empty or "0" is false.
-- In C (util.truthy of lexiftool.util, src/lexiftool/util.c): the hottest
-- facade function (one call per tag and option test, ~5600 per JPEG
-- command), half the time of the Lua version
--     if v == nil or v == false or v == 0 or v == '0' or v == '' then
--         return false end
--     if isCarray(v) then local n = v:len()
--         return n > 1 or (n == 1 and v:get(1) ~= 48) end
--     return true
-- with the same results (test_util.lua compares the two). Ported modules
-- bind it at load time (`local truthy = perl.truthy`).
local util = require('lexiftool.util')
perl.truthy = util.truthy

-- Fast paths in C (lexiftool.util, src/lexiftool/util.c) for the facade
-- functions every ported module calls most: util.<name>(luaFn) returns a C
-- function that takes the common arguments itself -- a string subject (for
-- substr, matches and isMatch also a carray of bytes), an integer offset --
-- and hands every other call, unchanged, to luaFn, the Lua version (so the
-- warnings, the number and undef subjects and the errors stay in one
-- place). The results are the Lua version's; test_util.lua compares the
-- two on many inputs. Each is set right after its Lua version, before any
-- ported module binds its local alias; the Lua versions stay reachable in
-- the internals tables for the tests (core.substrLua & Co.). Here: length,
-- substr and join; in the other parts str, lc and int (numeric.lua), ref and
-- grep (list.lua), matches, isMatch and subst (regex.lua).

-- Perl length() - bytes in a string, or bytes in a carray buffer.
function perl.length(x)
    if type(x) == "string" then return #x end
    if x == nil then return nil end -- (length undef is undef)
    if type(x) == "number" then
        -- the length of the number's string form (Perl stringifies an NV
        -- with %.15g, an IV exactly)
        if mtype(x) == 'integer' then return #string.format('%d', x) end
        if x ~= x then return 3 end                          -- 'NaN'
        if x == math.huge then return 3 end                  -- 'Inf'
        if x == -math.huge then return 4 end                 -- '-Inf'
        local s = string.format('%.15g', x)
        if DECPT ~= '.' then s = fixDec(s) end
        return #s
    end
    if perl.isUV(x) then return #tostring(x) end -- (a UV, see perl.uv)
    return x:len()  -- carray
end
-- (util.length: a string and undef in C, see "Fast paths in C" above)
local lengthLua = perl.length
perl.length = util.length(lengthLua)

-- Perl substr() - extract or replace a substring.
-- Inputs: 0) string (read-only) or carray (mutable), 1) 0-based offset
--            (negative = from the end), 2) optional length (negative = length
--            from the end; defaults to the rest), 3) optional replacement
-- Returns: the extracted substring.
-- The replacement (4-arg) form mutates its argument, so it only accepts a
-- carray (a Lua string is immutable and is an error here), matching Perl's
-- mutating-string-scalar semantics. carray's 1-based methods are reached via
-- the 0-based Perl offsets used throughout this facade.
local substrLua
do
-- (Perl_translate_substr_offsets: the 0-based start and length of the
--  part of a string of length n that substr(STR, off[, len]) takes, or nil
--  when it lies wholly outside -- Perl's undef and "substr outside of
--  string")
local function substrRange(n, off, len)
    local pos1, p1neg = off, false
    if pos1 < 0 then
        if n > 0 then pos1 = pos1 + n end
        p1neg = pos1 < 0
    end
    if not p1neg and pos1 > n then return nil end
    local pos2, p2neg
    if len ~= nil then
        if len < 0 then
            pos2 = n + len
            p2neg = pos2 < 0
        elseif p1neg then
            pos2 = pos1 + len
            p2neg = pos2 < 0
        else
            pos2 = (len > n - pos1) and n or pos1 + len
            p2neg = false
        end
    else
        pos2, p2neg = n, false
    end
    if p2neg then
        if p1neg then return nil end
        pos2 = 0
    elseif p1neg then
        pos1 = 0
    end
    if pos2 < pos1 then pos2 = pos1 end
    if pos2 > n then pos2 = n end
    return pos1, pos2 - pos1
end

function perl.substr(s, off, len, repl)
    -- (Perl numifies the offset and length: a numeric string such as an XMP
    --  value "152" is a valid length)
    if type(off) ~= 'number' then off = perl.int(off) end
    if len ~= nil and type(len) ~= 'number' then len = perl.int(len) end
    if off % 1 ~= 0 then off = perl.int(off) end
    if len ~= nil and len % 1 ~= 0 then len = perl.int(len) end
    -- (a number -- or a UV -- is read through its string form, as Perl
    --  stringifies the scalar; only the read form can take one)
    if repl == nil and (type(s) == 'number' or perl.isUV(s)) then s = perl.str(s) end
    if s == nil and repl == nil then s = '' end   -- (undef reads as '')
    if type(s) == "string" then
        if repl ~= nil then
            error("perl.substr: replacement requires a mutable carray, not a Lua string")
        end
        local a, l = substrRange(#s, off, len)
        if not a then
            perl.warn('substr outside of string')
            return nil
        end
        if l == 0 then return '' end
        return ssub(s, a + 1, a + l)
    end
    -- carray (mutable)
    local n = s:len()
    if repl == nil then
        local a, l = substrRange(n, off, len)
        if not a then
            perl.warn('substr outside of string')
            return nil
        end
        if l == 0 then return '' end
        return s:tostring(a + 1, a + l)
    end
    if off < 0 then off = n + off end
    if off < 0 then off = 0 elseif off > n then off = n end
    local a = off
    local b
    if len == nil then
        b = n - 1
    elseif len < 0 then
        b = n + len - 1
    else
        b = a + len - 1
    end
    if b >= n then b = n - 1 end
    -- (the replacement may itself be a carray; carray's set/insert take both)
    local rlen = perl.length(repl)
    if b < a then
        if rlen > 0 then s:insert(a + 1, repl) end
        return ''
    end
    local got = s:tostring(a + 1, b + 1)
    if rlen == b - a + 1 then
        -- same-length replacement: overwrite in place (what Perl's lvalue
        -- substr amounts to here) instead of an O(n) remove + insert --
        -- Set16u/Set32u patch offsets this way, in loops over large buffers
        s:set(a + 1, repl)
    else
        s:remove(a + 1, b + 1)
        if rlen > 0 then s:insert(a + 1, repl) end
    end
    return got
end
-- (util.substr: integer offset and length; a string subject without
--  replacement, inside the string, and a carray of bytes without
--  replacement, inside its data, or with a string replacement, in C, see
--  "Fast paths in C" above)
substrLua = perl.substr
perl.substr = util.substr(substrLua)

end

-- Perl array element access (0-based index; negative = from the end).
function perl.at(list, i)
    local n = #list
    if mtype(i) ~= 'integer' then i = perl.int(i) end  -- ($a[1.5] is $a[1])
    if i < 0 then i = n + i end
    if i < 0 or i >= n then return nil end
    return list[i + 1]
end

-- Perl join() - concatenate list elements with a separator.
-- (Perl stringifies each element: a float with an integral value joins as
--  "708", not table.concat's "708.0", and a UV object as its digits; so any
--  non-string element takes the perl.str path.)
function perl.join(sep, list)
    for i = 1, #list do
        if type(list[i]) ~= 'string' then
            local strs = {}
            for k = 1, #list do strs[k] = perl.str(list[k]) end
            return tconcat(strs, sep)
        end
    end
    return tconcat(list, sep)
end
-- (util.join: a string separator and a plain list of strings and integers
--  in C, see "Fast paths in C" above -- ReadValue joins the values of every
--  array tag, Exif's ProcessExif every list value)
local joinLua = perl.join
perl.join = util.join(joinLua)

-- Perl index() - 0-based position of the first occurrence of substr in s at
-- or after the 0-based position pos (default 0), or -1 if not found.
-- (A pos below 0 counts as 0 and one past the end as the end, as in Perl;
--  an empty substr is found at pos.)
function perl.index(s, sub, pos)
    s = perl.str(s)
    sub = perl.str(sub)
    pos = pos or 0
    if pos < 0 then pos = 0 elseif pos > #s then pos = #s end
    local i = sfind(s, sub, pos + 1, true)
    if i == nil then return -1 end
    return i - 1
end

-- Perl rindex() - 0-based position of the last occurrence of substr in s
-- that starts at or before the 0-based position pos (default: the end), or
-- -1 if not found.  (An empty substr is found at pos, or at the end.)
function perl.rindex(s, sub, pos)
    s = perl.str(s)
    sub = perl.str(sub)
    local maxStart = #s - #sub
    if pos ~= nil and pos < maxStart then maxStart = pos end
    if maxStart < 0 then return #sub == 0 and 0 or -1 end
    for i = maxStart + 1, 1, -1 do
        if s:sub(i, i + #sub - 1) == sub then return i - 1 end
    end
    return -1
end

-- Hash order. Perl returns the keys of a hash in an order that depends on
-- the process (PERL_HASH_SEED, and for reference keys their addresses), and
-- so does Lua's pairs. Where exiftool's result depends on that order (two
-- tags with the same ID copied into one directory, the order of some
-- warnings) Perl gives one of several results from run to run. The facade
-- fixes one order instead, so that lexiftool gives the same result every
-- time: the keys in Perl's string order (bytewise, a number key in its
-- Perl string form). A Lua table as a key stands for a Perl reference,
-- whose string form ("HASH(0x...)") is an address; such a key sorts by a
-- name built from its contents (refName), after the string keys.
-- (In a do block: its helpers are local to the hash-order functions.)
do
    -- The sort name of a table key: a tag information hash by its table, ID
    -- and name (plus its position in a conditional list, so that two entries
    -- of one list with the same name differ), a tag table by its name.
    -- Cached per table (weak keys); a tag information hash keeps these
    -- fields once it is in its table.
    local refNames = setmetatable({}, { __mode = 'k' })
    local function refName(t)
        local nm = refNames[t]
        if nm then return nm end
        local tbl = rawget(t, 'Table')
        local name = rawget(t, 'Name')
        if type(tbl) == 'table' and name ~= nil then
            local id = rawget(t, 'TagID')
            local pos = ''
            local entry = id ~= nil and rawget(tbl, id)
            if type(entry) == 'table' and entry ~= t then
                for i = 1, #entry do
                    if entry[i] == t then pos = perl.str(i) break end
                end
            end
            nm = '\255\1' .. perl.str(rawget(tbl, 'SHORT_NAME')) .. '\0' .. perl.str(id) .. '\0' ..
                perl.str(name) .. '\0' .. pos
        else
            local short = rawget(t, 'SHORT_NAME')
            nm = short ~= nil and '\255\2' .. perl.str(short) or '\255\3'
        end
        refNames[t] = nm
        return nm
    end

    -- The sort name of any key: a string is itself, an integer its decimal
    -- digits (Perl's string form; locale-free), anything else perl.str or
    -- refName.
    -- (integer key -> its digits, for tag IDs, which recur; bounded, since
    --  other hashes are keyed by arbitrary numbers such as offsets)
    local intNames, nIntNames = {}, 0
    local function keyName(k)
        local t = type(k)
        if t == 'string' then return k end
        if mtype(k) == 'integer' then
            local nm = intNames[k]
            if not nm then
                nm = ('%d'):format(k)
                if nIntNames < 65536 then intNames[k], nIntNames = nm, nIntNames + 1 end
            end
            return nm
        end
        if t == 'table' then return refName(k) end
        return perl.str(k)
    end

    -- The last ordered key list of each larger hash (weak keys): a tag
    -- table, a PrintConv hash and the like are asked for their keys again
    -- and again, and sorting them is what costs. A cached list is used only
    -- when it still has exactly the keys the hash has now -- as many keys,
    -- and each of the list's keys still present -- so that no code which
    -- changes a hash has to report the change. (Values do not count:
    -- perl.values reads them afresh.) A hash with its own __pairs is not
    -- cached, since its pairs need not be its raw keys.
    local keyCache = setmetatable({}, { __mode = 'k' })
    local tmove = table.move
    local CACHE_MIN = 8     -- (smaller hashes sort faster than they check)
    -- (the check and the copy in C: Exif::Main has several hundred keys,
    --  and the write path asks for them once per IFD -- see util.keysCopy)
    local keysCopy = util.keysCopy
    local sortedKeys = util.sortedKeys

    -- A copy of the cached key list of h, or nil when there is none or h's
    -- keys have changed since (h has as many keys as the list, and each of
    -- the list's keys).
    local function cachedKeys(h)
        local list = keyCache[h]
        if not list then return nil end
        -- (util.keysCopy runs exactly these lines in C)
        -- local n, m = 0, #list
        -- for _ in next, h do
        --     n = n + 1
        --     if n > m then return nil end
        -- end
        -- if n ~= m then return nil end
        -- for i = 1, m do
        --     if rawget(h, list[i]) == nil then return nil end
        -- end
        -- return tmove(list, 1, m, 1, {})
        return keysCopy(h, list)
    end

    -- Sort the n keys in list into the facade's fixed order (see "Hash
    -- order" above); plain: all keys are strings. Keys that are not all
    -- strings sort through their names: the names are sorted as plain
    -- strings (no Lua comparator) and mapped back; only when two keys share
    -- a name (1 and '1') a comparator decides.
    local function sortKeys(list, n, plain)
        if plain then
            if BYTE_ORDER then tsort(list) else tsort(list, strless) end
            return list
        end
        local names, back = {}, {}
        for i = 1, n do
            local k = list[i]
            local nm = keyName(k)
            if back[nm] ~= nil then
                -- (a shared name: sort by name, then by type name)
                tsort(list, function(a, b)
                    local na, nb = keyName(a), keyName(b)
                    if na ~= nb then
                        if BYTE_ORDER then return na < nb end
                        return strless(na, nb)
                    end
                    return type(a) < type(b)
                end)
                return list
            end
            back[nm] = k
            names[i] = nm
        end
        if BYTE_ORDER then tsort(names) else tsort(names, strless) end
        for i = 1, n do list[i] = back[names[i]] end
        return list
    end

    -- The keys of h in the facade's fixed order, from the cache when h's
    -- keys are the same as last time.
    local function orderedKeys(h)
        local mt = getmetatable(h)
        local cacheable = not (mt and rawget(mt, '__pairs'))
        local list, n
        if cacheable then
            list = cachedKeys(h)
            if list then return list end
            -- (keys that are all strings and integers, collected and sorted
            --  in C -- util.sortedKeys gives the order of the lines below
            --  when the host collates bytewise; nil for any other key)
            if BYTE_ORDER then list = sortedKeys(h) end
        end
        if list then
            n = #list
            if n < 2 then return list end
        else
            local plain = true
            list, n = {}, 0
            for k in pairs(h) do
                n = n + 1
                list[n] = k
                if plain and type(k) ~= 'string' then plain = false end
            end
            if n < 2 then return list end
            sortKeys(list, n, plain)
        end
        if cacheable and n >= CACHE_MIN then keyCache[h] = tmove(list, 1, n, 1, {}) end
        return list
    end

    -- Perl keys() - the keys of a hash, as a list, in the facade's fixed order
    -- (see "Hash order" above; Perl's own order varies from run to run).
    function perl.keys(h)
        return orderedKeys(h)
    end

    -- Perl values() - the values of a hash, as a list, in the order of
    -- perl.keys.
    function perl.values(h)
        local list = orderedKeys(h)
        for i = 1, #list do list[i] = h[list[i]] end
        return list
    end
end

-- Perl sort() - returns a new list sorted by cmp(a, b), a Perl sort block
-- returning <0/0/>0 (`$a <=> $b`, `$a cmp $b`), or by default in Perl's
-- string order (each element stringified like Perl: a key 10 sorts before 9;
-- bytewise whatever the host's LC_COLLATE, see BYTE_ORDER).
-- The order is stable, as Perl's mergesort is: elements the block calls
-- equal (without a block: elements with the same string form, 1 and '1')
-- keep their input order (table.sort is not stable).
function perl.sort(list, cmp)
    local out = {}
    for i = 1, #list do out[i] = list[i] end
    if cmp then
        local deco = {}
        for i = 1, #out do deco[i] = { out[i], i } end
        tsort(deco, function(a, b)
            local c = cmp(a[1], b[1])
            if c ~= 0 then return c < 0 end
            return a[2] < b[2]
        end)
        for i = 1, #deco do out[i] = deco[i][1] end
    else
        local plain = true      -- (a list of strings needs no comparator)
        for i = 1, #out do
            if type(out[i]) ~= 'string' then plain = false break end
        end
        if plain then
            if BYTE_ORDER then tsort(out) else tsort(out, strless) end
        else
            -- (each element stringified once: the string forms are sorted
            --  as plain strings and mapped back; when two elements share a
            --  string form, the input order decides between them)
            local n, names, back, shared = #out, {}, {}, false
            for i = 1, n do
                local v = out[i]
                local nm = type(v) == 'string' and v or perl.str(v)
                names[i] = nm
                if back[nm] ~= nil then shared = true else back[nm] = v end
            end
            if not shared then
                if BYTE_ORDER then tsort(names) else tsort(names, strless) end
                for i = 1, n do out[i] = back[names[i]] end
            else
                local deco = {}
                for i = 1, n do deco[i] = { names[i], i, out[i] } end
                tsort(deco, function(a, b)
                    if a[1] ~= b[1] then
                        if BYTE_ORDER then return a[1] < b[1] end
                        return strless(a[1], b[1])
                    end
                    return a[2] < b[2]
                end)
                for i = 1, n do out[i] = deco[i][3] end
            end
        end
    end
    return out
end

-- In-place sort of a Lua list (port: the facade's stand-in for table.sort,
-- which ported code never calls directly). With lt(a, b) it is table.sort;
-- a comparator that orders strings compares them with perl.lt/perl.cmp.
-- Without one, a list of strings sorts bytewise as Perl's default sort does,
-- whatever the host's LC_COLLATE (see BYTE_ORDER), and a list of numbers
-- numerically as table.sort does. Not stable, like table.sort.
function perl.tsort(list, lt)
    if lt then
        tsort(list, lt)
    elseif BYTE_ORDER or type(list[1]) ~= 'string' then
        tsort(list)
    else
        tsort(list, strless)
    end
end

-- Perl lt - true when the stringified a sorts before the stringified b, as
-- unsigned bytes (Perl outside `use locale`; see BYTE_ORDER). `$a gt $b` is
-- perl.lt(b, a).
function perl.lt(a, b)
    if type(a) ~= 'string' then a = perl.str(a) end
    if type(b) ~= 'string' then b = perl.str(b) end
    if BYTE_ORDER then return a < b end
    return strless(a, b)
end

-- Perl cmp - -1, 0 or 1 for the stringified a and b, as unsigned bytes
-- (Perl outside `use locale`; see BYTE_ORDER).
function perl.cmp(a, b)
    if type(a) ~= 'string' then a = perl.str(a) end
    if type(b) ~= 'string' then b = perl.str(b) end
    if BYTE_ORDER then
        if a < b then return -1 elseif a == b then return 0 end
        return 1
    end
    return strcmp(a, b)
end

-- Perl reverse() in LIST context - returns the arguments in reverse order.
-- (Perl's scalar-context reverse, which reverses a string, is Lua's own
--  s:reverse() and needs no facade.)
function perl.reverse(...)
    local a = { ... }
    local r = {}
    for i = #a, 1, -1 do r[#r + 1] = a[i] end
    return tunpack(r)
end

-- Perl defined() - true if the value is not undef.
function perl.D(x)
    return x ~= nil
end

-- Perl exists() - true if key is present in the hash.
function perl.E(h, k)
    return h ~= nil and h[k] ~= nil
end

-- Perl hash element `$h{$key}`: Perl stringifies the key, so the key "4" and
-- the number 4 name the same element; a port table carries such a key as a
-- Lua number (`[4] = 'x'`, `[2.1] = 'y'`) and a value from split/regex
-- arrives as the string, so a miss is retried under the other spelling --
-- for a string only when it is exactly how Perl prints that number ("4",
-- "2.1"; not "04", "4.0", " 4" or "0x4", which are other keys in Perl).
function perl.hget(h, key)
    local v = h[key]
    if v ~= nil or key == nil then return v end
    if type(key) == 'number' then return h[perl.str(key)] end
    if type(key) == 'string' then
        local b = sbyte(key, 1)
        if b and (b <= 57 and b >= 48 or b == 45) then
            local n = tonumber(key)
            local i = mtointeger(n)
            if i then
                if sformat('%d', i) == key then return h[i] end
            elseif n and perl.str(n) == key then
                return h[n]
            end
        end
    end
    return nil
end

-- Re-read the decimal point (see DECPT), the collation (see BYTE_ORDER) and
-- the case mapping (see CASE_ASCII) of the process's current C locale, and
-- hand the decimal point to the parts of the facade that keep a copy of
-- their own (core.onLocaleRefresh, below); when it changed, perl.sprintf's
-- cached runners are rebuilt on their next use.
-- Port addition, no Perl counterpart: called by ExifTool.new and by the C
-- API before each command, so a host's locale never shows in the output.
local LOCALE_HOOKS = {}
function perl.localeRefresh()
    BYTE_ORDER = collateIsBytes()
    CASE_ASCII = caseIsAscii()
    DECPT = sys.decimal_point()
    for i = 1, #LOCALE_HOOKS do LOCALE_HOOKS[i](DECPT) end
end

-- The internals the other parts of the facade (lexiftool/perl/*.lua) bind to
-- locals of their own when they load; `perl` is the facade table they fill.
-- DECPT is the one value here that changes after load (perl.localeRefresh;
-- BYTE_ORDER and CASE_ASCII are read only in this file): a part that reads
-- it takes its value from core.decimalPoint() and keeps it current with a
-- hook, core.onLocaleRefresh(fn), which runs fn(DECPT) after every refresh.
local core = {
    perl = perl,
    ARef = ARef,
    PerlHash = PerlHash,
    ElemRef = ElemRef,
    isCarray = isCarray,
    fixDec = fixDec,
    asciiLower = asciiLower,
    asciiUpper = asciiUpper,
    util = util,
    lengthLua = lengthLua,
    joinLua = joinLua,
    substrLua = substrLua,
}
function core.decimalPoint()
    return DECPT
end
function core.onLocaleRefresh(fn)
    LOCALE_HOOKS[#LOCALE_HOOKS + 1] = fn
end

return core
