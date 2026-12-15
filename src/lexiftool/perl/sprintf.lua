--------------------------------------------------------------------------------
-- File:         lexiftool/perl/sprintf.lua
--
-- Description:  Perl facade (lexiftool/perl.lua), sprintf part: sprintf.
--------------------------------------------------------------------------------

-- Frequently used library functions as local aliases (see lexiftool/perl.lua).
local sbyte = string.byte
local schar = string.char
local srep = string.rep
local smatch = string.match
local sfind = string.find
local sformat = string.format
local ssub = string.sub
local tconcat = table.concat
local mmin = math.min
local mtype = math.type

local core = require('lexiftool.perl.core')
local numeric = require('lexiftool.perl.numeric')
local perl = core.perl
local fixDec = core.fixDec
local perlStr, INF = numeric.perlStr, numeric.INF
local toIV, udec, nv = numeric.toIV, numeric.udec, numeric.nv
-- (core's DECPT, kept current by the hook at the end of this file)
local DECPT = core.decimalPoint()

-- Perl numification of a scalar for sprintf's numeric conversions: undef is
-- 0, a string reads as perl.num reads it and warns like Perl's sprintf
-- ("Argument "x" isn't numeric in sprintf").
local function numify(v)
    local t = type(v)
    if t == 'number' then return v end
    return perl.num(v, 'sprintf')
end

-- Binary digits of a 64-bit pattern read as unsigned (%b/%B).
local function bdigits(iv)
    if iv == 0 then return '0' end
    local d = {}
    while iv ~= 0 do
        d[#d + 1] = (iv & 1 == 1) and '1' or '0'
        iv = iv >> 1
    end
    return string.reverse(tconcat(d))
end

-- Pad a formatted field to the given width: left-justified with spaces
-- ('-'), zero-filled after `keep` leading characters (a sign or radix
-- prefix, '0'), or right-justified with spaces.
local function padField(s, width, left, zero, keep)
    local n = width - #s
    if n <= 0 then return s end
    if left then return s .. srep(' ', n) end
    if zero then
        keep = keep or 0
        return ssub(s, 1, keep) .. srep('0', n) .. ssub(s, keep + 1)
    end
    return srep(' ', n) .. s
end

-- Perl's spelling of an infinite/NaN value in any numeric conversion: 'Inf',
-- '-Inf', 'NaN' (never C's 'inf'/'-nan'); '+' or ' ' turn +Inf into '+Inf'
-- (NaN never gets a sign), precision is ignored and the '0' flag pads in
-- front of the sign. perl: printf '%06d|%+g|% f|%.2f', -Inf, Inf, Inf, Inf
-- gives 00-Inf|+Inf|+Inf|Inf.
local function infNan(n, d)
    local s
    if n ~= n then
        s = 'NaN'
    elseif n > 0 then
        s = (d.plus or d.space) and '+Inf' or 'Inf'
    else
        s = '-Inf'
    end
    return padField(s, d.width, d.left, d.zero, 0)
end

-- One integer conversion (d i u o x X b B) of a 64-bit pattern, C-style:
-- precision is the minimum digit count (and suppresses the '0' flag), '#'
-- adds the radix prefix, '+'/' ' only apply to the signed conversions.
local function fmtInt(d, iv, plus, space, width, prec)
    local conv = d.conv
    if d.size == 'h' then
        iv = iv & 0xFFFF
        if (conv == 'd' or conv == 'i') and iv >= 0x8000 then iv = iv - 0x10000 end
    elseif d.size == 'hh' then
        iv = iv & 0xFF
        if (conv == 'd' or conv == 'i') and iv >= 0x80 then iv = iv - 0x100 end
    end
    local prefix, digits = ''
    if conv == 'd' or conv == 'i' then
        if iv < 0 then
            prefix = '-'
            digits = ssub(sformat('%d', iv), 2)
        else
            prefix = plus and '+' or space and ' ' or ''
            digits = sformat('%d', iv)
        end
    elseif conv == 'u' then
        digits = udec(iv)
    elseif conv == 'x' or conv == 'X' then
        digits = sformat(conv == 'x' and '%x' or '%X', iv)
        if d.alt and iv ~= 0 then prefix = conv == 'x' and '0x' or '0X' end
    elseif conv == 'o' then
        digits = sformat('%o', iv)
    else -- b, B
        digits = bdigits(iv)
        if d.alt and iv ~= 0 then prefix = conv == 'b' and '0b' or '0B' end
    end
    if prec then
        if prec == 0 and iv == 0 then
            digits = ''
        elseif #digits < prec then
            digits = srep('0', prec - #digits) .. digits
        end
    end
    if conv == 'o' and d.alt and ssub(digits, 1, 1) ~= '0' then
        digits = '0' .. digits
    end
    return padField(prefix .. digits, width, d.left, d.zero and not prec, #prefix)
end

-- Parse a Perl sprintf format into a plan (cached per format string). The
-- grammar follows perldoc -f sprintf:
--   %[N$][flags][vector][width][.precision][size]conversion
-- with flags from "-+ #0", vector "v", "*v" or "*N$v", width/precision as
-- digits, "*" or "*N$", size one of hh h ll l q L V z t j. A directive that
-- does not parse is copied to the output verbatim, as Perl does ("%y" stays
-- "%y"). `plan.kinds`, when present, says the format is also a valid Lua
-- format with identical semantics as long as every argument has the listed
-- kind (see perl.sprintf).
local SPRINTF_CACHE = {}
local FAST_KIND = {
    d = 'int', i = 'int', x = 'int', X = 'int', o = 'int',
    c = 'chr',
    e = 'flt', E = 'flt', f = 'flt', g = 'flt', G = 'flt', a = 'flt', A = 'flt',
    s = 'str',
}
local SYNONYM = { D = 'd', U = 'u', O = 'o', F = 'F' }
local INT_CONV = { d = true, i = true, u = true, o = true, x = true, X = true, b = true, B = true }
local FLT_CONV = { e = true, E = true, f = true, F = true, g = true, G = true, a = true, A = true }
local SIZES = { hh = true, h = true, ll = true, l = true, q = true, L = true,
                V = true, z = true, t = true, j = true }

-- Parse "N$" at position p: the index and the position after it, or nil.
local function argIndex(fmt, p)
    local n, q = smatch(fmt, '^([1-9]%d*)%$()', p)
    if n then return tonumber(n), q end
end

-- Parse a width/precision field at p: digits, '*' or '*N$'. Returns the
-- value (number, '*' or {index}) and the position after it.
local function starOrNum(fmt, p)
    if ssub(fmt, p, p) == '*' then
        local idx, q = argIndex(fmt, p + 1)
        if idx then return { idx }, q end
        return '*', p + 1
    end
    local n, q = smatch(fmt, '^(%d+)()', p)
    if n then return tonumber(n), q end
    return nil, p
end

-- The general (slow) path, defined below.
local sprintfSlow

-- Argument checks of the fast path, by kind: the argument values for which
-- Lua's string.format prints exactly what Perl's sprintf does.
local FAST_CHECK = {
    int = 'mtype(%s) == "integer"',
    any = '(type(%s) == "string" or mtype(%s) == "integer")',
    str = '(mtype(%s) == "integer" or type(%s) == "string" and not sfind(%s, "\\0", 1, true))',
    flt = '(type(%s) == "number" and %s == %s and %s ~= INF and %s ~= -INF)',
    chr = '(mtype(%s) == "integer" and %s >= 0 and %s <= 255)',
    -- (a '*' precision: what Lua's format takes as digits, 0..99; Perl
    --  drops a negative one and the slow path caps it at 99 -- both left
    --  to the slow path)
    prec = '(mtype(%s) == "integer" and %s >= 0 and %s <= 99)',
}

-- Build the function perl.sprintf calls for one parsed format. Without
-- `kinds` (the format is not a Lua format with Perl semantics) it always
-- takes the slow path; otherwise it is generated code that checks each
-- argument against its kind and hands the call to string.format when all
-- pass -- inline checks instead of a loop over select(), which made the fast
-- path cost twice a raw string.format. A fast format consumes exactly one
-- argument per directive, so surplus arguments (which Perl ignores) are
-- dropped here. While the decimal point is not '.' (see DECPT) a format with
-- a float conversion formats directive by directive instead, each float
-- through fixDec (the format's literal text and %s arguments may contain
-- the same character, so the whole result cannot be repaired);
-- perl.localeRefresh drops the cached runners when DECPT changes, so with
-- '.' the fast path stays the single string.format call.
-- A float directive with a '*' precision (`%.*f`, ConvertUnixTime's; marked
-- d.star by parseSprintf, its precision argument of kind 'prec') has no Lua
-- counterpart: such a format, too, formats directive by directive, that
-- directive with its precision argument spliced into the spec (an integer
-- 0..99, so the spec is what parseSprintf checked with 99).
local RUNNER_CHUNKS = {}   -- generated code -> its compiled chunk
local function makeRunner(plan, kinds)
    local nk = kinds and #kinds
    if not kinds or nk > 100 then
        return function(_, ...) return sprintfSlow(plan, ...) end
    end
    if nk == 0 then
        return function(fmt) return sformat(fmt) end
    end
    local params, conds = {}, {}
    local hasFlt, hasStar = false, false
    for k = 1, nk do
        local a = 'a' .. k
        params[k] = a
        conds[k] = (FAST_CHECK[kinds[k]]:gsub('%%s', a))
        if kinds[k] == 'flt' then hasFlt = true end
        if kinds[k] == 'prec' then hasStar = true end
    end
    local list = tconcat(params, ', ')
    local result = 'sformat(fmt, ' .. list .. ')'
    if hasFlt and DECPT ~= '.' or hasStar then
        local items = plan.items
        if #items > 120 then
            return function(_, ...) return sprintfSlow(plan, ...) end
        end
        local parts, k = {}, 0
        for i = 1, #items do
            local d = items[i]
            if type(d) == 'string' then
                parts[#parts + 1] = sformat('%q', d)
            elseif d.conv == '%' then
                parts[#parts + 1] = "'%'"
            else
                local spec = sformat('%q', d.spec)
                if d.star then
                    local star = sfind(d.spec, '*', 1, true)
                    k = k + 1
                    spec = sformat('%q', ssub(d.spec, 1, star - 1)) .. ' .. a' .. k .. ' .. ' ..
                           sformat('%q', ssub(d.spec, star + 1))
                end
                k = k + 1
                local one = 'sformat(' .. spec .. ', a' .. k .. ')'
                parts[#parts + 1] = kinds[k] == 'flt' and DECPT ~= '.' and 'fixDec(' .. one .. ')' or one
            end
        end
        result = tconcat(parts, ' .. ')
    end
    local code = 'local sformat, slow, plan, mtype, type, sfind, INF, fixDec = ...\n' ..
        'return function(fmt, ...)\n' ..
        '    local ' .. list .. ' = ...\n' ..
        '    if ' .. tconcat(conds, ' and ') .. ' then\n' ..
        '        return ' .. result .. '\n' ..
        '    end\n' ..
        -- (the slow path gets the arguments as given: a missing one warns)
        '    return slow(plan, ...)\n' ..
        'end\n'
    -- (the code depends on the argument kinds only, not on the format
    --  itself -- formats of the same kinds share one compiled chunk, which
    --  makes each its own runner over its plan)
    local chunk = RUNNER_CHUNKS[code]
    if not chunk then
        chunk = load(code, "=perl.sprintf", "t")
        RUNNER_CHUNKS[code] = chunk
    end
    return chunk(sformat, sprintfSlow, plan, mtype, type, sfind, INF, fixDec)
end

local function parseSprintf(fmt)
    local items, kinds, fast = {}, {}, true
    local pos, len = 1, #fmt
    while pos <= len do
        local pct = sfind(fmt, '%', pos, true)
        if not pct then
            items[#items + 1] = ssub(fmt, pos)
            break
        end
        if pct > pos then items[#items + 1] = ssub(fmt, pos, pct - 1) end
        local d = {}
        local p = pct + 1
        local idx, q = argIndex(fmt, p)
        if idx then d.index, p = idx, q end
        local flags = smatch(fmt, '^[-+ #0]*', p)
        p = p + #flags
        d.left = sfind(flags, '-', 1, true) ~= nil
        d.plus = sfind(flags, '+', 1, true) ~= nil
        d.space = sfind(flags, ' ', 1, true) ~= nil
        d.alt = sfind(flags, '#', 1, true) ~= nil
        d.zero = sfind(flags, '0', 1, true) ~= nil
        -- vector flag
        if ssub(fmt, p, p) == 'v' then
            d.vector, p = true, p + 1
        elseif ssub(fmt, p, p) == '*' then
            local vidx, vq = argIndex(fmt, p + 1)
            vq = vq or p + 1
            if ssub(fmt, vq, vq) == 'v' then
                d.vector, d.vjoin, p = true, vidx and { vidx } or '*', vq + 1
            end
        end
        d.width, p = starOrNum(fmt, p)
        if ssub(fmt, p, p) == '.' then
            d.prec, p = starOrNum(fmt, p + 1)
            d.prec = d.prec or 0
        end
        local size = ssub(fmt, p, p + 1)
        if not SIZES[size] then size = ssub(fmt, p, p) end
        if SIZES[size] then
            d.size, p = size, p + #size
        end
        local conv = ssub(fmt, p, p)
        conv = SYNONYM[conv] or conv
        local valid = conv == 's' or conv == 'c' or conv == '%' or
                      INT_CONV[conv] or FLT_CONV[conv]
        if d.vector and not INT_CONV[conv] then valid = false end
        if not valid or conv == '' then
            -- not a directive: copied verbatim up to and including the
            -- character that broke it
            items[#items + 1] = ssub(fmt, pct, p)
            fast = false
        else
            d.conv = conv
            items[#items + 1] = d
            -- is this directive a Lua directive with Perl's semantics?
            local spec = ssub(fmt, pct, p)
            d.spec = spec
            local kind = FAST_KIND[conv]
            -- (a float with a plain '*' precision: see makeRunner)
            local star = kind == 'flt' and d.prec == '*'
            local check = star and ssub(spec, 1, -3) .. '99' .. ssub(spec, -1) or spec
            if conv == '%' and spec == '%%' then
                kind = 'pct'
            elseif not kind or d.index or d.vector or d.size or
                   type(d.width) ~= 'number' and d.width ~= nil or
                   type(d.prec) ~= 'number' and d.prec ~= nil and not star or
                   not pcall(sformat, check, kind == 'str' and 's' or kind == 'flt' and 1.5 or 1) then
                kind = nil
            end
            if not kind then
                fast = false
            elseif kind ~= 'pct' then
                if kind == 'str' and spec == '%s' then kind = 'any' end
                if star then
                    d.star = true
                    kinds[#kinds + 1] = 'prec'
                end
                kinds[#kinds + 1] = kind
            end
        end
        pos = p + 1
    end
    local run = makeRunner({ items = items }, fast and kinds or nil)
    SPRINTF_CACHE[fmt] = run
    return run
end

-- The general (slow) path: walk the plan with Perl's argument rules.
sprintfSlow = function(plan, ...)
    local args = { ... }
    local nargs = select('#', ...)
    local nextArg = 1
    -- (an argument beyond the list is undef, with Perl's warning for each)
    local function arg(k)
        if k > nargs then perl.warn('Missing argument in sprintf') end
        return args[k]
    end
    local function take(spec)
        if type(spec) == 'table' then return arg(spec[1]) end
        local v = arg(nextArg)
        nextArg = nextArg + 1
        return v
    end
    local out = {}
    local items = plan.items
    for i = 1, #items do
        local d = items[i]
        if type(d) == 'string' then
            out[#out + 1] = d
        else
            local vjoin = d.vjoin and perlStr(take(d.vjoin)) or '.'
            local width, prec = d.width, d.prec
            local left = d.left
            if width and type(width) ~= 'number' then
                width = toIV(numify(take(width)))
                if width < 0 then width, left = -width, true end
            end
            if prec and type(prec) ~= 'number' then
                prec = toIV(numify(take(prec)))
                if prec < 0 then prec = nil end
            end
            width = width or 0
            local dd = d
            if left ~= d.left then
                dd = setmetatable({ left = left }, { __index = d })
            end
            local conv = d.conv
            local s
            if conv == '%' then
                s = padField('%', width, left, d.zero, 0)
            else
                local v
                if d.index then v = arg(d.index) else v = take() end
                if conv == 's' then
                    s = perlStr(v)
                    if prec and #s > prec then s = ssub(s, 1, prec) end
                    s = padField(s, width, left, d.zero, 0)
                elseif conv == 'c' then
                    local n = numify(v)
                    if n ~= n or n == INF or n == -INF then
                        error("Cannot printf " .. perlStr(n) .. " with 'c'", 3)
                    end
                    local iv = toIV(n)
                    if iv < 0 then
                        error('Use of code point ' .. sformat('0x%X', iv) .. ' is not allowed', 3)
                    end
                    s = iv < 256 and schar(iv) or utf8.char(iv)
                    s = padField(s, width, left, d.zero, 0)
                elseif d.vector then
                    -- %vd: the ordinals of the string's bytes, each one
                    -- formatted with this directive, joined by '.' (or the
                    -- '*v' argument); '+'/' ' only apply to the first
                    local str = perlStr(v)
                    local parts = {}
                    for k = 1, #str do
                        parts[k] = fmtInt(dd, sbyte(str, k), k == 1 and d.plus,
                                          k == 1 and d.space, width, prec)
                    end
                    s = tconcat(parts, vjoin)
                else
                    local n = numify(v)
                    if n ~= n or n == INF or n == -INF then
                        s = infNan(n, { plus = d.plus, space = d.space, width = width,
                                        left = left, zero = d.zero })
                    elseif INT_CONV[conv] then
                        s = fmtInt(dd, toIV(n), d.plus, d.space, width, prec)
                    else
                        -- float conversions: C semantics, which Lua's format
                        -- has; only the field width is applied here (Lua
                        -- caps it at 99), precision is capped at Lua's 99
                        local spec = '%' .. (d.plus and '+' or '') .. (d.space and ' ' or '') ..
                                     (d.alt and '#' or '') ..
                                     (prec and '.' .. mmin(prec, 99) or '') ..
                                     (conv == 'F' and 'f' or conv)
                        s = sformat(spec, nv(n))
                        if DECPT ~= '.' then s = fixDec(s) end
                        local keep = 0
                        local c1 = ssub(s, 1, 1)
                        if c1 == '-' or c1 == '+' or c1 == ' ' then keep = 1 end
                        if conv == 'a' or conv == 'A' then keep = keep + 2 end
                        s = padField(s, width, left, d.zero, keep)
                    end
                end
            end
            out[#out + 1] = s
        end
    end
    return tconcat(out)
end

-- Perl sprintf(). Formats like Perl, not like Lua's string.format: numeric
-- conversions numify their argument ("12abc" is 12, undef is 0) and %d/%x/...
-- truncate a non-integral number instead of raising; %s stringifies like
-- Perl ("1", not "1.0"; undef is ''); Inf/NaN print as 'Inf'/'-Inf'/'NaN';
-- %u, %b/%B, the vector flag (%vd), explicit indexes (%2$s), '*' widths and
-- precisions, size modifiers (%hd) and the '0' flag on %s work; a missing
-- argument counts as undef and warns "Missing argument in sprintf"; an
-- invalid directive is copied verbatim.
-- Fast path: when the format is also a valid Lua format with the same
-- meaning and each argument already has a kind Lua formats exactly like Perl
-- (an integer for %d, a finite number for %f, a string or integer for %s,
-- ...), this is a single string.format call (a float directive with a '*'
-- precision, given as an integer 0..99, is formatted on its own; see
-- makeRunner).
-- Known differences: %c of a code point above 255 gives its UTF-8 bytes and
-- %vd works on bytes (lexiftool strings are byte strings); %n and %p are not
-- supported (copied verbatim); a float precision above 99 is capped at 99.
function perl.sprintf(fmt, ...)
    return (SPRINTF_CACHE[fmt] or parseSprintf(fmt))(fmt, ...)
end

-- perl.localeRefresh (lexiftool/perl/core.lua): the new decimal point; when
-- it changed, the cached runners are rebuilt on their next use
core.onLocaleRefresh(function(d)
    if d ~= DECPT then
        DECPT = d
        for k in pairs(SPRINTF_CACHE) do SPRINTF_CACHE[k] = nil end
    end
end)
