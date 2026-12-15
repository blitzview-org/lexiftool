--------------------------------------------------------------------------------
-- File:         lexiftool/perl.lua
--
-- Description:  Perl builtin primitives with Perl semantics (facade)
--------------------------------------------------------------------------------

-- Purpose: a single seam through which the ported Image::ExifTool code calls
-- every Perl builtin primitive (substr, unpack, ord, length, join, ...) with
-- Perl semantics. Ported modules call ONLY this facade for such operations and
-- never the raw string/table/math APIs (see doc/conventions.md §3a).
--
-- Conventions (Perl, not Lua):
--   * string offsets and array indices are 0-based (as in Perl);
--   * unpack template codes, counts and byte order follow Perl templates;
--   * the `off`-position unpack form also returns the final position.
--
-- Performance: frequently used library functions are bound to local aliases
-- at the top of each file so hot paths avoid repeated table lookups. A faster
-- backend (e.g. an FFI/carray implementation) may be selected by the caller
-- through the LEXIFTOOL_BACKEND global.
--
-- Configuration: the backend is selected through the global LEXIFTOOL_BACKEND
-- (set by the caller, e.g. `lua -e "LEXIFTOOL_BACKEND='carray'" ...`).
-- Environment variables are never read. The backend is selected exactly once
-- when this module loads (in lexiftool/perl/core.lua), so ported modules may
-- freely bind a facade function to a local alias at the top of their file
-- (`local unpack = perl.unpack`) to avoid table lookups on hot paths; the
-- backend is fixed at module load, so already-bound aliases can never be
-- invalidated.

-- Layout: the facade is this one module and the one table it returns, which
-- the parts in lexiftool/perl/ fill when this module loads them, in this
-- order (one file per part: a Lua chunk may have no more than 200 local
-- variables, fewer than the whole facade needs):
--   core     the state and helpers the other parts share (the reference
--            shapes of perl.eval, the locale reads, isCarray, the backend)
--            and length, substr, join, index, hash order, sort, cmp, hget
--   regex    m//, s///, split and their iterators, ord, tr///, compileEdit
--   numeric  chr, UVs, numification, perl.str, lc/uc, output redirection,
--            %SIG, warn/die, pcall/xpcall, log/hex/oct
--   sprintf  sprintf
--   time     Time::Local, gmtime/localtime, Time::Piece's strptime, time,
--            POSIX::strftime
--   os       directories, glob, qx/system, stat and the file tests, file
--            operations, abs_path, binmode, $^O, %ENV, Term::ReadKey, the
--            modules the port provides (evalRequire), truncate, pid, rand
--   pack     pack and unpack
--   list     ref, shift/unshift/pop/push, map/grep, ++ on strings, the
--            output handles (autoflush, print, tell, printf, sysread, select)
--   eval     eval STRING (the Perl-subset interpreter): loaded on first
--            use, see below
-- A part requires the earlier parts it uses -- core, regex and numeric
-- return their internals (helpers such as perlStr, isCarray, doIsMatch) --
-- and binds what it needs to file-scope locals once, when it loads, so a hot
-- path reaches them as upvalues. A part's mutable state has that part as its
-- only owner; another part changes it through a function of the owner
-- (core.onLocaleRefresh, numeric.swapWarnAt/swapWarnTrap). Only this module
-- is public: the ported modules require lexiftool.perl, never a part.

local perl = require('lexiftool.perl.core').perl
require('lexiftool.perl.regex')
require('lexiftool.perl.numeric')
require('lexiftool.perl.sprintf')
require('lexiftool.perl.time')
require('lexiftool.perl.os')
require('lexiftool.perl.pack')
require('lexiftool.perl.list')

-- The eval part is the largest and only code that evaluates Perl (-if,
-- ${TAG;EXPR}, a .fmt file, ...) needs it, so it loads on the first call of
-- one of the functions it defines (perl.eval, perl.setArg, perl.unsupported).
-- Until then each key holds a stub; loading the part replaces the keys with
-- the real functions, and a stub that a module bound to a local before that
-- forwards to the real function for good.
local function evalStub(name)
    local real
    return function(...)
        if not real then
            require('lexiftool.perl.eval')
            real = perl[name]
        end
        return real(...)
    end
end
do
    -- A code that is only a decimal integer literal (ProcessBinaryData's
    -- Format count, `string[4]`, is the common case on a plain read) needs
    -- no interpreter: eval gives the literal's integer, with no warning and
    -- no other effect. Taken conservatively: digits only, no sign, blanks,
    -- `_`, `.`, exponent or radix prefix, no leading 0 (octal in Perl) other
    -- than "0" itself, at most 18 digits (always a Lua integer, as in the
    -- interpreter); and only with no options. Anything else goes to eval.
    local stub = evalStub('eval')
    local find = string.find
    perl.eval = function(code, vars, funcs, outer, opts)
        if type(code) == 'string' and opts == nil and #code <= 18
                and (code == '0' or find(code, '^[1-9][0-9]*$')) then
            return tonumber(code)
        end
        return stub(code, vars, funcs, outer, opts)
    end
end
perl.setArg = evalStub('setArg')
perl.unsupported = evalStub('unsupported')

return perl
