--------------------------------------------------------------------------------
-- File:         lexiftool/perl/list.lua
--
-- Description:  Perl facade (lexiftool/perl.lua), list part: ref, the list
--               operators (shift, unshift, pop, push, map, grep), ++ on strings
--               and the output handles (autoflush, print, tell, printf,
--               sysread, select).
--------------------------------------------------------------------------------

-- Frequently used library functions as local aliases (see lexiftool/perl.lua).
local sbyte = string.byte
local schar = string.char
local smatch = string.match
local ssub = string.sub
local tconcat = table.concat
local tremove = table.remove

local core = require('lexiftool.perl.core')
local regex = require('lexiftool.perl.regex')
local numeric = require('lexiftool.perl.numeric')
local perl = core.perl
local ARef, PerlHash = core.ARef, core.PerlHash
local dynamic, doIsMatch = regex.dynamic, regex.doIsMatch
local UV, perlStr, REDIRECT = numeric.UV, numeric.perlStr, numeric.REDIRECT
local sys = require('lexiftool.sys')

-- Perl ref() - the kind of reference a value is, by the shapes the port
-- gives Perl's references: '' for a plain value (and for a UV object, which
-- stands for a number), 'SCALAR' for `{ ref = 'SCALAR', value = ... }`,
-- 'GLOB' for a file handle, 'CODE' for a function, 'HASH' for a table with
-- keys but no first element (or with the `_ordered_keys_` list OrderedKeys
-- reads), and 'ARRAY' for any other table -- an empty table included, since
-- the port's empty list and empty hash look the same; perl.eval's own
-- references say what they are (ARef: 'ARRAY', PerlHash: 'HASH'), and so
-- does a table whose `ref` field is 'HASH' (the hash of tag keys a
-- Composite tag stores, a table with integer keys).
-- (a plain value is decided by its type alone: GetValue asks for every
--  value it converts)
function perl.ref(v)
    local t = type(v)
    if t ~= 'table' then
        if t == 'function' then return 'CODE' end
        if t == 'userdata' and io.type(v) then return 'GLOB' end
        return ''
    end
    local mt = getmetatable(v)
    if mt == UV then return '' end
    if mt == ARef then return 'ARRAY' end
    if mt == PerlHash then return 'HASH' end
    local r = v.ref
    if r == 'SCALAR' or r == 'HASH' then return r end
    if v._ordered_keys_ then return 'HASH' end
    if v[1] == nil and next(v) ~= nil then return 'HASH' end
    return 'ARRAY'
end
-- (util.ref: everything but a table in C, see "Fast paths in C" in
--  perl/core.lua)
local refLua = perl.ref
perl.ref = core.util.ref(refLua)

-- Perl shift ARRAY - removes and returns the first element (undef for an
-- empty array).
function perl.shift(list)
    return tremove(list, 1)
end

-- Perl unshift ARRAY, LIST - prepends the list (in its order); returns the
-- new number of elements.  (An undef element cannot be stored in a Lua
-- array, so a nil argument is skipped.)
function perl.unshift(list, ...)
    local n = select('#', ...)
    for i = n, 1, -1 do
        local v = select(i, ...)
        if v ~= nil then table.insert(list, 1, v) end
    end
    return #list
end

-- Perl push ARRAY, LIST - appends the list; returns the new number of
-- elements.  (A nil argument is skipped, as in perl.unshift.)
-- Perl pop ARRAY - removes and returns the last element (undef for an
-- empty array).
function perl.pop(list)
    return tremove(list)
end

function perl.push(list, ...)
    local n = select('#', ...)
    if n == 1 then  -- (the common case, without the loop)
        local v = ...
        local len = #list
        if v ~= nil then len = len + 1 list[len] = v end
        return len
    end
    for i = 1, n do
        local v = select(i, ...)
        if v ~= nil then list[#list + 1] = v end
    end
    return #list
end

-- Perl `map { BLOCK } LIST` - a new list of what fn returns for each element
-- of the list (a Lua array; fn gets the element as Perl's $_).  fn may return
-- several values, as a map block may; an undef (nil) one is skipped, as in
-- perl.push.
local function mapCollect(out, n, ...)
    for k = 1, select('#', ...) do
        local v = select(k, ...)
        if v ~= nil then n = n + 1; out[n] = v end
    end
    return n
end
function perl.map(fn, list)
    local out, n = {}, 0
    for i = 1, #list do n = mapCollect(out, n, fn(list[i])) end
    return out
end

-- Perl `grep /pat/, LIST` - the elements of the list (a Lua array) that
-- match the literal pattern pat (cached like perl.matches).
function perl.grep(pat, list)
    local out = {}
    for i = 1, #list do
        if doIsMatch(pat, perlStr(list[i])) then out[#out + 1] = list[i] end
    end
    return out
end
-- (util.grep: a string pattern and a table in C, see "Fast paths in C" in
--  perl/core.lua -- ExifTool:Init greps the keys of the object per file)
local grepLua = perl.grep
perl.grep = core.util.grep(grepLua, regex.lpcreTest, perlStr)

-- Same as perl.grep, but for pat built at runtime (Perl `grep /$var/`):
-- compiled once per call, outside the pattern cache.
function perl.grepDyn(pat, list)
    pat = dynamic(pat)
    local out = {}
    for i = 1, #list do
        if doIsMatch(pat, perlStr(list[i])) then out[#out + 1] = list[i] end
    end
    return out
end

-- Perl's magic string increment (`++$s` on a string that is not a number):
-- 'a' -> 'b', 'az' -> 'ba', 'zz' -> 'aaa', 'Az9' -> 'Ba0' -- a string of
-- letters followed by digits counts up in place, carrying leftwards; any
-- other value is numified and incremented by 1.
function perl.increment(s)
    if type(s) ~= 'string' or s == '' or not smatch(s, '^[a-zA-Z]*[0-9]*$') then
        return perl.num(s) + 1
    end
    local chars = {}
    for i = 1, #s do chars[i] = ssub(s, i, i) end
    local i = #chars
    while i >= 1 do
        local c = chars[i]
        if c == 'z' then chars[i] = 'a'
        elseif c == 'Z' then chars[i] = 'A'
        elseif c == '9' then chars[i] = '0'
        else
            chars[i] = schar(sbyte(c) + 1)
            return tconcat(chars)
        end
        i = i - 1
    end
    -- carried past the first character: prepend one of its kind
    local first = ssub(s, 1, 1)
    local lead = smatch(first, '%d') and '1' or (smatch(first, '[A-Z]') and 'A' or 'a')
    return lead .. tconcat(chars)
end

-- Perl's $| (OUTPUT_AUTOFLUSH), per file handle: Perl sets it for the
-- currently selected handle (`$| = 1`), IO::Handle per handle
-- (`STDOUT->autoflush(1)`).  Setting it to a true value flushes the handle
-- at once, as Perl does, and makes perl.print flush after every print.
-- Standard Lua has no hook into a handle's buffering beyond setvbuf, which
-- cannot be undone portably (a terminal's line buffering is not knowable),
-- so the flag lives here and perl.print honours it.
-- Inputs: 0) file handle, 1) new value (omitted: only read the setting)
-- Returns: the previous setting (0 or 1), so `my $save = $|` ports as
--          `local save = autoflush(io.stdout)`
local AUTOFLUSH = setmetatable({}, { __mode = 'k' })
function perl.autoflush(fh, val)
    local old = AUTOFLUSH[fh] or 0
    if val ~= nil then
        if perl.truthy(val) then
            AUTOFLUSH[fh] = 1
            perl.flush(fh)
        else
            AUTOFLUSH[fh] = nil
        end
    end
    return old
end

-- IO::Handle's FILEHANDLE->flush.  A handle that perl.redirect has switched
-- to a buffer is not flushed: what the script prints there never reached the
-- handle, and the bytes in the C buffer of the handle belong to the
-- embedding host (its own stdout), which a session must leave as they are.
-- Returns: 1, or '' if the flush fails
function perl.flush(fh)
    if REDIRECT[fh] ~= nil then return 1 end
    return fh:flush() and 1 or ''
end

-- Perl print FILEHANDLE LIST - writes the list, each element stringified
-- like Perl (perl.str: a float 2 prints "2", undef ''), and flushes
-- afterwards if autoflush is set for the handle.  Returns 1 on success and
-- '' on a write error, like Perl's print.
-- (the bytes are counted per handle for perl.tell; a handle switched to a
--  buffer by perl.redirect gets them there instead)
-- (one argument, the usual case, takes a path without the select loop:
--  same writes, count, flush and result)
local PRINTED = setmetatable({}, { __mode = 'k' })
function perl.print(fh, ...)
    local n = select('#', ...)
    if n == 1 then
        local v = ...
        if type(v) ~= 'string' then v = perlStr(v) end
        local buf = REDIRECT[fh]    -- (perl.redirect)
        local ok = true
        if buf then
            buf[#buf + 1] = v
        elseif not fh:write(v) then
            ok = false
        end
        PRINTED[fh] = (PRINTED[fh] or 0) + #v
        if AUTOFLUSH[fh] and not buf then fh:flush() end
        return ok and 1 or ''
    end
    local ok = true
    local len = 0
    local buf = REDIRECT[fh]    -- (perl.redirect)
    for i = 1, n do
        local v = select(i, ...)
        if type(v) ~= 'string' then v = perlStr(v) end
        if buf then
            buf[#buf + 1] = v
        elseif not fh:write(v) then
            ok = false
        end
        len = len + #v
    end
    PRINTED[fh] = (PRINTED[fh] or 0) + len
    if AUTOFLUSH[fh] and not buf then fh:flush() end
    return ok and 1 or ''
end

-- Perl tell FILEHANDLE.  PerlIO keeps the position itself: where the handle
-- started plus every byte that went through it.  On a plain file that is
-- the OS file position, which file:seek('cur') (C ftell) answers; a pipe or
-- a character device has none -- lseek fails, or answers 0 for ever like
-- /dev/null -- but Perl still counts (perl -e 'print "x" x 100;
-- print STDERR tell STDOUT' >/dev/null prints 100, through a pipe as well),
-- so there it is the count of the bytes perl.print wrote to the handle (as
-- for a handle perl.redirect has switched to a buffer).
-- Returns -1 on error, like Perl.
function perl.tell(fh)
    if REDIRECT[fh] == nil and sys.isreg(fh) then return fh:seek('cur') or -1 end
    return PRINTED[fh] or 0
end

-- Perl printf FILEHANDLE FORMAT, LIST - perl.print of perl.sprintf.
function perl.printf(fh, fmt, ...)
    return perl.print(fh, perl.sprintf(fmt, ...))
end

-- Perl sysread FILEHANDLE, SCALAR, LENGTH, OFFSET - reads what the handle has
-- available and appends it to the buffer at offset (the end of the buffer
-- here).  Lua's io library has no unbuffered read: a read of LENGTH bytes
-- blocks on a pipe until all of them have arrived.  A line read returns as
-- soon as one complete line (or the data before EOF) is there, which is what
-- the one caller (the -stay_open ARGFILE reader) needs -- it only acts on
-- complete lines.  At end of file the EOF indicator of the stream is cleared
-- again (fseek), so that a later call sees data appended to a growing file,
-- as Perl's sysread does.
-- Returns: 0) the new buffer, 1) number of bytes read (0 at end of file),
--          or undef on a read error
function perl.sysread(fh, buff, len, offset) -- luacheck: ignore 212
    local ok, data, err = pcall(fh.read, fh, 'L')
    if not ok or err then return buff, nil end
    if data == nil then
        fh:seek('cur', 0)   -- (clear the EOF indicator; fails harmlessly on a pipe)
        return buff, 0
    end
    if offset then buff = ssub(buff, 1, offset) end
    return buff .. data, #data
end

-- Perl `select(undef, undef, undef, $time)` - sleep for the given number of
-- seconds (fractions allowed).  Standard Lua has no sleep; lexiftool.sys's
-- sleep_ms (nanosleep, or Sleep on Windows) does it, to the millisecond.
function perl.select(_r, _w, _e, time)
    time = tonumber(time)
    if time and time > 0 then
        sys.sleep_ms(math.floor(time * 1000 + 0.5))
    end
    return 0
end

-- (the Lua versions of the fast paths in C, for the tests)
return {
    refLua = refLua,
    grepLua = grepLua,
}
