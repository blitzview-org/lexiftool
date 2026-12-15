--------------------------------------------------------------------------------
-- File:         lexiftool/perl/eval.lua
--
-- Description:  Perl facade (lexiftool/perl.lua), eval part: eval STRING, an
--               interpreter for the subset of Perl that exiftool's user code
--               (-if, advanced formatting, config conversions) uses.
--------------------------------------------------------------------------------

-- Frequently used library functions as local aliases (see lexiftool/perl.lua).
local sbyte = string.byte
local schar = string.char
local srep = string.rep
local smatch = string.match
local sfind = string.find
local sformat = string.format
local ssub = string.sub
local sgsub = string.gsub
local sgmatch = string.gmatch
local tconcat = table.concat
local tsort = table.sort
local tremove = table.remove
local tunpack = table.unpack
local tpack = table.pack
local mtype = math.type
local mtointeger = math.tointeger

local core = require('lexiftool.perl.core')
local numeric = require('lexiftool.perl.numeric')
local perl = core.perl
local isCarray = core.isCarray
local asciiLower, asciiUpper = core.asciiLower, core.asciiUpper
local ARef, PerlHash, ElemRef = core.ARef, core.PerlHash, core.ElemRef
local UV, PerlDie, perlStr = numeric.UV, numeric.PerlDie, numeric.perlStr
local NUM_OPS, looksLikeNumber = numeric.NUM_OPS, numeric.looksLikeNumber
local toIV = numeric.toIV
local swapWarnAt, swapWarnTrap = numeric.swapWarnAt, numeric.swapWarnTrap
local lpcre = require('lpcre')
local lpcreFind = lpcre.find
local lpcreNew = lpcre.new

-- Perl eval STRING, for the places exiftool evaluates Perl code typed by
-- the user: the -if condition (after InsertTagValues has replaced the tags
-- by `$info{'TAG'}` variables), the advanced formatting expressions
-- "${TAG;EXPR}" (code that edits $_) and the conversion strings of config
-- files.  Lua cannot run Perl, so this is an interpreter for the part of
-- the language such code uses:
--   terms      numbers (Perl's literals: 1_000, 1.5, .5, 5., 1e3, 0x1F,
--              0b101, 0o17 and 017 octal, 0x1.8p1; see scanNum below),
--              '...', "...", q(...), qq(...) and qw(...) strings
--              (the double-quoted ones interpolating $name, ${name},
--              $name{key}, $$name{key}, $name[N], $1.., $& and @name, with
--              the case modifiers \U \L \F \Q \E \u \l, and any longer
--              variable expression -- $a[$i], $h{a}{b}, $r->[0], @$r, @{...},
--              $#a -- compiled as code), $name, @name, %name, the elements
--              $name[EXPR] and $name{KEY} (a bareword alone is the key), the
--              slices @name[LIST] and @name{LIST}, $#name, the capture
--              variables $1..$N and $& of the last successful match, undef,
--              ( ... ), (LIST) and the list slice (LIST)[INDEXES], `my $x`,
--              `my @a`, `my %h`, `my ($x, @a, %h, undef)` (variables of this
--              eval), function calls NAME(...) or NAME LIST (NAME may be
--              package-qualified, A::B::NAME), method calls $obj->Name(ARGS),
--              class method calls A::B->Name(ARGS) and `new A::B(ARGS)`,
--              `do BLOCK`, a bare /re/ (matches $_; in list context the
--              captures, with /g all matches), s/re/repl/flags (also /r, and
--              /e: the replacement is code), tr/a/b/flags and y/a/b/flags (on
--              $_, or on a variable bound with =~); a pattern interpolates
--              like a double-quoted string (a '$' before ')' or '|' or at
--              the end is the anchor), a replacement too, per match
--   references \$x (the box { ref = 'SCALAR', value } the variable lives in
--              from then on), \@a and \%h, \$h{key} (a box that reads and
--              writes the element), [LIST] and {LIST} (anonymous arrays and
--              hashes), the dereferences $$r, ${EXPR}, @$r, @{EXPR}, %$r,
--              %{EXPR}, $#$r, $$r[I], $$r{K}, ${EXPR}[I], $r->[I], $r->{K}
--              and chains of subscripts (the arrow optional between two),
--              with Perl's autovivification and the errors of `use strict
--              refs`; an array reference is { arr = ARRAY } (ARef), a hash
--              the code makes a table with the metatable PerlHash, and a
--              Lua sequence or table of the caller's stands for an array or
--              hash reference -- what the code returns or passes to the
--              caller's functions gets the port's shapes back (EV.export)
--   operators  ++ -- ** ! unary - + \ =~ !~ (with /re/flags or
--              m<d>re<d>flags) * / % x + - . << >> < > <= >= lt gt le ge
--              == != <=> eq ne cmp & | ^ && || // .. ?: = .= += -= *= /=
--              **= ||= &&= //= , => not and or xor -- with Perl's
--              precedence, short-circuit evaluation and scalar/list context
--              (an array in scalar context is its count, a literal list its
--              last element; `..` and (LIST) x N are lists in list context)
--   statements separated by ';', each with an optional `if COND`, `unless
--              COND`, `for LIST`, `while COND` or `until COND` modifier
--              (`do BLOCK while COND` runs the block first), the block forms
--              `if (COND) {...} elsif (COND) {...} else {...}`, `unless
--              (COND) {...}`, `{...}`, and the loops `for`/`foreach [my]
--              [$var] (LIST) {...}` (the variable aliases each element, as
--              does $_ in map, grep and the modifier), `for (INIT; COND;
--              STEP) {...}`, `while (COND) {...}`, `until (COND) {...}`,
--              with `next` and `last` (also `next LABEL` for a loop with
--              `LABEL:`); `return EXPR` ends the code with that value, else
--              the value is that of the last statement
--   builtins   defined length lc uc lcfirst ucfirst int abs ord chr hex
--              oct sqrt exp log sin cos atan2 ref quotemeta scalar substr
--              index rindex sprintf join split push unshift shift pop
--              splice reverse rand srand (Perl's drand48) time localtime
--              gmtime pack unpack chomp chop exists delete die warn, sort
--              LIST and sort BLOCK LIST ($a/$b), map and grep (BLOCK LIST
--              and EXPR, LIST), keys, values and each (in Perl's string
--              order: Perl's own is unpredictable), require (through the
--              caller's CORE::GLOBAL::require), plus the functions in funcs
--              (exiftool's End/EndDir, DateFmt, ShiftTime, NoDups, SetTags,
--              the Image::ExifTool functions)
--   warnings   those of `perl -w` (exiftool's), through perl.warn with
--              Perl's text: "Use of uninitialized value NAME in OP" for an
--              undef operand (named as Perl's find_uninit_var does: the
--              variable when it is the only non-constant operand, else when
--              it exists, never an element reached through a reference)
--              and "Argument "..." isn't numeric in OP"; boolean context,
--              defined, length, .= += -= ||= &&= //= and ++/-- take undef
--              silently, as in Perl; and at compile time, before the code
--              runs, "Useless use of WHAT in void context" for a statement
--              whose value is thrown away (see voidUse below), "Found = in
--              conditional" and "Scalar value @a[...] better written as
--              $a[...]"
--   not done   sub, local, our, eval, wantarray, redo, goto, code
--              references, @_, the flip-flop .. in scalar context, \(LIST),
--              v-strings (1.2.3),
--              file and system functions, print -- reported as unsupported
--              (below); the `use strict` check of undeclared variables is
--              not made; an undef stored in a hash or array element does
--              not exist in Lua (the key is absent, the element a hole)
-- The code is compiled once (compileEval) and the compiled form kept by
-- code text and options, for the next eval of the same code -- -if runs one
-- condition for every file.
-- Inputs: 0) code, 1) variables by name (a scalar, or a hash table for
--         $name{key} and $$name{key}, or a sequence for @name -- with `n`
--         when it may have holes; assignments and s///, tr/// write back
--         into this table, so the caller reads the new $_ as vars._ -- `my`
--         variables stay inside the eval),
--         2) functions by name (a name that is not a builtin is looked up
--         here, package-qualified ones included -- a table with an
--         __index resolves a package's functions, see ExifTool.evalFuncs;
--         they may assign to their arguments with perl.setArg),
--         3) optional last successful match of the caller's scope, as
--         { $1, $2, ..., amp = $& }: Perl's capture variables are
--         dynamically scoped, so the code sees the caller's until it
--         matches itself (a failed match changes nothing),
--         4) optional options: `void` (the eval runs in void context, so
--         the value of the last statement is thrown away -- otherwise it is
--         taken in scalar context) and `globals` (the set of variable names
--         that are package variables in the caller, for the void-context
--         warning; the others count as `my` variables)
-- Returns: the value of the last statement or of `return` (in scalar
--          context, as the port's shapes: EV.export); dies
--          (perl.die) with Perl's message for a syntax error ("syntax error
--          at (eval 1) line 1, near ...") and with "Perl syntax unsupported
--          in lexiftool: WHAT (near "...") at (eval 1) line 1." for valid
--          Perl outside this subset -- the die object then carries
--          `unsupported` (perl.isUnsupported), so a caller can say so
--          loudly instead of treating it as an ordinary failed eval
local PerlList = {}     -- metatable of a list value: split, (A, B), @array
local function newList(t, n, literal)
    t.n = n or #t
    t.literal = literal     -- (a literal list: the comma operator's value)
    return setmetatable(t, PerlList)
end
-- scalar context: an array or a function's list gives its count, a literal
-- list its last element (Perl's comma operator)
local function sc(v)
    if getmetatable(v) ~= PerlList then return v end
    if v.literal then return v[v.n] end
    return v.n
end
-- list context: append the elements of v to the list out
local function flatInto(out, v)
    if getmetatable(v) == PerlList then
        for i = 1, v.n do
            out.n = out.n + 1
            out[out.n] = v[i]
        end
    else
        out.n = out.n + 1
        out[out.n] = v
    end
    return out
end
-- (a number truncated toward zero, as an integer where it fits)
local function trunc(n)
    if getmetatable(n) == UV then return n end
    n = n < 0 and math.ceil(n) or math.floor(n)
    return math.tointeger(n) or n
end
-- (op: the operator a non-numeric string warns about, see perl.num)
local function intVal(v, op)
    local n = perl.num(v, op)
    -- (a UV is above every IV: pp_substr's "pos1_is_uv")
    if getmetatable(n) == UV then return math.maxinteger end
    n = n < 0 and math.ceil(n) or math.floor(n)
    return math.tointeger(n) or 0
end
-- (what all compiled codes share: the metatables of a scalar variable that a
--  reference aliases -- { cell = box }, the box `\$name` gave out holds the
--  variable's value -- and of a loop control or return, raised as an error
--  object -- { ctl = 'next'|'last'|'return', label = LABEL, value = VALUE };
--  the array references by array, so that the same array gives the same one)
local EV = { Alias = {}, Ctl = {}, arefs = setmetatable({}, { __mode = 'kv' }),
             iters = setmetatable({}, { __mode = 'k' }) }
-- the reference to the array t
function EV.aref(t)
    local r = EV.arefs[t]
    if not r then
        r = setmetatable({ arr = t }, ARef)
        EV.arefs[t] = r
    end
    return r
end
-- the number of elements of an array: a PerlList, or a sequence of the
-- caller's (which gives its length as `n`, table.pack's way, when it may
-- have holes)
function EV.alen(t)
    if getmetatable(t) == PerlList then return t.n end
    local n = rawget(t, 'n')
    if mtype(n) == 'integer' then return n end
    return #t
end
-- a value as it leaves the code (the eval's value, an argument of the
-- caller's functions): an array reference and a hash the code made become
-- the port's shapes for them, a Lua sequence and a plain table
function EV.export(v, memo)
    if type(v) ~= 'table' then return v end
    local mt = getmetatable(v)
    if mt ~= ARef and mt ~= PerlHash then return v end
    if mt == ARef and getmetatable(v.arr) ~= PerlList then return v.arr end
    memo = memo or {}
    local out = memo[v]
    if out then return out end
    out = {}
    memo[v] = out
    if mt == ARef then
        local a = v.arr
        for i = 1, a.n do out[i] = EV.export(a[i], memo) end
    else
        for k, x in pairs(v) do out[k] = EV.export(x, memo) end
    end
    return out
end
local EVAL_FUNCS = {
    defined = function(v) return v ~= nil and 1 or '' end,
    length = function(v) return perl.length(v) end,
    lc = function(v) return perl.lc(v) end,
    uc = function(v) return perl.uc(v) end,
    lcfirst = function(v) return perl.lcfirst(v) end,
    ucfirst = function(v) return perl.ucfirst(v) end,
    int = function(v) return perl.int(v) end,
    abs = function(v) return perl.abs(v) end,
    ord = function(v) return perl.ord(perlStr(v)) end,
    chr = function(v) return perl.chr(perl.num(v, 'chr')) end,
    hex = function(v) return perl.hex(perlStr(v)) end,
    oct = function(v) return perl.oct(perlStr(v)) end,
    sqrt = function(v)
        local n = numeric.fnum(v, 'sqrt')
        if n < 0 then perl.die("Can't take sqrt of " .. perl.sprintf('%g', n) .. ' at (eval 1) line 1.\n') end
        return math.sqrt(n)
    end,
    exp = function(v) return perl.exp(v) end,
    log = function(v) return perl.log(v) end,
    scalar = function(v) return v end,  -- (the argument is evaluated in scalar context)
    substr = function(s, off, len)
        s = perlStr(s)
        off = intVal(off, 'substr')
        if len ~= nil then len = intVal(len, 'substr') end
        -- (beyond either end of the string: undef and a warning, as
        --  Perl_translate_substr_offsets decides)
        local n = #s
        if off < 0 and n > 0 then off = off + n end
        if off > n then
            perl.warn('substr outside of string')
            return nil
        end
        local off2
        if len == nil then
            off2 = n
        elseif len < 0 then
            off2 = n + len
        elseif off < 0 then
            off2 = off + len
        else
            off2 = off + len < n and off + len or n
        end
        if off2 < 0 then
            if off < 0 then
                perl.warn('substr outside of string')
                return nil
            end
            off2 = 0
        elseif off < 0 then
            off = 0
        end
        if off2 < off then off2 = off end
        if off2 > n then off2 = n end
        return ssub(s, off + 1, off2)
    end,
    index = function(s, t, p) return perl.index(s, t, p ~= nil and intVal(p, 'index') or nil) end,
    rindex = function(s, t, p) return perl.rindex(s, t, p ~= nil and intVal(p, 'rindex') or nil) end,
    sprintf = function(fmt, ...) return perl.sprintf(fmt, ...) end,
    join = function(sep, ...)
        local t = tpack(...)
        local list = {}
        for i = 1, t.n do list[i] = t[i] == nil and '' or t[i] end
        return perl.join(sep, list)
    end,
    rand = function(n) return perl.rand(n) end,
    srand = function(...)
        -- (an undef argument seeds as Perl's SvPV of undef: '')
        if select('#', ...) > 0 then return perl.srand((...) == nil and '' or (...)) end
        return perl.srand()
    end,
    -- (an object: the class its metatable names as __perlClass, the
    --  package Perl blesses it into)
    ref = function(v)
        local r = perl.ref(v)
        if r == 'HASH' then
            local mt = getmetatable(v)
            if type(mt) == 'table' and rawget(mt, '__perlClass') then return mt.__perlClass end
        end
        return r
    end,
    quotemeta = function(v) return perl.quotemeta(v) end,
    sin = function(v) return perl.sin(v) end,
    cos = function(v) return perl.cos(v) end,
    atan2 = function(y, x) return perl.atan2(y, x) end,
    time = function() return perl.time() end,
    pack = function(fmt, ...) return perl.pack(perlStr(fmt), ...) end,
    -- (in list context all the values, in scalar context the first one)
    unpack = function(fmt, data)
        if type(data) ~= 'string' and type(data) ~= 'userdata' then data = perlStr(data) end
        return perl.unpack(perlStr(fmt), data)
    end,
}
-- (named unary operators: an argument without parentheses binds tighter
--  than a comparison, `length $x == 5` is `length($x) == 5`; without an
--  argument they act on $_)
local EVAL_NAMED_UNARY = { defined = 1, length = 1, lc = 1, uc = 1, lcfirst = 1,
                           ucfirst = 1, int = 1, abs = 1, ord = 1, chr = 1, hex = 1,
                           oct = 1, sqrt = 1, exp = 1, log = 1, rand = 1, srand = 1,
                           ref = 1, quotemeta = 1, sin = 1, cos = 1, scalar = 1 }
-- (the named unary operators that do not default to $_: rand is rand(1),
--  srand seeds unpredictably)
local EVAL_NO_DEFAULT = { rand = 1, srand = 1, scalar = 1 }
-- (list operators: their arguments are flattened, and without parentheses
--  they take everything up to the next low-precedence operator)
local EVAL_LIST_OPS = { sprintf = 1, join = 1, atan2 = 1, pack = 1, unpack = 1 }
-- (the builtins that warn "Use of uninitialized value ... in NAME" for an
--  undef argument, under the name Perl gives them; defined, length and
--  scalar take undef silently)
local EVAL_UNINIT = { lc = 'lc', uc = 'uc', lcfirst = 'lcfirst', ucfirst = 'ucfirst', int = 'int',
                      abs = 'abs', ord = 'ord', chr = 'chr', hex = 'hex', oct = 'oct', sqrt = 'sqrt',
                      exp = 'exp', log = 'log', substr = 'substr', index = 'index', rindex = 'rindex',
                      sprintf = 'sprintf', join = 'join or string', rand = 'rand', srand = 'srand',
                      quotemeta = 'quotemeta', sin = 'sin', cos = 'cos', atan2 = 'atan2', pack = 'pack',
                      unpack = 'unpack' }
-- (the builtins' names in "Useless use of NAME in void context"; scalar,
--  rand and srand do not warn there)
local EVAL_VOID = { defined = 'defined operator', length = 'length', lc = 'lc', uc = 'uc',
                    lcfirst = 'lcfirst', ucfirst = 'ucfirst', int = 'int', abs = 'abs', ord = 'ord',
                    chr = 'chr', hex = 'hex', oct = 'oct', sqrt = 'sqrt', exp = 'exp', log = 'log',
                    substr = 'substr', index = 'index', rindex = 'rindex', sprintf = 'sprintf',
                    join = 'join or string', ref = 'reference-type operator', quotemeta = 'quotemeta',
                    sin = 'sin', cos = 'cos', atan2 = 'atan2', time = 'time', pack = 'pack',
                    unpack = 'unpack' }
-- (the builtins Perl folds at compile time when their arguments are
--  constants)
local EVAL_FOLD = { length = 1, lc = 1, uc = 1, lcfirst = 1, ucfirst = 1, int = 1, abs = 1,
                    ord = 1, chr = 1, hex = 1, oct = 1, sqrt = 1, exp = 1, log = 1, sprintf = 1,
                    join = 1, quotemeta = 1, sin = 1, cos = 1, atan2 = 1, pack = 1 }
-- (the functions behind the case modifiers of a double-quoted string)
local EVAL_CASE_FUNC = { U = 'uc', L = 'lc', Q = 'quotemeta', F = 'fc', u = 'ucfirst', l = 'lcfirst' }
-- Perl keywords and builtins this interpreter does not do (named in the
-- "unsupported" message rather than reported as unknown functions)
local EVAL_UNSUPPORTED = {
    ['local'] = 'local', our = 'our', sub = 'sub', eval = 'eval', redo = 'redo', ['goto'] = 'goto',
    print = 'print', printf = 'printf', say = 'say', wantarray = 'wantarray', use = 'use',
    no = 'no', package = 'package', pos = 'pos', lock = 'lock', fc = 'fc', crypt = 'crypt',
    vec = 'vec', bless = 'bless', study = 'study', exit = 'exit', sleep = 'sleep', kill = 'kill',
    fork = 'fork', wait = 'wait', waitpid = 'waitpid', system = 'system', exec = 'exec',
    open = 'open', close = 'close', chdir = 'chdir', mkdir = 'mkdir', rmdir = 'rmdir',
    unlink = 'unlink', rename = 'rename', link = 'link', symlink = 'symlink',
    readlink = 'readlink', stat = 'stat', lstat = 'lstat', chmod = 'chmod', chown = 'chown',
    utime = 'utime', glob = 'glob', opendir = 'opendir', readdir = 'readdir',
    closedir = 'closedir', binmode = 'binmode', eof = 'eof', fileno = 'fileno', getc = 'getc',
    read = 'read', seek = 'seek', tell = 'tell', sysread = 'sysread', syswrite = 'syswrite',
    sysopen = 'sysopen', select = 'select', caller = 'caller', format = 'format',
    write = 'write', alarm = 'alarm', umask = 'umask', times = 'times', state = 'state',
}
-- binary operators: precedence (higher binds tighter) and associativity
-- ('L'eft, 'R'ight, 'N'on-associative), as in perlop
-- (assignment sits between `not` (3) and ?: (4), the comma operator
--  between `not` and assignment, see perlop)
local EVAL_BIN = {
    ['or'] = { 1, 'L' }, ['xor'] = { 1, 'L' }, ['and'] = { 2, 'L' },
    [','] = { 3.2, 'L' }, ['=>'] = { 3.2, 'L' },
    ['='] = { 3.5, 'R' }, ['.='] = { 3.5, 'R' }, ['+='] = { 3.5, 'R' },
    ['-='] = { 3.5, 'R' }, ['*='] = { 3.5, 'R' }, ['/='] = { 3.5, 'R' },
    ['**='] = { 3.5, 'R' }, ['||='] = { 3.5, 'R' }, ['&&='] = { 3.5, 'R' },
    ['//='] = { 3.5, 'R' },
    ['?'] = { 4, 'R' },
    ['..'] = { 4.5, 'N' },
    ['||'] = { 5, 'L' }, ['//'] = { 5, 'L' }, ['&&'] = { 6, 'L' },
    ['|'] = { 6.4, 'L' }, ['^'] = { 6.4, 'L' }, ['&'] = { 6.7, 'L' },
    ['=='] = { 7, 'N' }, ['!='] = { 7, 'N' }, ['<=>'] = { 7, 'N' },
    ['eq'] = { 7, 'N' }, ['ne'] = { 7, 'N' }, ['cmp'] = { 7, 'N' },
    ['<'] = { 8, 'N' }, ['>'] = { 8, 'N' }, ['<='] = { 8, 'N' }, ['>='] = { 8, 'N' },
    ['lt'] = { 8, 'N' }, ['gt'] = { 8, 'N' }, ['le'] = { 8, 'N' }, ['ge'] = { 8, 'N' },
    ['<<'] = { 9.5, 'L' }, ['>>'] = { 9.5, 'L' },
    ['+'] = { 10, 'L' }, ['-'] = { 10, 'L' }, ['.'] = { 10, 'L' },
    ['*'] = { 11, 'L' }, ['/'] = { 11, 'L' }, ['%'] = { 11, 'L' }, ['x'] = { 11, 'L' },
    ['=~'] = { 12, 'L' }, ['!~'] = { 12, 'L' },
    ['**'] = { 14, 'R' },
}
-- (compound assignments: the binary operator they apply)
local EVAL_ASSIGN_OP = { ['.='] = '.', ['+='] = '+', ['-='] = '-', ['*='] = '*', ['/='] = '/',
                         ['**='] = '**', ['||='] = '||', ['&&='] = '&&', ['//='] = '//' }
-- (longest first, so that `**=` is not read as `**` and `=`)
local EVAL_OPS = { '...', '<=>', '**=', '||=', '&&=', '//=', '**', '=~', '!~', '==', '!=', '<=', '>=',
                   '=>', '&&', '||', '//', '->', '++', '--', '.=', '+=', '-=', '*=', '/=',
                   '<<', '>>', '..', '+', '-', '*', '/', '%', '.', '<', '>', '!', '?', ':', '(', ')',
                   ',', ';', '=', '&', '|', '^', '[', ']', '{', '}' }
-- (token kinds after which a '/' is the division operator, not a regex)
local EVAL_TERM_END = { num = 1, str = 1, istr = 1, var = 1, [')'] = 1, [']'] = 1,
                        regex = 1, array = 1, hash = 1, qw = 1, lastidx = 1, aderef = 1 }
local EVAL_CLOSE = { ['('] = ')', ['['] = ']', ['{'] = '}', ['<'] = '>' }
local EVAL_ESC = { n = '\n', t = '\t', r = '\r', ['0'] = '\0', a = '\a', b = '\b', e = '\27', f = '\f' }
local function evalDie(code, pos)
    perl.die('syntax error at (eval 1) line 1, near "' .. ssub(code, pos, pos + 9) .. '"\n')
end
local function evalUnsupported(code, pos, what)
    local near = ssub(code, pos, pos + 19)
    error(setmetatable({ msg = 'Perl syntax unsupported in lexiftool: ' .. what .. ' (near "' ..
                           near .. '") at (eval 1) line 1.\n', unsupported = what }, PerlDie), 0)
end
local function boolVal(b) if b then return 1 end return '' end
-- Perl's numeric literals (toke.c's scan_num): the value and length of the
-- one at code[pos], or nil when none starts there.  Decimal: digits with an
-- optional fraction (`5.`, `.5`; not the `.` of `1..3`) and exponent (`1e3`,
-- `1e-3`), an integer while it fits 64 bits unsigned, else a double, and a
-- double with a fraction or exponent.  Hexadecimal `0x1F`, binary `0b101`,
-- octal `0o17` or with a leading 0, `017`: an integer up to 2^64-1, a double
-- beyond; with a binary exponent (`0x1.8p1`) a hexadecimal floating point
-- double.  Underscores are dropped anywhere in the digits (where Perl warns
-- "Misplaced _ in number" the port does not, nor about overflow); a digit
-- the base does not have (`08`, `0b2`) or a prefix without digits (`0x`)
-- dies with Perl's compile error.  A second fraction (`1.2.3`) is a
-- v-string: unsupported.
local RADIX_BASE = { x = 16, X = 16, b = 2, B = 2, o = 8, O = 8 }
local RADIX_NAME = { [16] = 'hexadecimal', [2] = 'binary', [8] = 'octal' }
local RADIX_CLASS = { [16] = '0-9A-Fa-f', [2] = '01', [8] = '0-7' }
local RADIX_BITS = { [16] = 4, [2] = 1, [8] = 3 }
local function scanNum(code, pos)
    local c, c2 = ssub(code, pos, pos), ssub(code, pos + 1, pos + 1)
    local base, i
    if c == '0' and RADIX_BASE[c2] then
        base, i = RADIX_BASE[c2], pos + 2
    elseif c == '0' and sfind(c2, '^[0-9_]') then
        base, i = 8, pos    -- (a leading 0: octal)
    end
    if base then
        local cls = RADIX_CLASS[base]
        local int = smatch(code, '^[' .. cls .. '_]*', i)
        local e = i + #int
        local bad = base ~= 16 and smatch(code, '^[0-9]', e)
        if bad then
            perl.die('Illegal ' .. RADIX_NAME[base] .. " digit '" .. bad .. "' at (eval 1) line 1, at end of line\n")
        end
        -- a binary exponent, with an optional fraction before it: floating point
        local frac = smatch(code, '^%.([' .. cls .. '][' .. cls .. '_]*)', e) or smatch(code, '^%.()[pP]', e) and ''
        local j = frac and e + 1 + #frac or e
        local exp = smatch(code, '^[pP]([-+]?%d[0-9_]*)', j)
        if not exp then frac = nil end
        local digits = sgsub(int, '_', '') .. sgsub(frac or '', '_', '')
        if digits == '' then
            perl.die('No digits found for ' .. RADIX_NAME[base] .. ' literal at (eval 1) line 1, near "' ..
                     ssub(code, pos, pos + 9) .. '"\n')
        end
        if not exp then return numeric.radixValue(digits, base), e - pos end
        local n = 0.0
        for k = 1, #digits do n = n * base + tonumber(ssub(digits, k, k), 16) end
        local shift = tonumber((sgsub(exp, '_', ''))) - RADIX_BITS[base] * #sgsub(frac or '', '_', '')
        if n ~= 0 then n = n * 2.0 ^ shift end
        return n, j + 1 + #exp - pos
    end
    local int = smatch(code, '^%d[0-9_]*', pos)
    if not int then
        if c ~= '.' or not sfind(c2, '^%d') then return nil end
        int = ''
    end
    local j = pos + #int
    local frac
    if ssub(code, j, j) == '.' and ssub(code, j + 1, j + 1) ~= '.' then
        frac = smatch(code, '^%.([0-9_]*)', j)
        j = j + 1 + #frac
        if sfind(code, '^%.%d', j) then evalUnsupported(code, pos, 'v-string') end
    end
    local exp = smatch(code, '^[eE]_?[-+]?[0-9_]*', j)
    if exp and not sfind(exp, '%d') then exp = nil end
    if not frac and not exp then return numeric.radixValue(sgsub(int, '_', ''), 10), j - pos end
    local str = int .. (frac and '.' .. frac or '') .. (exp and 'e' .. smatch(exp, '^.(.*)') or '')
    return perl.num((sgsub(str, '_', ''))), j + (exp and #exp or 0) - pos
end
-- Raises perl.eval's "Perl syntax unsupported in lexiftool: WHAT" error (see
-- perl.isUnsupported), for a function perl.eval calls that meets Perl it
-- cannot do (the require of a Perl module).
function perl.unsupported(what)
    error(setmetatable({ msg = 'Perl syntax unsupported in lexiftool: ' .. what .. ' at (eval 1) line 1.\n',
                         unsupported = what }, PerlDie), 0)
end
-- (assigns to argument k of the function perl.eval is calling, see perl.setArg)
local argAlias
-- Perl `$_[N] = VALUE` in a function that perl.eval calls (one of its funcs):
-- @_ aliases the caller's arguments, so this assigns to the variable passed
-- as argument N (0-based; Shift.pl's ShiftTime($val, $shift) shifts $val in
-- place this way).  Dies "Modification of a read-only value attempted" for
-- an argument that is not a variable, as Perl does.
function perl.setArg(n, val)
    if not argAlias then error('perl.setArg: not called from code perl.eval runs', 2) end
    argAlias(n, val)
end
local function cmpNum(a, b)
    if a < b then return -1 elseif a > b then return 1 end
    return 0
end
local function cmpStr(a, b)
    return perl.cmp(a, b)
end
-- Compiles the code for perl.eval: parses it into closures and returns the
-- function that runs them, run(vars, funcs, outer) -- the state of one run
-- (the caller's variables and functions, the `my` variables, the captures)
-- lives in upvalues that run sets and restores, so a compiled code runs any
-- number of times, and recursively.  Inputs: 0) code, 1) the functions
-- (only which names exist matters here: funcNames records them, since a
-- name that is neither a builtin nor a function is unsupported), 2) the
-- options (void, globals), 3) the list that takes the compile-time warnings
-- (perl.eval issues them at each run, as Perl compiles the string at each
-- eval), 4) the table that takes the function names looked up
local function compileEval(code, funcs, opts, compileWarns, funcNames)
    local globals = opts and opts.globals
    local vars = {}         -- (the caller's variables: set by run)
    local pos, n = 1, #code
    local tok, tokVal       -- current token kind and value
    local tokPos            -- where the current token starts
    local lastKind          -- kind of the previous token (regex or division?)
    local lex, declared = {}, {}    -- `my` variables ('@name' for an array)
    local caps = {}         -- $1, $2, ... of the last successful match
    local lastMatch         -- $&, the text it matched
    local function unsupported(what, at) evalUnsupported(code, at or tokPos or pos, what) end
    -- tokenizer ...........................................................
    local function skipWs()
        while true do
            pos = smatch(code, '^[ \t\n\r\f\v]*()', pos)
            if ssub(code, pos, pos) ~= '#' then return end
            pos = (sfind(code, '\n', pos, true) or n) + 1
        end
    end
    -- read a delimited part starting after the opening delimiter
    local function delimited(open)
        local close = EVAL_CLOSE[open] or open
        local buf, depth = {}, 0
        while pos <= n do
            local c = ssub(code, pos, pos)
            if c == '\\' and pos < n then
                buf[#buf + 1] = ssub(code, pos, pos + 1)
                pos = pos + 2
            elseif c == close and depth == 0 then
                pos = pos + 1
                return tconcat(buf)
            else
                if open ~= close then
                    if c == open then depth = depth + 1 elseif c == close then depth = depth - 1 end
                end
                buf[#buf + 1] = c
                pos = pos + 1
            end
        end
        evalDie(code, pos)
    end
    -- read the two parts of s/// or tr/// after the operator name (an
    -- escaped delimiter is the plain character; bracketing delimiters have
    -- a second bracketed part, which may follow after whitespace)
    local function twoParts()
        local d = ssub(code, pos, pos)
        pos = pos + 1
        local a, b
        if EVAL_CLOSE[d] then
            a = delimited(d)
            pos = smatch(code, '^[ \t\n\r\f\v]*()', pos)
            local d2 = ssub(code, pos, pos)
            if not EVAL_CLOSE[d2] then evalDie(code, pos) end
            pos = pos + 1
            b = delimited(d2)
        else
            a = delimited(d)
            b = delimited(d)
            local esc = '\\' .. d
            a = sgsub(a, esc:gsub('[!-/:-@[-`{-~]', '%%%0'), function() return d end)
            b = sgsub(b, esc:gsub('[!-/:-@[-`{-~]', '%%%0'), function() return d end)
        end
        local fl = smatch(code, '^[A-Za-z]*', pos)
        pos = pos + #fl
        return a, b, fl
    end
    local function nextTok()
        skipWs()
        lastKind = tok
        tokPos = pos
        if pos > n then tok, tokVal = 'eof', nil return end
        local c = ssub(code, pos, pos)
        -- a regex where a term is expected (after =~ or !~, or at the start
        -- of a statement or operand: not after a term)
        if c == '/' and not EVAL_TERM_END[lastKind] then
            pos = pos + 1
            local re = delimited('/')
            local fl = smatch(code, '^[A-Za-z]*', pos)
            pos = pos + #fl
            tok, tokVal = 'regex', { re, fl }
            return
        end
        -- a number (where an operator is expected, `.5` is `. 5`)
        if sfind(c, '^%d') or (c == '.' and not EVAL_TERM_END[lastKind]) then
            local val, len = scanNum(code, pos)
            if val ~= nil then
                pos = pos + len
                tok, tokVal = 'num', val
                return
            end
        end
        if c == "'" then
            pos = pos + 1
            local str = delimited("'")
            tok, tokVal = 'str', (sgsub(str, "\\([\\'])", '%1'))
            return
        end
        if c == '"' then
            pos = pos + 1
            tok, tokVal = 'istr', delimited('"')
            return
        end
        if c == '$' then
            -- $1, $2, ...: the captures of the last successful match
            local digits = smatch(code, '^%$(%d+)', pos)
            if digits then
                pos = pos + 1 + #digits
                tok, tokVal = 'var', { k = 'cap', cap = tonumber(digits) }
                return
            end
            -- $&: the text the last successful match matched
            if ssub(code, pos, pos + 1) == '$&' then
                pos = pos + 2
                tok, tokVal = 'var', { k = 'amp', amp = true }
                return
            end
            local c2 = ssub(code, pos + 1, pos + 1)
            if c2 == '#' then
                -- $#name, $#$name and $#{EXPR}: the last index of an array
                local deref, name = smatch(code, '^%$#(%$?)([A-Za-z_][A-Za-z0-9_]*)', pos)
                if name then
                    pos = pos + 2 + #deref + #name
                    tok, tokVal = 'lastidx', { name, deref = deref ~= '' or nil }
                    return
                end
                if ssub(code, pos + 2, pos + 2) == '{' then
                    pos = pos + 2
                    tok, tokVal = 'lastidx', false     -- (the block follows)
                    return
                end
                unsupported('special variable $#')
            end
            if c2 == '{' then
                -- ${name} is $name, ${ EXPR } dereferences what EXPR yields
                local name, after = smatch(code, '^%${[ \t]*([A-Za-z_][A-Za-z0-9_]*)[ \t]*}()', pos)
                if name then
                    pos = after
                    tok, tokVal = 'var', { name }
                    return
                end
                pos = pos + 1
                tok, tokVal = 'sderef', nil     -- (the block follows)
                return
            end
            -- $name, and $$name (what the reference in $name refers to); a
            -- subscript after the name is the parser's
            local deref, name = smatch(code, '^%$(%$?)([A-Za-z_][A-Za-z0-9_]*)', pos)
            if not name then
                if c2 == '$' then unsupported('dereference ' .. ssub(code, pos, pos + 2) .. '...') end
                unsupported('special variable ' .. ssub(code, pos, pos + 1))
            end
            pos = pos + 1 + #deref + #name
            if ssub(code, pos, pos + 1) == '::' then unsupported('package variable') end
            tok, tokVal = 'var', { name, deref = deref ~= '' or nil }
            return
        end
        if c == '@' then
            -- @name and @$name (an array, or the array a scalar refers to),
            -- @{ EXPR } (the array EXPR refers to)
            local deref, name = smatch(code, '^@(%$?)([A-Za-z_][A-Za-z0-9_]*)', pos)
            if name then
                pos = pos + 1 + #deref + #name
                if ssub(code, pos, pos + 1) == '::' then unsupported('package variable') end
                if name == '_' and deref == '' then unsupported('@_') end
                if deref ~= '' then
                    tok, tokVal = 'aderef', name
                else
                    tok, tokVal = 'array', name
                end
                return
            end
            if ssub(code, pos + 1, pos + 1) == '{' then
                pos = pos + 1
                tok, tokVal = 'aderef', false   -- (the block follows)
                return
            end
            unsupported('array expression ' .. ssub(code, pos, pos + 1))
        end
        if not EVAL_TERM_END[lastKind] then
            -- (characters that start a term Perl has but this subset lacks)
            if c == '%' then
                -- %name and %$name (a hash, or the hash a scalar refers to),
                -- %{ EXPR } (the hash EXPR refers to)
                local deref, name = smatch(code, '^%%(%$?)([A-Za-z_][A-Za-z0-9_]*)', pos)
                if name then
                    pos = pos + 1 + #deref + #name
                    if ssub(code, pos, pos + 1) == '::' then unsupported('package variable') end
                    if smatch(code, '^[{[]', pos) then
                        unsupported('key/value slice %' .. name .. ssub(code, pos, pos))
                    end
                    tok, tokVal = 'hash', { name, deref = deref ~= '' or nil }
                    return
                end
                if ssub(code, pos + 1, pos + 1) == '{' then
                    pos = pos + 1
                    tok, tokVal = 'hderef', nil     -- (the block follows)
                    return
                end
                if smatch(code, '^%%%$', pos) then unsupported('hash expression ' .. ssub(code, pos, pos + 1)) end
            end
            if c == '&' then unsupported('&subroutine call') end
            if c == '<' then unsupported('<FILEHANDLE> or glob') end
        end
        if c == '\\' then
            pos = pos + 1
            tok, tokVal = '\\', nil
            return
        end
        if c == '~' then unsupported('~ operator') end
        if c == '`' then unsupported('`command`') end
        local word = smatch(code, '^[A-Za-z_][A-Za-z0-9_]*', pos)
        if word then
            pos = pos + #word
            -- a package-qualified name (Image::ExifTool::ConvertFileSize):
            -- one word, which the caller's funcs resolve
            while ssub(code, pos, pos + 1) == '::' do
                local part = smatch(code, '^::([A-Za-z_][A-Za-z0-9_]*)', pos)
                if not part then unsupported('package name ' .. word .. '::') end
                word = word .. '::' .. part
                pos = pos + 2 + #part
            end
            local d = ssub(code, pos, pos)
            if word == 'm' or word == 'qr' then
                if d ~= '' and not smatch(d, '[A-Za-z0-9_ \t\n\r\f\v]') then
                    if word == 'qr' then unsupported('qr// object') end
                    pos = pos + 1
                    local re = delimited(d)
                    local fl = smatch(code, '^[A-Za-z]*', pos)
                    pos = pos + #fl
                    tok, tokVal = 'regex', { re, fl }
                    return
                end
            elseif word == 'q' or word == 'qq' then
                if d ~= '' and not smatch(d, '[A-Za-z0-9_ \t\n\r\f\v=,;)]') then
                    pos = pos + 1
                    local str = delimited(d)
                    if word == 'q' then
                        tok, tokVal = 'str', (sgsub(str, '\\([\\' .. d .. (EVAL_CLOSE[d] or '') .. '])', '%1'))
                    else
                        tok, tokVal = 'istr', str
                    end
                    return
                end
            elseif word == 'qw' then
                if d ~= '' and not smatch(d, '[A-Za-z0-9_ \t\n\r\f\v=,;)]') then
                    pos = pos + 1
                    local words = {}
                    for w in sgmatch(delimited(d), '[^ \t\n\r\f\v]+') do words[#words + 1] = w end
                    tok, tokVal = 'qw', words
                    return
                end
            elseif word == 'qx' then
                -- (a command, like `...`: never run)
                if d ~= '' and not smatch(d, '[A-Za-z0-9_ \t\n\r\f\v=,;)]') then
                    unsupported('qx' .. d .. '...' .. (EVAL_CLOSE[d] or d) .. ' command')
                end
            elseif word == 's' or word == 'tr' or word == 'y' then
                if d ~= '' and not smatch(d, '[A-Za-z0-9_ \t\n\r\f\v=,;)]') then
                    local a, b, fl = twoParts()
                    tok, tokVal = word == 's' and 'subst' or 'trans', { a, b, fl }
                    return
                end
            end
            tok, tokVal = 'word', word
            return
        end
        for _, op in ipairs(EVAL_OPS) do
            if ssub(code, pos, pos + #op - 1) == op then
                if op == '...' then unsupported('... operator') end
                pos = pos + #op
                tok, tokVal = op, nil
                return
            end
        end
        unsupported("character '" .. c .. "'")
    end
    -- variables ...........................................................
    -- A variable or element is given by a descriptor; `k` says what it is:
    --   (none)    { name }            the scalar $name
    --   'h'       { name, key }       the element $name{key} of the hash %name
    --             { name, keyFn = F } (the key F yields), hkey: '%name' for
    --                                 a `my` hash
    --   'a'       { name, idx = F }   the element $name[F] of the array @name
    --   'elem'    { kind, base, key | keyFn | idx }
    --                                 an element of the array (kind 'ARRAY')
    --                                 or hash ('HASH') a reference refers
    --                                 to: base is { place = D } (the
    --                                 reference in the variable or element D,
    --                                 which an undef there becomes, as Perl
    --                                 autovivifies) or { fn = F } (the one F
    --                                 yields)
    --   'sderef'  { base }            $$name, ${EXPR}: what a SCALAR
    --                                 reference refers to
    --   'array'   { array = name }    @name
    --   'aderef'  { base }            @$name, @{EXPR}
    --   'hash'    { name, hkey }      %name
    --   'hderef'  { base }            %$name, %{EXPR}
    --   'aslice'  { array = name | base, idx = F }    @name[LIST]
    --   'hslice'  { hashD = D | base, keys = F }      @name{LIST}
    --   'lastidx' { array = name | base }             $#name
    --   'list'    { list = { descriptors } }          (A, B) and my (A, B)
    --   'skip'    {}                  undef in a list assignment
    --   'cap'     { cap = N }         $N;  'amp' { amp = true }: $&
    local Alias, Ctl, alen = EV.Alias, EV.Ctl, EV.alen
    local lvalues = setmetatable({}, { __mode = 'k' })  -- closure -> variable it reads
    local listForm = setmetatable({}, { __mode = 'k' }) -- closure -> its list-context form
    local function listOf(f) return (listForm[f] or f)() end
    local hasAlias = false      -- (compile time: the code takes a reference to a scalar variable)
    local aliasedVars = false   -- (run time: a caller's variable is aliased)
    -- (the table that holds a variable: the `my` variables, or the caller's)
    local function store(name)
        if declared[name] then return lex end
        return vars
    end
    -- the list value of @name (nil if it does not exist, unless create); a
    -- caller passes an array (exiftool's @val) as a plain sequence under its
    -- plain name
    local function getArray(name, create)
        local key = '@' .. name
        local st = store(key)
        local t = st[key]
        if t == nil and st == vars then
            local v = vars[name]
            if type(v) == 'table' and getmetatable(v) == nil and
               (v[1] ~= nil or next(v) == nil or mtype(rawget(v, 'n')) == 'integer') then
                local len = EV.alen(v)
                t = newList({ tunpack(v, 1, len) }, len)
                vars[key] = t
            end
        end
        if t == nil and create then
            t = newList({}, 0)
            st[key] = t
        end
        return t
    end
    -- the hash %name of descriptor d (nil if there is none, unless create);
    -- a caller passes a hash (exiftool's %info) under its plain name
    local function hashVar(d, create)
        local h
        if d.hkey then
            h = lex[d.hkey]
            if h == nil and create then
                h = setmetatable({}, PerlHash)
                lex[d.hkey] = h
            end
            return h
        end
        h = vars[d[1]]
        if type(h) == 'table' then return h end
        if h == nil and create then
            h = setmetatable({}, PerlHash)
            vars[d[1]] = h
        end
        return h
    end
    -- (what a reference used as KIND refers to; Perl's error for anything
    --  else -- the code runs under `use strict`, as upstream's evals do)
    local REF_NAME = { ARRAY = 'an ARRAY', HASH = 'a HASH', SCALAR = 'a SCALAR' }
    local function badRef(r, kind)
        if r == nil then
            perl.die("Can't use an undefined value as " .. REF_NAME[kind] .. ' reference at (eval 1) line 1.\n')
        end
        if type(r) ~= 'table' or getmetatable(r) == UV then
            -- (the string shown as Perl's %-32p does: at most 32 characters)
            local str = perlStr(r)
            local shown = #str > 32 and '"' .. ssub(str, 1, 32) .. '"...' or '"' .. str .. '"'
            perl.die("Can't use string (" .. shown .. ') as ' .. REF_NAME[kind] ..
                     ' ref while "strict refs" in use at (eval 1) line 1.\n')
        end
        perl.die('Not ' .. REF_NAME[kind] .. ' reference at (eval 1) line 1.\n')
    end
    local function asArray(r)
        if type(r) == 'table' then
            local mt = getmetatable(r)
            if mt == ARef then return r.arr end
            -- (a sequence of the caller's: the port's shape of an array reference)
            if mt == nil and r.ref == nil and (perl.ref(r) == 'ARRAY' or mtype(rawget(r, 'n')) == 'integer') then
                return r
            end
        end
        badRef(r, 'ARRAY')
    end
    local function asHash(r)
        if type(r) == 'table' then
            local mt = getmetatable(r)
            if mt == PerlHash then return r end
            -- (a table of the caller's that is no array, an empty one, an object)
            if mt == nil then
                if r.ref == nil and (next(r) == nil or perl.ref(r) == 'HASH') then return r end
            elseif mt ~= ARef and mt ~= UV and mt ~= PerlList and mt ~= Alias then
                return r
            end
        end
        badRef(r, 'HASH')
    end
    local function asScalar(r)
        if type(r) == 'table' and (getmetatable(r) == nil or getmetatable(r) == ElemRef) and r.ref == 'SCALAR' then
            return r
        end
        badRef(r, 'SCALAR')
    end
    local AS_REF = { ARRAY = asArray, HASH = asHash, SCALAR = asScalar }
    local NEW_REF = {
        ARRAY = function() return EV.aref(newList({}, 0)) end,
        HASH = function() return setmetatable({}, PerlHash) end,
        SCALAR = function() return { ref = 'SCALAR' } end,
    }
    local getVar, setVar
    -- the array, hash or scalar box (kind) a base refers to; create: an
    -- undef in the base's variable or element becomes a new one
    local function container(b, kind, create)
        local r
        if b.place then
            r = sc(getVar(b.place))
            if r == nil and create then
                r = NEW_REF[kind]()
                setVar(b.place, r)
            end
        else
            r = sc(b.fn())
        end
        return AS_REF[kind](r)
    end
    -- the array of an array descriptor ('array', 'aderef', and the 'aslice'
    -- and 'lastidx' ones), or nil
    local function arrayOf(d, create)
        if d.array then return getArray(d.array, create) end
        return container(d.base, 'ARRAY', create)
    end
    -- the hash of a hash descriptor ('hash', 'hderef'), or nil
    local function hashOf(d, create)
        if d.base then return container(d.base, 'HASH', create) end
        return hashVar(d.hashD or d, create)
    end
    -- the key of a hash element (an undef one warns, as Perl does)
    local varName = setmetatable({}, { __mode = 'k' })  -- closure -> function() name, exists
    local warnUninit
    local function keyOf(d)
        local key = d.key
        if key ~= nil then return key end
        if d[2] ~= nil then return d[2] end
        local v = sc(d.keyFn())
        if v == nil then
            warnUninit('hash element', varName[d.keyFn], true)
            return ''
        end
        return perlStr(v)
    end
    -- h[key], also where a table of the caller's has the number for a key
    -- that is an integer
    local function hget(h, key)
        local v = h[key]
        if v == nil and getmetatable(h) ~= PerlHash then
            local b = sbyte(key, 1)
            if b and (b <= 57 and b >= 48 or b == 45) then
                local num = mtointeger(tonumber(key))
                if num and sformat('%d', num) == key then v = h[num] end
            end
        end
        return v
    end
    -- the 0-based index of an array element (negative: from the end)
    local function indexOf(d, arr)
        local i = intVal(sc(d.idx()))
        if i < 0 then i = i + alen(arr) end
        return i
    end
    -- the value in c[k], and c[k] = val: a scalar variable a reference
    -- aliases holds its value in the box (see `\`); an array's length
    -- follows its last element
    local function cget(c, key)
        local val = c[key]
        if type(val) == 'table' and getmetatable(val) == Alias then return val.cell.value end
        return val
    end
    local function cset(c, key, val)
        local old = c[key]
        if type(old) == 'table' and getmetatable(old) == Alias then
            old.cell.value = val
        else
            c[key] = val
            if getmetatable(c) == PerlList and mtype(key) == 'integer' and key > c.n then c.n = key end
        end
        return val
    end
    -- where a scalar place is: the table and key (for an array element the
    -- 1-based index; nil for a negative index beyond the start), nil for a
    -- read-only one ($1, $&); its containers are created
    local function locate(d, create)
        local k = d.k
        if k == nil then return store(d[1]), d[1] end
        if k == 'h' then return hashVar(d, true), keyOf(d) end
        if k == 'a' then
            local arr = getArray(d[1], true)
            local i = indexOf(d, arr)
            return arr, i >= 0 and i + 1 or nil
        end
        if k == 'elem' then
            local c = container(d.base, d.kind, true)
            if d.kind == 'HASH' then return c, keyOf(d) end
            local i = indexOf(d, c)
            return c, i >= 0 and i + 1 or nil
        end
        if k == 'sderef' then return container(d.base, 'SCALAR', create), 'value' end
        return nil
    end
    -- the elements of a list as Perl assigns them to a hash
    local function fillHash(h, src, what)
        if src.n % 2 == 1 then
            perl.warn('Odd number of elements in ' .. (what or 'hash assignment') .. ' at (eval 1) line 1.\n')
        end
        for i = 1, src.n, 2 do
            local key = src[i]
            if key == nil then
                warnUninit(what or 'list assignment', nil, false)
                key = ''
            end
            h[perlStr(key)] = src[i + 1]
        end
        return h
    end
    -- replace the elements of the array arr (in place: a reference to it
    -- sees the new ones) by those of the list src
    local function fillArray(arr, src)
        local old = alen(arr)
        for i = 1, src.n do arr[i] = src[i] end
        for i = src.n + 1, old do arr[i] = nil end
        if getmetatable(arr) == PerlList then arr.n = src.n end
        return arr
    end
    -- (the keys of a hash in Perl's string order: Perl's own order is
    --  unpredictable, so this one is as good, and repeatable -- without the
    --  port's _ordered_keys_ list of a struct)
    -- (returns the key strings, and the table keys by key string)
    local function hashKeys(h)
        local list, orig = {}, {}
        if h then
            for k in pairs(h) do
                if k ~= '_ordered_keys_' then
                    local key = perlStr(k)
                    list[#list + 1] = key
                    orig[key] = k
                end
            end
        end
        return perl.sort(list, function(x, y) return perl.cmp(x, y) end), orig
    end
    -- a hash in list context: its keys and values
    local function hashList(h)
        local out = newList({}, 0)
        local list, orig = hashKeys(h)
        for _, k in ipairs(list) do
            flatInto(out, k)
            flatInto(out, h[orig[k]])
        end
        return out
    end
    local srcOf = setmetatable({}, { __mode = 'k' })    -- list copy -> the array (or { hash, keys }) it comes from
    -- the list value of an array (a copy of an array of the caller's, which
    -- remembers where its elements come from)
    local function arrayList(arr)
        if getmetatable(arr) == PerlList then return arr end
        local len = alen(arr)
        local out = newList({ tunpack(arr, 1, len) }, len)
        srcOf[out] = arr
        return out
    end
    -- read and write a variable, given its descriptor
    local GET, SET = {}, {}
    getVar = function(v)
        local k = v.k
        if k then return GET[k](v) end
        local val = store(v[1])[v[1]]
        if hasAlias and type(val) == 'table' and getmetatable(val) == Alias then return val.cell.value end
        return val
    end
    setVar = function(v, val)
        local k = v.k
        if k then return SET[k](v, val) end
        return cset(store(v[1]), v[1], sc(val))
    end
    GET.h = function(v)
        local h = hashVar(v)
        if type(h) ~= 'table' then return nil end
        return hget(h, keyOf(v))
    end
    SET.h = function(v, val)
        local h = hashVar(v, true)
        if type(h) ~= 'table' then badRef(h, 'HASH') end
        val = sc(val)
        h[keyOf(v)] = val
        return val
    end
    GET.a = function(v)
        local arr = getArray(v[1])
        if not arr then return nil end
        local i = indexOf(v, arr)
        if i < 0 then return nil end
        return arr[i + 1]
    end
    SET.a = function(v, val)
        val = sc(val)
        local arr = getArray(v[1], true)
        local i = indexOf(v, arr)
        if i < 0 then
            perl.die('Modification of non-creatable array value attempted, subscript ' ..
                     perlStr(i - alen(arr)) .. ' at (eval 1) line 1.\n')
        end
        return cset(arr, i + 1, val)
    end
    GET.elem = function(v)
        local c = container(v.base, v.kind, true)
        if v.kind == 'HASH' then return hget(c, keyOf(v)) end
        local i = indexOf(v, c)
        if i < 0 then return nil end
        return c[i + 1]
    end
    SET.elem = function(v, val)
        val = sc(val)
        local c = container(v.base, v.kind, true)
        if v.kind == 'HASH' then
            c[keyOf(v)] = val
            return val
        end
        local i = indexOf(v, c)
        if i < 0 then
            perl.die('Modification of non-creatable array value attempted, subscript ' ..
                     perlStr(i - alen(c)) .. ' at (eval 1) line 1.\n')
        end
        return cset(c, i + 1, val)
    end
    GET.sderef = function(v) return container(v.base, 'SCALAR', false).value end
    SET.sderef = function(v, val)
        val = sc(val)
        container(v.base, 'SCALAR', true).value = val
        return val
    end
    GET.cap = function(v) return caps[v.cap] end
    GET.amp = function() return lastMatch end
    SET.cap = function() perl.die('Modification of a read-only value attempted at (eval 1) line 1.\n') end
    SET.amp = SET.cap
    GET.skip = function() return nil end
    SET.skip = function() return nil end
    GET.array = function(v) return getArray(v.array) or newList({}, 0) end
    SET.array = function(v, val)
        local src = flatInto(newList({}, 0), val)
        return fillArray(getArray(v.array, true), src)
    end
    GET.aderef = function(v) return arrayList(container(v.base, 'ARRAY', false)) end
    SET.aderef = function(v, val)
        local src = flatInto(newList({}, 0), val)
        local arr = container(v.base, 'ARRAY', true)
        fillArray(arr, src)
        return arrayList(arr)
    end
    GET.hash = function(v) return hashList(hashVar(v)) end
    GET.hderef = function(v) return hashList(container(v.base, 'HASH', false)) end
    local function setHash(h, val)
        local src = flatInto(newList({}, 0), val)
        for key in pairs(h) do h[key] = nil end
        fillHash(h, src)
        return newList({}, src.n)   -- (in scalar context: the number of values)
    end
    SET.hash = function(v, val) return setHash(hashVar(v, true), val) end
    SET.hderef = function(v, val) return setHash(container(v.base, 'HASH', true), val) end
    -- (a slice: in scalar context its last element)
    GET.aslice = function(v)
        local arr = arrayOf(v, true)
        local ix = flatInto(newList({}, 0), listOf(v.idx))
        local out, len = newList({}, ix.n, true), alen(arr)
        for k = 1, ix.n do
            local i = intVal(ix[k])
            if i < 0 then i = i + len end
            if i >= 0 then out[k] = arr[i + 1] end
        end
        return out
    end
    GET.hslice = function(v)
        local h = hashOf(v, true)
        local keys = flatInto(newList({}, 0), listOf(v.keys))
        local out = newList({}, keys.n, true)
        for k = 1, keys.n do out[k] = hget(h, perlStr(keys[k])) end
        return out
    end
    SET.aslice = function(v, val)
        local src = flatInto(newList({}, 0), val)
        local arr = arrayOf(v, true)
        local ix = flatInto(newList({}, 0), listOf(v.idx))
        for k = 1, ix.n do
            local i = intVal(ix[k])
            if i < 0 then i = i + alen(arr) end
            if i < 0 then
                perl.die('Modification of non-creatable array value attempted, subscript ' ..
                         perlStr(i - alen(arr)) .. ' at (eval 1) line 1.\n')
            end
            cset(arr, i + 1, src[k])
        end
        return newList({}, src.n)
    end
    SET.hslice = function(v, val)
        local src = flatInto(newList({}, 0), val)
        local h = hashOf(v, true)
        local keys = flatInto(newList({}, 0), listOf(v.keys))
        for k = 1, keys.n do h[perlStr(keys[k])] = src[k] end
        return newList({}, src.n)
    end
    GET.lastidx = function(v)
        local arr
        if v.array then arr = getArray(v.array) else arr = container(v.base, 'ARRAY', true) end
        if not arr then return -1 end
        return alen(arr) - 1
    end
    SET.lastidx = function(v, val)
        local arr = arrayOf(v, true)
        local len, new = alen(arr), intVal(sc(val)) + 1
        if new < 0 then new = 0 end
        for i = new + 1, len do arr[i] = nil end
        if getmetatable(arr) == PerlList then arr.n = new end
        return new - 1
    end
    GET.list = function(v)
        local out = newList({}, 0, true)
        for _, d in ipairs(v.list) do flatInto(out, getVar(d)) end
        return out
    end
    -- (the places that take a list in an assignment: the rest of the values)
    local LIST_PLACE = { array = 1, aderef = 1, hash = 1, hderef = 1, aslice = 1, hslice = 1, list = 1 }
    SET.list = function(v, val)
        local src = flatInto(newList({}, 0), val)
        local i = 0
        for _, d in ipairs(v.list) do
            if d.k == 'array' or d.k == 'aderef' or d.k == 'hash' or d.k == 'hderef' then
                local rest = newList({}, 0)     -- (an array or hash takes the rest)
                for j = i + 1, src.n do flatInto(rest, src[j]) end
                setVar(d, rest)
                i = src.n
            elseif d.k == 'aslice' or d.k == 'hslice' then
                local cnt = flatInto(newList({}, 0), listOf(d.idx or d.keys)).n
                local part = newList({}, 0)
                for j = i + 1, i + cnt do flatInto(part, src[j]) end
                part.n = cnt
                setVar(d, part)
                i = i + cnt
            else
                i = i + 1
                setVar(d, src[i])
            end
        end
        return newList({}, src.n)   -- (in scalar context: the number of values)
    end
    -- void context ........................................................
    -- Perl's compile-time warning "Useless use of WHAT in void context"
    -- (op.c's scalarvoid) for a term whose value is thrown away: a
    -- statement other than the last one of the code (whose value the eval
    -- returns) or of a block (whose value is the block's), and what such a
    -- statement passes the void context on to -- both operands of `,`, the
    -- right one of && || // and or, both branches of ?:, the body of a
    -- statement modifier or of if/unless.  WHAT is the operator's name in
    -- Perl's op table, "a variable"/"private variable" (a package or a `my`
    -- one; the caller's variables are `my` ones in exiftool, except $_, the
    -- sort variables $a and $b and the names in globals), or "a constant
    -- (VALUE)" -- for a literal and for an operator Perl folds at compile
    -- time because its operands are literals (see fold), except 0 and 1
    -- and what a comparison or && || // folded.  Calls, assignments,
    -- matches and the other terms with side effects never warn.  A block
    -- warns about its statements when it is closed, the code about its own
    -- at the end of the compilation: all before anything runs, also for a
    -- statement that never runs, and not for code a literal condition makes
    -- unreachable (`... if 0`).
    local voidUse = setmetatable({}, { __mode = 'k' })  -- closure -> WHAT
    local voidKids = setmetatable({}, { __mode = 'k' }) -- closure -> closures it passes void context to
    local folded = setmetatable({}, { __mode = 'k' })   -- closure -> { value, quiet = no warning }
    -- is the variable of this name and sigil ('$', '@' or '%') a `my` one?
    local function isLexical(name, sigil)
        if declared[sigil == '@' and '@' .. name or name] then return true end
        if sigil == '$' and (name == 'a' or name == 'b') then return false end
        return not (name == '_' or (globals and globals[name]))
    end
    -- WHAT for a variable descriptor (see getVar)
    local function varUse(d)
        local k = d.k
        if k == nil then return isLexical(d[1], '$') and 'private variable' or 'a variable' end
        if k == 'h' or k == 'elem' and d.kind == 'HASH' then return 'hash element' end
        if k == 'a' or k == 'elem' then return 'array element' end
        if k == 'aslice' then return 'array slice' end
        if k == 'hslice' then return 'hash slice' end
        if k == 'lastidx' then return 'array length' end
        return 'a variable'
    end
    -- the constant string s as Perl's pv_pretty shows it in the warning:
    -- quoted, with \" \\ \t \n \r \f \v and octal escapes, at most 32
    -- characters of it and "..." after a longer one
    local PRETTY_ESC = { [9] = '\\t', [10] = '\\n', [11] = '\\v', [12] = '\\f', [13] = '\\r',
                         [34] = '\\"', [92] = '\\\\' }
    local function prettyConst(str)
        local out, len = {}, 0
        for i = 1, #str do
            local c = sbyte(str, i)
            local e = PRETTY_ESC[c]
            if not e then
                if c >= 32 and c < 127 then
                    e = schar(c)
                elseif smatch(ssub(str, i + 1, i + 1), '^[0-9]') then
                    e = sformat('\\%03o', c)     -- (a digit follows)
                else
                    e = sformat('\\%o', c)
                end
            end
            if len + #e > 32 then return '"' .. tconcat(out) .. '"...' end
            out[#out + 1] = e
            len = len + #e
        end
        return '"' .. tconcat(out) .. '"'
    end
    local function voidWarn(what)
        compileWarns[#compileWarns + 1] = 'Useless use of ' .. what .. ' in void context at (eval 1) line 1.\n'
    end
    -- warn for the closure f in void context
    local function inVoid(f)
        local c = folded[f]
        if c then
            if c.quiet then return end
            local v = c[1]
            if type(v) == 'string' then
                voidWarn('a constant (' .. prettyConst(v) .. ')')
            elseif v ~= 0 and v ~= 1 then
                voidWarn('a constant (' .. perlStr(v) .. ')')
            end
            return
        end
        local kids = voidKids[f]
        if kids then
            for _, k in ipairs(kids) do inVoid(k) end
        elseif voidUse[f] then
            voidWarn(voidUse[f])
        end
    end
    -- a closure used in scalar context: the left operand of a comma
    -- operator is then in void context (and the right one in scalar
    -- context), as is what passes its context on (see voidKids)
    local commaOf = setmetatable({}, { __mode = 'k' })  -- comma closure -> { left, right }
    local function scalarCtx(f)
        local c = commaOf[f]
        if c then
            inVoid(c[1])
            scalarCtx(c[2])
        elseif voidKids[f] then
            for _, k in ipairs(voidKids[f]) do scalarCtx(k) end
        end
        return f
    end
    -- statements in void context: all but the last one
    local function voidStatements(stmts)
        for k = 1, #stmts - 1 do inVoid(stmts[k]) end
    end
    -- Perl's constant folding: an operator whose operands (closures args)
    -- are all constants is evaluated at compile time, unless that warns or
    -- dies; the closure f then counts as the constant (quiet: a comparison
    -- or a logical operator, whose result does not warn in void context).
    -- Returns f.
    local function fold(f, args, quiet)
        for i = 1, #args do
            if not folded[args[i]] then return f end
        end
        local warned
        local oldTrap = swapWarnTrap(function() warned = true end)
        local ok, v = pcall(f)
        swapWarnTrap(oldTrap)
        if ok and not warned and v ~= nil and (type(v) ~= 'table' or getmetatable(v) == UV) then
            folded[f] = { v, quiet = quiet }
        end
        return f
    end
    -- warnings ............................................................
    -- Perl's "Use of uninitialized value NAME in OP" (perl -w, which the
    -- exiftool script runs under): NAME is the variable that is undef, as
    -- Perl's find_uninit_var reports it -- given for an operand that is the
    -- only non-constant one of its operator; with several, only for a
    -- variable that exists (a scalar, a hash element of a hash the caller
    -- passes -- exiftool's %info holds every tag the expression names --,
    -- an array element inside the array), never for an element reached
    -- through a reference ($$self{X}).
    local constant = setmetatable({}, { __mode = 'k' }) -- closure -> true for a defined literal
    local function descName(d)
        local k = d.k
        if k == nil then return '$' .. d[1], true end
        if k == 'cap' then return '$' .. d.cap, true end
        if k == 'amp' then return '$&', true end
        if k == 'a' then
            -- (the index as Perl shows it, evaluated -- only an index
            --  without side effects: a literal or a plain variable)
            local i = d.idxNum
            if not i then
                if not (constant[d.idx] or varName[d.idx]) then return nil end
                i = intVal(sc(d.idx()))
            end
            local arr = getArray(d[1])
            local cnt = arr and alen(arr) or 0
            return '$' .. d[1] .. '[' .. perlStr(i) .. ']', i < cnt and i >= -cnt
        end
        if k == 'h' then
            local key = d[2]
            if key == nil then
                -- (a computed key: the same, a literal or a plain variable)
                if not (constant[d.keyFn] or varName[d.keyFn]) then return nil end
                key = sc(d.keyFn())
                if key == nil then return nil end
                key = perlStr(key)
            end
            return '$' .. d[1] .. '{"' .. key .. '"}', true
        end
        return nil
    end
    local function nameOf(d) return function() return descName(d) end end
    local NAME_ = nameOf({ '_' })
    -- warn for an undef value used in desc; nameFn names it (or nil),
    -- single: it is the only non-constant operand
    warnUninit = function(desc, nameFn, single)
        local name
        if nameFn then
            local nm, exists = nameFn()
            if nm and (single or exists) then name = nm end
        end
        perl.warn('Use of uninitialized value ' .. (name and name .. ' ' or '') .. 'in ' .. desc ..
                  ' at (eval 1) line 1.\n')
    end
    -- the operand value v (of closure f) as a number for operator op:
    -- warns for undef and for a string that is not a number, like Perl
    local function numArg(v, f, op, single)
        if v == nil then
            warnUninit(NUM_OPS[op] or op, varName[f], single)
            return 0
        end
        return perl.num(v, op)
    end
    -- the operand value v (of closure f) as a string for desc
    local function strArg(v, f, desc, single)
        if v == nil then
            warnUninit(desc, varName[f], single)
            return ''
        end
        return perlStr(v)
    end
    local expr, block, subCode, subExpr     -- (the parser, below)
    -- interpolation ........................................................
    -- A double-quoted string ('str'), a regex ('re': backslash sequences
    -- stay for the regex compiler, a '$' before ')' or '|' or at the end is
    -- the anchor) or a s/// replacement ('repl': \1 is $1) is compiled once
    -- into parts: literal text, variables ($name, ${name}, $name{key},
    -- $name{'key'}, $$name{key}, $name[N], $1.., $&, @name) and the case
    -- modifiers \U \L \F \Q \E \u \l.  Returns the function that builds the
    -- string (its argument: what an undef variable is used in, for the
    -- warning) and whether the text is constant, plus the number of
    -- variables and whether the text is one variable and nothing else.
    -- (the element $name{key} of %name, or of the hash $name refers to)
    local function interpHash(dr, name, key)
        if dr ~= '' then return { k = 'elem', kind = 'HASH', base = { place = { name } }, key = key } end
        return { k = 'h', name, key, hkey = declared['%' .. name] and '%' .. name or nil }
    end
    local INTERP_VAR = {
        { '^%${([A-Za-z_][A-Za-z0-9_]*)}()', function(name) return { name } end },
        { "^%$(%$?)([A-Za-z_][A-Za-z0-9_]*){'([^']*)'}()", interpHash },
        { '^%$(%$?)([A-Za-z_][A-Za-z0-9_]*){"([^"]*)"}()', interpHash },
        { '^%$(%$?)([A-Za-z_][A-Za-z0-9_]*){([A-Za-z0-9_]*)}()', interpHash },
        { '^%$([A-Za-z_][A-Za-z0-9_]*)%[(%-?%d+)%]()', function(name, idx)
            local num = tonumber(idx)
            local f = function() return num end
            constant[f] = true
            return { k = 'a', name, idx = f }
        end },
        { '^%$(%d+)()', function(d) return { k = 'cap', cap = tonumber(d) } end },
        { '^%$&()', function() return { k = 'amp', amp = true } end },
        { '^%$([A-Za-z_][A-Za-z0-9_]*)()', function(name) return { name } end },
    }
    -- (the position after the bracket at j and its match, or nil)
    local function bracketEnd(str, j)
        local open = ssub(str, j, j)
        local close, depth = EVAL_CLOSE[open], 0
        while j <= #str do
            local c = ssub(str, j, j)
            if c == '\\' then
                j = j + 1
            elseif c == open then
                depth = depth + 1
            elseif c == close then
                depth = depth - 1
                if depth == 0 then return j + 1 end
            end
            j = j + 1
        end
        return nil
    end
    -- the end (the position after it) of the variable expression at i in an
    -- interpolated string: $name, $$name or ${...} with the subscripts that
    -- follow ([...], {...}, ->[...], ->{...}; in a pattern only the ones
    -- after an arrow, as [ and { can be a character class or a quantifier
    -- there), @name, @$name or @{...} with one slice subscript; nil if there
    -- is none
    local function interpExtent(str, i, mode, noSub)
        local sigil, j = ssub(str, i, i), i + 1
        while ssub(str, j, j) == '$' do j = j + 1 end
        if ssub(str, j, j) == '{' then
            j = bracketEnd(str, j)
            if not j then return nil end
        else
            local name = smatch(str, '^[A-Za-z_][A-Za-z0-9_]*', j)
            if not name then return nil end
            j = j + #name
            if ssub(str, j, j + 1) == '::' then return nil end
        end
        while not noSub do
            local at, c = j, ssub(str, j, j)
            if ssub(str, j, j + 1) == '->' then
                at = j + 2
                c = ssub(str, at, at)
                if c ~= '[' and c ~= '{' then break end
            elseif (c ~= '[' and c ~= '{') or mode == 're' then
                break
            end
            local e = bracketEnd(str, at)
            if not e then break end
            j = e
            if sigil == '@' then break end      -- (a slice)
        end
        return j
    end
    local function compileInterp(str, mode)
        local parts, nVars, i, len = {}, 0, 1, #str
        local static = true
        local function lit(t)
            local last = parts[#parts]
            if last and last.lit then last.lit = last.lit .. t else parts[#parts + 1] = { lit = t } end
        end
        while i <= len do
            local c = ssub(str, i, i)
            if c == '\\' and i < len then
                local e = ssub(str, i + 1, i + 1)
                i = i + 2
                if sfind('ULFQEul', e, 1, true) then
                    parts[#parts + 1] = { ctl = e }
                    static = false
                elseif mode == 're' then
                    lit('\\' .. e)
                elseif mode == 'repl' and smatch(e, '^[1-9]') then
                    parts[#parts + 1] = { var = { cap = tonumber(e) } }
                    nVars = nVars + 1
                    static = false
                elseif e == 'x' then
                    local hex = smatch(str, '^{([0-9A-Fa-f]*)}', i)
                    if hex then
                        i = i + #hex + 2
                    else
                        hex = smatch(str, '^[0-9A-Fa-f]?[0-9A-Fa-f]?', i)
                        i = i + #hex
                    end
                    lit(perl.chr(tonumber(hex, 16) or 0))
                elseif smatch(e, '^[0-7]') then
                    local oct = e .. smatch(str, '^[0-7]?[0-7]?', i)
                    i = i + #oct - 1
                    lit(schar(tonumber(oct, 8) & 0xff))
                else
                    lit(EVAL_ESC[e] or e)
                end
            elseif c == '$' then
                local nx = ssub(str, i + 1, i + 1)
                local d, newPos
                if not (mode == 're' and (nx == '' or nx == ')' or nx == '|')) then
                    for _, form in ipairs(INTERP_VAR) do
                        local r = { smatch(str, form[1], i) }
                        if r[1] ~= nil then
                            newPos = tremove(r)
                            d = form[2](tunpack(r))
                            break
                        end
                    end
                end
                -- (a longer variable expression: compiled as code)
                local ext = d and d.k ~= 'cap' and d.k ~= 'amp' and interpExtent(str, i, mode)
                if nx == '#' and mode ~= 're' then
                    -- ($#name, $#$name, $#{...}: the last index)
                    ext = interpExtent(str, i + 1, mode, true)
                end
                if not d and nx == '{' and mode ~= 're' then ext = interpExtent(str, i, mode) end
                if not d and nx == '$' and mode ~= 're' then ext = interpExtent(str, i, mode) end
                if ext and ext > (newPos or i + 1) then
                    parts[#parts + 1] = { fn = subExpr(ssub(str, i, ext - 1)) }
                    nVars = nVars + 1
                    static = false
                    i = ext
                elseif d then
                    parts[#parts + 1] = { var = d }
                    nVars = nVars + 1
                    static = false
                    i = newPos
                else
                    lit('$')
                    i = i + 1
                end
            elseif c == '@' and smatch(str, '^@[$%[{]', i) and mode ~= 're' then
                -- (@$name, @{...}, and slices: compiled as code)
                local ext = interpExtent(str, i, mode)
                if ext then
                    parts[#parts + 1] = { fn = subExpr(ssub(str, i, ext - 1)), list = true }
                    nVars = nVars + 1
                    static = false
                    i = ext
                else
                    lit('@')
                    i = i + 1
                end
            elseif c == '@' and smatch(str, '^@[A-Za-z_][A-Za-z0-9_]*[[{]', i) and mode ~= 're' then
                local ext = interpExtent(str, i, mode)
                parts[#parts + 1] = { fn = subExpr(ssub(str, i, ext - 1)), list = true }
                nVars = nVars + 1
                static = false
                i = ext
            elseif c == '@' and smatch(str, '^@[A-Za-z_]', i) then
                local name = smatch(str, '^@([A-Za-z_][A-Za-z0-9_]*)', i)
                parts[#parts + 1] = { array = name }
                nVars = nVars + 1
                static = false
                i = i + 1 + #name
            else
                local run = smatch(str, '^[^\\$@]+', i) or c
                lit(run)
                i = i + #run
            end
        end
        local onlyVar = #parts == 1 and (parts[1].var ~= nil or parts[1].fn ~= nil and not parts[1].list)
        if static then
            local text = parts[1] and parts[1].lit or ''
            return function() return text end, true, 0, false
        end
        local single = nVars == 1
        return function(desc)
            local out, stack, caseMode, quote, pending = {}, {}, nil, 0, nil
            local function setModes()
                caseMode, quote = nil, 0
                for k = 1, #stack do
                    if stack[k] == 'Q' then quote = quote + 1 else caseMode = stack[k] end
                end
            end
            local function emit(t)
                if t == '' then return end
                if caseMode == 'U' then t = asciiUpper(t) elseif caseMode then t = asciiLower(t) end
                if pending then
                    local first = ssub(t, 1, 1)
                    t = (pending == 'u' and asciiUpper(first) or asciiLower(first)) .. ssub(t, 2)
                    pending = nil
                end
                for _ = 1, quote do t = perl.quotemeta(t) end
                out[#out + 1] = t
            end
            for _, part in ipairs(parts) do
                if part.lit then
                    emit(part.lit)
                elseif part.ctl then
                    local e = part.ctl
                    if e == 'u' or e == 'l' then
                        pending = e
                    elseif e == 'E' then
                        stack[#stack] = nil
                    else
                        -- (a case modifier ends the one before it: \U...\L)
                        if e ~= 'Q' and caseMode then stack[#stack] = nil end
                        stack[#stack + 1] = e
                    end
                    setModes()
                elseif part.array then
                    local arr = getArray(part.array)
                    if not arr then
                        emit('@' .. part.array)     -- (not an array: stays as it is)
                    else
                        local list = {}
                        for k = 1, arr.n do
                            if arr[k] == nil then
                                warnUninit('join or string', nameOf({ k = 'a', part.array, idxNum = k - 1 }), false)
                                list[k] = ''
                            else
                                list[k] = arr[k]
                            end
                        end
                        emit(perl.join(' ', list))
                    end
                elseif part.list then
                    local a, list = flatInto(newList({}, 0), listOf(part.fn)), {}
                    for k = 1, a.n do
                        if a[k] == nil then
                            warnUninit('join or string', nil, false)
                            list[k] = ''
                        else
                            list[k] = a[k]
                        end
                    end
                    emit(perl.join(' ', list))
                else
                    local val
                    if part.fn then val = sc(part.fn()) else val = sc(getVar(part.var)) end
                    if val == nil then
                        warnUninit(onlyVar and desc == 'concatenation (.) or string' and 'string' or desc,
                                   part.fn and varName[part.fn] or nameOf(part.var), single)
                        val = ''
                    end
                    emit(perlStr(val))
                end
            end
            return tconcat(out)
        end, false, nVars, onlyVar
    end
    -- parser: each parse function returns a closure that evaluates the node
    -- a regex pattern (interpolated like a double-quoted string, see
    -- compileInterp) with its flags: returns the function that yields the
    -- compiled regex -- compiled once for a pattern without variables, else
    -- at each use (a cache per distinct pattern text)
    local function patternFn(re, mods)
        local build, static = compileInterp(re, 're')
        local function compile(pat)
            local ok, rx = pcall(lpcreNew, pat, mods .. 'n')
            if not ok then
                perl.die('Invalid regular expression /' .. pat .. '/ at (eval 1) line 1.\n')
            end
            return rx
        end
        if static then
            local rx = compile(build())
            return function() return rx end
        end
        local cache = {}
        return function()
            local pat = build('regexp compilation')
            local rx = cache[pat]
            if not rx then
                rx = compile(pat)
                cache[pat] = rx
            end
            return rx
        end
    end
    -- record $& and the captures of the match r (lpcre.find's result) in s
    local function found(s, r)
        if r[2] < r[1] then
            lastMatch = ''
        elseif isCarray(s) then
            lastMatch = s:tostring(r[1], r[2])
        else
            lastMatch = ssub(s, r[1], r[2])
        end
        caps = { tunpack(r, 3, r.n) }
    end
    -- a regex: returns the scalar matcher (true/false, sets $1..) and the
    -- list-context one (the captures, 1 without groups, () on no match;
    -- with /g every match); both take the subject and the function naming
    -- it (for the warning about an undef subject, which matches as '')
    local function regexFn(re, fl)
        if smatch(fl, '[^imsxgo]') then unsupported('regex flag /' .. fl) end
        local global = sfind(fl, 'g', 1, true)
        -- (Perl's /imsx are lpcre's compile flag letters as well; the code
        --  comes from data, so the regex stays outside the pattern cache)
        local getRx = patternFn(re, sgsub(fl, '[go]', ''))
        local function subject(s, nameFn)
            s = sc(s)
            if s == nil then
                warnUninit('pattern match (m//)', nameFn, true)
                return ''
            end
            if not isCarray(s) then s = perlStr(s) end
            return s
        end
        local function match(s, nameFn)
            local rx = getRx()
            s = subject(s, nameFn)
            local r = tpack(lpcreFind(s, rx, 1))
            if not r[1] then return false end
            found(s, r)
            return true
        end
        local function matchList(s, nameFn)
            local rx = getRx()
            s = subject(s, nameFn)
            local out = newList({}, 0)
            if global then
                local init = 1
                local len = isCarray(s) and s:len() or #s
                while init <= len + 1 do
                    local r = tpack(lpcreFind(s, rx, init))
                    if not r[1] then break end
                    found(s, r)
                    if r.n > 2 then
                        for i = 3, r.n do flatInto(out, r[i]) end
                    else
                        flatInto(out, lastMatch)
                    end
                    init = r[2] >= r[1] and r[2] + 1 or r[1] + 1
                end
                return out
            end
            local r = tpack(lpcreFind(s, rx, 1))
            if not r[1] then return out end
            found(s, r)
            if r.n == 2 then return flatInto(out, 1) end
            for i = 3, r.n do flatInto(out, r[i]) end
            return out
        end
        return match, matchList
    end
    -- s/// or tr/// on the variable v: returns a closure that edits it and
    -- yields Perl's value (the number of substitutions/characters, or '';
    -- with s///r the new string)
    -- (pre: the closure to run first -- the assignment of `($x = $y) =~ s///`)
    local function editFn(kind, parts, v, pre)
        local a, b, fl = parts[1], parts[2], parts[3]
        local vName = nameOf(v)
        if kind == 'subst' then
            local _, nE = sgsub(fl, 'e', '')
            if nE > 1 then unsupported('s///ee') end
            if smatch(fl, '[^gimsxre]') then unsupported('s///' .. sgsub(fl, '[gimsxre]', '') .. ' flag') end
            local getRx = patternFn(a, sgsub(fl, '[gre]', ''))
            -- (the replacement is a double-quoted string, built per match;
            --  an undef variable that is all of it is used "in
            --  substitution (s///)" -- with /e it is code, run per match,
            --  whose undef value is used "in substitution iterator")
            local repl, replDesc
            if nE == 1 then
                local replCode = scalarCtx(subCode(b))
                -- (Perl says "in substitution (s///)" when the code is a
                --  plain scalar variable)
                local d = lvalues[replCode]
                local plain = d and d.k == nil
                local desc = plain and 'substitution (s///)' or 'substitution iterator'
                repl = function()
                    local r = sc(replCode())
                    if r == nil then
                        warnUninit(desc, varName[replCode], true)
                        return ''
                    end
                    return perlStr(r)
                end
            else
                local onlyVar
                repl, _, _, onlyVar = compileInterp(b, 'repl')
                replDesc = onlyVar and 'substitution (s///)' or 'concatenation (.) or string'
            end
            local global = sfind(fl, 'g', 1, true)
            local nondestructive = sfind(fl, 'r', 1, true)
            return function()
                if pre then pre() end
                local rx = getRx()
                local val = sc(getVar(v))
                if val == nil then
                    warnUninit('substitution (s///)', vName, true)
                    val = ''
                end
                val = isCarray(val) and val:tostring() or perlStr(val)
                -- every match from left to right; after an empty match the
                -- next one starts a character further on
                local out, init, last, count, len = {}, 1, 1, 0, #val
                while init <= len + 1 do
                    local r = tpack(lpcreFind(val, rx, init))
                    if not r[1] then break end
                    found(val, r)
                    out[#out + 1] = ssub(val, last, r[1] - 1)
                    out[#out + 1] = repl(replDesc)
                    count = count + 1
                    last = r[2] + 1
                    if not global then break end
                    if r[2] >= r[1] then
                        init = r[2] + 1
                    else
                        if r[1] > len then break end
                        out[#out + 1] = ssub(val, r[1], r[1])
                        last = r[1] + 1
                        init = r[1] + 1
                    end
                end
                if count == 0 then
                    if nondestructive then return val end
                    return ''
                end
                out[#out + 1] = ssub(val, last)
                if nondestructive then return tconcat(out) end
                setVar(v, tconcat(out))
                return count
            end
        end
        if smatch(fl, '[^cdsr]') then unsupported('tr///' .. sgsub(fl, '[cdsr]', '') .. ' flag') end
        local nondestructive = sfind(fl, 'r', 1, true)
        local trFlags = sgsub(fl, 'r', '')
        return function()
            if pre then pre() end
            local val = sc(getVar(v))
            if val == nil then
                -- (Perl names the variable here only when it is a `my` one)
                warnUninit('transliteration (tr///)', v[1] ~= '_' and vName or nil, true)
                val = ''
            end
            local new, count = perl.tr(val, a, b, trFlags)
            if nondestructive then return new end
            if new ~= perlStr(val) then setVar(v, new) end
            return count
        end
    end
    local NONDESTRUCTIVE = { subst = 'non-destructive substitution (s///r)',
                             trans = 'non-destructive transliteration (tr///r)' }
    local unary                 -- (below)
    local loopCtl = 0           -- (compile time: the number of next/last parsed so far)
    local pureRead = setmetatable({}, { __mode = 'k' })     -- closure -> true: it only reads a place
    local parenList = setmetatable({}, { __mode = 'k' })    -- closure -> true: a list in parentheses, qw()
    local doBlock = setmetatable({}, { __mode = 'k' })      -- do-BLOCK closure -> its block
    local constAssign = setmetatable({}, { __mode = 'k' })  -- closure -> true: `$x = CONSTANT`
    -- (Perl's compile-time warning for an assignment of a constant as a
    --  condition: of if/unless, ?:, and the left operand of && || // and or)
    local function condCheck(e)
        if constAssign[e] then
            compileWarns[#compileWarns + 1] = 'Found = in conditional, should be == at (eval 1) line 1.\n'
        end
        return e
    end
    -- (the words after which a list operator has no more arguments, and that
    --  are no label)
    local STMT_WORDS = { ['if'] = 1, unless = 1, ['while'] = 1, ['until'] = 1, ['for'] = 1,
                         foreach = 1, ['else'] = 1, elsif = 1 }
    -- (the tokens that start a term after a list operator, beyond startsTerm's)
    local LIST_TERM = { ['-'] = 1, ['+'] = 1, ['!'] = 1, ['++'] = 1, ['--'] = 1 }
    -- does the current token start a term (an argument without parentheses;
    -- listOp: of a list operator, which takes `-1` as its argument)?
    local function startsTerm(listOp)
        return tok == 'var' or tok == 'num' or tok == 'str' or tok == 'istr' or tok == '(' or
               tok == 'array' or tok == 'regex' or tok == 'subst' or tok == 'trans' or
               tok == 'hash' or tok == '\\' or tok == 'qw' or tok == 'aderef' or tok == 'hderef' or
               tok == 'sderef' or tok == 'lastidx' or tok == '[' or tok == '{' or
               (listOp and LIST_TERM[tok]) or
               (tok == 'word' and not EVAL_BIN[tokVal] and not STMT_WORDS[tokVal])
    end
    -- the arguments of a call in parentheses (current token '(')
    local function callArgs()
        local args = {}
        nextTok()
        while tok ~= ')' do
            args[#args + 1] = expr(3.5)     -- (above the comma operator)
            if tok == ',' or tok == '=>' then
                nextTok()
            elseif tok ~= ')' then
                evalDie(code, pos)
            end
        end
        nextTok()
        return args
    end
    -- the flattened values of argument closures (list context); with desc,
    -- an undef value among them warns as used in desc (after all are
    -- evaluated, as the builtin sees them)
    local function flatArgs(args, desc)
        local a = newList({}, 0)
        local vals = {}
        for i = 1, #args do
            vals[i] = listOf(args[i])
            flatInto(a, vals[i])
        end
        if desc then
            for i = 1, #args do
                local v = vals[i]
                if getmetatable(v) == PerlList then
                    local d = lvalues[args[i]]
                    for k = 1, v.n do
                        if v[k] == nil then
                            warnUninit(desc, d and d.k == 'array' and nameOf({ k = 'a', d.array, idxNum = k - 1 }), false)
                        end
                    end
                elseif v == nil then
                    warnUninit(desc, varName[args[i]], #args == 1)
                end
            end
        end
        return a
    end
    -- the elements of the lists args yields, for a loop or map/grep that
    -- aliases them: returns the elements, their number, and for each one
    -- the table and key it comes from (an array element, a hash value, a
    -- variable) or, ro, true for a literal
    local function aliasItems(args)
        local items, cs, ks, ro, cnt = {}, {}, {}, {}, 0
        local function addItems(a)
            local comma = commaOf[a]
            if comma then
                addItems(comma[1])
                addItems(comma[2])
                return
            end
            local d = lvalues[a]
            if d and (d.k == 'array' or d.k == 'aderef') then
                -- (an array: created, as Perl's foreach does)
                local arr = arrayOf(d, true)
                for j = 1, alen(arr) do
                    cnt = cnt + 1
                    items[cnt], cs[cnt], ks[cnt] = arr[j], arr, j
                end
                return
            end
            local v = listOf(a)
            if getmetatable(v) == PerlList then
                local src = srcOf[v]
                for j = 1, v.n do
                    cnt = cnt + 1
                    items[cnt] = v[j]
                    if src and src.hash then
                        cs[cnt], ks[cnt] = src.hash, src.keys[j]
                    else
                        cs[cnt], ks[cnt] = src or v, j
                    end
                end
            else
                cnt = cnt + 1
                items[cnt] = v
                if d and d.k ~= 'list' and not LIST_PLACE[d.k] and d.k ~= 'cap' and d.k ~= 'amp' then
                    cs[cnt], ks[cnt] = locate(d, true)
                elseif constant[a] then
                    ro[cnt] = true
                end
            end
        end
        for i = 1, #args do addItems(args[i]) end
        return items, cnt, cs, ks, ro
    end
    -- after the body ran with the element `item` in the variable st[name]:
    -- the variable's value goes back where the element came from, if it
    -- changed
    local function writeBack(st, name, item, c, key, readOnly)
        local now = st[name]
        if type(now) == 'table' and getmetatable(now) == Alias then now = now.cell.value end
        if rawequal(now, item) then return end
        if c then
            cset(c, key, now)
        elseif readOnly then
            perl.die('Modification of a read-only value attempted at (eval 1) line 1.\n')
        end
    end
    -- split /RE/, EXPR, LIMIT (current token: the word split)
    local function parseSplit()
        nextTok()
        local paren = tok == '('
        if paren then nextTok() end
        local rxPat, rxFn, patFn, strFn, limFn
        if tok == 'regex' then
            local re, fl = tokVal[1], tokVal[2]
            if smatch(fl, '[^imsx]') then unsupported('split flag /' .. fl) end
            -- (/ / is a single space; only the string ' ' is the awk mode)
            if re == ' ' then re = '[ ]' end
            local prefix = fl ~= '' and '(?' .. fl .. ')' or ''
            local build, static = compileInterp(re, 're')
            if static then
                rxPat = prefix .. build()
            else
                rxFn = function() return prefix .. build('regexp compilation') end
            end
            nextTok()
        else
            patFn = expr(3.5)
        end
        if tok == ',' then
            nextTok()
            strFn = expr(3.5)
            if tok == ',' then
                nextTok()
                limFn = expr(3.5)
            end
        end
        if paren then
            if tok ~= ')' then evalDie(code, pos) end
            nextTok()
        end
        return function()
            local pat = rxPat or (rxFn and rxFn()) or perlStr(sc(patFn()))
            local s
            if strFn then s = sc(strFn()) else s = getVar({ '_' }) end
            if s == nil then warnUninit('split', strFn and varName[strFn] or NAME_, true) end
            local lim = limFn and intVal(sc(limFn())) or nil
            local t = perl.splitDyn(pat, perlStr(s), lim)
            return newList(t, #t)
        end
    end
    -- the array operand of push, unshift, shift, pop, splice (@name,
    -- @$name, @{EXPR}); nil when there is none
    local function arrayOperand(name)
        if tok ~= 'array' and tok ~= 'aderef' then return nil end
        local e = unary()
        local d = lvalues[e]
        if not d or (d.k ~= 'array' and d.k ~= 'aderef') then unsupported(name .. ' on an array expression') end
        return d
    end
    -- push/unshift ARRAY, LIST (current token: the word): in place, as a
    -- reference to the array sees it
    local function parsePush(name)
        nextTok()
        local paren = tok == '('
        if paren then nextTok() end
        local d = arrayOperand(name)
        if not d then unsupported(name .. ' on an array expression') end
        local args = {}
        while tok == ',' or tok == '=>' do
            nextTok()
            args[#args + 1] = expr(3.5)
        end
        if paren then
            if tok ~= ')' then evalDie(code, pos) end
            nextTok()
        end
        return function()
            local items = flatArgs(args)
            local arr = arrayOf(d, true)
            local len = alen(arr)
            if name == 'unshift' then
                for i = len, 1, -1 do arr[i + items.n] = arr[i] end
                for i = 1, items.n do arr[i] = items[i] end
            else
                for i = 1, items.n do arr[len + i] = items[i] end
            end
            if getmetatable(arr) == PerlList then arr.n = len + items.n end
            return len + items.n
        end
    end
    -- shift/pop ARRAY (current token: the word): the element removed (undef
    -- for an empty array)
    local function parseShift(name)
        nextTok()
        local paren = tok == '('
        if paren then nextTok() end
        local d = arrayOperand(name)
        -- (without an array: @_ of a sub, or @ARGV)
        if not d then unsupported(name .. ' without an array') end
        if paren then
            if tok ~= ')' then evalDie(code, pos) end
            nextTok()
        end
        return function()
            local arr = arrayOf(d, true)
            local len = alen(arr)
            if len == 0 then return nil end
            local v
            if name == 'shift' then
                v = arr[1]
                for i = 1, len - 1 do arr[i] = arr[i + 1] end
            else
                v = arr[len]
            end
            arr[len] = nil
            if getmetatable(arr) == PerlList then arr.n = len - 1 end
            return v
        end
    end
    -- splice ARRAY, OFFSET, LENGTH, LIST (current token: the word): the
    -- elements removed, in scalar context the last of them
    local function parseSplice()
        nextTok()
        local paren = tok == '('
        if paren then nextTok() end
        local d = arrayOperand('splice')
        if not d then unsupported('splice without an array') end
        local args = {}
        while tok == ',' or tok == '=>' do
            nextTok()
            args[#args + 1] = expr(3.5)
        end
        if paren then
            if tok ~= ')' then evalDie(code, pos) end
            nextTok()
        end
        local f = function()
            local arr = arrayOf(d, true)
            local size = alen(arr)
            local off = args[1] and intVal(sc(args[1]())) or 0
            if off < 0 then off = off + size end
            if off > size then
                perl.warn('splice() offset past end of array at (eval 1) line 1.\n')
                off = size
            end
            if off < 0 then perl.die('Modification of non-creatable array value attempted, subscript ' ..
                                     perlStr(off - size) .. ' at (eval 1) line 1.\n') end
            local len = size - off
            if args[2] then
                len = intVal(sc(args[2]()))
                if len < 0 then len = size - off + len end
                if len < 0 then len = 0 end
                if off + len > size then len = size - off end
            end
            local new = newList({}, 0)
            for i = 3, #args do flatInto(new, listOf(args[i])) end
            local removed = newList({}, 0, true)
            for i = 1, len do
                removed.n = i
                removed[i] = arr[off + i]
            end
            local all = newList({}, 0)
            for i = 1, off do all.n = i all[i] = arr[i] end
            for i = 1, new.n do all.n = all.n + 1 all[all.n] = new[i] end
            for i = off + len + 1, size do all.n = all.n + 1 all[all.n] = arr[i] end
            fillArray(arr, all)
            return removed
        end
        return f
    end
    -- my $x, my @a, my %h, my ($x, @a, %h, undef) (current token: the word my)
    local function parseMy()
        nextTok()
        local function decl(inList)
            if tok == 'var' and tokVal[1] and not tokVal.deref and not tokVal.k then
                local name = tokVal[1]
                declared[name] = true
                nextTok()
                return { name }
            elseif tok == 'array' then
                local name = tokVal
                declared['@' .. name] = true
                nextTok()
                return { k = 'array', array = name }
            elseif tok == 'hash' and not tokVal.deref then
                local name = tokVal[1]
                declared['%' .. name] = true
                nextTok()
                return { k = 'hash', name, hkey = '%' .. name }
            elseif inList and tok == 'word' and tokVal == 'undef' then
                nextTok()
                return { k = 'skip' }
            end
            unsupported('this kind of my declaration')
        end
        local d
        if tok == '(' then
            nextTok()
            local list = {}
            while tok ~= ')' do
                list[#list + 1] = decl(true)
                if tok == ',' then
                    nextTok()
                elseif tok ~= ')' then
                    evalDie(code, pos)
                end
            end
            nextTok()
            d = { k = 'list', list = list }
        else
            d = decl()
        end
        local function reset(v)
            if v.k == 'list' then
                for _, e in ipairs(v.list) do reset(e) end
            elseif v.k == 'array' then
                lex['@' .. v.array] = newList({}, 0)
            elseif v.k == 'hash' then
                lex[v.hkey] = setmetatable({}, PerlHash)
            elseif v.k == nil then
                lex[v[1]] = nil
            end
        end
        -- (a fresh variable each time the declaration runs)
        local f = function() reset(d) return getVar(d) end
        lvalues[f] = d
        return f
    end
    -- a method call on the value of closure obj (current token: the method
    -- name after `->`): in list context all the values the method returns,
    -- else the first; the arguments leave the code (EV.export)
    local function methodCall(obj)
        local meth = tokVal
        nextTok()
        local args = {}
        if tok == '(' then args = callArgs() end
        local function call()
            local o = sc(obj())
            local m = type(o) == 'table' and o[meth]
            if type(m) ~= 'function' then
                perl.die('Can\'t locate object method "' .. meth .. '" at (eval 1) line 1.\n')
            end
            local a = flatArgs(args)
            for i = 1, a.n do a[i] = EV.export(a[i]) end
            return m(o, tunpack(a, 1, a.n))
        end
        local f = function() return (call()) end
        listForm[f] = function()
            local r = tpack(call())
            return newList(r, r.n)
        end
        return f
    end
    -- the closure that reads the place d
    local function placeFn(d)
        local f = function() return getVar(d) end
        lvalues[f] = d
        pureRead[f] = true
        varName[f] = nameOf(d)
        voidUse[f] = varUse(d)
        return f
    end
    -- {KEY} of a hash subscript (current token '{'): a bareword alone (or
    -- -bareword) is the key; returns the constant key or nil and the
    -- closure of the key expression
    local function closeTerm()
        -- (the token after a subscript: what follows a term, so that `/` is
        --  the division)
        tok = ']'
        nextTok()
    end
    local function hashSubscript()
        local w, after = smatch(code, '^[ \t\n\r\f\v]*(%-?[A-Za-z_][A-Za-z0-9_]*)[ \t\n\r\f\v]*}()', pos)
        if w then
            pos = after
            closeTerm()
            return w
        end
        nextTok()
        local e = expr(0)
        if tok ~= '}' then evalDie(code, pos) end
        closeTerm()
        local c = folded[e]
        if c and constant[e] then return perlStr(c[1]) end
        return nil, scalarCtx(e)
    end
    -- [INDEX] or {KEY} after a term (current token '[' or '{'): the element
    -- of what base refers to
    local function subscript(b)
        if tok == '[' then
            nextTok()
            local idx = scalarCtx(expr(0))
            if tok ~= ']' then evalDie(code, pos) end
            closeTerm()
            return { k = 'elem', kind = 'ARRAY', base = b, idx = idx }
        end
        local key, keyFn = hashSubscript()
        return { k = 'elem', kind = 'HASH', base = b, key = key, keyFn = keyFn }
    end
    -- (the places holding a scalar: a reference in them can be dereferenced
    --  with autovivification)
    local function scalarPlace(d)
        if not d then return false end
        local k = d.k
        return k == nil or k == 'h' or k == 'a' or k == 'elem' or k == 'sderef'
    end
    -- what follows a term f (place d): subscripts ->[...], ->{...} (and [...],
    -- {...} right after a subscript, where the arrow is optional), method
    -- calls ->Name(...)
    local function postfix(d, f)
        f = f or placeFn(d)
        local sub = d and (d.k == 'elem' or d.k == 'a' or d.k == 'h')
        while true do
            if tok == '->' then
                nextTok()
                if tok == 'word' then
                    f = methodCall(f)
                    d, sub = nil, false
                elseif tok == '[' or tok == '{' then
                    d = subscript(scalarPlace(d) and { place = d } or { fn = f })
                    f, sub = placeFn(d), true
                elseif tok == '(' then
                    unsupported('code reference call ->(...)')
                else
                    unsupported('dereference ->' .. tostring(tok))
                end
            elseif sub and (tok == '[' or tok == '{') then
                d = subscript({ place = d })
                f = placeFn(d)
            else
                return f
            end
        end
    end
    -- the block of ${...}, @{...}, %{...} (current token '{'): the base of
    -- the dereference (the place the block names, or its value), and the
    -- character right after the block
    local function derefBlock()
        nextTok()
        local e = expr(0)
        if tok ~= '}' then evalDie(code, pos) end
        local adj = ssub(code, pos, pos)
        closeTerm()
        local d = lvalues[e]
        if scalarPlace(d) then return { place = d }, adj end
        return { fn = scalarCtx(e) }, adj
    end
    -- the list of a slice subscript (current token '[' or '{'; a bareword
    -- alone in braces is the key)
    local function sliceList()
        if tok == '{' then
            local w, after = smatch(code, '^[ \t\n\r\f\v]*(%-?[A-Za-z_][A-Za-z0-9_]*)[ \t\n\r\f\v]*}()', pos)
            if w then
                pos = after
                closeTerm()
                local f = function() return w end
                constant[f] = true
                folded[f] = { w }
                return f
            end
        end
        local close = tok == '[' and ']' or '}'
        nextTok()
        local e = expr(0)
        if tok ~= close then evalDie(code, pos) end
        closeTerm()
        return e
    end
    -- an array term (@name: name; @$name, @{...}: base) and what follows it
    -- right away: a slice [...] or {...}
    -- (Perl's compile-time warning for a slice of one element, @a[1] or
    --  @h{a}: when the subscript's text has only word characters and
    --  ` \t$#+-'"`, and is one term -- shown when it is a constant)
    local function sliceWarn(name, open, list)
        local close = open == '[' and ']' or '}'
        if commaOf[list] or listForm[list] or parenList[list] then return end
        local shown = '...'
        local c = folded[list]
        if c then shown = type(c[1]) == 'string' and prettyConst(c[1]) or perlStr(c[1]) end
        compileWarns[#compileWarns + 1] = 'Scalar value @' .. name .. open .. shown .. close ..
            ' better written as $' .. name .. open .. shown .. close .. ' at (eval 1) line 1.\n'
    end
    local function sliceText()
        local e = bracketEnd(code, tokPos)
        local text = e and ssub(code, tokPos + 1, e - 2)
        return text and smatch(text, '^[ \t]*()') and not smatch(text, '^[ \t]*qw[^A-Za-z0-9_]') and
               smatch(text, '^[A-Za-z0-9_ \t$#+\'"-]*$') ~= nil
    end
    local function arrayTerm(name, b, adj)
        local d
        local warnSlice = name and (adj == '[' or adj == '{') and tok == adj and sliceText()
        if adj == '[' and tok == '[' then
            d = { k = 'aslice', array = name, base = b, idx = sliceList() }
        elseif adj == '{' and tok == '{' then
            if name then
                d = { k = 'hslice', hashD = { name, hkey = declared['%' .. name] and '%' .. name or nil },
                      keys = sliceList() }
            else
                d = { k = 'hslice', base = b, keys = sliceList() }
            end
        elseif name then
            d = { k = 'array', array = name }
        else
            d = { k = 'aderef', base = b }
        end
        if warnSlice then sliceWarn(name, adj, d.idx or d.keys) end
        local f = placeFn(d)
        if d.k == 'array' then voidUse[f] = isLexical(name, '@') and 'private array' or 'a variable' end
        return f
    end
    -- the hash operand of keys, values, each (%name, %$name, %{...}, and an
    -- array for keys/values); returns its descriptor
    local function hashOperand(name)
        if tok == 'hash' or tok == 'hderef' or tok == 'array' or tok == 'aderef' then
            local e = unary()
            local d = lvalues[e]
            if d and (d.k == 'hash' or d.k == 'hderef' or d.k == 'array' or d.k == 'aderef') then return d end
        end
        unsupported(name .. ' on an expression')
    end
    -- keys HASH, values HASH, each HASH (current token: the word): in list
    -- context the keys, the values (aliases of the hash's) or the next key
    -- and value; in scalar context their number, or the next key.  (For an
    -- array: its indexes and elements.)
    local function parseKeys(name)
        nextTok()
        local paren = tok == '('
        if paren then nextTok() end
        local d = hashOperand(name)
        if paren then
            if tok ~= ')' then evalDie(code, pos) end
            nextTok()
        end
        local isArray = d.k == 'array' or d.k == 'aderef'
        if isArray and name == 'each' then unsupported('each on an array') end
        local function list()
            if isArray then
                local arr = arrayOf(d, true)
                local out = newList({}, 0)
                for i = 1, alen(arr) do flatInto(out, name == 'keys' and i - 1 or arr[i]) end
                if name == 'values' then srcOf[out] = arr end
                return out
            end
            local h = hashOf(d, true)
            if name == 'each' then
                -- (the iterator of the hash, which keys and values reset)
                local it = EV.iters[h]
                if not it then
                    local keys, orig = hashKeys(h)
                    it = { keys = keys, orig = orig, i = 0 }
                    EV.iters[h] = it
                end
                it.i = it.i + 1
                local key = it.keys[it.i]
                if key == nil then
                    EV.iters[h] = nil
                    return newList({}, 0)
                end
                return newList({ key, h[it.orig[key]] }, 2)
            end
            EV.iters[h] = nil
            local keys, orig = hashKeys(h)
            local out = newList({}, 0)
            local src = { hash = h, keys = {} }
            for i, k in ipairs(keys) do
                if name == 'keys' then
                    flatInto(out, k)
                else
                    flatInto(out, h[orig[k]])
                    src.keys[i] = orig[k]
                end
            end
            if name == 'values' then srcOf[out] = src end
            return out
        end
        local f
        if name == 'each' then
            f = function() return list()[1] end
        else
            f = function() return list().n end
        end
        listForm[f] = list
        return f
    end
    -- exists ELEMENT, delete ELEMENT (current token: the word): whether the
    -- hash has the key (the array the element), and removing it -- the
    -- containers on the way are created, as in Perl
    local function parseExists(name)
        nextTok()
        local paren = tok == '('
        if paren then nextTok() end
        local e = paren and expr(0) or expr(9)
        if paren then
            if tok ~= ')' then evalDie(code, pos) end
            nextTok()
        end
        local d = lvalues[e]
        if d and d.paren then d = d.single end
        if d and (d.k == 'aslice' or d.k == 'hslice') then unsupported(name .. ' of a slice') end
        if not d or not (d.k == 'h' or d.k == 'a' or d.k == 'elem') then
            unsupported(name .. ' on this kind of argument')
        end
        local isHash = d.k == 'h' or d.kind == 'HASH'
        if name == 'exists' then
            return function()
                local c, key = locate(d, true)
                if isHash then return boolVal(hget(c, key) ~= nil) end
                return boolVal(key ~= nil and key <= alen(c) and c[key] ~= nil)
            end
        end
        return function()
            local c, key = locate(d, true)
            if isHash then
                local v = hget(c, key)
                if c[key] == nil and v ~= nil then key = mtointeger(tonumber(key)) end
                c[key] = nil
                return v
            end
            if key == nil or key > alen(c) then return nil end
            local v = c[key]
            c[key] = nil
            if getmetatable(c) == PerlList and key == c.n then
                -- (deleting the last element shortens the array)
                local len = key - 1
                while len > 0 and c[len] == nil do len = len - 1 end
                c.n = len
            end
            return v
        end
    end
    -- chomp/chop [PLACE] (current token: the word; $_ by default): in place;
    -- the number of characters removed, or the last character removed
    local function parseChomp(name)
        nextTok()
        local paren = tok == '('
        if paren then nextTok() end
        local d
        if (paren and tok ~= ')') or (not paren and startsTerm()) then
            local e = paren and expr(0) or expr(9)
            d = lvalues[e]
            if d and d.paren then d = d.single end
            if not d then unsupported(name .. ' on an expression') end
            if d.k == 'list' or d.k == 'aslice' or d.k == 'hslice' or d.k == 'hash' or d.k == 'hderef' then
                unsupported(name .. ' on a list')
            end
            local body = e
            -- (`chomp(my $x = ...)`: the assignment runs first)
            d = { run = body, place = d }
        else
            d = { place = { '_' } }
        end
        if paren then
            if tok ~= ')' then evalDie(code, pos) end
            nextTok()
        end
        local place = d.place
        local function one(c, key, r)
            local v = cget(c, key)
            if v == nil then return r end
            local s = perlStr(v)
            if name == 'chomp' then
                local new, cnt = perl.chomp(s)
                if cnt > 0 then cset(c, key, new) end
                return (r or 0) + cnt
            end
            if s == '' then return r or '' end
            cset(c, key, ssub(s, 1, -2))
            return ssub(s, -1)
        end
        local f = function()
            if d.run then d.run() end
            if place.k == 'array' or place.k == 'aderef' then
                local arr = arrayOf(place, true)
                local r
                for i = 1, alen(arr) do r = one(arr, i, r) end
                return r or (name == 'chomp' and 0 or '')
            end
            local c, key = locate(place, true)
            if not c then perl.die('Modification of a read-only value attempted at (eval 1) line 1.\n') end
            return one(c, key) or (name == 'chomp' and 0 or '')
        end
        return f
    end
    -- the localtime/gmtime of the closure t (now without one): in list
    -- context the fields, in scalar context the date as ctime(3) writes it
    local DAY_NAMES = { 'Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat' }
    local MON_NAMES = { 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec' }
    local function timeFn(name, t)
        local get = name == 'localtime' and perl.localtime or perl.gmtime
        local function fields()
            if not t then return get() end
            local v = sc(t())
            if v == nil then
                warnUninit(name, varName[t], true)
                v = 0
            end
            return get(perl.num(v, name))
        end
        local f = function()
            local tm = fields()
            if #tm == 0 then return nil end
            return sformat('%s %s %2d %02d:%02d:%02d %s', DAY_NAMES[tm[7] + 1], MON_NAMES[tm[5] + 1], tm[4],
                           tm[3], tm[2], tm[1], perlStr(tm[6] + 1900))
        end
        listForm[f] = function()
            local tm = fields()
            return newList({ tunpack(tm, 1, #tm) }, #tm)
        end
        voidUse[f] = name
        return f
    end
    -- the arguments of a list operator: in parentheses, or without them
    -- everything up to the next low-precedence operator
    local function listOpArgs()
        if tok == '(' then return callArgs() end
        local args = {}
        if startsTerm(true) then
            args[1] = expr(3.5)
            while tok == ',' or tok == '=>' do
                nextTok()
                args[#args + 1] = expr(3.5)
            end
        end
        return args
    end
    -- sort LIST, sort BLOCK LIST (current token: the word sort): Perl's
    -- string order, or the order of the block comparing $a and $b
    local function parseSort()
        nextTok()
        local paren = tok == '('
        if paren then nextTok() end
        local cmpBlock
        if tok == '{' then cmpBlock = block() end
        local args = {}
        if paren then
            while tok ~= ')' do
                args[#args + 1] = expr(3.5)
                if tok == ',' or tok == '=>' then
                    nextTok()
                elseif tok ~= ')' then
                    evalDie(code, pos)
                end
            end
            nextTok()
        elseif startsTerm() then
            args = listOpArgs()
        end
        return function()
            local list = flatArgs(args)
            local items = {}
            for i = 1, list.n do items[i] = { list[i] } end
            local sorted
            if cmpBlock then
                -- ($a and $b are package variables, localized by sort)
                local sa, sb = store('a'), store('b')
                local oldA, oldB = sa.a, sb.b
                sorted = perl.sort(items, function(x, y)
                    sa.a, sb.b = x[1], y[1]
                    return perl.num(sc(cmpBlock()))
                end)
                sa.a, sb.b = oldA, oldB
            else
                sorted = perl.sort(items, function(x, y) return perl.cmp(x[1], y[1]) end)
            end
            local out = newList({}, 0)
            for i = 1, #sorted do flatInto(out, sorted[i][1]) end
            return out
        end
    end
    -- reverse LIST (current token: the word reverse): in list context the
    -- elements in reverse order, in scalar context their concatenation (or
    -- $_) reversed
    local function parseReverse()
        nextTok()
        local args = listOpArgs()
        local f = function()
            local str
            if #args == 0 then
                str = perlStr(sc(getVar({ '_' })))
            else
                local a, t = flatArgs(args), {}
                for i = 1, a.n do t[i] = perlStr(a[i]) end
                str = tconcat(t)
            end
            return str:reverse()
        end
        listForm[f] = function()
            local a = flatArgs(args)
            local out = newList({}, 0)
            for i = a.n, 1, -1 do flatInto(out, a[i]) end
            return out
        end
        return f
    end
    -- map BLOCK LIST, map EXPR, LIST, grep BLOCK LIST, grep EXPR, LIST
    -- (current token: the word): $_ is each element in turn (an alias: a
    -- change to it changes the element where it comes from), map gives the
    -- values of the block in list context, grep the elements for which it
    -- is true; in scalar context their number
    local function parseMapGrep(name)
        nextTok()
        local paren = tok == '('
        if paren then nextTok() end
        local body
        if tok == '{' then
            body = block()
        else
            body = expr(3.5)
            if tok ~= ',' and tok ~= '=>' then evalDie(code, pos) end
            nextTok()
        end
        local args = {}
        if paren then
            while tok ~= ')' do
                args[#args + 1] = expr(3.5)
                if tok == ',' or tok == '=>' then
                    nextTok()
                elseif tok ~= ')' then
                    evalDie(code, pos)
                end
            end
            nextTok()
        elseif startsTerm() then
            args = listOpArgs()
        end
        return function()
            local items, cnt, cs, ks, ro = aliasItems(args)
            local st = store('_')
            local old = st._
            local out = newList({}, 0)
            -- ($_ is restored however the block ends)
            local ok, err = pcall(function()
                for i = 1, cnt do
                    st._ = items[i]
                    if name == 'map' then
                        flatInto(out, listOf(body))
                    elseif perl.truthy(sc(body())) then
                        flatInto(out, cget(st, '_'))
                    end
                    writeBack(st, '_', items[i], cs[i], ks[i], ro[i])
                end
            end)
            st._ = old
            if not ok then error(err, 0) end
            return out
        end
    end
    -- is every operand closure but the k-th a defined literal?
    local function othersConstant(list, k)
        for i = 1, #list do
            if i ~= k and not constant[list[i]] then return false end
        end
        return true
    end
    -- a hash term (%name, %$name, %{...}): in list context its keys and
    -- values, in scalar context the number of keys
    local function hashTerm(d)
        local function get()
            local h = hashOf(d, false)
            if type(h) ~= 'table' then return nil end
            return h
        end
        local f = function() return #hashKeys(get()) end
        listForm[f] = function() return hashList(get()) end
        lvalues[f] = d
        pureRead[f] = true
        voidUse[f] = d.k == 'hash' and isLexical(d[1], '%') and 'private hash' or 'a variable'
        return f
    end
    -- Pkg->Name(ARGS) (current token '->' after the package name; with meth
    -- the token after the package name): the function Pkg::Name, called with
    -- the package name first, as Perl calls a class method
    local function classMethod(pkg, meth)
        if not meth then
            nextTok()   -- (past the arrow)
            if tok ~= 'word' then evalDie(code, pos) end
            meth = tokVal
            nextTok()
        end
        local args = {}
        if tok == '(' then args = callArgs() end
        local function call()
            local fn = funcs[pkg .. '::' .. meth]
            if not fn then
                perl.die('Can\'t locate object method "' .. meth .. '" via package "' .. pkg ..
                         '" at (eval 1) line 1.\n')
            end
            local a = flatArgs(args)
            for i = 1, a.n do a[i] = EV.export(a[i]) end
            return fn(pkg, tunpack(a, 1, a.n))
        end
        local f = function() return (call()) end
        listForm[f] = function()
            local r = tpack(call())
            return newList(r, r.n)
        end
        return f
    end
    -- (the range operator in list context: Perl's RANGE_IS_NUMERIC decides
    --  between the integers from a to b and the magic string increment from
    --  a until b, or until the string is longer than b)
    local function range(a, b)
        if isCarray(a) then a = a:tostring() end
        if isCarray(b) then b = b:tostring() end
        local out = newList({}, 0)
        local strA, strB = type(a) == 'string', type(b) == 'string'
        local isNumeric = (a ~= nil and not strA) or (b ~= nil and not strB) or
                          (((a == nil and b ~= nil) or (strA and looksLikeNumber(a) and ssub(a, 1, 1) ~= '0')) and
                           (b == nil or looksLikeNumber(b)))
        if isNumeric then
            local i, j = intVal(a, 'range (or flop)'), intVal(b, 'range (or flop)')
            for v = i, j do
                out.n = out.n + 1
                out[out.n] = v
            end
            return out
        end
        local s, e = a == nil and '' or a, b == nil and '' or b
        local len = #e
        while #s <= len do
            flatInto(out, s)
            if s == e then break end
            local nx = (s ~= '' and smatch(s, '^[a-zA-Z]*[0-9]*$')) and perl.increment(s)
            if type(nx) ~= 'string' then break end  -- (not a magic string: it became a number)
            s = nx
        end
        return out
    end
    local function primary()
        local t, v = tok, tokVal
        if t == 'word' and smatch(code, '^[ \t\n\r\f\v]*=>', pos) then
            -- (a bareword before => is a string)
            nextTok()
            local f = function() return v end
            constant[f] = true
            folded[f] = { v }
            return f
        end
        if t == 'num' or t == 'str' then
            nextTok()
            local f = function() return v end
            constant[f] = true
            folded[f] = { v }
            return f
        elseif t == 'istr' then
            nextTok()
            local build, static, nVars = compileInterp(v, 'str')
            local f = function() return build('concatenation (.) or string') end
            if static then constant[f] = true end
            -- (in void context: the function a leading case modifier
            --  stands for, join for "@array" alone, else "string")
            local mod = smatch(v, '^\\([ULQFul])')
            voidUse[f] = mod and EVAL_CASE_FUNC[mod] or
                         smatch(v, '^@[A-Za-z_][A-Za-z0-9_]*$') and 'join or string' or 'string'
            if nVars == 0 then fold(f, {}) end
            return f
        elseif t == 'qw' then
            -- qw(...): a list of the words (each a constant in void context)
            nextTok()
            local words, kids = v, {}
            for i, w in ipairs(words) do
                kids[i] = function() return w end
                folded[kids[i]] = { w }
            end
            local f = function() return newList({ tunpack(words) }, #words, true) end
            voidKids[f] = kids
            parenList[f] = true
            return f
        elseif t == 'var' then
            -- $name, and what follows it right away: [INDEX] (an element of
            -- @name) or {KEY} (of %name); $$name (with [..]/{..}: an element
            -- of what $name refers to)
            local adj = ssub(code, pos, pos)
            nextTok()
            local d
            if v.k then
                d = v       -- ($1, $&)
            elseif adj == '[' and tok == '[' then
                if v[1] == '_' and not v.deref then unsupported('@_') end
                nextTok()
                local idx = scalarCtx(expr(0))
                if tok ~= ']' then evalDie(code, pos) end
                closeTerm()
                if v.deref then
                    d = { k = 'elem', kind = 'ARRAY', base = { place = { v[1] } }, idx = idx }
                else
                    d = { k = 'a', v[1], idx = idx }
                end
            elseif adj == '{' and tok == '{' then
                local key, keyFn = hashSubscript()
                if v.deref then
                    d = { k = 'elem', kind = 'HASH', base = { place = { v[1] } }, key = key, keyFn = keyFn }
                else
                    d = { k = 'h', v[1], key, keyFn = keyFn,
                          hkey = declared['%' .. v[1]] and '%' .. v[1] or nil }
                end
            elseif v.deref then
                d = { k = 'sderef', base = { place = { v[1] } } }
            else
                d = v
            end
            return placeFn(d)
        elseif t == 'array' then
            local adj = ssub(code, pos, pos)
            nextTok()
            return arrayTerm(v, nil, adj)
        elseif t == 'aderef' then
            local b, adj
            if v then
                adj = ssub(code, pos, pos)
                nextTok()
                b = { place = { v } }
            else
                nextTok()   -- (the '{')
                b, adj = derefBlock()
            end
            return arrayTerm(nil, b, adj)
        elseif t == 'hash' then
            nextTok()
            if v.deref then return hashTerm({ k = 'hderef', base = { place = { v[1] } } }) end
            return hashTerm({ k = 'hash', v[1], hkey = declared['%' .. v[1]] and '%' .. v[1] or nil })
        elseif t == 'hderef' then
            nextTok()   -- (the '{')
            return hashTerm({ k = 'hderef', base = derefBlock() })
        elseif t == 'sderef' then
            -- ${ EXPR }, ${ EXPR }[INDEX], ${ EXPR }{KEY}
            nextTok()   -- (the '{')
            local b, adj = derefBlock()
            local d
            if (adj == '[' and tok == '[') or (adj == '{' and tok == '{') then
                d = subscript(b)
            else
                d = { k = 'sderef', base = b }
            end
            return placeFn(d)
        elseif t == 'lastidx' then
            nextTok()
            local d
            if not v then
                d = { k = 'lastidx', base = derefBlock() }   -- ($#{ EXPR })
            elseif v.deref then
                d = { k = 'lastidx', base = { place = { v[1] } } }
            else
                d = { k = 'lastidx', array = v[1] }
            end
            return placeFn(d)
        elseif t == 'subst' or t == 'trans' then
            nextTok()
            local f = editFn(t, v, { '_' })
            if sfind(v[3], 'r', 1, true) then voidUse[f] = NONDESTRUCTIVE[t] end
            return f
        elseif t == 'word' and v == 'undef' then
            -- undef, and undef EXPR (the variable, array or hash becomes
            -- undefined or empty)
            nextTok()
            local d
            if tok == '(' then
                nextTok()
                if tok ~= ')' then
                    d = lvalues[expr(0)]
                    if not d then unsupported('undef(EXPR)') end
                end
                if tok ~= ')' then evalDie(code, pos) end
                nextTok()
            elseif tok == 'var' or tok == 'array' or tok == 'hash' or tok == 'aderef' or
                   tok == 'hderef' or tok == 'sderef' then
                d = lvalues[unary()]
                if not d then unsupported('undef EXPR') end
            end
            if d and d.paren then d = d.single end
            if not d then
                local f = function() return nil end
                lvalues[f] = { k = 'skip' }     -- (undef in a list assignment)
                return f
            end
            if d.k == 'list' or d.k == 'aslice' or d.k == 'hslice' or d.k == 'skip' then
                unsupported('undef on a list')
            end
            return function()
                if d.k == 'array' or d.k == 'aderef' then
                    fillArray(arrayOf(d, true), newList({}, 0))
                elseif d.k == 'hash' or d.k == 'hderef' then
                    local h = hashOf(d, true)
                    for key in pairs(h) do h[key] = nil end
                else
                    setVar(d, nil)
                end
                return nil
            end
        elseif t == 'word' and v == 'my' then
            return parseMy()
        elseif t == 'word' and v == 'split' then
            local f = parseSplit()
            voidUse[f] = 'split'
            return f
        elseif t == 'word' and (v == 'push' or v == 'unshift') then
            return parsePush(v)
        elseif t == 'word' and (v == 'shift' or v == 'pop') then
            return parseShift(v)
        elseif t == 'word' and v == 'splice' then
            return parseSplice()
        elseif t == 'word' and v == 'sort' then
            local f = parseSort()
            voidUse[f] = 'sort'
            return f
        elseif t == 'word' and v == 'reverse' then
            local f = parseReverse()
            voidUse[f] = 'reverse'
            return f
        elseif t == 'word' and (v == 'map' or v == 'grep') then
            return parseMapGrep(v)
        elseif t == 'word' and (v == 'keys' or v == 'values' or v == 'each') then
            return parseKeys(v)
        elseif t == 'word' and (v == 'exists' or v == 'delete') then
            return parseExists(v)
        elseif t == 'word' and (v == 'chomp' or v == 'chop') then
            return parseChomp(v)
        elseif t == 'word' and (v == 'localtime' or v == 'gmtime') then
            nextTok()
            local arg
            if tok == '(' then
                local args = callArgs()
                arg = args[1]
            elseif startsTerm() then
                arg = expr(9)
            end
            return timeFn(v, arg)
        elseif t == 'word' and v == 'return' then
            -- return EXPR: the value of the eval (in its scalar context)
            nextTok()
            local e
            if startsTerm(true) then e = expr(3.2) end
            return function()
                local val
                if e then val = sc(e()) end
                error(setmetatable({ ctl = 'return', value = val }, Ctl), 0)
            end
        elseif t == 'word' and (v == 'next' or v == 'last') then
            -- next/last [LABEL]: leave the iteration or the loop
            nextTok()
            local label
            if tok == 'word' and not EVAL_BIN[tokVal] and not STMT_WORDS[tokVal] then
                label = tokVal
                nextTok()
            end
            loopCtl = loopCtl + 1
            local signal = setmetatable({ ctl = v, label = label }, Ctl)
            return function() error(signal, 0) end
        elseif t == 'word' and v == 'do' then
            -- do BLOCK: the value of the block's last statement
            nextTok()
            if tok ~= '{' then unsupported('do FILE') end
            local body = block()
            local f = function() return body() end
            listForm[f] = function() return listOf(body) end
            voidKids[f] = voidKids[body]
            doBlock[f] = body
            return f
        elseif t == 'word' and v == 'require' then
            -- require Module::Name, require 'file.pl': through the caller's
            -- CORE::GLOBAL::require (as Perl calls an override of require),
            -- with the file name Perl gives it
            nextTok()
            local file, nameFn
            if tok == 'word' then
                file = sgsub(tokVal, '::', '/') .. '.pm'
                nextTok()
            elseif tok == 'num' then
                unsupported('require VERSION')
            else
                nameFn = scalarCtx(expr(9))
            end
            local hook = funcs['CORE::GLOBAL::require']
            funcNames['CORE::GLOBAL::require'] = hook ~= nil
            if not hook then unsupported('require') end
            return function()
                local name = file or perlStr(sc(nameFn()))
                return funcs['CORE::GLOBAL::require'](name)
            end
        elseif t == 'word' and (v == 'die' or v == 'warn') then
            -- die LIST, warn LIST: the message, " at (eval 1) line 1." added
            -- unless it ends in a newline
            nextTok()
            local args = listOpArgs()
            return function()
                local a, parts = flatArgs(args), {}
                for i = 1, a.n do parts[i] = perlStr(a[i]) end
                local msg = tconcat(parts)
                if v == 'warn' then return perl.warn(msg) end
                if msg == '' then msg = 'Died' end
                if ssub(msg, -1) ~= '\n' then msg = msg .. ' at (eval 1) line 1.\n' end
                perl.die(msg)
            end
        elseif t == 'word' and v == 'new' and smatch(code, '^[ \t\n\r\f\v]*[A-Za-z_]', pos) then
            -- new CLASS(ARGS): Perl's indirect object syntax for CLASS->new
            nextTok()
            local pkg = tokVal
            nextTok()
            return classMethod(pkg, 'new')
        elseif t == '(' then
            nextTok()
            local e
            if tok == ')' then
                nextTok()
                e = function() return newList({}, 0, true) end
                lvalues[e] = { k = 'list', list = {} }
            else
                e = expr(0)
                if tok ~= ')' then evalDie(code, pos) end
                nextTok()
            end
            parenList[e] = true
            if tok == '[' then
                -- a list slice (LIST)[INDEXES]: the elements at the indexes (a
                -- negative one counts from the end; one past the end is undef),
                -- in scalar context the last of them; nothing of an empty list
                nextTok()
                local idx = expr(0)
                if tok ~= ']' then evalDie(code, pos) end
                closeTerm()
                local f = function()
                    local list = flatInto(newList({}, 0), listOf(e))
                    local ix = flatInto(newList({}, 0), listOf(idx))
                    local out = newList({}, 0, true)
                    if list.n == 0 then return out end
                    for k = 1, ix.n do
                        local i = intVal(ix[k])
                        if i < 0 then i = i + list.n end
                        out.n = out.n + 1
                        if i >= 0 then out[out.n] = list[i + 1] end
                    end
                    return out
                end
                voidUse[f] = 'list slice'
                return f
            end
            local d = lvalues[e]
            if d and d.k ~= 'list' then
                -- ((PLACE): a list of one place in an assignment, the place
                --  itself for the rest)
                local f = function() return e() end
                lvalues[f] = { k = 'list', list = { d }, paren = true, single = d }
                listForm[f], varName[f], voidUse[f] = listForm[e], varName[e], voidUse[e]
                voidKids[f], folded[f], constant[f] = voidKids[e], folded[e], constant[e]
                if not voidKids[f] and not voidUse[f] and not folded[f] then voidKids[f] = { e } end
                pureRead[f] = pureRead[e]
                parenList[f] = true
                return f
            end
            return e
        elseif t == '[' then
            -- [LIST]: a reference to a new array of the values
            nextTok()
            local e
            if tok ~= ']' then e = expr(0) end
            if tok ~= ']' then evalDie(code, pos) end
            closeTerm()
            local f = function()
                local list = newList({}, 0)
                if e then flatInto(list, listOf(e)) end
                return EV.aref(list)
            end
            voidUse[f] = 'anonymous array ([])'
            return f
        elseif t == '{' then
            -- {LIST}: a reference to a new hash of the keys and values
            nextTok()
            local e
            if tok ~= '}' then e = expr(0) end
            if tok ~= '}' then evalDie(code, pos) end
            closeTerm()
            local f = function()
                local h = setmetatable({}, PerlHash)
                if e then fillHash(h, flatInto(newList({}, 0), listOf(e)), 'anonymous hash') end
                return h
            end
            voidUse[f] = 'anonymous hash ({})'
            return f
        elseif t == 'regex' then
            -- a bare /re/ matches $_
            nextTok()
            local m, ml = regexFn(v[1], v[2])
            local f = function() return boolVal(m(getVar({ '_' }), NAME_)) end
            listForm[f] = function() return ml(getVar({ '_' }), NAME_) end
            return f
        elseif t == 'word' then
            -- (a Perl builtin, else a function of the caller's funcs)
            local fn = EVAL_FUNCS[v]
            local userFn = not fn
            if userFn then
                if EVAL_UNSUPPORTED[v] then unsupported(EVAL_UNSUPPORTED[v]) end
                if STMT_WORDS[v] then evalDie(code, pos) end
                -- (looked up again at run time, among the functions of the run)
                fn = funcs[v]
                funcNames[v] = fn ~= nil
            end
            local qualified = sfind(v, '::', 1, true)
            if qualified and smatch(code, '^[ \t\n\r\f\v]*%->', pos) then
                nextTok()
                return classMethod(v)
            end
            if not fn and not qualified then unsupported('function ' .. v .. '()') end
            nextTok()
            local isList = EVAL_LIST_OPS[v] or userFn
            local args = {}
            if tok == '(' then
                args = callArgs()
            elseif EVAL_NAMED_UNARY[v] and startsTerm() then
                args[1] = expr(9)
            elseif isList then
                args = listOpArgs()
            end
            local unaryDefault = EVAL_NAMED_UNARY[v] and not EVAL_NO_DEFAULT[v] and #args == 0
            -- (a builtin warns about an undef argument, see EVAL_UNINIT)
            local uninitDesc = not userFn and EVAL_UNINIT[v] or nil
            local f = function()
                local func = fn
                if userFn then func = funcs[v] end
                if not func then
                    -- (a package's function that is not there, as Perl's
                    --  run time says)
                    perl.die('Undefined subroutine &' .. v .. ' called at (eval 1) line 1.\n')
                end
                if unaryDefault then    -- ($_ by default)
                    local x = sc(getVar({ '_' }))
                    if x == nil and uninitDesc then warnUninit(uninitDesc, NAME_, true) end
                    return func(x)
                end
                if userFn then
                    -- (@_ aliases the arguments: perl.setArg assigns to the
                    --  variable passed, as `$_[0] = $val` does; the values
                    --  leave the code, EV.export)
                    local a, alias = newList({}, 0), {}
                    for i = 1, #args do
                        local val, d = listOf(args[i]), lvalues[args[i]]
                        if d and not LIST_PLACE[d.k] and getmetatable(val) ~= PerlList then
                            alias[a.n] = d
                        end
                        flatInto(a, val)
                    end
                    for i = 1, a.n do a[i] = EV.export(a[i]) end
                    local oldAlias = argAlias
                    argAlias = function(k, val)
                        if not alias[k] then
                            perl.die('Modification of a read-only value attempted at (eval 1) line 1.\n')
                        end
                        setVar(alias[k], val)
                    end
                    local r = tpack(pcall(func, tunpack(a, 1, a.n)))
                    argAlias = oldAlias
                    if not r[1] then error(r[2], 0) end
                    return tunpack(r, 2, r.n)
                end
                if isList then
                    local a = flatArgs(args, uninitDesc)
                    return func(tunpack(a, 1, a.n))
                end
                local a = {}
                for i = 1, #args do a[i] = sc(args[i]()) end
                if uninitDesc then
                    for i = 1, #args do
                        if a[i] == nil then warnUninit(uninitDesc, varName[args[i]], othersConstant(args, i)) end
                    end
                end
                return func(tunpack(a, 1, #args))
            end
            if userFn or v == 'unpack' then
                -- (in list context all the values the function returns)
                listForm[f] = function()
                    local r = tpack(f())
                    return newList(r, r.n)
                end
            end
            if not userFn then
                if not isList then
                    for i = 1, #args do scalarCtx(args[i]) end
                end
                voidUse[f] = EVAL_VOID[v]
                if EVAL_FOLD[v] and not unaryDefault then fold(f, args) end
            end
            return f
        end
        evalDie(code, pos)
    end
    -- ++/-- on the variable behind closure e (prefix: the new value,
    -- postfix: the old one; ++ on a non-numeric string is Perl's magic
    -- increment)
    local function incDec(op, e, prefix)
        local v = lvalues[e]
        if v and v.paren then v = v.single end
        if not v or LIST_PLACE[v.k] or v.k == 'skip' or v.k == 'lastidx' then
            unsupported(op .. ' on an expression')
        end
        local pre = not pureRead[e] and e
        return function()
            if pre then pre() end
            local c, key = locate(v, true)
            if not c then perl.die('Modification of a read-only value attempted at (eval 1) line 1.\n') end
            if key == nil then
                perl.die('Modification of non-creatable array value attempted at (eval 1) line 1.\n')
            end
            local old = sc(cget(c, key))
            local new
            if op == '++' then
                new = type(old) == 'string' and old ~= '' and not smatch(old, '^[ \t\n\r\f\v]*[-+]?[%d.]') and
                      perl.increment(old) or perl.num(old) + 1
            else
                new = perl.num(old) - 1
            end
            cset(c, key, new)
            if prefix then return new end
            return old == nil and (op == '++' and 0 or nil) or old
        end
    end
    unary = function()
        if tok == '!' then
            nextTok()
            local e = unary()
            local f = function() return boolVal(not perl.truthy(sc(e()))) end
            voidUse[f] = 'not'
            return fold(f, { scalarCtx(e) }, true)
        elseif tok == '-' then
            nextTok()
            local e = scalarCtx(unary())
            local f = function()
                local v = sc(e())
                -- (Perl negates a string that is not a number as a string:
                --  -"foo" is "-foo", -"-foo" is "+foo", -"+5" is "-5")
                if type(v) == 'string' then
                    local c = ssub(v, 1, 1)
                    if smatch(c, '^[A-Za-z_]') then return '-' .. v end
                    if c == '+' or (c == '-' and not looksLikeNumber(v)) then
                        return (c == '-' and '+' or '-') .. ssub(v, 2)
                    end
                end
                return -numArg(v, e, 'neg', true)
            end
            voidUse[f] = NUM_OPS.neg
            return fold(f, { e })
        elseif tok == '+' then
            nextTok()
            return unary()
        elseif tok == '\\' then
            -- a reference: to an array, a hash, a scalar variable (which
            -- the box it gives out holds from now on, see Alias), else to a
            -- copy of the value (perl.str shows it as Perl does, "SCALAR(0x...)")
            local at = tokPos
            nextTok()
            local e = unary()
            local d = lvalues[e]
            local paren = d and d.paren
            if paren then d = d.single end
            local k = d and d.k
            -- (\(@a): a reference to each element)
            if paren and LIST_PLACE[k] then unsupported('reference \\ to a list', at) end
            local pre = not pureRead[e] and e
            local f
            if d and (k == 'array' or k == 'aderef') then
                f = function()
                    if pre then pre() end
                    return EV.aref(arrayOf(d, true))
                end
            elseif d and (k == 'hash' or k == 'hderef') then
                f = function()
                    if pre then pre() end
                    return hashOf(d, true)
                end
            elseif d and k == nil then
                hasAlias = true
                local name = d[1]
                f = function()
                    if pre then pre() end
                    local st = store(name)
                    local old = st[name]
                    if type(old) == 'table' and getmetatable(old) == Alias then return old.cell end
                    local cell = { ref = 'SCALAR', value = old }
                    st[name] = setmetatable({ cell = cell }, Alias)
                    if st == vars then aliasedVars = true end
                    return cell
                end
            elseif d and (k == 'h' or k == 'a' or k == 'elem') then
                -- (an element: a box that reads and writes it)
                f = function()
                    if pre then pre() end
                    local c, key = locate(d, true)
                    if key == nil then
                        perl.die('Modification of non-creatable array value attempted at (eval 1) line 1.\n')
                    end
                    return setmetatable({ ref = 'SCALAR', c = c, k = key }, ElemRef)
                end
            elseif d and k == 'sderef' then
                f = function()
                    if pre then pre() end
                    return container(d.base, 'SCALAR', true)
                end
            elseif d and k ~= 'cap' and k ~= 'amp' and k ~= 'skip' then
                unsupported('reference \\ to a list', at)
            else
                f = function() return { ref = 'SCALAR', value = sc(e()) } end
            end
            voidUse[f] = 'single ref constructor'
            return f
        elseif tok == '++' or tok == '--' then
            local op = tok
            nextTok()
            return incDec(op, unary(), true)
        elseif tok == 'word' and tokVal == 'not' then
            nextTok()
            local e = scalarCtx(expr(3))
            local f = function() return boolVal(not perl.truthy(sc(e()))) end
            voidUse[f] = 'not'
            return fold(f, { e }, true)
        end
        local p = primary()
        p = postfix(lvalues[p], p)
        if tok == '++' or tok == '--' then
            local op = tok
            nextTok()
            return incDec(op, p, false)
        end
        return p
    end
    -- (the descriptions Perl's warnings give the string operators)
    local STR_OPS = { ['.'] = 'concatenation (.) or string', eq = 'string eq', ne = 'string ne',
                      lt = 'string lt', gt = 'string gt', le = 'string le', ge = 'string ge',
                      cmp = 'string comparison (cmp)' }
    -- a binary operator on the closures l0 and r0; quietLeft: an undef left
    -- operand does not warn (the compound assignments .= += -=)
    local function binaryOp(op, l0, r0, quietLeft)
        if op == ',' or op == '=>' then
            return function()
                local out = newList({}, 0, true)
                flatInto(out, listOf(l0))
                flatInto(out, listOf(r0))
                return out
            end
        end
        local function l() return sc(l0()) end
        local function r() return sc(r0()) end
        -- (an operand is the only non-constant one when the other is a literal)
        local lSingle, rSingle = constant[r0] or false, constant[l0] or false
        -- numeric operands: Perl numifies the right one first
        local function nums()
            local a, b = l(), r()
            b = numArg(b, r0, op, rSingle)
            if a == nil and quietLeft then return 0, b end
            return numArg(a, l0, op, lSingle), b
        end
        local function strs()
            local a, b = l(), r()
            local desc = STR_OPS[op]
            if a == nil and quietLeft then a = '' else a = strArg(a, l0, desc, lSingle) end
            return a, strArg(b, r0, desc, rSingle)
        end
        -- (integer operands: a UV's bits, a double cast as Perl casts it)
        local function ints()
            local a, b = nums()
            return toIV(a) or 0, toIV(b) or 0
        end
        if op == 'or' or op == '||' then
            return function() local v = l() if perl.truthy(v) then return v end return r() end
        elseif op == 'and' or op == '&&' then
            return function() local v = l() if not perl.truthy(v) then return v end return r() end
        elseif op == '//' then
            return function() local v = l() if v ~= nil then return v end return r() end
        elseif op == 'xor' then
            return function() return boolVal(perl.truthy(l()) ~= perl.truthy(r())) end
        elseif op == '==' then return function() return boolVal(cmpNum(nums()) == 0) end
        elseif op == '!=' then return function() return boolVal(cmpNum(nums()) ~= 0) end
        elseif op == '<=>' then return function() return cmpNum(nums()) end
        elseif op == '<' then return function() return boolVal(cmpNum(nums()) < 0) end
        elseif op == '>' then return function() return boolVal(cmpNum(nums()) > 0) end
        elseif op == '<=' then return function() return boolVal(cmpNum(nums()) <= 0) end
        elseif op == '>=' then return function() return boolVal(cmpNum(nums()) >= 0) end
        elseif op == 'eq' then return function() return boolVal(cmpStr(strs()) == 0) end
        elseif op == 'ne' then return function() return boolVal(cmpStr(strs()) ~= 0) end
        elseif op == 'cmp' then return function() return cmpStr(strs()) end
        elseif op == 'lt' then return function() return boolVal(cmpStr(strs()) < 0) end
        elseif op == 'gt' then return function() return boolVal(cmpStr(strs()) > 0) end
        elseif op == 'le' then return function() return boolVal(cmpStr(strs()) <= 0) end
        elseif op == 'ge' then return function() return boolVal(cmpStr(strs()) >= 0) end
        elseif op == '+' then return function() local a, b = nums() return a + b end
        elseif op == '-' then return function() local a, b = nums() return a - b end
        elseif op == '*' then return function() local a, b = nums() return a * b end
        elseif op == '/' then
            return function()
                local a, d = nums()
                if d == 0 then perl.die('Illegal division by zero at (eval 1) line 1.\n') end
                return a / d
            end
        elseif op == '%' then
            return function()
                -- (pp_modulo: integers -- a UV with its own % -- or, for a
                --  double beyond the integers, Lua's float %, which also
                --  takes the sign of the right operand)
                local a, d = nums()
                a, d = trunc(a), trunc(d)
                if d == 0 then perl.die('Illegal modulus zero at (eval 1) line 1.\n') end
                return a % d
            end
        elseif op == '**' then return function() local a, b = nums() return a ^ b end
        elseif op == '.' then return function() local a, b = strs() return a .. b end
        elseif op == '&' then return function() local a, b = ints() return a & b end
        elseif op == '|' then return function() local a, b = ints() return a | b end
        elseif op == '^' then return function() local a, b = ints() return a ~ b end
        elseif op == '<<' then return function() local a, b = ints() return a << b end
        elseif op == '>>' then return function() local a, b = ints() return a >> b end
        end
        -- (op == 'x': the count first)
        return function()
            local a, b = l(), r()
            local count = mtointeger(trunc(numArg(b, r0, 'x', rSingle))) or 0
            -- (Perl names the string operand only when the count is a literal)
            return srep(strArg(a, lSingle and l0 or nil, 'repeat (x)', lSingle), count)
        end
    end
    -- (the comparisons: their folded value, true or false, does not warn in
    --  void context)
    local BOOL_OPS = { ['=='] = 1, ['!='] = 1, ['<'] = 1, ['>'] = 1, ['<='] = 1, ['>='] = 1,
                       eq = 1, ne = 1, lt = 1, gt = 1, le = 1, ge = 1, xor = 1 }
    local function binary(op, l0, r0, quietLeft)
        local f = binaryOp(op, l0, r0, quietLeft)
        if op == ',' or op == '=>' then
            voidKids[f] = { l0, r0 }
            commaOf[f] = voidKids[f]
            -- (a list of places: the target of a list assignment)
            local dl, dr = lvalues[l0], lvalues[r0]
            if dl and dr then
                local list = {}
                for _, d in ipairs({ dl, dr }) do
                    if d.k == 'list' then
                        for _, x in ipairs(d.list) do list[#list + 1] = x end
                    else
                        list[#list + 1] = d
                    end
                end
                lvalues[f] = { k = 'list', list = list }
            end
        elseif op == 'or' or op == '||' or op == 'and' or op == '&&' or op == '//' then
            scalarCtx(condCheck(l0))
            -- (a literal left operand decides at compile time: it is the
            --  value, or the right operand stands in the operator's place)
            local c = folded[l0]
            local decides
            if c then
                if op == '//' then
                    decides = true
                elseif op == 'or' or op == '||' then
                    decides = perl.truthy(c[1])
                else
                    decides = not perl.truthy(c[1])
                end
            end
            if decides then
                folded[f] = { c[1], quiet = true }
            elseif c and folded[r0] then
                folded[f] = { folded[r0][1], quiet = true }
            else
                voidKids[f] = { r0 }
            end
        else
            scalarCtx(l0)
            scalarCtx(r0)
            voidUse[f] = op == 'xor' and 'logical xor' or NUM_OPS[op] or STR_OPS[op]
            fold(f, { l0, r0 }, BOOL_OPS[op])
            if op == 'x' and parenList[l0] then
                -- ((LIST) x N in list context: the list repeated)
                listForm[f] = function()
                    local src = flatInto(newList({}, 0), listOf(l0))
                    local cnt = mtointeger(trunc(numArg(sc(r0()), r0, 'x', constant[l0] or false))) or 0
                    local out = newList({}, 0)
                    for _ = 1, cnt do flatInto(out, src) end
                    return out
                end
            end
        end
        return f
    end
    expr = function(minPrec)
        local left = unary()
        while true do
            local op = tok
            if op == 'word' then op = tokVal end
            local info = EVAL_BIN[op]
            if not info or info[1] < minPrec then break end
            local prec, assoc = info[1], info[2]
            local opPos = tokPos
            nextTok()
            local l = left
            if (op == ',' or op == '=>') and (tok == ')' or tok == ';' or tok == 'eof' or tok == ']' or tok == '}') then
                -- (a trailing comma)
                local empty = function() return newList({}, 0, true) end
                lvalues[empty] = { k = 'list', list = {} }
                left = binary(',', l, empty)
            elseif op == '?' then
                local a = expr(3.5)     -- (the middle operand may be an assignment)
                if tok ~= ':' then evalDie(code, pos) end
                nextTok()
                local b = expr(4)
                condCheck(l)
                left = function() if perl.truthy(sc(l())) then return a() end return b() end
                -- (in list context the branch's list)
                listForm[left] = function() if perl.truthy(sc(l())) then return listOf(a) end return listOf(b) end
                -- (a literal condition chooses the branch at compile time)
                scalarCtx(l)
                local c = folded[l]
                if c then
                    local chosen = perl.truthy(c[1]) and a or b
                    voidKids[left] = { chosen }
                    folded[left] = folded[chosen]
                else
                    voidKids[left] = { a, b }
                end
            elseif op == '..' then
                -- the range operator: in list context the list from the left
                -- to the right value (in scalar context Perl's flip-flop)
                local r = expr(prec + 0.001)
                local text = code
                left = function()
                    evalUnsupported(text, opPos, 'range operator .. in scalar context (flip-flop)')
                end
                listForm[left] = function() return range(sc(l()), sc(r())) end
                voidUse[left] = 'range (or flop)'
            elseif op == '=' then
                local v = lvalues[l]
                if not v then unsupported('assignment to an expression') end
                local r = expr(prec)
                -- (`my` runs after the value: a fresh variable each time)
                local pre = not pureRead[l] and l
                if LIST_PLACE[v.k] then
                    left = function()
                        local val = listOf(r)
                        if pre then pre() end
                        return setVar(v, val)
                    end
                else
                    scalarCtx(r)
                    left = function()
                        local val = r()
                        if pre then pre() end
                        return setVar(v, val)
                    end
                    if folded[r] then constAssign[left] = true end
                    -- (the assignment is the variable: `($x = $y) =~ s/...//`)
                    lvalues[left] = v
                end
            elseif EVAL_ASSIGN_OP[op] then
                local v = lvalues[l]
                if v and v.paren then v = v.single end
                if not v or LIST_PLACE[v.k] or v.k == 'skip' or v.k == 'lastidx' then
                    unsupported(op .. ' on this kind of target')
                end
                local pre = not pureRead[l] and l
                -- (the place, located once per evaluation)
                local cur = {}
                local target = function()
                    if pre then pre() end
                    local c, key = locate(v, true)
                    if not c then perl.die('Modification of a read-only value attempted at (eval 1) line 1.\n') end
                    if key == nil then
                        perl.die('Modification of non-creatable array value attempted at (eval 1) line 1.\n')
                    end
                    cur[1], cur[2] = c, key
                    return cget(c, key)
                end
                varName[target] = nameOf(v)
                -- (an undef target is quietly 0 or '' for .= += -= -- and
                --  ||= &&= //=, which do not use its value)
                local apply = binary(EVAL_ASSIGN_OP[op], target, expr(prec),
                                     op == '.=' or op == '+=' or op == '-=')
                left = function()
                    local c0, k0 = cur[1], cur[2]
                    local val = sc(apply())
                    cset(cur[1], cur[2], val)
                    cur[1], cur[2] = c0, k0
                    return val
                end
                lvalues[left] = v
            elseif (op == '=~' or op == '!~') and (tok == 'subst' or tok == 'trans') then
                local v = lvalues[l]
                if v and v.paren then v = v.single end
                if not v or LIST_PLACE[v.k] or v.k == 'skip' then
                    unsupported(op .. ' s/// or tr/// on an expression')
                end
                if op == '!~' then evalDie(code, pos) end
                local kind, parts = tok, tokVal
                nextTok()
                left = editFn(kind, parts, v, not pureRead[l] and l)
                -- (tr///r warns in void context only on a `my` scalar)
                if sfind(parts[3], 'r', 1, true) and (kind == 'subst' or
                   (v.k == nil and isLexical(v[1], '$'))) then
                    voidUse[left] = NONDESTRUCTIVE[kind]
                end
            elseif op == '=~' or op == '!~' then
                if tok ~= 'regex' then unsupported(op .. ' with a pattern expression') end
                local m, ml = regexFn(tokVal[1], tokVal[2])
                nextTok()
                local neg = op == '!~'
                local lName = varName[l]
                left = function()
                    local r = m(l(), lName)
                    if neg then r = not r end
                    return boolVal(r)
                end
                if neg then voidUse[left] = 'negative pattern binding (!~)' end
                if not neg then listForm[left] = function() return ml(l(), lName) end end
            else
                -- (a left-associative operator: its right operand has only
                --  the operators that bind tighter)
                left = binary(op, l, expr(assoc == 'R' and prec or prec + 0.001))
            end
            if assoc == 'N' then
                local o2 = tok == 'word' and tokVal or tok
                if EVAL_BIN[o2] and EVAL_BIN[o2][1] == prec then evalDie(code, pos) end
            end
        end
        return left
    end
    -- statements: EXPR [if COND | unless COND | for LIST | while COND |
    -- until COND], the block forms of if/unless, the loops, bare blocks,
    -- separated by ';'
    local statements
    -- a block {...} (current token '{'); void: a loop body, whose statements
    -- are all in void context (else the last one gives the block's value)
    block = function(void)
        if tok ~= '{' then evalDie(code, pos) end
        nextTok()
        local stmts = statements('}')
        nextTok()
        if void then
            for k = 1, #stmts do inVoid(stmts[k]) end
        else
            voidStatements(stmts)
        end
        local f = function()
            local r
            for k = 1, #stmts do r = stmts[k]() end
            return r
        end
        if not void then voidKids[f] = { stmts[#stmts] } end
        -- (in list context the last statement gives its list)
        listForm[f] = function()
            for k = 1, #stmts - 1 do stmts[k]() end
            if #stmts == 0 then return newList({}, 0) end
            return listOf(stmts[#stmts])
        end
        return f
    end
    local function condition()
        if tok ~= '(' then evalDie(code, pos) end
        nextTok()
        local c = scalarCtx(condCheck(expr(0)))
        if tok ~= ')' then evalDie(code, pos) end
        nextTok()
        return c
    end
    -- loops ...............................................................
    -- A loop body that contains next or last (`guarded`) runs under pcall:
    -- they raise their Ctl object, which the loop with the label (or the
    -- innermost one) catches.
    -- the body of a loop (current token '{'), and whether it can be left
    -- through next/last
    local function loopBody()
        local before = loopCtl
        local body = block(true)
        return body, loopCtl ~= before
    end
    -- run a loop body once: nil to go on, 'next' or 'last' when it said so
    local function runBody(body, guarded, label)
        if not guarded then
            body()
            return nil
        end
        local ok, err = pcall(body)
        if ok then return nil end
        if getmetatable(err) == Ctl and err.ctl ~= 'return' and (err.label == nil or err.label == label) then
            return err.ctl
        end
        error(err, 0)
    end
    -- foreach over the list closure listE with the loop variable name
    -- (aliasing each element, restored after the loop); its value is '',
    -- undef when last left it
    local function foreachFn(name, listE, body, guarded, label)
        return function()
            local items, cnt, cs, ks, ro = aliasItems(listE and { listE } or {})
            local st = store(name)
            local old = st[name]
            local ok, r = pcall(function()
                for i = 1, cnt do
                    st[name] = items[i]
                    local how = runBody(body, guarded, label)
                    writeBack(st, name, items[i], cs[i], ks[i], ro[i])
                    if how == 'last' then return nil end
                end
                return ''
            end)
            st[name] = old
            if not ok then error(r, 0) end
            return r
        end
    end
    -- for/foreach (current token: what follows the keyword): foreach with
    -- `my $x`, `$x` or $_, or the C-style for (INIT; COND; STEP)
    local function parseFor(label)
        local name, isMy
        if tok == 'word' and tokVal == 'my' then
            nextTok()
            isMy = true
        end
        if tok == 'var' then
            if tokVal.k or tokVal.deref then unsupported('this kind of loop variable') end
            name = tokVal[1]
            nextTok()
        elseif isMy then
            unsupported('this kind of loop variable')
        end
        if tok ~= '(' then evalDie(code, pos) end
        nextTok()
        local listE
        if tok ~= ')' then
            if not name and tok == ';' then
                listE = nil
            else
                listE = expr(0)
            end
        end
        if not name and tok == ';' then
            -- for (INIT; COND; STEP) BLOCK: the value is the last condition's
            local init = listE
            nextTok()
            local cond, step
            if tok ~= ';' then cond = scalarCtx(expr(0)) end
            if tok ~= ';' then evalDie(code, pos) end
            nextTok()
            if tok ~= ')' then step = expr(0) end
            if tok ~= ')' then evalDie(code, pos) end
            nextTok()
            if init then inVoid(init) end
            if step then inVoid(step) end
            local body, guarded = loopBody()
            return function()
                if init then init() end
                local c
                while true do
                    if cond then
                        c = sc(cond())
                        if not perl.truthy(c) then break end
                    end
                    if runBody(body, guarded, label) == 'last' then return nil end
                    if step then step() end
                end
                return c
            end
        end
        if tok ~= ')' then evalDie(code, pos) end
        nextTok()
        if isMy then declared[name] = true end
        local body, guarded = loopBody()
        return foreachFn(name or '_', listE, body, guarded, label)
    end
    -- while/until (COND) BLOCK (current token '('): the value is the last
    -- condition's
    local function parseWhile(neg, label)
        if tok ~= '(' then evalDie(code, pos) end
        nextTok()
        local cond
        if tok ~= ')' then cond = scalarCtx(expr(0)) end
        if tok ~= ')' then evalDie(code, pos) end
        nextTok()
        local body, guarded = loopBody()
        if tok == 'word' and tokVal == 'continue' then unsupported('continue block') end
        return function()
            local c
            while true do
                if cond then
                    c = sc(cond())
                    if perl.truthy(c) == neg then break end
                end
                if runBody(body, guarded, label) == 'last' then return nil end
            end
            return c
        end
    end
    -- (after a '{' that starts a statement: a word or a quoted string and
    --  then `,` or `=>`, the start of an anonymous hash)
    local HASH_START = { '^[ \t\n\r\f\v]*[A-Za-z_][A-Za-z0-9_]*[ \t\n\r\f\v]*()',
                         "^[ \t\n\r\f\v]*'[^']*'[ \t\n\r\f\v]*()", '^[ \t\n\r\f\v]*"[^"]*"[ \t\n\r\f\v]*()' }
    local function anonHashAhead()
        for _, pat in ipairs(HASH_START) do
            local after = smatch(code, pat, pos)
            if after and (ssub(code, after, after) == ',' or ssub(code, after, after + 1) == '=>') then
                return true
            end
        end
        return false
    end
    local function statement()
        local ctlBefore = loopCtl
        -- LABEL: (of a loop, for next/last)
        local label
        if tok == 'word' and not EVAL_BIN[tokVal] and not STMT_WORDS[tokVal] and
           smatch(code, '^[ \t\n\r\f\v]*:', pos) and not smatch(code, '^[ \t\n\r\f\v]*::', pos) then
            label = tokVal
            nextTok()
            nextTok()
        end
        if tok == 'word' and (tokVal == 'if' or tokVal == 'unless') then
            local neg = tokVal == 'unless'
            nextTok()
            local conds, bodies = { condition() }, {}
            bodies[1] = block()
            while tok == 'word' and tokVal == 'elsif' do
                nextTok()
                conds[#conds + 1] = condition()
                bodies[#bodies + 1] = block()
            end
            local elseBody
            if tok == 'word' and tokVal == 'else' then
                nextTok()
                elseBody = block()
            end
            local f = function()
                local r
                for k = 1, #conds do
                    r = sc(conds[k]())
                    if perl.truthy(r) ~= (k == 1 and neg) then return bodies[k]() end
                end
                if elseBody then return elseBody() end
                return r
            end
            -- (in void context the bodies that can run: a literal condition
            --  decides at compile time)
            local kids = {}
            voidKids[f] = kids
            for k = 1, #conds do
                local c = folded[conds[k]]
                if not c then
                    kids[#kids + 1] = bodies[k]
                elseif perl.truthy(c[1]) ~= (k == 1 and neg) then
                    kids[#kids + 1] = bodies[k]
                    return f, true
                end
            end
            kids[#kids + 1] = elseBody
            return f, true
        elseif tok == 'word' and (tokVal == 'for' or tokVal == 'foreach') then
            nextTok()
            return parseFor(label), true
        elseif tok == 'word' and (tokVal == 'while' or tokVal == 'until') then
            local neg = tokVal == 'until'
            nextTok()
            return parseWhile(neg, label), true
        elseif tok == '{' and not anonHashAhead() then
            -- (a bare block; `{ WORD =>` or `{ 'string',` is an anonymous
            --  hash instead, as Perl guesses)
            local body = block()
            if loopCtl == ctlBefore then return body, true end
            -- (a bare block is a loop that runs once: next and last leave it)
            local f = function()
                local ok, r = pcall(body)
                if ok then return r end
                if getmetatable(r) == Ctl and r.ctl ~= 'return' and (r.label == nil or r.label == label) then
                    return nil
                end
                error(r, 0)
            end
            voidKids[f] = voidKids[body]
            return f, true
        end
        local e = expr(0)
        if tok == 'word' and (tokVal == 'if' or tokVal == 'unless') then
            local neg = tokVal == 'unless'
            nextTok()
            local c, body = scalarCtx(condCheck(expr(0))), e
            e = function()
                local r = sc(c())
                if perl.truthy(r) ~= neg then return body() end
                return r
            end
            -- (`EXPR if COND` is `COND && EXPR`: a literal condition decides
            --  at compile time, see binary)
            local lit = folded[c]
            if not lit then
                voidKids[e] = { body }
            elseif perl.truthy(lit[1]) == neg then
                voidKids[e] = {}
            elseif folded[body] then
                folded[e] = { folded[body][1], quiet = true }
            else
                voidKids[e] = { body }
            end
        elseif tok == 'word' and (tokVal == 'for' or tokVal == 'foreach') then
            -- EXPR for LIST: EXPR for each element in $_
            nextTok()
            local listE = expr(0)
            inVoid(e)
            e = foreachFn('_', listE, e, loopCtl ~= ctlBefore)
        elseif tok == 'word' and (tokVal == 'while' or tokVal == 'until') then
            -- EXPR while COND (do BLOCK while COND: the block first)
            local neg = tokVal == 'until'
            nextTok()
            local cond = scalarCtx(expr(0))
            local body, guarded = e, loopCtl ~= ctlBefore
            local first = doBlock[e]
            inVoid(e)
            e = function()
                if first then body() end
                local c
                while true do
                    c = sc(cond())
                    if perl.truthy(c) == neg then break end
                    if first then
                        body()
                    elseif runBody(body, guarded) == 'last' then
                        return nil
                    end
                end
                return c
            end
        end
        return e, false
    end
    statements = function(endTok)
        local stmts = {}
        while true do
            while tok == ';' do nextTok() end
            if tok == endTok then break end
            if tok == 'eof' then evalDie(code, pos) end
            local e, isBlock = statement()
            stmts[#stmts + 1] = e
            if not isBlock and tok ~= ';' and tok ~= endTok then
                if tok == 'word' or tok == 'var' or tok == '{' then evalDie(code, tokPos) end
                evalDie(code, pos)
            end
        end
        return stmts
    end
    -- the code text of a s///e replacement, parsed with this eval's
    -- variables: returns the closure that runs it (its last statement's)
    subCode = function(text)
        local saved = { code, pos, n, tok, tokVal, tokPos, lastKind }
        code, pos, n, tok = text, 1, #text, nil
        nextTok()
        local stmts = statements('eof')
        code, pos, n, tok, tokVal, tokPos, lastKind = tunpack(saved, 1, 7)
        voidStatements(stmts)
        if #stmts == 1 then return stmts[1] end
        local f = function()
            local r
            for k = 1, #stmts do r = stmts[k]() end
            return r
        end
        return f
    end
    -- the text of a variable expression in an interpolated string (see
    -- interpExtent), parsed as an expression of this eval
    subExpr = function(text)
        local saved = { code, pos, n, tok, tokVal, tokPos, lastKind }
        code, pos, n, tok = text, 1, #text, nil
        nextTok()
        local e = expr(0)
        if tok ~= 'eof' then evalDie(code, pos) end
        code, pos, n, tok, tokVal, tokPos, lastKind = tunpack(saved, 1, 7)
        return e
    end
    nextTok()
    local stmts = statements('eof')
    voidStatements(stmts)
    -- (the value of the last statement: in scalar context, or thrown away
    --  in a void-context eval)
    if not (opts and opts.void) and #stmts > 0 then scalarCtx(stmts[#stmts]) end
    local function main()
        local r
        for k = 1, #stmts do r = stmts[k]() end
        return sc(r)
    end
    return function(vars1, funcs1, outer)
        -- (the state of the run this one interrupts, if any)
        local oldVars, oldFuncs, oldLex, oldCaps, oldMatch, oldAliased = vars, funcs, lex, caps, lastMatch, aliasedVars
        vars, funcs, lex, aliasedVars = vars1, funcs1, {}, false
        if outer then caps, lastMatch = { tunpack(outer) }, outer.amp else caps, lastMatch = {}, nil end
        local oldWarnAt = swapWarnAt(' at (eval 1) line 1.\n')
        local ok, rtn = pcall(main)
        swapWarnAt(oldWarnAt)
        if aliasedVars then
            -- (the caller's variables that `\` aliased get their values back)
            for name, v in pairs(vars) do
                if type(v) == 'table' and getmetatable(v) == Alias then vars[name] = v.cell.value end
            end
        end
        vars, funcs, lex, caps, lastMatch, aliasedVars = oldVars, oldFuncs, oldLex, oldCaps, oldMatch, oldAliased
        if not ok then
            if getmetatable(rtn) ~= Ctl then error(rtn, 0) end
            if rtn.ctl == 'return' then
                rtn = rtn.value
            else
                -- (next/last outside a loop)
                perl.warn('Exiting eval via ' .. rtn.ctl .. ' at (eval 1) line 1.\n')
                if rtn.label then
                    perl.die('Label not found for "' .. rtn.ctl .. ' ' .. rtn.label .. '" at (eval 1) line 1.\n')
                end
                perl.die('Can\'t "' .. rtn.ctl .. '" outside a loop block at (eval 1) line 1.\n')
            end
        end
        return EV.export(rtn)
    end
end

-- (compiled codes by code text and options; emptied when full)
local evalCache = { progs = {}, size = 0, max = 512, noFuncs = {} }
function perl.eval(code, vars, funcs, outer, opts)
    code = perlStr(code)
    funcs = funcs or evalCache.noFuncs
    local key = code
    if opts then
        -- (the options that change the compilation: void, globals)
        local sig = opts.void and 'v' or ''
        if opts.globals then
            local g = {}
            for name in pairs(opts.globals) do g[#g + 1] = name end
            tsort(g)
            sig = sig .. ':' .. tconcat(g, ',')
        end
        key = sig .. '\0' .. code
    end
    local prog = evalCache.progs[key]
    if prog then
        -- (compiled with other functions: a name that is there now and was
        --  not then, or the other way round)
        for name, had in pairs(prog.funcNames) do
            if (funcs[name] ~= nil) ~= had then
                prog = nil
                break
            end
        end
    end
    if not prog then
        prog = { warns = {}, funcNames = {} }
        local ok, res = pcall(compileEval, code, funcs, opts, prog.warns, prog.funcNames)
        if ok then
            prog.run = res
        elseif getmetatable(res) == PerlDie then
            prog.err = res      -- (a syntax error, or code outside the subset)
        else
            error(res, 0)
        end
        if evalCache.size >= evalCache.max then evalCache.progs, evalCache.size = {}, 0 end
        evalCache.progs[key] = prog
        evalCache.size = evalCache.size + 1
    end
    local warns = prog.warns
    for i = 1, #warns do perl.warn(warns[i]) end
    if prog.err then error(prog.err, 0) end
    return prog.run(vars or {}, funcs, outer)
end
