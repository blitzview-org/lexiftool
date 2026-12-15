--------------------------------------------------------------------------------
-- File:         test/test_perl_numlit.lua
--
-- Description:  Perl's numeric literals in perl.eval (decimal with
--               underscores, fraction and exponent, hexadecimal, binary,
--               octal with 0o or a leading 0, hexadecimal floating point,
--               integers beyond 2^63 and 2^64, the compile errors of a
--               digit the base does not have), next to string numification
--               (no radix prefixes there; decimal integers at the IV/UV/NV
--               boundaries, through perl.num, `+ 0` and int()) and
--               hex()/oct(). The expectations
--               come from perl: the value and its kind (IV: integer, UV,
--               NV: float, a string), and for a compile error the message
--               up to its location.
--------------------------------------------------------------------------------

local TestLib = require('test.TestLib')
local is, ok, done = TestLib.is, TestLib.ok, TestLib.done
local perl = require('lexiftool.perl')

-- (code, what perl's eval of it gives; valueOnly: the value alone -- string
--  numification gives the port's number kind, not necessarily Perl's IV/NV
--  flags, which do not show in a value's text)
local CASES = {
    { "010",                         "integer 8" },
    { "0",                           "integer 0" },
    { "00",                          "integer 0" },
    { "007",                         "integer 7" },
    { "0_10",                        "integer 8" },
    { "08",                          "die: Illegal octal digit '8'" },
    { "018",                         "die: Illegal octal digit '8'" },
    { "0b10",                        "integer 2" },
    { "0B10",                        "integer 2" },
    { "0b",                          "die: No digits found for binary literal" },
    { "0b2",                         "die: Illegal binary digit '2'" },
    { "0b1_0",                       "integer 2" },
    { "0b_1",                        "integer 1" },
    { "0b1_",                        "integer 1" },
    { "1_000",                       "integer 1000" },
    { "1__000",                      "integer 1000" },
    { "1_",                          "integer 1" },
    { "0x",                          "die: No digits found for hexadecimal literal" },
    { "0x_ff",                       "integer 255" },
    { "0xf_f",                       "integer 255" },
    { "0Xff",                        "integer 255" },
    { "0xf_",                        "integer 15" },
    { "0o17",                        "integer 15" },
    { "0O17",                        "integer 15" },
    { "0o",                          "die: No digits found for octal literal" },
    { "0o8",                         "die: Illegal octal digit '8'" },
    { "1_000.5",                     "float 1000.5" },
    { "1_000.5_5",                   "float 1000.55" },
    { "1e3",                         "float 1000" },
    { "1e+3",                        "float 1000" },
    { "1E-3",                        "float 0.001" },
    { "1_0e1_0",                     "float 100000000000" },
    { "1e",                          "die: syntax error" },
    { ".5",                          "float 0.5" },
    { "5.",                          "float 5" },
    { "5.e3",                        "float 5000" },
    { ".5e1",                        "float 5" },
    { "1.5_",                        "float 1.5" },
    { "0.5",                         "float 0.5" },
    { "00.5",                        "string 05" },
    { "07.5",                        "string 75" },
    { "08.5",                        "die: Illegal octal digit '8'" },
    { "0e0",                         "float 0" },
    { "01e2",                        "die: syntax error" },
    { "0x1p3",                       "float 8" },
    { "1.0",                         "float 1" },
    { "0xFFFFFFFFFFFFFFFF",          "UV 18446744073709551615" },
    { "0x10000000000000000",         "float 1.84467440737096e+19" },
    { "18446744073709551615",        "UV 18446744073709551615" },
    { "18446744073709551616",        "float 1.84467440737096e+19" },
    { "9223372036854775807",         "integer 9223372036854775807" },
    { "9223372036854775808",         "UV 9223372036854775808" },
    { "99999999999999999999",        "float 1e+20" },
    { "01777777777777777777777",     "UV 18446744073709551615" },
    { "02000000000000000000000",     "float 1.84467440737096e+19" },
    { "0b1111111111111111111111111111111111111111111111111111111111111111", "UV 18446744073709551615" },
    { "0b10000000000000000000000000000000000000000000000000000000000000000", "float 1.84467440737096e+19" },
    { "join(\",\",1..3)",            "string 1,2,3" },
    { "join(\",\",010..012)",        "string 8,9,10" },
    { "0x1.8p1",                     "float 3" },
    { "1_000+1",                     "integer 1001" },
    { "0b10+010",                    "integer 10" },
    { "-010",                        "integer -8" },
    { "1e400",                       "float Inf" },
    { "0.1e-400",                    "float 0" },
    { "5 .5",                        "string 55" },
    { "1e_3",                        "float 1000" },
    { "1_e3",                        "float 1000" },
    { "1._5",                        "float 1.5" },
    { "1_.5",                        "float 1.5" },
    { ".5_5",                        "float 0.55" },
    { "1.5e3_",                      "float 1500" },
    { "1.5e_",                       "die: syntax error" },
    { "0x1p-1",                      "float 0.5" },
    { "0x.8p1",                      "float 1" },
    { "0x1.p1",                      "float 2" },
    { "0x1.8",                       "string 18" },
    { "0x1.8+1",                     "integer 19" },
    { "0b1.1p0",                     "float 1.5" },
    { "0b1p3",                       "float 8" },
    { "01.1p0",                      "float 1.125" },
    { "07p1",                        "float 14" },
    { "0x1P3",                       "float 8" },
    { "0x1p",                        "die: syntax error" },
    { "0xp1",                        "die: No digits found for hexadecimal literal" },
    { "0x_1p0",                      "float 1" },
    { "0x1_p0",                      "float 1" },
    { "0x1p1_0",                     "float 1024" },
    { "0b1.1",                       "string 11" },
    { "0o1.1p0",                     "float 1.125" },
    { "1.5 .5",                      "string 1.55" },
    { "1_000_000",                   "integer 1000000" },
    { "0__1",                        "integer 1" },
    { "1.e5",                        "float 100000" },
    { "1.e",                         "die: syntax error" },
    { "0x8000000000000000",          "UV 9223372036854775808" },
    { "-0x8000000000000000",         "integer -9223372036854775808" },
    { "1.2e+3_4",                    "float 1.2e+34" },
    { "1e_+3",                       "float 1000" },
    { "1e+_3",                       "float 1000" },
    { "0_",                          "integer 0" },
    { "0_7",                         "integer 7" },
    { "1._e3",                       "float 1000" },
    { "1_.e3",                       "float 1000" },
    { "0x1.8_p1",                    "float 3" },
    { "0x1p1_",                      "float 2" },
    { "0b8",                         "die: Illegal binary digit '8'" },
    { "0o_7",                        "integer 7" },
    { "0x1.8p-1_",                   "float 0.75" },
    { "00p1",                        "float 0" },
    { "0p1",                         "die: syntax error" },
    { "0.e1",                        "float 0" },
    { "0b1.2",                       "string 12" },
    { "0x.p1",                       "die: No digits found for hexadecimal literal" },
    { "0_8",                         "die: Illegal octal digit '8'" },
    { "07_8",                        "die: Illegal octal digit '8'" },
    { "-9223372036854775808",        "integer -9223372036854775808" },
    { "\"010\" + 0",                 "10",                  valueOnly = true },
    { "\" 010 \" + 0",               "10",                  valueOnly = true },
    { "\"0x10\" + 0",                "0",                   valueOnly = true },
    { "\"0b10\" + 0",                "0",                   valueOnly = true },
    { "\"1_000\" + 0",               "1",                   valueOnly = true },
    { "\"1e3\" + 0",                 "1000",                valueOnly = true },
    { "\".5\" + 0",                  "0.5",                 valueOnly = true },
    { "hex(\"1__2\")",               "integer 1" },
    { "hex(\"_12\")",                "integer 18" },
    { "hex(\"12_\")",                "integer 18" },
    { "hex(\"x1F\")",                "integer 31" },
    { "hex(\"0X1f\")",               "integer 31" },
    { "hex(\"FFFFFFFFFFFFFFFF\")",   "UV 18446744073709551615" },
    { "hex(\"8000000000000000\")",   "UV 9223372036854775808" },
    { "hex(\"10000000000000000\")",  "float 1.84467440737096e+19" },
    { "hex(\"1g\")",                 "integer 1" },
    { "hex(\"\")",                   "integer 0" },
    { "oct(\"0o17\")",               "integer 15" },
    { "oct(\"o17\")",                "integer 15" },
    { "oct(\"017\")",                "integer 15" },
    { "oct(\"0b1_01\")",             "integer 5" },
    { "oct(\"B11\")",                "integer 3" },
    { "oct(\"X1F\")",                "integer 31" },
    { "oct(\" 0x1F\")",              "integer 31" },
    { "oct(\"1777777777777777777777\")", "UV 18446744073709551615" },
    { "oct(\"2000000000000000000000\")", "float 1.84467440737096e+19" },
    { "oct(\"789\")",                "integer 7" },
    { "oct(\"1__7\")",               "integer 1" },
    { "oct(\"00x1\")",               "integer 0" },
    { "9223372036854775808 == 9223372036854775808", "integer 1" },
    { "0xFFFFFFFFFFFFFFFF + 1",      "float 1.84467440737096e+19" },
    { "18446744073709551615 - 1",    "UV 18446744073709551614" },
    { "-9223372036854775808",        "integer -9223372036854775808" },
}

-- the outcome of perl.eval(code) in the form of CASES: the kind and value,
-- or the die message up to its location
local function outcome(code, valueOnly)
    local okRun, res = pcall(perl.eval, code, {})
    if not okRun then
        return 'die: ' .. (perl.isDie(res) and res.msg or tostring(res)):gsub(' at %(eval.*', ''):gsub('\n.*', '')
    end
    if valueOnly then return perl.str(res) end
    local kind = math.type(res) or (perl.isUV(res) and 'UV') or type(res)
    return kind .. ' ' .. perl.str(res)
end

-- (a string that is not a number warns, as in Perl; not part of the check)
local oldWarn = perl.SIG.__WARN__
perl.SIG.__WARN__ = function() end
for _, case in ipairs(CASES) do
    is(case[2], outcome(case[1], case.valueOnly), 'perl.eval(' .. ('%q'):format(case[1]) .. ') as in Perl')
end
perl.SIG.__WARN__ = oldWarn

-- String numification of decimal integers, as Perl's grok_number reads them:
-- an IV up to 2^63-1, a positive UV up to 2^64-1 (surrounding whitespace, a
-- sign and leading zeros allowed), a double (NV) beyond, with a fraction or
-- an exponent, and for a string with trailing garbage (which warns). The
-- expectation is the kind and value of `$s + 0` in perl (B's IOK/IsUV/NOK
-- flags of the result); strings whose `+ 0` turns an integral double into
-- an integer (pp_add's IV_please: "1e19" + 0 is a UV) are left out. warns:
-- perl warns "isn't numeric in addition (+)".
local STR_CASES = {
    { "0",                                               "IV 0" },
    { "12",                                              "IV 12" },
    { "-12",                                             "IV -12" },
    { "12abc",                                           "NV 12", warns = true },
    { " 12 ",                                            "IV 12" },
    { "+12",                                             "IV 12" },
    { "9007199254740992",                                "IV 9007199254740992" },
    { "9007199254740993",                                "IV 9007199254740993" },
    { "-9007199254740993",                               "IV -9007199254740993" },
    { "9223372036854775807",                             "IV 9223372036854775807" },
    { "9223372036854775808",                             "UV 9223372036854775808" },
    { "-9223372036854775807",                            "IV -9223372036854775807" },
    { "-9223372036854775808",                            "IV -9223372036854775808" },
    { "-9223372036854775809",                            "NV -9.22337203685478e+18" },
    { "18446744073709551614",                            "UV 18446744073709551614" },
    { "18446744073709551615",                            "UV 18446744073709551615" },
    { "18446744073709551616",                            "NV 1.84467440737096e+19" },
    { "18446744073709551617",                            "NV 1.84467440737096e+19" },
    { "99999999999999999999",                            "NV 1e+20" },
    { " 18446744073709551615",                           "UV 18446744073709551615" },
    { "18446744073709551615 ",                           "UV 18446744073709551615" },
    { " \t18446744073709551615\n",                       "UV 18446744073709551615" },
    { "+18446744073709551615",                           "UV 18446744073709551615" },
    { "+9223372036854775808",                            "UV 9223372036854775808" },
    { "0018446744073709551615",                          "UV 18446744073709551615" },
    { "00000000000000000000000018446744073709551615",    "UV 18446744073709551615" },
    { "0009223372036854775807",                          "IV 9223372036854775807" },
    { "-18446744073709551615",                           "NV -1.84467440737096e+19" },
    { "-18446744073709551616",                           "NV -1.84467440737096e+19" },
    { "18446744073709551615abc",                         "NV 1.84467440737096e+19", warns = true },
    { "9223372036854775808abc",                          "NV 9.22337203685478e+18", warns = true },
    { "9223372036854775807abc",                          "NV 9.22337203685478e+18", warns = true },
    { "9007199254740993abc",                             "NV 9.00719925474099e+15", warns = true },
    { "-9007199254740993abc",                            "NV -9.00719925474099e+15", warns = true },
    { "-9223372036854775809x",                           "NV -9.22337203685478e+18", warns = true },
    { "18446744073709551615 x",                          "NV 1.84467440737096e+19", warns = true },
    { "18446744073709551615.0",                          "NV 1.84467440737096e+19" },
    { "18446744073709551615.",                           "NV 1.84467440737096e+19" },
    { "9223372036854775808.5",                           "NV 9.22337203685478e+18" },
    { "9223372036854775807.0",                           "NV 9.22337203685478e+18" },
    { "9007199254740993.0",                              "NV 9.00719925474099e+15" },
    { "1844674407370955161.5",                           "NV 1.84467440737096e+18" },
    { "18446744073709551615e0",                          "NV 1.84467440737096e+19" },
    { "1e20",                                            "NV 1e+20" },
    { "1e400",                                           "NV Inf" },
    { "-1e400",                                          "NV -Inf" },
    { "12345678901234567890",                            "UV 12345678901234567890" },
    { "0x10",                                            "NV 0", warns = true },
    { "- 5",                                             "NV 0", warns = true },
    { "abc",                                             "NV 0", warns = true },
    { "",                                                "NV 0", warns = true },
}

-- the kind of a value the port gives: IV (integer), UV (object) or NV (float)
local function kindOf(v)
    if perl.isUV(v) then return 'UV' end
    if math.type(v) == 'integer' then return 'IV' end
    return 'NV'
end

-- (the port's kind matches Perl's; an integral NV below 2^53 may be an
--  integer in the port, which prints the same -- "12abc" is Perl's NV 12)
local function sameKind(want, v)
    local wk = want:match('^(%u+) ')
    local k = kindOf(v)
    if k == wk then return want end
    if wk == 'NV' and k == 'IV' and v > -2 ^ 53 and v < 2 ^ 53 then return want end
    return k .. ' ' .. perl.str(v)
end

-- (a string as a Lua literal on one line, for the test names)
local function show(s)
    return (('%q'):format(s):gsub('\\\n', '\\n'))
end

local warned
perl.SIG.__WARN__ = function() warned = true end
for _, case in ipairs(STR_CASES) do
    local s, want = case[1], case[2]
    warned = false
    local n = perl.num(s, '+')
    is(sameKind(want, n), want, ('perl.num(%s) as in Perl'):format(show(s)))
    is(perl.str(n), want:match(' (.*)$'), ('perl.str(perl.num(%s)) as in Perl'):format(show(s)))
    is(warned, case.warns or false, ('perl.num(%s) warns as in Perl'):format(show(s)))
    local r = s + 0     -- (the string metatable's __add)
    is(sameKind(want, r), want, ('%s + 0 as in Perl'):format(show(s)))
end
perl.SIG.__WARN__ = oldWarn

-- int() of a string: pp_int gives a UV for a double from 2^63 to below 2^64,
-- an NV below -2^63 + 1 or from 2^64 on (perl: int($s), B's flags)
local INT_CASES = {
    { "1e19",                        "UV 10000000000000000000" },
    { "1.5e19",                      "UV 15000000000000000000" },
    { "1e20",                        "NV 1e+20" },
    { "9223372036854775807abc",      "UV 9223372036854775808" },
    { "-9223372036854775808abc",     "NV -9.22337203685478e+18" },
    { "-9223372036854775807abc",     "NV -9.22337203685478e+18" },
    { "18446744073709551615",        "UV 18446744073709551615" },
    { "18446744073709551614abc",     "NV 1.84467440737096e+19" },
    { "-1e19",                       "NV -1e+19" },
    { "12.7",                        "IV 12" },
    { "-12.7",                       "IV -12" },
    { "1e15",                        "IV 1000000000000000" },
}
perl.SIG.__WARN__ = function() end
for _, case in ipairs(INT_CASES) do
    local r = perl.int(case[1])
    is(kindOf(r) .. ' ' .. perl.str(r), case[2], ('int(%q) as in Perl'):format(case[1]))
end
perl.SIG.__WARN__ = oldWarn

-- a v-string (two dots in a decimal number) is outside the subset
local okRun, err = pcall(perl.eval, '1.5.6', {})
ok(not okRun and perl.isUnsupported(err), 'a v-string literal is reported as unsupported')

done()
