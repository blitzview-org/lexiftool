--------------------------------------------------------------------------------
-- File:         lexiftool/perl/regex.lua
--
-- Description:  Perl facade (lexiftool/perl.lua), regex part: pattern matching
--               (m//, s///, split, the /g iterators and their *Dyn twins for
--               runtime patterns), ord, tr/// and compileEdit. Returns its
--               internals for the later parts.
--------------------------------------------------------------------------------

-- Frequently used library functions as local aliases (see lexiftool/perl.lua).
local sbyte = string.byte
local schar = string.char
local smatch = string.match
local ssub = string.sub
local sgsub = string.gsub
local tconcat = table.concat
local tsort = table.sort
local tremove = table.remove
local tunpack = table.unpack
local tpack = table.pack
local mmin = math.min

local core = require('lexiftool.perl.core')
local perl = core.perl
local isCarray = core.isCarray

-- PCRE2 backend for perl.matches/subst/split/findAll/eachMatch/eachSplit
-- (see doc/perl-facade.md, doc/conventions.md §6): lpcre, which takes a Lua
-- string or a carray as subject (a carray without copying; gsub edits it in
-- place) and caches compiled patterns itself (LRU, see LPCRE_CACHE_SIZE).
local lpcre = require('lpcre')
local lpcreFind = lpcre.find
local lpcreTest = lpcre.test
local lpcreMatchpos = lpcre.matchpos
local lpcreFindmatch = lpcre.findmatch
local lpcreGsub = lpcre.gsub
local lpcreNew = lpcre.new

-- Compiled PCRE2 patterns.  A pattern that is fixed in the ported source
-- (perl.matches & Co.) is handed to lpcre as the string itself and compiled
-- through lpcre's pattern cache, keyed by the pattern string.  A pattern
-- built at runtime from data (Perl `/$var/`: tag names, -if expressions,
-- interpolated conditions; the *Dyn functions) would only evict those from
-- the cache, so it is compiled into a regex object of its own, outside the
-- cache (lpcre's NOCACHE flag "n"), once per call -- or once for good where
-- the caller holds on to it (compileEdit, eval).
--
-- Cache size, measured: one
-- CLI call on one file uses up to ~360 distinct literal patterns, one
-- process over all 194 test images 806 (282703 lookups) -- with lpcre's
-- default of 256 that run recompiles 542 evicted patterns, with 1024 none.
local LPCRE_CACHE_SIZE = 1024
lpcre.cache(LPCRE_CACHE_SIZE)

-- A pattern that does not compile dies as Perl's regex compiler does, with
-- the reason (in PCRE2's words, not Perl's) and the pattern marked where the
-- compiler stopped: "missing closing parenthesis in regex; marked by
-- <-- HERE in m/( <-- HERE / at (eval) line 1."
--
-- Dynamic patterns have a small cache of their own (DYN_CACHE), apart from
-- lpcre's cache of the literal patterns: Perl recompiles `/$var/` only when
-- the interpolated text changed, and the texts that recur -- a quote
-- character per XMP attribute, `^(FileType)$` per tag -- recompiled 65 us
-- each.  The cache is emptied when it is full, so a run with unbounded
-- distinct patterns (file names, tag values) cannot grow it.
local DYN_CACHE_SIZE = 256
local DYN_CACHE, dynCached = {}, 0
local function dynamic(pat)
    -- a number interpolated into a pattern (`/$noWarn/` with NoWarning set
    -- to 1) is its string form, as Perl stringifies it
    if type(pat) == 'number' then pat = perl.str(pat) end
    if type(pat) == 'string' then
        local cached = DYN_CACHE[pat]
        if cached then return cached end
        local ok, re = pcall(lpcreNew, pat, 'n')
        if ok then
            if dynCached >= DYN_CACHE_SIZE then DYN_CACHE, dynCached = {}, 0 end
            DYN_CACHE[pat] = re
            dynCached = dynCached + 1
            return re
        end
        local why, off = tostring(re):match('%((.*) at offset (%d+)%)$')
        if not why then error(re, 0) end
        off = tonumber(off)
        error(why .. ' in regex; marked by <-- HERE in m/' .. pat:sub(1, off) .. ' <-- HERE ' ..
              pat:sub(off + 1) .. '/ at (eval) line 1.\n', 0)
    end
    return pat -- (already a regex object)
end

-- Match p (a pattern string from the ported source, or a regex object)
-- against s, starting at the 0-based offset pos. Returns the captures (like
-- Perl's $1, $2, ...; or true if pat has no capturing groups), plus the
-- 0-based end offset of the match (Perl pos() semantics) - or nil on no
-- match.  s may be a Lua string or a carray (Perl's mutable scalar,
-- doc/perl-facade.md §4), which lpcre matches in place, without a copy.
--
-- A group that took no part in the match is nil, as Perl's $N is undef
-- (lpcre returns it as nil, so the captures need no translation).  The
-- price: when the FIRST group is such a group, the first return value of a
-- successful match is nil, so a match can only be tested for in boolean
-- context through perl.isMatch (doc/conventions.md §6).  The trailing end
-- offset is never nil, so `{ matches(...) }` is empty exactly when nothing
-- matched.
--
-- lpcre.matchpos returns exactly this shape (the captures, or true without
-- groups, then the 1-based inclusive end of the match, which is Perl's
-- 0-based pos()), so the call is a plain tail call.
-- (a number subject -- or a UV -- is matched in its Perl string form: lpcre
--  would stringify it the Lua way, %.14g and the locale's decimal point)
-- (an undef subject: Perl's "Use of uninitialized value in pattern match
--  (m//)" -- without a variable name, which Perl gives only for a plain
--  variable, not for `$$self{Model}`, the usual undef subject in exiftool's
--  conversions and Conditions -- and '' to match; perl.uninitMatch is the
--  helper for the three subject checks)
function perl.uninitMatch()
    perl.warn('Use of uninitialized value in pattern match (m//)')
    return ''
end

-- Perl `$s =~ /pat/` (no /g) in list context - pat is a literal pattern
-- from the ported source, compiled through lpcre's pattern cache (or a
-- regex object, see perl.matchesDyn).
-- (a string subject skips the subject checks)
function perl.matches(s, pat, pos)
    if type(s) ~= 'string' then
        -- (Perl matches undef as '' -- /^$/ and /^(.*)$/ match, any pattern
        --  that needs a character does not -- and warns, see uninitMatch)
        if s == nil then s = perl.uninitMatch() end
        if type(s) ~= 'string' and not isCarray(s) then s = perl.str(s) end
    end
    return lpcreMatchpos(s, pat, (pos or 0) + 1)
end
-- (util.matches: a string or byte carray subject in C, see "Fast paths in
--  C" in perl/core.lua)
local matchesLua = perl.matches
perl.matches = core.util.matches(matchesLua, lpcreMatchpos)

-- Same as perl.matches, but for pat built at runtime (e.g. Perl `/$var/`):
-- compiles pat on every call, outside the pattern cache.
-- (a pattern string already in the dynamic cache is looked up here, without
--  the call of dynamic())
function perl.matchesDyn(s, pat, pos)
    return perl.matches(s, DYN_CACHE[pat] or dynamic(pat), pos)
end

-- Perl `$s =~ /pat/` (no /g) in scalar (boolean) context: true if p matches
-- s from the 0-based offset pos, else false - whatever the captures are.
-- On a match the captures follow (nil for a group that took no part, as in
-- perl.matches; no end offset), so a Perl test that goes on to read $1 ports
-- as `local ok, c1 = isMatch(...)`.
--
-- Without groups that is exactly lpcre.test's boolean (no captures, no
-- positions converted).  NCAPT answers the number of groups (also for the
-- /g loops below): for a literal pattern kept per pattern string (bounded
-- by the patterns in the source; the regex object comes from lpcre's cache,
-- where the match compiles it anyway), and for a regex object (of a *Dyn
-- call) as long as the object lives (weak keys).
local NCAPT = setmetatable({}, { __mode = 'k', __index = function(t, p)
    local n
    if type(p) ~= 'string' then n = p:ncapt() else n = lpcreNew(p):ncapt() end
    t[p] = n
    return n
end })
local function isMatchResult(st, _, ...)
    if not st then return false end
    return true, ...
end
local function doIsMatch(p, s, pos)
    if s == nil then s = perl.uninitMatch() end    -- (undef matches as '', as in perl.matches)
    if type(s) ~= 'string' and not isCarray(s) then s = perl.str(s) end
    if NCAPT[p] == 0 then return lpcreTest(s, p, (pos or 0) + 1) end
    return isMatchResult(lpcreFind(s, p, (pos or 0) + 1))
end

-- pat is a literal pattern from the ported source, compiled through
-- lpcre's pattern cache.
-- (the body of doIsMatch, as in perl.matches)
function perl.isMatch(s, pat, pos)
    if type(s) ~= 'string' then
        if s == nil then s = perl.uninitMatch() end
        if type(s) ~= 'string' and not isCarray(s) then s = perl.str(s) end
    end
    if NCAPT[pat] == 0 then return lpcreTest(s, pat, (pos or 0) + 1) end
    return isMatchResult(lpcreFind(s, pat, (pos or 0) + 1))
end
-- (util.isMatch: a string or byte carray subject in C, see "Fast paths in
--  C" in perl/core.lua)
local isMatchLua = perl.isMatch
perl.isMatch = core.util.isMatch(isMatchLua, NCAPT, lpcreTest, lpcreFind)

-- Same as perl.isMatch, but for pat built at runtime: compiles pat on every
-- call, outside the pattern cache.
-- (the cache lookup as in perl.matchesDyn)
function perl.isMatchDyn(s, pat, pos)
    return perl.isMatch(s, DYN_CACHE[pat] or dynamic(pat), pos)
end

-- The subject of a /g loop: a string or a carray as it is, anything else
-- stringified as Perl does; plus its length.
local function gSubject(s)
    if type(s) == 'string' then return s, #s end
    if isCarray(s) then return s, s:len() end
    if s == nil then s = perl.uninitMatch() end
    s = perl.str(s)
    return s, #s
end

-- One match of p in s from the 1-based position pos, packed: { st, en,
-- captures..., n = 2 + number of groups } (a group that took no part is
-- nil), or nil.  The /g loops below need the count, which `#` cannot give
-- for a list with nil holes.
local function findPacked(s, p, pos)
    local ret = tpack(lpcreFind(s, p, pos))
    if not ret[1] then return nil end
    return ret
end

-- Iterate all non-overlapping matches of p in s (Perl `while ($s =~ /pat/g)
-- { ... }`, or a drop-in for Lua's own string.gmatch). Returns the captures
-- per match (or the whole match when pat has no capturing groups), never a
-- position; advances past empty matches by one byte to avoid an infinite
-- loop, like string.gmatch.
-- A group that took no part in the match is nil (Perl's undef), as with
-- perl.matches - except the first, which is yielded as false: a nil first
-- value would end the caller's for loop, so literal patterns whose first
-- group can stay unset are kept away from eachMatch (doc/conventions.md §6).
-- Without groups lpcre.findmatch hands over the match text itself (for a
-- carray without a separate copy of the bytes), and nothing is packed.
local function doEachMatch(p, s)
    local n
    s, n = gSubject(s)
    local pos = 1
    if NCAPT[p] == 0 then
        return function()
            if pos > n + 1 then return nil end
            local st, en, m = lpcreFindmatch(s, p, pos)
            if not st then return nil end
            pos = (en >= st) and (en + 1) or (st + 1)
            return m
        end
    end
    return function()
        if pos > n + 1 then return nil end
        local ret = findPacked(s, p, pos)
        if not ret then return nil end
        local st, en = ret[1], ret[2]
        pos = (en >= st) and (en + 1) or (st + 1)
        if ret[3] == nil then ret[3] = false end
        return tunpack(ret, 3, ret.n)
    end
end

-- pat is a literal pattern from the ported source, compiled through
-- lpcre's pattern cache.
function perl.eachMatch(s, pat)
    return doEachMatch(pat, s)
end

-- Same as perl.eachMatch, but for pat built at runtime: compiles pat once
-- per call, outside the pattern cache.
function perl.eachMatchDyn(s, pat)
    return doEachMatch(dynamic(pat), s)
end

-- Perl `my @all = $s =~ /pat/g` in list context - collects every value
-- perl.eachMatch would yield into a flat array (captures from every match,
-- or the whole match text per match when pat has no capturing groups).
--
-- A Lua array cannot hold undef, so here (as in the fields split
-- intersperses) a group that took no part in the match is false.
-- Literal patterns with such groups are kept away from findAll, split and
-- eachSplit (and from subst with a replacement function;
-- doc/conventions.md §6).
local function doFindAll(p, s)
    local out = {}
    local n
    s, n = gSubject(s)
    local pos = 1
    local whole = NCAPT[p] == 0 -- (the match text, as in doEachMatch)
    while pos <= n + 1 do
        if whole then
            local st, en, m = lpcreFindmatch(s, p, pos)
            if not st then break end
            pos = (en >= st) and (en + 1) or (st + 1)
            out[#out + 1] = m
        else
            local ret = findPacked(s, p, pos)
            if not ret then break end
            local st, en = ret[1], ret[2]
            pos = (en >= st) and (en + 1) or (st + 1)
            for i = 3, ret.n do
                local v = ret[i]
                if v == nil then v = false end
                out[#out + 1] = v
            end
        end
    end
    return out
end

-- pat is a literal pattern from the ported source, compiled through
-- lpcre's pattern cache.
function perl.findAll(s, pat)
    return doFindAll(pat, s)
end

-- Same as perl.findAll, but for pat built at runtime: compiles pat once
-- per call, outside the pattern cache.
function perl.findAllDyn(s, pat)
    return doFindAll(dynamic(pat), s)
end

-- Translate a Perl replacement string into the one lpcre.gsub understands
-- (string.gsub's syntax).  The two syntaxes disagree twice over, and both
-- ways silently: lpcre spells a backreference `%1` (so a copied-over Perl
-- `$1` inserts those two literal characters), and lpcre gives `%` a meaning
-- Perl does not (so a literal percent sign is an error or eaten).  Keeping
-- the ported source in Perl's spelling is the whole point of this facade, so
-- the translation happens here rather than at ~650 call sites:
--
--   `%`  -> `%%`       (lpcre's escape; Perl has no metacharacter here)
--   `$1` -> `%1`       and `${1}` likewise, up to $9 - lpcre has no %10
--   `$&` -> `%0`       (the whole match)
--   `\$` -> `$`        (Perl's escape for a literal dollar sign)
--   `\\` -> `\`        (Perl's escape for a literal backslash)
--   `\+` -> `+`        (any other backslashed punctuation: the character)
--
-- Anything else keeps its `$`, as in Perl, where `$` before a non-digit is
-- just a dollar sign unless it names a variable - and a ported replacement
-- cannot name one.
--   `\n` `\t` `\r` `\f` `\e` `\a`, `\0`/`\0NN` (octal), `\xHH`/`\x{HH}`
--        -> the character (the double-quote escapes of the replacement;
--           other backslashed letters keep their backslash)
local REPL_CACHE = {}
local REPL_ESC = { n = '\n', t = '\t', r = '\r', f = '\f', e = '\27', a = '\a' }
local function perlRepl(repl)
    local r = REPL_CACHE[repl]
    if r ~= nil then return r end
    -- one left-to-right pass, so that `\$1` is consumed as an escaped dollar
    -- sign before the `$1` rule can see it
    local out, i, n = {}, 1, #repl
    while i <= n do
        local c = ssub(repl, i, i)
        if c == '%' then
            out[#out + 1] = '%%'         -- lpcre's escape; a plain % in Perl
            i = i + 1
        elseif c == '\\' and ssub(repl, i + 1, i + 1) == '$' then
            out[#out + 1] = '$'          -- Perl's escape for a literal $
            i = i + 2
        elseif c == '\\' and ssub(repl, i + 1, i + 1) == '\\' then
            out[#out + 1] = '\\'         -- Perl's escape for a literal \
            i = i + 2
        elseif c == '\\' and REPL_ESC[ssub(repl, i + 1, i + 1)] then
            -- the double-quote escapes of Perl's replacement (`s/\0+/\n/g`)
            out[#out + 1] = REPL_ESC[ssub(repl, i + 1, i + 1)]
            i = i + 2
        elseif c == '\\' and ssub(repl, i + 1, i + 1) == '0' then
            -- octal: `\0` is a null byte, `\012` a newline
            local o = smatch(repl, '^0[0-7]?[0-7]?', i + 1)
            local ch = schar(tonumber(o, 8) & 0xff)
            out[#out + 1] = ch == '%' and '%%' or ch
            i = i + 1 + #o
        elseif c == '\\' and smatch(repl, '^x%x', i + 1) then
            -- hex: `\x1c` (up to two digits) or `\x{1c}`
            local h = smatch(repl, '^x(%x%x?)', i + 1)
            local ch = schar(tonumber(h, 16))
            out[#out + 1] = ch == '%' and '%%' or ch
            i = i + 2 + #h
        elseif c == '\\' and smatch(repl, '^x{%x%x?}', i + 1) then
            local h = smatch(repl, '^x{(%x%x?)}', i + 1)
            local ch = schar(tonumber(h, 16))
            out[#out + 1] = ch == '%' and '%%' or ch
            i = i + 4 + #h
        elseif c == '\\' and smatch(repl, '^[^A-Za-z0-9 \t\n\r\f\v]', i + 1) then
            -- any other backslashed punctuation is the character itself in
            -- Perl's double-quotish replacement (`s/ \d+/ \\d\+/` gives " \d+")
            local p = ssub(repl, i + 1, i + 1)
            out[#out + 1] = p == '%' and '%%' or p
            i = i + 2
        elseif c == '$' then
            local d = smatch(repl, '^%$([1-9])', i)
            local w = 2
            if not d then
                d = smatch(repl, '^%${([1-9])}', i)
                w = 4
            end
            if d then
                out[#out + 1] = '%' .. d
                i = i + w
            elseif ssub(repl, i + 1, i + 1) == '&' then
                out[#out + 1] = '%0'     -- the whole match
                i = i + 2
            else
                out[#out + 1] = '$'      -- a dollar sign naming nothing
                i = i + 1
            end
        else
            out[#out + 1] = c
            i = i + 1
        end
    end
    r = tconcat(out)
    REPL_CACHE[repl] = r
    return r
end

-- Perl `$s =~ s/pat/repl/[g]` - replaces the first match, or every match
-- when flag is 'g'. Returns the substituted string.  repl is either a Perl
-- replacement string (see perlRepl above) or a function, which lpcre calls
-- with the captures (nil for a group that took no part) - Perl's /e, where
-- the port needs real code.
-- On a carray (a mutable scalar, doc/perl-facade.md §4) lpcre substitutes in
-- place, as in Perl, and the carray itself is returned, so the call site
-- reads `buf = subst(buf, ...)` either way.
local function doSubst(p, s, repl, flag, count)
    -- (/e is the function form of repl, the other modifiers are inline
    --  options of the pattern: a flag other than 'g' is a port bug)
    if flag ~= nil and flag ~= 'g' then error('perl.subst: unsupported flag ' .. tostring(flag), 3) end
    if type(repl) == 'string' then
        repl = perlRepl(repl)
    elseif type(repl) == 'function' then
        -- (a number the /e code returns is inserted in its Perl string form)
        local f = repl
        repl = function(...)
            local r = f(...)
            if type(r) == 'number' then return perl.str(r) end
            return r
        end
    end
    -- (likewise a number subject, see perl.matches)
    if type(s) ~= 'string' and s ~= nil and not isCarray(s) then s = perl.str(s) end
    if s == nil then
        -- (Perl substitutes in undef as in '' and warns; without a match
        --  the value stays undef)
        perl.warn('Use of uninitialized value in substitution (s///)')
        local out, n = lpcreGsub('', p, repl, flag ~= 'g' and 1 or nil)
        if n == 0 then out = nil end
        if count then return out, n end
        return out
    end
    if count then
        -- (perl.substN: the number of substitutions too)
        if flag == 'g' then return lpcreGsub(s, p, repl) end
        return lpcreGsub(s, p, repl, 1)
    end
    if flag == 'g' then
        return (lpcreGsub(s, p, repl))
    end
    return (lpcreGsub(s, p, repl, 1))
end

-- pat is a literal pattern from the ported source, compiled through
-- lpcre's pattern cache.
function perl.subst(s, pat, repl, flag)
    return doSubst(pat, s, repl, flag)
end
-- (util.subst: a string subject and a replacement string already
--  translated -- in REPL_CACHE -- in C, see "Fast paths in C" in
--  perl/core.lua)
local substLua = perl.subst
perl.subst = core.util.subst(substLua, REPL_CACHE, lpcreGsub)

-- Same as perl.subst, but for pat built at runtime: compiles pat on every
-- call, outside the pattern cache.
function perl.substDyn(s, pat, repl, flag)
    return doSubst(dynamic(pat), s, repl, flag)
end

-- perl.subst plus the value of the `s///` expression itself: the number of
-- substitutions, or Perl's false when nothing matched -- what a conversion
-- string such as '$val =~ s/\s*V$//' returns as its result.  The false value
-- is `false`, the port's stand-in for Perl's PL_sv_no: '' as a string
-- (perl.str), 0 as a number (perl.num), without a "not numeric" warning.
function perl.substN(s, pat, repl, flag)
    local out, n = doSubst(pat, s, repl, flag, true)
    if n == 0 then return out, false end
    return out, n
end

-- Perl `split /pat/, s[, limit]` - pat is a regex separator; captures in pat
-- are interspersed into the result (Perl semantics). Without limit (or
-- limit == 0), trailing empty fields are stripped; a positive limit caps the
-- number of fields (the last one keeps the untouched remainder of s); a
-- negative limit behaves like no limit but keeps trailing empty fields.
local function doSplit(p, s, limit)
    local result = {}
    local pos = 1
    local count = 0
    while not (limit and limit > 0 and count >= limit - 1) do
        local ret = findPacked(s, p, pos)
        -- (a zero-width match where the field starts separates nothing:
        --  Perl looks one character further, so `split //` yields the
        --  characters and never a leading empty field)
        if ret and ret[2] < ret[1] and ret[1] == pos then
            if pos > #s then break end
            ret = findPacked(s, p, pos + 1)
        end
        if not ret then break end
        local st, en = ret[1], ret[2]
        result[#result + 1] = ssub(s, pos, st - 1)
        for i = 3, ret.n do
            local v = ret[i]
            if v == nil then v = false end
            result[#result + 1] = v
        end
        pos = (en >= st) and (en + 1) or st
        count = count + 1
    end
    result[#result + 1] = ssub(s, pos)
    if not limit or limit == 0 then
        while #result > 0 and result[#result] == '' do
            tremove(result)
        end
    end
    return result
end

-- pat is a literal pattern from the ported source,
-- compiled through lpcre's pattern cache.
-- A pattern of exactly one space is Perl's special awk mode (`split ' ',
-- $s`): split on runs of whitespace after skipping leading whitespace, so
-- "  a b" yields ('a', 'b') and not ('', 'a', 'b').
function perl.split(pat, s, limit)
    -- (Perl stringifies the operand: a number or undef splits as its string)
    if type(s) ~= 'string' then s = perl.str(s) end
    if pat == ' ' then
        return doSplit([[\s+]], (s:gsub('^[ \t\n\r\f\v]+', '')), limit)
    end
    return doSplit(pat, s, limit)
end

-- Same as perl.split, but for pat built at runtime: compiles pat on every
-- call, outside the pattern cache.
function perl.splitDyn(pat, s, limit)
    if type(s) ~= 'string' then s = perl.str(s) end
    -- (since Perl 5.18 any pattern expression that evaluates to the single
    --  space string selects the awk mode too, as in perl.split above)
    if pat == ' ' then
        return doSplit([[\s+]], (s:gsub('^[ \t\n\r\f\v]+', '')), limit)
    end
    return doSplit(dynamic(pat), s, limit)
end

-- Streaming sibling of perl.split: same semantics (capture interspersion,
-- trailing-empty-field stripping when limit is nil/0, limit/negative-limit
-- behavior identical to doSplit) but never materializes the full result
-- array, and yields plain values only (no running index - see
-- conventions.md §6). Trailing empties can only be identified in hindsight
-- (once a later non-empty value proves they weren't trailing), so they are
-- buffered in `pending` - a small, bounded buffer of only the empty values
-- seen since the last non-empty one, not the whole result.
local function doEachSplit(p, s, limit)
    local strip = not limit or limit == 0
    return coroutine.wrap(function()
        local pending = {}
        local function emit(v)
            if strip and v == '' then
                pending[#pending + 1] = v
                return
            end
            if strip and #pending > 0 then
                for i = 1, #pending do coroutine.yield(pending[i]) end
                pending = {}
            end
            coroutine.yield(v)
        end
        local pos = 1
        local count = 0
        while not (limit and limit > 0 and count >= limit - 1) do
            local ret = findPacked(s, p, pos)
            -- (a zero-width match where the field starts separates nothing:
            --  Perl looks one character further, so `split //` yields the
            --  characters and never a leading empty field)
            if ret and ret[2] < ret[1] and ret[1] == pos then
                if pos > #s then break end
                ret = findPacked(s, p, pos + 1)
            end
            if not ret then break end
            local st, en = ret[1], ret[2]
            emit(ssub(s, pos, st - 1))
            for i = 3, ret.n do
                local v = ret[i]
                if v == nil then v = false end
                emit(v)
            end
            pos = (en >= st) and (en + 1) or st
            count = count + 1
        end
        emit(ssub(s, pos))
        -- any values still in `pending` here were trailing empties (strip
        -- active) - drop them for good, mirroring doSplit's stripping loop.
    end)
end

-- pat is a literal pattern from the ported source,
-- compiled through lpcre's pattern cache.
function perl.eachSplit(pat, s, limit)
    if pat == ' ' then -- Perl's awk mode, see perl.split
        return doEachSplit([[\s+]], (s:gsub('^[ \t\n\r\f\v]+', '')), limit)
    end
    return doEachSplit(pat, s, limit)
end

-- Same as perl.eachSplit, but for pat built at runtime: compiles pat on
-- every call, outside the pattern cache.
function perl.eachSplitDyn(pat, s, limit)
    return doEachSplit(dynamic(pat), s, limit)
end

-- Perl ord() - byte value at position (1-based here, matching Perl + 1 call
-- via the 0-based facade convention; Perl's ord() has no position argument
-- but exiftool uses "ord substr($s,$i,1)").
function perl.ord(s, i)
    -- Perl's ord() of undef or of an empty string (as substr() past the end
    -- of a scalar, or a short $raf->Read() at EOF, produces) is 0, not undef
    if s == nil then return 0 end
    return sbyte(s, i or 1) or 0
end

-- Expand a tr/// search or replacement list into its byte values: backslash
-- escapes (\\ \- \n \t \r \f \b \e \a \0 \NNN \xHH, any other \c is c itself)
-- and a-z style ranges, as perlop describes them.
local TR_ESC = { n = 10, t = 9, r = 13, f = 12, b = 8, e = 27, a = 7 }
local function trList(spec)
    local chars = {}
    local i, n = 1, #spec
    local isLit = {}   -- the char came from an escape (a '\-' is no range)
    while i <= n do
        local c = ssub(spec, i, i)
        local b
        if c == '\\' and i < n then
            local e = ssub(spec, i + 1, i + 1)
            if TR_ESC[e] then
                b = TR_ESC[e]; i = i + 2
            elseif e == 'x' then
                local hex = smatch(spec, '^%x%x?', i + 2) or ''
                b = tonumber(hex, 16) or 0; i = i + 2 + #hex
            elseif smatch(e, '[0-7]') then
                local oct = smatch(spec, '^[0-7][0-7]?[0-7]?', i + 1)
                b = tonumber(oct, 8); i = i + 1 + #oct
            else
                b = sbyte(e); i = i + 2
            end
            chars[#chars + 1] = b
            isLit[#chars] = true
        else
            chars[#chars + 1] = sbyte(c)
            i = i + 1
        end
    end
    -- expand ranges ("a-z"; a leading or trailing '-' is literal)
    local out = {}
    local k = 1
    while k <= #chars do
        if chars[k + 1] == 45 and not isLit[k + 1] and chars[k + 2] and k + 2 <= #chars then
            for b = chars[k], chars[k + 2] do out[#out + 1] = b end
            k = k + 3
        else
            out[#out + 1] = chars[k]
            k = k + 1
        end
    end
    return out
end

-- Perl `$s =~ tr/SEARCH/REPLACE/cdsr` (y/// is the same operator) on a byte
-- string. search/repl are the lists as written between the delimiters;
-- flags may contain c (complement), d (delete found but unreplaced
-- characters) and s (squeeze runs translated to the same character).
-- Returns the new string and the number of characters matched (Perl's
-- return value; with /r Perl returns the string instead -- the caller picks).
-- On a carray the translation happens in place, directly on its bytes (a
-- tr never lengthens the scalar: the result is written over the bytes
-- already read, then the carray is cut to the new length), and the carray
-- itself is returned in place of the new string.
--
-- Like Perl, which compiles a tr/// once, the lists are compiled once per
-- (search, repl, flags) into trCompile's translator and kept in TR_CACHE
-- (the call sites pass literals, so the cache stays small).  A string
-- without /s is translated by one string.gsub with a character class of
-- exactly the search set and a byte -> replacement table: gsub's match
-- count is Perl's return value (every character of the search set counts,
-- deleted or mapped to itself alike).  /s and the in-place carray form keep
-- the byte loop over the same map.
local TR_CHUNK = 4096 -- bytes of a carray translated per get/set round
local TR_CACHE = {}   -- flags -> search -> repl -> translator
-- ASCII punctuation is escaped with '%' in a Lua character class (any of
-- them may be magic there); every other byte stands for itself
local function trClassChar(b)
    if (b >= 33 and b <= 47) or (b >= 58 and b <= 64) or (b >= 91 and b <= 96) or (b >= 123 and b <= 126) then
        return '%' .. schar(b)
    end
    return schar(b)
end
-- character class body for a set of bytes (the keys of `set`, whatever
-- their values -- a deleted character maps to false), runs of three or more
-- as ranges where both ends need no escape
local function trClassBody(set)
    -- (the set's bytes in order: at most 256 keys, fewer than the range)
    local keys, n = {}, 0
    for b in pairs(set) do n = n + 1 keys[n] = b end
    tsort(keys)
    local parts = {}
    local i = 1
    while i <= n do
        local b = keys[i]
        local j = i
        while j < n and keys[j + 1] == keys[j] + 1 do j = j + 1 end
        local e = keys[j]
        if e - b >= 2 and #trClassChar(b) == 1 and #trClassChar(e) == 1 then
            parts[#parts + 1] = schar(b) .. '-' .. schar(e)
        else
            for c = b, e do parts[#parts + 1] = trClassChar(c) end
        end
        i = j + 1
    end
    return tconcat(parts)
end
local function trCompile(search, repl, flags)
    local complement = flags:find('c', 1, true)
    local delete = flags:find('d', 1, true)
    local squeeze = flags:find('s', 1, true)
    local from = trList(search)
    local to = trList(repl)
    local inList = {}
    for _, b in ipairs(from) do inList[b] = true end
    if complement then
        from = {}
        for b = 0, 255 do
            if not inList[b] then from[#from + 1] = b end
        end
    end
    -- an empty replacement list is the search list (unless /d)
    if #to == 0 and not delete then
        for k = 1, #from do to[k] = from[k] end
    end
    -- a short replacement list repeats its last character (unless /d)
    if not delete and #to < #from then
        local last = to[#to]
        for k = #to + 1, #from do to[k] = last end
    end
    local map = {}
    local allDelete, allSame = true, true
    for k, b in ipairs(from) do
        if map[b] == nil then -- (first occurrence wins)
            local t = to[k] or false
            map[b] = t
            if t then allDelete = false end
            if t ~= b then allSame = false end
        end
    end
    -- gsub's replacement: '' when every character is deleted, the match
    -- itself when every character maps to itself (a count), else a table
    -- byte -> replacement
    local gmap
    if allDelete then
        gmap = ''
    elseif allSame then
        gmap = '%0'
    else
        gmap = {}
        for b, t in pairs(map) do gmap[schar(b)] = t and schar(t) or '' end
    end
    -- the class matches exactly the keys of map
    local class
    if #from == 0 then
        class = nil                              -- nothing can match
    elseif complement then
        local body = trClassBody(inList)
        class = body == '' and '.' or ('[^' .. body .. ']')
    else
        class = '[' .. trClassBody(map) .. ']'
    end
    return { map = map, gmap = gmap, class = class, squeeze = squeeze }
end
function perl.tr(s, search, repl, flags)
    -- (Perl stringifies the operand: `$val =~ tr/ /./` on a number)
    local inPlace = isCarray(s)
    if not inPlace and type(s) ~= 'string' then s = perl.str(s) end
    flags = flags or ''
    local byFlags = TR_CACHE[flags]
    if not byFlags then byFlags = {} TR_CACHE[flags] = byFlags end
    local bySearch = byFlags[search]
    if not bySearch then bySearch = {} byFlags[search] = bySearch end
    local tt = bySearch[repl]
    if not tt then tt = trCompile(search, repl, flags) bySearch[repl] = tt end
    if not inPlace and not tt.squeeze then
        if not tt.class then return s, 0 end
        return sgsub(s, tt.class, tt.gmap)
    end
    local map, squeeze = tt.map, tt.squeeze
    local count = 0
    local lastTo -- last character appended through a translation (for /s)
    if inPlace then
        local n = s:len()
        local w = 1 -- where the next result byte goes (never past the read position)
        for i = 1, n, TR_CHUNK do
            local vals = { s:get(i, mmin(i + TR_CHUNK - 1, n)) }
            local k = 0
            local changed = false
            for r = 1, #vals do
                local b = vals[r]
                local m = map[b]
                if m == nil then
                    k = k + 1
                    vals[k] = b
                    lastTo = nil
                else
                    count = count + 1
                    changed = true
                    if m then
                        if not (squeeze and lastTo == m) then
                            k = k + 1
                            vals[k] = m
                        end
                        lastTo = m
                    end
                end
            end
            if k > 0 and (changed or w ~= i) then s:set(w, tunpack(vals, 1, k)) end
            w = w + k
        end
        if w - 1 ~= n then s:setlen(w - 1) end
        return s, count
    end
    local out = {}
    for k = 1, #s do
        local b = sbyte(s, k)
        local m = map[b]
        if m == nil then
            out[#out + 1] = schar(b)
            lastTo = nil
        else
            count = count + 1
            if m then
                if not (squeeze and lastTo == m) then out[#out + 1] = schar(m) end
                lastTo = m
            end
        end
    end
    return tconcat(out), count
end

-- Compile a string of Perl code that edits $_ with tr///, y/// and s///
-- statements separated by ';' (the form the Filter option and the
-- advanced-formatting expressions of the exiftool documentation use, e.g.
-- 'tr/ /_/;tr/0-9/#/' or 's/\s+$//'). Returns a function that takes the
-- value of $_ and returns the new one -- or nil when the code uses anything
-- beyond this subset (the caller then treats it as an eval that failed to
-- compile, which leaves $_ untouched).
local COMPILED_CODE = {}
function perl.compileEdit(code)
    local cached = COMPILED_CODE[code]
    if cached ~= nil then return cached or nil end
    local ops = {}
    local i, n = 1, #code
    -- read one delimited part starting after the opening delimiter at i
    -- (with a bracketing delimiter -- `tr(a)(b)`, perlop "Quote and
    --  Quote-like Operators" -- `open` is the opening bracket: nested pairs
    --  of it stay part of the text, and the part ends at the matching close)
    local function part(delim, open)
        local buf = {}
        local depth = 0
        while i <= n do
            local c = ssub(code, i, i)
            if c == '\\' and i < n then
                local e = ssub(code, i + 1, i + 1)
                -- an escaped delimiter is the plain character
                buf[#buf + 1] = (e == delim or e == open) and e or (c .. e)
                i = i + 2
            elseif open and c == open then
                depth = depth + 1
                buf[#buf + 1] = c
                i = i + 1
            elseif c == delim and depth > 0 then
                depth = depth - 1
                buf[#buf + 1] = c
                i = i + 1
            elseif c == delim then
                i = i + 1
                return tconcat(buf)
            else
                buf[#buf + 1] = c
                i = i + 1
            end
        end
        return nil
    end
    local CLOSE = { ['('] = ')', ['['] = ']', ['{'] = '}', ['<'] = '>' }
    local ok = true
    while true do
        i = (smatch(code, '^[ \t\n\r\f\v;]*()', i))
        if i > n then break end
        local op = smatch(code, '^(tr)[^A-Za-z0-9_ \t\n\r\f\v]', i) or smatch(code, '^([ys])[^A-Za-z0-9_ \t\n\r\f\v]', i)
        if not op then ok = false break end
        i = i + #op
        local delim = ssub(code, i, i)
        i = i + 1
        local a, b
        if CLOSE[delim] then
            -- bracketed form: the second part has its own brackets, which
            -- may follow after whitespace (`tr(a) (b)`, `s{a}{b}`)
            a = part(CLOSE[delim], delim)
            if a then
                i = (smatch(code, '^[ \t\n\r\f\v]*()', i))
                local delim2 = ssub(code, i, i)
                if CLOSE[delim2] then
                    i = i + 1
                    b = part(CLOSE[delim2], delim2)
                end
            end
        else
            a = part(delim)
            b = a and part(delim)
        end
        if not b then ok = false break end
        local fl = smatch(code, '^[A-Za-z]*', i)
        i = i + #fl
        if op == 's' then
            if fl:find('[^gimsx]') then ok = false break end -- (no /e, /r, ...)
            -- (Perl's /imsx are lpcre's compile flag letters as well; the
            --  code comes from data, so the regex is compiled once, here,
            --  outside the pattern cache)
            local mods = fl:gsub('g', '')
            local okc, re = pcall(lpcreNew, a, mods .. 'n')
            if not okc then ok = false break end
            local global = fl:find('g', 1, true) and 'g' or nil
            ops[#ops + 1] = function(v) return perl.substDyn(v, re, b, global) end
        else
            if fl:find('[^cds]') then ok = false break end
            ops[#ops + 1] = function(v) return (perl.tr(v, a, b, fl)) end
        end
    end
    local fn
    if ok then
        fn = function(v)
            for k = 1, #ops do v = ops[k](v) end
            return v
        end
    end
    COMPILED_CODE[code] = fn or false
    return fn
end

-- The internals the later parts of the facade bind (perl.grep).
local regex = {
    dynamic = dynamic,
    doIsMatch = doIsMatch,
    matchesLua = matchesLua,
    isMatchLua = isMatchLua,
    substLua = substLua,
    lpcreTest = lpcreTest,
}

return regex
