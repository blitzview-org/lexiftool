--------------------------------------------------------------------------------
-- File:         lexiftool/perl/numeric.lua
--
-- Description:  Perl facade (lexiftool/perl.lua), numeric part: chr, the UV
--               objects, numification with Perl's warnings, the string
--               metatable's arithmetic, stringification (perl.str), lc/uc,
--               chomp, output redirection, %SIG, warn/die, pcall/xpcall,
--               int/abs, log/sqrt/exp/sin/cos/atan2, hex/oct. Returns its
--               internals for the later parts.
--------------------------------------------------------------------------------

-- Frequently used library functions as local aliases (see lexiftool/perl.lua).
local sbyte = string.byte
local schar = string.char
local smatch = string.match
local sfind = string.find
local sformat = string.format
local ssub = string.sub
local sgsub = string.gsub
local mfloor = math.floor
local mtype = math.type
local mtointeger = math.tointeger

local core = require('lexiftool.perl.core')
local perl = core.perl
local isCarray, fixDec = core.isCarray, core.fixDec
local asciiLower, asciiUpper = core.asciiLower, core.asciiUpper
local ARef, PerlHash, ElemRef = core.ARef, core.PerlHash, core.ElemRef
local sys = require('lexiftool.sys')
-- (core's DECPT, kept current through perl.localeRefresh)
local DECPT = core.decimalPoint()
core.onLocaleRefresh(function(d) DECPT = d end)

-- Perl chr() - single byte from a code.  Perl numifies the argument (a
-- string of digits, a float is truncated); a code above 255 is a wide
-- character in Perl, which this byte-string port represents by its UTF-8
-- encoding (what Perl itself prints for it).
function perl.chr(n)
    n = perl.int(perl.num(n))
    if n > 255 then return utf8.char(n) end
    if n < 0 then n = 0xfffd return utf8.char(n) end
    return schar(n)
end

-- The 64-bit pattern Perl's integer conversions (%d %i %u %o %x %X %b %B %c)
-- format for a number: an IV as is; an NV truncated toward zero, clamped the
-- way Perl casts it (beyond the UV range: all bits set; in the upper half of
-- the UV range: that UV, i.e. negative as a Lua integer; below the IV range:
-- IV_MIN), and a UV object (perl.uv) its bits. perl: printf '%d|%d|%d', 1e20,
-- 1e19, -1e20 gives -1|-8446744073709551616|-9223372036854775808.
local TWO63 = 2.0^63
local TWO64 = 2.0^64
local UV = {} -- the metatable of Perl UVs (perl.uv, below)
local function toIV(n)
    if mtype(n) == 'integer' then return n end
    if getmetatable(n) == UV then return n.iv end
    if n >= TWO64 then return -1 end
    if n >= TWO63 then return mtointeger(n - TWO64) end
    if n < -TWO63 then return math.mininteger end
    if n >= 0 then return mtointeger(mfloor(n)) end
    return mtointeger(-mfloor(-n))
end

-- Decimal digits of a 64-bit pattern read as unsigned (Perl's UV), which
-- Lua's %d cannot print for values with the top bit set.
local function udec(iv)
    if iv >= 0 then return sformat('%d', iv) end
    local q = (iv >> 1) // 5            -- the unsigned value divided by 10
    return sformat('%d%d', q, iv - q * 10)
end

-- Perl UVs: unsigned integers from 2^63 to 2^64-1.
--
-- Perl keeps an integer as a signed IV or, when it does not fit, as an
-- unsigned UV, and its integer arithmetic stays exact as long as the result
-- fits either one: `$hi * 4294967296 + $lo` (Get64u) is exact up to 2^64-1,
-- printing 13830554455654793216 where a Lua integer has wrapped to
-- -4616189618054758400. A Lua integer already carries the right 64 bits, it
-- only lacks Perl's "unsigned" flag, and a negative integer alone cannot say
-- whether it was meant as an IV or a UV. perl.uv() supplies that flag at the
-- place where upstream's arithmetic produces a UV: it takes the (wrapped) Lua
-- integer and returns it unchanged when it is below 2^63, otherwise a UV
-- object holding the bit pattern. A UV object behaves like Perl's UV:
--   * it stringifies exactly (perl.str, tostring, `..`, sprintf %s/%u; %d
--     and %x see the bit pattern, as in Perl);
--   * comparisons (< <= > >=) with any number are exact the way Perl's are:
--     integer against integer (IV, UV or an integral NV inside the IV/UV
--     range), otherwise as doubles;
--   * + - * % // and unary minus give an exact IV/UV while the result fits
--     and a double (NV) once it does not; / is exact for an exact integer
--     quotient of a dividend above 2^53 (Perl's PERL_TRY_UV_DIVIDE) and a
--     double otherwise; ^ is a double;
--   * & | ~ << >> and the unary ~ work on the 64 bits and return a UV again.
-- The objects are interned (one per value), so == between two UVs, rawequal
-- and their use as table keys work too. A UV object is a Lua table: `type()`
-- says 'table', and `.ref` is '' (Perl's ref() of a number), so the port's
-- reference tests (`type(v) == 'table' and v.ref == nil` for an ARRAY ref,
-- `v.ref == 'SCALAR'`) do not take it for one. What does not work, by Lua's
-- rules: `==` against a plain number (always false; no UV equals an IV, and
-- an NV equal to one is a rounding coincidence), tonumber()/math.* and a raw
-- string.format('%d'). See doc/conventions.md §3b.
local UV_CACHE = setmetatable({}, { __mode = 'v' })

local function newUV(iv)
    local u = UV_CACHE[iv]
    if not u then
        u = setmetatable({ iv = iv, ref = '' }, UV)
        UV_CACHE[iv] = u
    end
    return u
end

-- Mark the result of an integer expression as Perl's UV: a Lua integer
-- below 2^63 (or any other value) is returned as it is, a negative integer
-- -- the wrapped bit pattern of a value from 2^63 to 2^64-1 -- becomes a UV
-- object. Use it only where the true result is known to lie in 0..2^64-1,
-- as for upstream's `$hi * 4294967296 + $lo` with two unsigned 32-bit words.
function perl.uv(n)
    if mtype(n) == 'integer' and n < 0 then return newUV(n) end
    return n
end

-- Is the value a UV object (perl.uv)?
function perl.isUV(v)
    return getmetatable(v) == UV
end

-- The signed 64-bit integer (IV) a Perl builtin with an integer argument
-- (seek) takes for a number: a value from 2^63 on wraps to a negative one.
function perl.iv(n)
    return toIV(perl.num(n)) or 0       -- (0 for NaN)
end

local INT_MIN = math.mininteger
local TWO53 = 0x20000000000000
local ult = math.ult

-- Unsigned floor division of two 64-bit patterns (b ~= 0), the recipe from
-- the Lua manual.
local function udiv(a, b)
    if b < 0 then return ult(a, b) and 0 or 1 end
    local q = ((a >> 1) // b) << 1
    local r = a - q * b
    if not ult(r, b) then q = q + 1 end
    return q
end

-- The double nearest to a 64-bit pattern read as unsigned, rounded once like
-- Perl's (NV) cast of a UV.
local function unv(iv)
    if iv >= 0 then return iv + 0.0 end
    return ((iv >> 1) | (iv & 1)) * 2.0
end

-- The value of an unsigned integer in base 2, 8, 10 or 16, given as its
-- digits alone (no prefix, sign or underscores), as Perl reads a numeric
-- literal and hex()/oct() a string: an integer while it fits 64 bits
-- unsigned (a UV object from 2^63 on, perl.uv), beyond that a double -- for
-- base 10 the nearest one to the whole number (Perl's Atof), for the others
-- the digits accumulated as a double from the point of overflow on (Perl's
-- grok_bin_oct_hex; Perl also warns "Integer overflow in ... number").
-- UV_MAX divided by the base, and the largest digit that may follow it:
local RADIX_LIMIT = { [2] = { 0x7FFFFFFFFFFFFFFF, 1 }, [8] = { 0x1FFFFFFFFFFFFFFF, 7 },
                      [10] = { 1844674407370955161, 5 }, [16] = { 0x0FFFFFFFFFFFFFFF, 15 } }
local function radixValue(digits, base)
    local q, r = RADIX_LIMIT[base][1], RADIX_LIMIT[base][2]
    local u = 0
    for i = 1, #digits do
        local d = tonumber(ssub(digits, i, i), 16)
        if ult(q, u) or (u == q and d > r) then
            if base == 10 then return tonumber(digits) + 0.0 end
            local n = unv(u)
            for j = i, #digits do n = n * base + tonumber(ssub(digits, j, j), 16) end
            return n
        end
        u = u * base + d
    end
    return perl.uv(u)
end

-- The digits of a base-2/8/16 number at the start of s from position i, as
-- Perl's hex() and oct() scan them: a valid digit is taken, an underscore
-- skipped when a valid digit follows it, and anything else ends the number.
-- Returns the digits without underscores and the position where they end.
local RADIX_DIGITS = { [2] = '^[01]+', [8] = '^[0-7]+', [16] = '^[0-9A-Fa-f]+' }
local function scanRadixDigits(s, i, base)
    local pat, buf = RADIX_DIGITS[base], {}
    while true do
        local d = smatch(s, pat, i)
        if d then
            buf[#buf + 1] = d
            i = i + #d
        elseif ssub(s, i, i) == '_' and smatch(s, pat, i + 1) then
            i = i + 1
        else
            return table.concat(buf), i
        end
    end
end

-- A Perl value as a double (NV).
local function nv(x)
    if type(x) == 'number' then return x + 0.0 end
    if x == nil then return 0.0 end
    x = perl.num(x)                     -- (a UV stays one)
    if getmetatable(x) == UV then return unv(x.iv) end
    return x + 0.0
end

-- Sign and magnitude (a 64-bit pattern read as unsigned) of a value taking
-- part in Perl's integer arithmetic -- an IV, a UV or an integral NV inside
-- the IV/UV range (Perl's SvIV_please) -- or nil for any other value.
local function uvParts(x)
    if type(x) ~= 'number' then
        if x == nil then return false, 0 end
        x = perl.num(x)                 -- (a UV stays one)
        if getmetatable(x) == UV then return false, x.iv end
    end
    if mtype(x) == 'integer' then
        if x < 0 then return true, -x end
        return false, x
    end
    if x ~= x or x < -TWO63 or x >= TWO64 or x % 1 ~= 0 then return nil end
    if x >= TWO63 then return false, mtointeger(x - TWO64) end
    if x >= 0 then return false, mtointeger(x) end
    if x == -TWO63 then return true, INT_MIN end
    return true, mtointeger(-x)
end

-- The Perl value with the given sign and magnitude: an IV, a UV, or an NV
-- when a negative value is below the IV range.
local function fromParts(neg, mag)
    if not neg then
        if mag >= 0 then return mag end
        return newUV(mag)
    end
    if mag >= 0 or mag == INT_MIN then return -mag end
    return -unv(mag)
end

-- Perl `$a + $b` (flip: `$a - $b`)
local function add(a, b, flip)
    local na, ma = uvParts(a)
    local nb, mb = uvParts(b)
    if ma and mb then
        if flip then nb = not nb end
        if na == nb then
            local sum = ma + mb
            if not ult(sum, ma) then return fromParts(na, sum) end
        elseif not ult(ma, mb) then
            return fromParts(na, ma - mb)
        else
            return fromParts(nb, mb - ma)
        end
    end
    if flip then return nv(a) - nv(b) end
    return nv(a) + nv(b)
end

-- Perl's numeric comparison: -1, 0, 1, or nil for NaN.
local function cmp(a, b)
    local na, ma = uvParts(a)
    local nb, mb = uvParts(b)
    if ma and mb then
        if na ~= nb then
            if ma == 0 and mb == 0 then return 0 end
            return na and -1 or 1
        end
        if ma == mb then return 0 end
        local less = ult(ma, mb)
        if na then less = not less end
        return less and -1 or 1
    end
    local x, y = nv(a), nv(b)
    if x < y then return -1 end
    if x > y then return 1 end
    if x == y then return 0 end
    return nil
end

-- The 64 bits a Perl bit operation works on.
local function uvBits(x)
    if getmetatable(x) == UV then return x.iv end
    if type(x) ~= 'number' then
        if x == nil then return 0 end
        x = perl.num(x)
    end
    return toIV(x)
end

UV.__name = 'UV'
UV.__tostring = function(a) return udec(a.iv) end
UV.__concat = function(a, b)
    return (getmetatable(a) == UV and udec(a.iv) or perl.str(a)) ..
           (getmetatable(b) == UV and udec(b.iv) or perl.str(b))
end
UV.__eq = function(a, b)
    return getmetatable(a) == UV and getmetatable(b) == UV and a.iv == b.iv
end
-- (a UV is 2^63 or more, above every integer: an integer against a UV is
--  decided without cmp -- Protobuf compares each varint with two UVs)
UV.__lt = function(a, b)
    if mtype(a) == 'integer' then
        if getmetatable(b) == UV then return true end
    elseif mtype(b) == 'integer' and getmetatable(a) == UV then
        return false
    end
    return cmp(a, b) == -1
end
UV.__le = function(a, b)
    if mtype(a) == 'integer' then
        if getmetatable(b) == UV then return true end
    elseif mtype(b) == 'integer' and getmetatable(a) == UV then
        return false
    end
    local c = cmp(a, b)
    return c == -1 or c == 0
end
UV.__add = function(a, b) return add(a, b) end
UV.__sub = function(a, b) return add(a, b, true) end
UV.__unm = function(a) return fromParts(true, a.iv) end
UV.__mul = function(a, b)
    local na, ma = uvParts(a)
    local nb, mb = uvParts(b)
    if ma and mb then
        if ma == 0 or mb == 0 then return 0 end
        if not ult(udiv(-1, ma), mb) then return fromParts(na ~= nb, ma * mb) end
    end
    return nv(a) * nv(b)
end
UV.__div = function(a, b)
    local na, ma = uvParts(a)
    local nb, mb = uvParts(b)
    if ma and mb and mb ~= 0 and not ult(ma, mb) and ult(TWO53, ma) then
        local q = udiv(ma, mb)
        if q * mb == ma then return fromParts(na ~= nb, q) end
    end
    return nv(a) / nv(b)
end
UV.__mod = function(a, b)
    local na, ma = uvParts(a)
    local nb, mb = uvParts(b)
    if ma and mb and mb ~= 0 then
        -- (the result takes the sign of the right operand, as in Perl)
        local r = ma - udiv(ma, mb) * mb
        if na ~= nb and r ~= 0 then r = mb - r end
        return fromParts(nb, r)
    end
    return nv(a) % nv(b)
end
UV.__idiv = function(a, b)
    local na, ma = uvParts(a)
    local nb, mb = uvParts(b)
    if ma and mb and mb ~= 0 then
        local q = udiv(ma, mb)
        if na ~= nb and q * mb ~= ma then q = q + 1 end
        return fromParts(na ~= nb, q)
    end
    return nv(a) // nv(b)
end
UV.__pow = function(a, b) return nv(a) ^ nv(b) end
UV.__band = function(a, b) return perl.uv(uvBits(a) & uvBits(b)) end
UV.__bor = function(a, b) return perl.uv(uvBits(a) | uvBits(b)) end
UV.__bxor = function(a, b) return perl.uv(uvBits(a) ~ uvBits(b)) end
UV.__shl = function(a, b) return perl.uv(uvBits(a) << uvBits(b)) end
UV.__shr = function(a, b) return perl.uv(uvBits(a) >> uvBits(b)) end
UV.__bnot = function(a) return perl.uv(~uvBits(a)) end

local INF = math.huge

-- Perl's `use warnings` for numification.  Upstream runs with warnings on,
-- and a conversion that numifies a non-numeric string -- "undef" from a
-- rational with a zero denominator, "2.971 1" from a two-value field --
-- warns; GetValue and friends catch that through $SIG{'__WARN__'} and show
-- it as "Warning = ValueConv Tag: Argument "undef" isn't numeric in
-- division (/)".  The operator names below are Perl's own (perldiag, op.c),
-- keyed by the Perl operator spelling a call site passes to perl.num.
local NUM_OPS = {
    ['+'] = 'addition (+)',          ['-'] = 'subtraction (-)',
    ['*'] = 'multiplication (*)',    ['/'] = 'division (/)',
    ['%'] = 'modulus (%)',           ['**'] = 'exponentiation (**)',
    ['neg'] = 'negation (-)',
    ['=='] = 'numeric eq (==)',      ['!='] = 'numeric ne (!=)',
    ['<'] = 'numeric lt (<)',        ['>'] = 'numeric gt (>)',
    ['<='] = 'numeric le (<=)',      ['>='] = 'numeric ge (>=)',
    ['<=>'] = 'numeric comparison (<=>)',
    ['&'] = 'bitwise and (&)',       ['|'] = 'bitwise or (|)',
    ['^'] = 'bitwise xor (^)',       ['<<'] = 'left bitshift (<<)',
    ['>>'] = 'right bitshift (>>)',  ['x'] = 'repeat (x)',
    ['~'] = "1's complement (~)",
    -- (named builtins report their name: int, abs, sqrt, log, exp, sprintf)
}

-- Perl's looks_like_number for a string: optional surrounding whitespace,
-- a sign, digits with an optional fraction (or a bare fraction) and
-- exponent, or Inf/Infinity/NaN in any case; "0 but true" is exempt.
local function looksLikeNumber(s)
    local body = smatch(s, '^[ \t\n\r\f\v]*[-+]?(.-)[ \t\n\r\f\v]*$')
    local mant, rest = smatch(body, '^(%d*%.?%d*)(.*)$')
    if sfind(mant, '%d') then
        return rest == '' or smatch(rest, '^[eE][-+]?%d+$') ~= nil
    end
    local w = asciiLower(body)
    return w == 'inf' or w == 'infinity' or w == 'nan' or s == '0 but true'
end

-- The argument as Perl's not_a_number() shows it: control characters as
-- \n \r \f \\ \0 or ^X, a byte >= 0x80 as "M-" plus its 7-bit form (the C
-- locale, where no high byte is printable -- the harness runs with
-- LC_ALL=C), cut with "..." once 56 characters are written.
local function notANumberDisplay(s)
    local out, n, i, len = {}, 0, 1, #s
    while i <= len and n < 56 do
        local c = sbyte(s, i)
        local piece = ''
        if c >= 0x80 then
            piece = 'M-'
            c = c & 0x7f
        end
        if c == 10 then piece = piece .. '\\n'
        elseif c == 13 then piece = piece .. '\\r'
        elseif c == 12 then piece = piece .. '\\f'
        elseif c == 92 then piece = piece .. '\\\\'
        elseif c == 0 then piece = piece .. '\\0'
        elseif c >= 32 and c < 127 then piece = piece .. schar(c)
        else piece = piece .. '^' .. schar(c ~ 64)
        end
        out[#out + 1] = piece
        n = n + #piece
        i = i + 1
    end
    if i <= len then out[#out + 1] = '...' end
    return table.concat(out)
end

-- warn like Perl does when string s is numified by operator op.  Perl
-- warns only on the first numification of a scalar (the number is cached in
-- the SV).  While the __WARN__ handler is one listed in perl.WARN_ONCE
-- (the Writer's SetWarning for the inverse conversions, installed like
-- upstream's `local $SIG{'__WARN__'}` around each one), the strings warned
-- about are remembered until the next perl.SIG.__WARN__ assignment -- so
-- `$val > 0 ? log($val) : 0` warns once, for the `>`, as in Perl.  (Two
-- scalars holding the same string would warn twice in Perl.)
-- (numWarnedUsed: whether numWarned holds a string; an assignment starts a
--  new table only then -- the handler is set around every conversion, the
--  table is filled only under a WARN_ONCE handler)
perl.WARN_ONCE = setmetatable({}, { __mode = 'k' })
local numWarned = {}
local numWarnedUsed = false
local sigStore = {}
local function warnNotNumeric(s, op)
    if not looksLikeNumber(s) and not numWarned[s] then
        local h = sigStore.__WARN__
        if h ~= nil and perl.WARN_ONCE[h] then
            numWarned[s] = true
            numWarnedUsed = true
        end
        perl.warn('Argument "' .. notANumberDisplay(s) .. "\" isn't numeric in " ..
                  (NUM_OPS[op] or op))
    end
end
perl.warnNotNumeric = warnNotNumeric

-- Numeric value of a string the way Perl's numification reads it: the
-- leading decimal number ("12abc" is 12, " 12" is 12, "1e3" is 1000),
-- "Inf"/"Infinity"/"NaN" (any case, optionally signed) as the special
-- values, and anything else 0 -- a hex string is *not* a number ("0x1A" is
-- 0; Lua's tonumber() accepts hex, so it is only trusted for strings without
-- an 'x').
--
-- The type follows Perl's grok_number: a string that is a whole decimal
-- integer (surrounding whitespace and a sign allowed) is an IV up to 2^63-1
-- and, positive, a UV up to 2^64-1 ("18446744073709551615"; Lua's tonumber
-- gives a double from 2^63 on, so that case is redone by radixValue); any
-- other string -- a fraction, an exponent, a number beyond those limits, or
-- trailing garbage ("9007199254740993abc") -- is the double nearest to its
-- numeric prefix (Perl's Atof). (Below 2^53 a double and an integer print
-- the same, so there the integer Lua gives is kept.)
local function numStr(v)
    local n = tonumber(v)
    if n and not sfind(v, '[xX]') then
        if n >= TWO63 and n <= TWO64 then
            local digits = smatch(v, '^[ \t\n\r\f\v]*%+?(%d+)[ \t\n\r\f\v]*$')
            if digits then return radixValue(digits, 10) end
        end
        return n
    end
    local sign, rest = smatch(v, '^[ \t\n\r\f\v]*([-+]?)(.*)')
    local lr = asciiLower(ssub(rest, 1, 3))
    if lr == 'inf' then return sign == '-' and -INF or INF end
    if lr == 'nan' then return 0 / 0 end
    local num = smatch(rest, '^%d*%.?%d*[eE][-+]?%d+') or smatch(rest, '^%d*%.?%d*')
    n = tonumber(num)
    if not n then return 0 end
    if n > TWO53 then n = n + 0.0 end   -- (a double, see above)
    return sign == '-' and -n or n
end

-- Perl scalar numification (what `$s + 0` does): a string contributes its
-- leading numeric prefix (numStr), and anything else is 0 -- never nil, so
-- arithmetic on a non-numeric value yields a number instead of raising, as
-- in Perl.  `op` is the Perl operator the numification stands for ('/' for
-- `$val / 2`, '+', '*', '<', 'int', ... see NUM_OPS): with it, a string
-- that is not a number warns as under Perl's `use warnings` ("Argument
-- "undef" isn't numeric in division (/)"), through perl.warn and so through
-- a $SIG{'__WARN__'} handler.  Without `op` no warning is issued (the call
-- site numifies where the Perl line has no operator of its own).  undef
-- numifies silently: Perl's "Use of uninitialized value $name" names the
-- variable, which only the call site knows.
function perl.num(v, op)
    local t = type(v)
    if t == 'number' then return v end
    if t == 'string' then
        if op then warnNotNumeric(v, op) end
        return numStr(v)
    end
    if getmetatable(v) == UV then return v end
    if v == true then return 1 end
    if t == 'userdata' and isCarray(v) then
        v = v:tostring()
        if op then warnNotNumeric(v, op) end
        return numStr(v)
    end
    return 0
end

-- Perl's SvIV_please for a double n, the numification of v: the integer (an
-- IV, or a UV object) that Perl's integer-preferring builtins (abs) take in
-- its place, or nil where Perl keeps the double. A value that was a double
-- already counts when it is integral and below 2^53 in magnitude
-- (NV_PRESERVES_UV_BITS: abs(-1e15) is 1000000000000000, abs(-1e17) is
-- 1e+17); a string with an exponent when its value is integral and inside
-- the IV/UV range (sv_2iuv_non_preserve: abs("-1e17") is
-- 100000000000000000); a string with a decimal point and no exponent
-- ("1.0"), one with trailing garbage and a whole number beyond the IV/UV
-- range never do. (A whole decimal integer inside the range is an IV or UV
-- already, perl.num.)
local TWO53F = 2.0^53
local function ivPlease(v, n)
    if n ~= n or n % 1 ~= 0 then return nil end      -- (also Inf: Inf % 1 is NaN)
    local t = type(v)
    if t == 'number' then
        if n > -TWO53F and n < TWO53F then return mtointeger(n) end
        return nil
    end
    if t == 'userdata' and isCarray(v) then
        v = v:tostring()
    elseif t ~= 'string' then
        return nil
    end
    if not sfind(v, '[eE]') or not looksLikeNumber(v) then return nil end
    if n < -TWO63 or n >= TWO64 then return nil end
    if n < TWO63 then return mtointeger(n) end
    return newUV(mtointeger(n - TWO64))
end

-- Perl int() - the integer part of a number, truncated toward zero (not
-- floored: int(-39.8) is -39); the argument is numified like Perl does
-- (and warns "isn't numeric in int" like it).
-- Perl unary minus (`-$val`): a string that does not look like a number and
-- starts with a letter or underscore becomes "-" .. string, one starting
-- with "+" or a non-numeric "-" gets the opposite sign (pp_negate); anything
-- else is negated as a number (warning "isn't numeric in negation (-)").
function perl.neg(v)
    if type(v) == 'string' then
        local c = ssub(v, 1, 1)
        if sfind(c, '^[A-Za-z_]') then return '-' .. v end
        if c == '+' then return '-' .. ssub(v, 2) end
        if c == '-' and not looksLikeNumber(v) then return '+' .. ssub(v, 2) end
    end
    return -perl.num(v, 'neg')
end

-- The result is an integer where pp_int gives one: an NV from 2^63 up to
-- below 2^64 a UV, an NV of -2^63 or below stays a double.
function perl.int(v)
    local n = v
    if type(v) ~= 'number' then
        n = perl.num(v, 'int')
        if getmetatable(n) == UV then return n end
        if mtype(n) == 'float' then
            -- (a string Perl reads as an integer: "-9.223372036854775808e18"
            --  is IV_MIN, not the double)
            local i = ivPlease(v, n)
            if i ~= nil then return i end
        end
    end
    if n >= 0 then
        n = mfloor(n)
        if n >= TWO63 and n < TWO64 then return newUV(mtointeger(n - TWO64)) end
        return n
    end
    local c = math.ceil(n)
    if c == INT_MIN and mtype(n) == 'float' then return n end
    return c
end
-- (util.int: an integer, and a string of 1 to 18 ASCII digits, in C, see
--  "Fast paths in C" in perl/core.lua -- the xref table of a PDF numifies
--  two such strings per object)
local intLua = perl.int
perl.int = core.util.int(intLua)

-- Perl abs() (pp_abs): an integer argument -- an IV, a UV, or a value
-- Perl reads as one (ivPlease) -- gives an integer, abs(IV_MIN) the UV
-- 9223372036854775808; anything else the absolute value as a double. The
-- argument is numified like Perl does (and warns "isn't numeric in abs").
local mabs = math.abs
function perl.abs(v)
    local n = v
    if type(v) ~= 'number' then
        n = perl.num(v, 'abs')
        if getmetatable(n) == UV then return n end
    end
    if mtype(n) == 'float' then
        local i = ivPlease(v, n)
        if i == nil then return mabs(n) end
        n = i
        if getmetatable(n) == UV then return n end
    end
    if n >= 0 then return n end
    if n == INT_MIN then return newUV(n) end
    return -n
end

-- Perl numification for Lua's own operators on strings.  Ported
-- conversions keep Perl's arithmetic on a value that may be a string
-- (`$val / 2`, `$val > 0`, `$val & 0x0f`); Lua 5.4+ coerces only strings
-- that are numerals (and reads "0x10" as hex), raises for anything else,
-- and never compares a string with a number.  The string metatable's
-- arithmetic metamethods (which Lua's string library installs for that
-- coercion) are replaced here, and order and bitwise metamethods added, so
-- a string operand numifies the way Perl's does -- leading number, "0x10"
-- is 0, "abc" is 0 with Perl's "isn't numeric" warning -- instead of
-- raising.  Limits: `==`/`~=` between a string and a number never reach a
-- metamethod (they stay false: compare `perl.num(v) == n`); two strings
-- compare as strings; nil (Perl's undef) reaches no metamethod either
-- (`perl.num(x, op)` where an operand can be undef); Lua turns `a > b` into
-- `b < a`, so a warning from a comparison names the operator as if the
-- string stood on the left (`$val > 0`; for `0 < $val` Perl would say "lt"
-- where this says "gt").  Operators on two numbers stay Lua's own: a
-- division by zero is caught by perl.pcall (below), a bitwise operator keeps
-- Lua's signed result and raises on a non-integral float (keep the operand
-- a string where Perl has one), and `**` of two integers is a float where
-- Perl's pp_pow keeps an integer (visible only from 1e15 on).
do
    local smt = getmetatable('')
    local num = perl.num
    -- (the operand as an integer: a UV as it is, a double cast the way
    --  Perl casts it, toIV; NaN is 0)
    local function iv(v, op)
        local n = num(v, op)
        if getmetatable(n) == UV then return n end
        return toIV(n) or 0
    end
    smt.__add = function(a, b) return num(a, '+') + num(b, '+') end
    smt.__sub = function(a, b) return num(a, '-') - num(b, '-') end
    smt.__mul = function(a, b) return num(a, '*') * num(b, '*') end
    smt.__div = function(a, b)
        local d = num(b, '/')
        local n = num(a, '/')
        if d == 0 then perl.die('Illegal division by zero at (eval) line 1.\n') end
        return n / d
    end
    smt.__mod = function(a, b)
        local d = iv(b, '%')
        local n = iv(a, '%')
        if d == 0 then perl.die('Illegal modulus zero at (eval) line 1.\n') end
        return n % d
    end
    smt.__pow = function(a, b) return num(a, '**') ^ num(b, '**') end
    smt.__idiv = function(a, b) return num(a, '/') // num(b, '/') end
    smt.__unm = function(a) return perl.neg(a) end
    -- (`v > 0` arrives as __lt(0, v): a string on the right is taken for
    --  the left operand of `>`, the way ported code writes `$val > 0`)
    smt.__lt = function(a, b)
        if type(a) == 'string' then return num(a, '<') < num(b, '<') end
        return num(a, '>') < num(b, '>')
    end
    smt.__le = function(a, b)
        if type(a) == 'string' then return num(a, '<=') <= num(b, '<=') end
        return num(a, '>=') <= num(b, '>=')
    end
    smt.__band = function(a, b) return perl.uv(iv(a, '&') & iv(b, '&')) end
    smt.__bor = function(a, b) return perl.uv(iv(a, '|') | iv(b, '|')) end
    smt.__bxor = function(a, b) return perl.uv(iv(a, '^') ~ iv(b, '^')) end
    smt.__shl = function(a, b) return perl.uv(iv(a, '<<') << iv(b, '<<')) end
    smt.__shr = function(a, b) return perl.uv(iv(a, '>>') >> iv(b, '>>')) end
    smt.__bnot = function(a) return perl.uv(~iv(a, '~')) end
    -- (Perl's bitwise operators work on UVs outside `use integer`: a result
    --  with the top bit set is a number from 2^63 to 2^64-1 -- "-3" << 16 is
    --  18446744073709355008 -- which perl.uv marks; the bits are the same)
end

-- Perl scalar stringification (what `"$v"` does): undef is '', an IV prints
-- exactly, an NV with %.15g ($Config{nvgformat} on standard 64-bit builds;
-- Lua's tostring() would add '.0' to integral floats and use 14 digits), and
-- the special values as Perl spells them: 'Inf', '-Inf', 'NaN', and -0.0 as
-- '0'. Booleans (a Lua-side stand-in for Perl's 1/'' results) print as Perl's
-- true/false values.
local function perlStr(v)
    local t = type(v)
    if t == 'string' then return v end
    if t == 'number' then
        if mtype(v) == 'integer' then return sformat('%d', v) end
        if v ~= v then return 'NaN' end
        if v == INF then return 'Inf' end
        if v == -INF then return '-Inf' end
        if v == 0 then return '0' end
        if DECPT == '.' then return sformat('%.15g', v) end
        return fixDec(sformat('%.15g', v))
    end
    if v == nil or v == false then return '' end
    if v == true then return '1' end
    if isCarray(v) then return v:tostring() end -- (a mutable scalar's bytes)
    -- a scalar reference (`{ ref = 'SCALAR', value = ... }`) in its Perl string
    -- form, "SCALAR(0x55d0c8a3b2c8)" -- the address is the Lua table's
    if t == 'table' then
        local mt = getmetatable(v)
        local kind
        if (mt == nil or mt == ElemRef) and rawget(v, 'ref') == 'SCALAR' then
            kind = 'SCALAR'
        elseif mt == ARef then
            -- (an array reference shows the address of the array)
            kind, v = 'ARRAY', v.arr
        elseif mt == PerlHash then
            kind = 'HASH'
        elseif mt == nil then
            -- (a plain table is a hash or an array reference, told apart
            --  as perl.ref does)
            kind = perl.ref(v)
        end
        if kind then
            local addr = smatch(tostring(v), '(%x+)$') or '0'
            return kind .. '(0x' .. asciiLower(smatch(addr, '^0*(.-.)$')) .. ')'
        end
    end
    -- a code reference, "CODE(0x55d0c8a3b2c8)"
    if t == 'function' then
        local addr = smatch(tostring(v), '(%x+)$') or '0'
        return 'CODE(0x' .. asciiLower(smatch(addr, '^0*(.-.)$')) .. ')'
    end
    return tostring(v)
end
-- (util.str: a string, an integer, undef and a boolean in C, see "Fast
--  paths in C" in perl/core.lua; the local perlStr of the functions below
--  and of the other parts is the C one as well)
local perlStrLua = perlStr
perlStr = core.util.str(perlStrLua)
perl.str = perlStr

-- Perl lc() - lower-case the stringified value (undef is '').
function perl.lc(s)
    return asciiLower(perlStr(s))
end
-- (util.lc: a string in C, its ASCII letters A-Z lower-cased whatever the
--  locale, as asciiLower; see "Fast paths in C" in perl/core.lua)
local lcLua = perl.lc
perl.lc = core.util.lc(lcLua)

-- Perl uc() - upper-case the stringified value.
function perl.uc(s)
    return asciiUpper(perlStr(s))
end

-- Perl ucfirst()/lcfirst() - change the case of the first character only.
function perl.ucfirst(s)
    s = perlStr(s)
    return asciiUpper(ssub(s, 1, 1)) .. ssub(s, 2)
end

function perl.lcfirst(s)
    s = perlStr(s)
    return asciiLower(ssub(s, 1, 1)) .. ssub(s, 2)
end

-- Perl quotemeta(): backslash every character that is not a word character
-- (ASCII letters, digits, underscore), so the result matches literally in a
-- regex (`\Q...\E`).  Bytes >= 0x80 are escaped too, as Perl does for a
-- byte string. (The class is spelled out: Lua's %w follows LC_CTYPE.)
function perl.quotemeta(s)
    s = perlStr(s)
    return (sgsub(s, '[^A-Za-z0-9_]', '\\%0'))
end

-- Perl chomp: remove one trailing record separator rs (Perl's `$/`, default
-- "\n") from s.  Returns the chomped string and the number of characters
-- removed (Perl's return value); a Lua string is a value, so the caller
-- assigns it back (`buff = chomp(buff, rs)`).
function perl.chomp(s, rs)
    rs = rs or '\n'
    if s == nil then return nil, 0 end
    s = perlStr(s)
    local n = #rs
    if n > 0 and #s >= n and s:sub(-n) == rs then
        return s:sub(1, -n - 1), n
    end
    return s, 0
end

-- (port: output into buffers, for an embedding host -- doc/capi.md)
-- Perl's STDOUT and STDERR are the process's.  A host that runs the script
-- in-process (main.lua's `session`) takes each command's output as values
-- instead: perl.redirect(fh, buf) makes every write to the handle fh append
-- its bytes to the Lua table buf (the host table.concat's it), and
-- perl.redirect(fh, nil) ends that.  Only the facade's own output functions
-- -- perl.print, perl.printf, perl.warn -- look at the switch (each checks
-- REDIRECT itself at its call site below); a plain Lua `fh:write(...)` is
-- never affected, redirected handle or not, because the port never calls a
-- handle's `write` method for anything that corresponds to a Perl `print`/
-- `warn` -- every such call site goes through the facade instead (see
-- doc/conventions.md §3a). The bytes are kept as they are (binary output,
-- -b).
local REDIRECT = setmetatable({}, { __mode = 'k' })

function perl.redirect(fh, buf)
    REDIRECT[fh] = buf
end

-- Perl %SIG.  $SIG{'__WARN__'}: a caller that upstream wraps in
-- `local $SIG{'__WARN__'} = \&SetWarning` sets perl.SIG.__WARN__ for the
-- duration of the call (and puts the old value back), so a warn() deep inside
-- a conversion reaches it.  Any other key is a real signal ($SIG{INT} =
-- \&handler, 'IGNORE', 'DEFAULT' or undef): assigning it installs the
-- handler through lexiftool.sys.signal, which runs it -- with the signal name
-- as argument, as Perl does -- at the next safe point between two Lua
-- instructions (Perl's "safe signals").  A name this platform has no signal
-- for is stored but installs nothing (Perl: "No such signal" under -w only).
perl.SIG = setmetatable({}, {
    __index = sigStore,
    __newindex = function(_, name, handler)
        sigStore[name] = handler
        if name == '__WARN__' and numWarnedUsed then   -- (see warnNotNumeric)
            numWarned = {}
            numWarnedUsed = false
        end
        if name ~= '__WARN__' and name ~= '__DIE__' then
            sys.signal(name, handler)
        end
    end,
})

-- Perl warn(): the arguments joined; a message without a trailing newline gets
-- Perl's " at (eval) line 1." tail (which CleanWarning strips again) -- while
-- perl.eval runs user code, " at (eval 1) line 1." as Perl's eval of a string
-- says (exiftool's -if strips it as `s/ at \(eval .*//s`).  Calls the
-- __WARN__ handler if one is set, prints to stderr otherwise.  Returns 1
-- like Perl, so `warn(...) and return undef` reads the same.
local warnAt = ' at (eval) line 1.\n'
-- (set while perl.eval folds a constant expression: a function that takes
--  the warning instead of the handler, see fold in perl.eval)
local warnTrap
function perl.warn(...)
    local args = { ... }
    for i = 1, #args do args[i] = perl.str(args[i]) end
    local msg = table.concat(args)
    if msg == '' then msg = "Warning: something's wrong" end
    if msg:sub(-1) ~= '\n' then msg = msg .. warnAt end
    if warnTrap then
        warnTrap(msg)
        return 1
    end
    local handler = perl.SIG.__WARN__
    if handler then
        handler(msg)
    else
        local buf = REDIRECT[io.stderr]     -- (perl.redirect)
        if buf then buf[#buf + 1] = msg else io.stderr:write(msg) end
    end
    return 1
end

-- Perl die(): raised as a tagged error object, so the code standing in for
-- upstream's `eval` of a conversion string (GetValue) can catch exactly a
-- Perl-level die and leave the value undefined, while a genuine Lua error (a
-- port bug) still propagates. The message is Perl's, including the
-- " at (eval) line 1." tail that CleanWarning strips.
local PerlDie = {}
PerlDie.__tostring = function(e) return e.msg end
function perl.die(msg)
    error(setmetatable({ msg = msg }, PerlDie), 0)
end

-- true if a caught error is a perl.die (and not a Lua error)
function perl.isDie(e)
    return getmetatable(e) == PerlDie
end

-- perl.pcall(f, ...) / perl.xpcall(f, handler, ...): pcall/xpcall with the
-- arithmetic of a Perl eval.  Perl's `/` dies "Illegal division by zero" and
-- `%` "Illegal modulus zero"; Lua's `/` on two numbers gives Inf (or NaN)
-- without reaching a metamethod, and its integer `//`/`%` by zero raise a
-- Lua error.  So the call runs with the floating-point "division by zero"
-- flag cleared (lexiftool.sys fpe_test; an enclosing call's flag is set
-- again afterwards), and a call that raised it fails like Perl's eval with
-- the division message; the Lua integer errors become the same perl.die.
-- 0/0 (only the "invalid" flag, which comparisons with NaN raise too) keeps
-- Lua's NaN; `0 ** -1` (Perl: Inf) raises the flag and so counts as a
-- division by zero.  The conversion call sites of the library (GetValue,
-- RawConv, Condition, the Writer's inverse conversions, DelCheck/
-- WriteCheck/WriteAlso) go through these.
do
local DIV_ZERO = 'Illegal division by zero at (eval) line 1.\n'
local MOD_ZERO = 'Illegal modulus zero at (eval) line 1.\n'
local fpe_test, fpe_raise = sys.fpe_test, sys.fpe_raise
local function arithDie(e)
    if type(e) == 'string' then
        if sfind(e, "attempt to perform 'n%0'", 1, true) then return setmetatable({ msg = MOD_ZERO }, PerlDie) end
        if sfind(e, 'attempt to divide by zero', 1, true) then return setmetatable({ msg = DIV_ZERO }, PerlDie) end
    end
    return e
end
local function fpeResult(outer, ok, ...)
    local div = fpe_test()
    if outer then fpe_raise(true) end
    if not ok then return false, arithDie((...)) end
    if div then return false, setmetatable({ msg = DIV_ZERO }, PerlDie) end
    return true, ...
end
function perl.pcall(f, ...)
    return fpeResult(fpe_test(), pcall(f, ...))
end
function perl.xpcall(f, handler, ...)
    return fpeResult(fpe_test(), xpcall(f, function(e)
        e = arithDie(e)
        if getmetatable(e) == PerlDie then return e end
        return handler(e)
    end, ...))
end
end

-- true if a caught error is perl.eval's "Perl syntax unsupported in
-- lexiftool" -- valid Perl outside the subset perl.eval interprets, which a
-- caller reports loudly rather than as an ordinary failed eval
function perl.isUnsupported(e)
    return getmetatable(e) == PerlDie and e.unsupported ~= nil
end

-- Perl log(): natural logarithm; like Perl it dies for 0 and negative
-- numbers ("Can't take log of 0") instead of returning -inf/nan.  (The
-- number in the message is "%g", as in pp_log: -0.0416667.)
function perl.log(x)
    local n = perl.num(x, 'log')
    if n <= 0 then
        -- (pp_log's "%g" keeps the sign of -0)
        local shown = (n == 0 and 1 / n < 0) and '-0' or perl.sprintf('%g', n)
        perl.die("Can't take log of " .. shown .. ' at (eval) line 1.\n')
    end
    return math.log(nv(n))
end

-- The argument of Perl's floating-point builtins (sqrt, exp, sin, cos,
-- atan2) as a double: numified like Perl does (warning "isn't numeric in
-- sqrt" etc.), a UV as the nearest double.
local function fnum(v, op)
    if type(v) == 'number' then return v end
    local n = perl.num(v, op)
    if getmetatable(n) == UV then return unv(n.iv) end
    return n
end

-- Perl sqrt(); like Perl it dies for a negative number ("Can't take sqrt
-- of -1") instead of returning NaN.
local msqrt = math.sqrt
function perl.sqrt(x)
    local n = fnum(x, 'sqrt')
    if n < 0 then perl.die("Can't take sqrt of " .. perl.sprintf('%g', n) .. ' at (eval) line 1.\n') end
    return msqrt(n)
end

-- Perl exp(), sin(), cos() and atan2(Y, X): always a double.
local mexp, msin, mcos, matan = math.exp, math.sin, math.cos, math.atan
function perl.exp(x) return mexp(fnum(x, 'exp')) end
function perl.sin(x) return msin(fnum(x, 'sin')) end
function perl.cos(x) return mcos(fnum(x, 'cos')) end
function perl.atan2(y, x) return matan(fnum(y, 'atan2'), fnum(x, 'atan2')) end

-- Perl hex() - the number a hex string stands for: an optional leading "0x"
-- or "x", an underscore between digits ignored, conversion stopping at the
-- first non-hex character; '' and undef are 0.  The value is an integer up
-- to 0xFFFFFFFFFFFFFFFF (a UV from 2^63 on), a double beyond (radixValue).
-- Perl's warnings come with it (a conversion that warns is rejected when
-- writing): about the character that ended the number -- none for a NUL, and
-- in octal for an 8 or 9 only -- and about a value of more than 32 bits.
local RADIX_NAME = { [2] = 'binary', [8] = 'octal', [16] = 'hexadecimal' }
local RADIX_32BIT = { [2] = 'Binary number > 0b11111111111111111111111111111111',
                      [8] = 'Octal number > 037777777777',
                      [16] = 'Hexadecimal number > 0xffffffff' }
local function radixNumber(s, i, base)
    local digits, e = scanRadixDigits(s, i, base)
    local c = ssub(s, e, e)
    if c ~= '' and c ~= '\0' and (base ~= 8 or c == '8' or c == '9') then
        perl.warn('Illegal ' .. RADIX_NAME[base] .. " digit '" .. c .. "' ignored")
    end
    local val = radixValue(digits, base)
    if mtype(val) == 'float' then
        perl.warn('Integer overflow in ' .. RADIX_NAME[base] .. ' number')
    end
    if mtype(val) ~= 'integer' or val > 0xffffffff then
        perl.warn(RADIX_32BIT[base] .. ' non-portable')
    end
    return val
end
function perl.hex(s)
    s = perlStr(s)
    -- (a prefix with nothing behind it is none: "0x" is 0 and an illegal 'x')
    local i = smatch(s, '^0?[xX]().') or 1
    return radixNumber(s, i, 16)
end

-- Perl oct(): interprets a string as octal (with an optional leading "0o"/
-- "o"), as hex with a leading "0x"/"x", or as binary with a leading "0b"/"b"
-- (leading whitespace ignored, an underscore between digits too; stops at
-- the first invalid digit; the value as for hex()).
function perl.oct(s)
    s = perlStr(s)
    local i = smatch(s, '^[ \t\n\r\f\v]*()')
    local c = asciiLower(smatch(s, '^0?([xXbBoO]?)', i))
    local base = c == 'x' and 16 or c == 'b' and 2 or 8
    if c ~= '' then i = smatch(s, '^0?[xXbBoO]()', i) end
    return radixNumber(s, i, base)
end

-- The internals the later parts of the facade bind.  warnAt and warnTrap
-- stay this file's: perl.eval sets them for the duration of a run or of a
-- constant fold through swapWarnAt/swapWarnTrap, which install the new value
-- and return the old one for the caller to put back.
local numeric = {
    UV = UV,
    toIV = toIV,
    radixValue = radixValue,
    udec = udec,
    nv = nv,
    fnum = fnum,
    INF = INF,
    NUM_OPS = NUM_OPS,
    looksLikeNumber = looksLikeNumber,
    perlStr = perlStr,
    perlStrLua = perlStrLua,
    lcLua = lcLua,
    intLua = intLua,
    REDIRECT = REDIRECT,
    PerlDie = PerlDie,
}
function numeric.swapWarnAt(at)
    local old = warnAt
    warnAt = at
    return old
end
function numeric.swapWarnTrap(trap)
    local old = warnTrap
    warnTrap = trap
    return old
end

return numeric
