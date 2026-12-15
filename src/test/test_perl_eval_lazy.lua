--------------------------------------------------------------------------------
-- File:         test/test_perl_eval_lazy.lua
--
-- Description:  the facade's eval part (lexiftool/perl/eval.lua, the
--               Perl-subset interpreter) loads on the first call of one of
--               its functions, not with the library: the library and the
--               CLI load without it, the first perl.eval loads it, and a
--               stub a module bound to a local before that keeps working
--               after it. A code that is only a decimal integer literal
--               (ProcessBinaryData's Format count, `string[4]`) needs no
--               interpreter: perl.eval gives its value without loading the
--               part, the same value (and number subtype) the interpreter
--               gives.
--------------------------------------------------------------------------------

local TestLib = require('test.TestLib')
local is, ok, done = TestLib.is, TestLib.ok, TestLib.done

-- (the runner unloads the library before each test file and TestLib loads
--  it afresh, so what is loaded here is what loading the library loads)
require('lexiftool')
require('lexiftool.main')
local perl = require('lexiftool.perl')
is(nil, package.loaded['lexiftool.perl.eval'], 'loading the library and the CLI leaves the eval part unloaded')

-- (Pentax.jpg's maker notes have Format counts such as `string[4]`, which
--  ProcessBinaryData evaluates with perl.eval)
local ExifTool = require('lexiftool')
local calls, wrapped = 0, perl.eval
perl.eval = function(...) calls = calls + 1 return wrapped(...) end
local info = ExifTool.new():ImageInfo(TestLib.T_DIR .. '/images/Pentax.jpg')
perl.eval = wrapped
ok(calls > 0 and info.Make ~= nil, 'reading Pentax.jpg evaluates Format counts')
is(nil, package.loaded['lexiftool.perl.eval'], 'an integer-literal Format count leaves the eval part unloaded')

-- (bound before the load, as a ported module binds a facade function)
local evalStub, setArgStub, unsupportedStub = perl.eval, perl.setArg, perl.unsupported
ok(type(evalStub) == 'function' and type(setArgStub) == 'function' and type(unsupportedStub) == 'function',
   'perl.eval, perl.setArg and perl.unsupported exist before the load')

is(10, evalStub('10'), 'an integer literal needs no interpreter')
is(nil, package.loaded['lexiftool.perl.eval'], 'an integer literal leaves the eval part unloaded')

is(5, perl.eval([[$x + 2]], { x = 3 }), 'the first perl.eval works')
ok(package.loaded['lexiftool.perl.eval'] ~= nil, 'the first perl.eval loads the eval part')
ok(perl.eval ~= evalStub, 'the load puts the real perl.eval into the table')

is('ab', perl.str(evalStub([[$x . 'b']], { x = 'a' })), 'a perl.eval bound before the load still works')
local funcs = { Bump = function(arg) setArgStub(0, arg .. '!') return 1 end }
is('x!', perl.str(evalStub([[my $t = 'x'; Bump($t); $t]], {}, funcs)),
   'a perl.setArg bound before the load still works')
local okCall, err = pcall(unsupportedStub, 'require Foo')
ok(not okCall and perl.isUnsupported(err), 'a perl.unsupported bound before the load still works')

-- The integer-literal fast path (still in the stub bound above) against the
-- interpreter (now in the table): the same outcome, value and number subtype
-- for what it takes and what it passes on.
local function outcome(fn, code)
    local okRun, res = pcall(fn, code, {})
    if not okRun then return 'die: ' .. (perl.isDie(res) and res.msg or tostring(res)):gsub('\n$', '') end
    return (math.type(res) or (perl.isUV(res) and 'UV') or type(res)) .. ' ' .. perl.str(res)
end
for _, code in ipairs({ '0', '00', '007', '010', '4', '10', '1000', '123456789012345678',
                        '1234567890123456789', '9223372036854775807', '9223372036854775808',
                        '18446744073709551615', '99999999999999999999', ' 4', '4 ', '4\n', '+4', '-4',
                        '4.0', '4.', '1e3', '0x10', '0b10', '1_000', '', '0 ', ' ', 'a', 4, 4.5 }) do
    is(outcome(perl.eval, code), outcome(evalStub, code),
       'perl.eval(' .. ('%q'):format(code):gsub('\\\n', '\\n') .. ') with and without the interpreter')
end
-- and what the fast path passes on gets Perl's value (from perl: a leading 0
-- is octal, 0b binary, `_` is dropped; beyond the IV range a UV, beyond 2^64
-- a double)
for _, case in ipairs({ { '00', 'integer 0' }, { '007', 'integer 7' }, { '010', 'integer 8' },
                        { '0b10', 'integer 2' }, { '1_000', 'integer 1000' }, { '0x10', 'integer 16' },
                        { '4.', 'float 4' }, { '1e3', 'float 1000' },
                        { '1234567890123456789', 'integer 1234567890123456789' },
                        { '9223372036854775808', 'UV 9223372036854775808' },
                        { '18446744073709551615', 'UV 18446744073709551615' },
                        { '99999999999999999999', 'float 1e+20' } }) do
    is(case[2], outcome(evalStub, case[1]), 'perl.eval(' .. ('%q'):format(case[1]) .. ') as in Perl')
end

done()
