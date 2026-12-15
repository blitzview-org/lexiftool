--------------------------------------------------------------------------------
-- File:         lexiftool/perl/time.lua
--
-- Description:  Perl facade (lexiftool/perl.lua), time part: Time::Local
--               (timegm, timelocal), time64.c's gmtime/localtime, Time::Piece's
--               strptime, time, localtime and POSIX::strftime.
--------------------------------------------------------------------------------

-- Frequently used library functions as local aliases (see lexiftool/perl.lua).
local sbyte = string.byte
local smatch = string.match
local sfind = string.find
local ssub = string.sub
local mfloor = math.floor
local mtype = math.type
local mtointeger = math.tointeger

local core = require('lexiftool.perl.core')
local numeric = require('lexiftool.perl.numeric')
local perl = core.perl
local asciiLower = core.asciiLower
local perlStr = numeric.perlStr
local sys = require('lexiftool.sys')

-- Days since 1970-01-01 for a civil date (Howard Hinnant's algorithm); the
-- calendar arithmetic behind Time::Piece's normalisation below (gmtime is
-- time64.c's own, timegm/timelocal use Time::Local's formula), which must
-- not go through os.time/os.date: those follow the local zone and reject
-- dates outside the platform's time_t range.
local function daysFromCivil(year, month, day)
    year = year - (month <= 2 and 1 or 0)
    local era = (year >= 0 and year // 400) or ((year - 399) // 400)
    local yoe = year - era * 400
    local doy = ((153 * (month + (month > 2 and -3 or 9))) + 2) // 5 + day - 1
    local doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
    return era * 146097 + doe - 719468
end

-- Inverse of daysFromCivil: civil date from days since 1970-01-01
local function civilFromDays(z)
    z = z + 719468
    local era = (z >= 0 and z // 146097) or ((z - 146096) // 146097)
    local doe = z - era * 146097
    local yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
    local y = yoe + era * 400
    local doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
    local mp = (5 * doy + 2) // 153
    local d = doy - (153 * mp + 2) // 5 + 1
    local m = mp + (mp < 10 and 3 or -9)
    return y + (m <= 2 and 1 or 0), m, d
end

-- Time::Local (version 1.35, the module Perl ships; exiftool calls its
-- timegm and timelocal) -- module state, computed when the module loads,
-- and its private subs, in one table.
local TL = { }
TL.MonthDays = { 31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 }

-- Determine breakpoint for rolling century
TL.ThisYear = os.date('*t').year - 1900
TL.Breakpoint = (TL.ThisYear + 50) % 100
TL.NextCentury = TL.ThisYear - TL.ThisYear % 100
if TL.Breakpoint < 50 then TL.NextCentury = TL.NextCentury + 100 end
TL.Century = TL.NextCentury - 100
TL.SecOff = 0

-- recent localtime()'s limit is the year 2**31 ($MaxDay = 365 * (2**31))
TL.MaxDay = 365 * 2147483648

-- %Cheat: the month-start cache of _daygm. Like the original it is keyed by
-- pack('ss', $month, $year) -- both truncated to signed 16 bits, so two
-- years 65536 apart share an entry and the later one reuses the earlier
-- one's value -- and refilled whenever the cached value is 0 (`||=`).
TL.Cheat = { }
TL.Epoc = 0

-- pack('s', $v): the integer value truncated to a signed 16-bit short
function TL.short(v)
    local n = perl.int(perl.num(v))
    if mtype(n) ~= 'integer' then n = math.tointeger(n) or 0 end
    return ((n + 32768) & 0xffff) - 32768
end

-- _daygm($_[3], $_[4], $_[5]): days since the epoch for mday/month/year
-- (year as an offset from 1900); Perl's int() truncates toward zero, also
-- for the years before 0 the formula reaches
function TL.daygm(mday, month, year)
    local key = TL.short(month) * 65536 + TL.short(year)
    local days = TL.Cheat[key]
    if not days or days == 0 then
        local m = perl.int(perl.num(month) + 10) % 12
        local y = perl.num(year) + 1900 - perl.int(m / 10)
        days = ((365 * y)
            + perl.int(y / 4)
            - perl.int(y / 100)
            + perl.int(y / 400)
            + perl.int(((m * 306) + 5) / 10))
            - TL.Epoc
        TL.Cheat[key] = days
    end
    return perl.num(mday) + days
end

-- Determine the EPOC day for this machine ($Epoc = _daygm(gmtime(0))),
-- then clear the cache as epoc has changed
TL.Epoc = TL.daygm(1, 0, 70)
TL.Cheat = { }

-- this file's chunk name, which TL.croak skips like Carp skips Time::Local
TL.SOURCE = debug.getinfo(1, 'S').source

-- Carp::croak() as Time::Local calls it: a Perl die whose message ends in
-- " at FILE line N.\n", naming the first caller outside the module (here:
-- outside this file), so the eval around a conversion catches it like
-- Perl's and CleanWarning reduces it to the bare text.
function TL.croak(msg)
    local level = 3
    local info = debug.getinfo(level, 'Sl')
    while info and (info.source == TL.SOURCE or info.what == 'C') do
        level = level + 1
        info = debug.getinfo(level, 'Sl')
    end
    info = info or { source = '=?', currentline = 0 }
    perl.die(msg .. ' at ' .. info.source:sub(2) .. ' line ' .. info.currentline .. '.\n')
end

-- Leap-year test of Time::Local (_is_leap_year)
function TL.isLeapYear(y)
    y = perl.int(y)
    if y % 4 ~= 0 then return false end
    if y % 100 ~= 0 then return true end
    if y % 400 ~= 0 then return false end
    return true
end

-- Time::Local::timegm($sec,$min,$hour,$mday,$mon,$year), line for line -
-- Unix time for a UTC date. $mon is 0-based; a year of 1000 or more is the
-- full year, 0..99 a two-digit year in the rolling century window, anything
-- else an offset from 1900. The arguments may be strings, as Perl's regex
-- captures are: they are compared numerically, and a croak quotes them as
-- given ("Day '00' out of range 1..31"). Out-of-range values croak (month
-- 0..11, day 1..days in that month, hour 0..23, minute 0..59, second
-- 0..59 after int()), and so does a day count beyond $MaxDay; fractional
-- seconds survive.
function perl.timegm(sec, min, hour, mday, month, year)
    local nsec = perl.num(sec)
    local subsec = nsec - perl.int(nsec)
    sec = perl.int(nsec)
    year = perl.num(year)

    if year >= 1000 then
        year = year - 1900
    elseif year < 100 and year >= 0 then
        year = year + ((year > TL.Breakpoint) and TL.Century or TL.NextCentury)
    end

    local nmon, nmday = perl.num(month), perl.num(mday)
    local nhour, nmin = perl.num(hour), perl.num(min)
    if nmon > 11 or nmon < 0 then
        TL.croak("Month '" .. perl.str(month) .. "' out of range 0..11")
    end
    local md = TL.MonthDays[perl.int(nmon) + 1]
    if nmon == 1 and TL.isLeapYear(year + 1900) then md = md + 1 end
    if nmday > md or nmday < 1 then
        TL.croak("Day '" .. perl.str(mday) .. "' out of range 1.." .. md)
    end
    if nhour > 23 or nhour < 0 then
        TL.croak("Hour '" .. perl.str(hour) .. "' out of range 0..23")
    end
    if nmin > 59 or nmin < 0 then
        TL.croak("Minute '" .. perl.str(min) .. "' out of range 0..59")
    end
    if sec >= 60 or sec < 0 then
        TL.croak("Second '" .. perl.str(sec) .. "' out of range 0..59")
    end

    local days = TL.daygm(mday, month, year)

    if math.abs(days) > TL.MaxDay then
        local msg = 'Day too big - abs(' .. perl.str(days) .. ') > ' .. perl.str(TL.MaxDay) .. '\n'
        year = year + 1900
        msg = msg .. 'Cannot handle date (' .. perl.str(sec) .. ', ' .. perl.str(min) .. ', ' ..
            perl.str(hour) .. ', ' .. perl.str(mday) .. ', ' .. perl.str(month) .. ', ' ..
            perl.str(year) .. ')'
        TL.croak(msg)
    end

    -- Adding in the $subsec value last seems to prevent floating point errors
    -- from creeping in.
    return (sec + TL.SecOff + (60 * nmin) + (3600 * nhour) + (86400 * days)) + subsec
end

-- Time::Local's _timegm(localtime($t)): the local wall-clock time of $t read
-- back as if it were UTC (no munging, no checks; the same month cache).
function TL.localAsGm(t)
    local lt = perl.localtime(t)
    return TL.SecOff + lt[1] + 60 * lt[2] + 3600 * lt[3] + 86400 * TL.daygm(lt[4], lt[5], lt[6])
end

-- Time::Local::timelocal($sec,$min,$hour,$mday,$mon,$year) (Time::Local
-- 1.35, line for line) - Unix time for a local date. $mon is 0-based; a
-- year of 1000 or more is the full year, 0..99 a two-digit year in
-- Time::Local's rolling century window, anything else an offset from 1900.
-- DST is resolved through localtime() round trips like the original does
-- (a time in a DST gap moves forward, an ambiguous one takes the earlier
-- (DST) instant); fractional seconds survive. The range checks and their
-- croak are perl.timegm's, reported for the caller of perl.timelocal.
function perl.timelocal(sec, min, hour, mday, mon, year)
    local nsec = perl.num(sec)
    local subsec = nsec - perl.int(nsec)
    sec = perl.int(nsec)
    local ref_t = perl.timegm(sec, min, hour, mday, mon, year)
    local loc_for_ref_t = TL.localAsGm(ref_t)
    local zone_off = loc_for_ref_t - ref_t
    if zone_off == 0 then return loc_for_ref_t + subsec end
    -- Adjust for timezone
    local loc_t = ref_t - zone_off
    -- Are we close to a DST change or are we done
    local dst_off = ref_t - TL.localAsGm(loc_t)
    -- If this evaluates to true, it means that the value in $loc_t is
    -- the _second_ hour after a DST change where the local time moves
    -- backward.
    if dst_off == 0 and ((ref_t - 3600) - TL.localAsGm(loc_t - 3600) < 0) then
        return (loc_t - 3600) + subsec
    end
    -- Adjust for DST change
    loc_t = loc_t + dst_off
    if dst_off > 0 then return loc_t + subsec end
    -- If the original date was a non-existent gap in a forward DST jump, we
    -- should now have the wrong answer - undo the DST adjustment
    local lt = perl.localtime(loc_t)
    if lt[1] ~= sec or lt[2] ~= perl.num(min) or lt[3] ~= perl.num(hour) then loc_t = loc_t - dst_off end
    return loc_t + subsec
end

-- Perl's own gmtime/localtime (time64.c and pp_sys.c's pp_gmtime of Perl
-- 5.42, in use since Perl 5.12), ported line for line, so that both give
-- Perl's result for any time and on every platform -- where Lua's os.date
-- fails for times its C library rejects (on Windows everything before 1970
-- and after the year 3000).
--  - pp_gmtime floors the argument (an NV), and gives the empty list for
--    NaN and for times beyond its bounds (TIME_LOWER_BOUND/UPPER_BOUND, the
--    years -2147481748 and 2147483647). Its "gmtime(...) too large/small/
--    failed" warnings are WARN_OVERFLOW ones, emitted only where warnings
--    are enabled: no caller in the port has them (the library has no
--    `use warnings`, and the exiftool script, which has, calls neither),
--    so none are emitted here.
--  - gmtime is time64.c's own calendar arithmetic (Perl_gmtime64_r; Perl
--    never uses the system's gmtime outside VMS), in doubles as there --
--    in C: util.gmtime64 of lexiftool.util (src/lexiftool/util.c, with
--    its tables, the 2008 shortcut and the 400-year cycles).
--  - localtime (Perl_localtime64_r) uses the system localtime within
--    LOCALTIME_MIN..LOCALTIME_MAX, the range Perl's build found the
--    system's localtime to handle (config.h, see T64.SYSTEM_LOCALTIME
--    below). Outside it, the UTC date's year is mapped to a "safe year"
--    in 2010..2037 with the same calendar (leap year, weekday of January
--    1st, and the neighbouring years' too), the system localtime is taken
--    there, and the year is shifted back -- so the zone rules of the safe
--    year apply, as in Perl. Here the system localtime is os.date('*t');
--    if it fails, the result is the empty list, as Perl's is.
-- (one table: time64.c's names as its fields)
local T64 = {}
T64.julian_days_by_month = {
    { 0, 31, 59, 90, 120, 151, 181, 212, 243, 273, 304, 334 },
    { 0, 31, 60, 91, 121, 152, 182, 213, 244, 274, 305, 335 },
}
T64.length_of_year = { 365, 366 }
-- 28 year calendar cycle between 2010 and 2037
T64.SOLAR_CYCLE_LENGTH = 28
T64.safe_years = {
    2016, 2017, 2018, 2019,
    2020, 2021, 2022, 2023,
    2024, 2025, 2026, 2027,
    2028, 2029, 2030, 2031,
    2032, 2033, 2034, 2035,
    2036, 2037, 2010, 2011,
    2012, 2013, 2014, 2015,
}
-- (pp_sys.c) The 32 bit int year limits the times we can represent to these
-- boundaries with a few days wiggle room to account for time zone offsets
T64.TIME_LOWER_BOUND = -67768100567755200.0    -- Sat Jan  3 00:00:00 -2147481748
T64.TIME_UPPER_BOUND = 67767976233316800.0     -- Sun Dec 29 12:00:00  2147483647

-- SYSTEM_LOCALTIME_MIN/MAX (time64_config.h): LOCALTIME_MIN/MAX of Perl's
-- config.h, which Configure probes on the build machine (the smallest and
-- largest time_t whose localtime() is not NULL, with a tm_year in
-- -1900..INT_MAX, i.e. from the year 0 on), and which win32/config.gc and
-- config.vc fix for the Windows builds:
--   POSIX (64-bit time_t: glibc, macOS, Cygwin): -62167219200 (0000-01-01
--     00:00:00 UTC) .. 67768036191676799 (the end of the year 2147485547),
--     above TIME_UPPER_BOUND, so only the lower limit is ever reached;
--   MSWin32: 0 .. 2147483647 (2038-01-19 03:14:07 UTC), the values of
--     config.gc, i.e. of the gcc build Strawberry Perl is (config_sh.PL
--     raises the maximum to 32535244799 only for an MSVC-built perl).
-- perl.localtimeSystemRange(min, max) replaces them (for tests: to take the
-- safe-year path on a POSIX system as Perl on Windows takes it).
if sys.platform() == 'MSWin32' then
    T64.SYSTEM_LOCALTIME_MIN, T64.SYSTEM_LOCALTIME_MAX = 0.0, 2147483647.0
else
    T64.SYSTEM_LOCALTIME_MIN, T64.SYSTEM_LOCALTIME_MAX = -62167219200.0, 67768036191676799.0
end
function perl.localtimeSystemRange(min, max)
    local oldMin, oldMax = T64.SYSTEM_LOCALTIME_MIN, T64.SYSTEM_LOCALTIME_MAX
    if min ~= nil then T64.SYSTEM_LOCALTIME_MIN, T64.SYSTEM_LOCALTIME_MAX = min + 0.0, max + 0.0 end
    return oldMin, oldMax
end

-- The time zones of ExifTool objects (port: upstream's TimeZone option
-- writes $ENV{TZ} and calls tzset, so in Perl it changes localtime for the
-- whole process and for good; here it belongs to the object that set it).
-- T64.ZONES maps an object to its zone (a lexiftool.sys zone object, read
-- from the option value as the platform's C library reads $ENV{TZ}); weak
-- keys, so the entry goes with the object. The localtime of a call is that
-- of the innermost running function whose first argument is an object with
-- a zone (a method of it: `self`), else the system's -- so library
-- functions without an object (ConvertUnixTime, TimeLocal, ...) take the
-- zone of the object they run for, a helper object that an object's method
-- creates without a zone of its own (Geotag's, SetNewValuesFromFile's
-- source) takes its creator's as in Perl, and an object without one, run
-- on its own, keeps the system's. Per Lua state (and coroutine), with no
-- state outside it.
T64.ZONES = setmetatable({ }, { __mode = 'k' })
function perl.setObjectTimeZone(obj, value)
    T64.ZONES[obj] = sys.tz_new(perl.str(value))
end
-- the zone of the current call, or nil for the system's
function T64.zone()
    local zones = T64.ZONES
    if next(zones) == nil then return nil end
    local getinfo, getlocal = debug.getinfo, debug.getlocal
    local level = 3
    while true do
        local info = getinfo(level, 'u')
        if info == nil then return nil end
        if info.nparams > 0 then
            local _, v = getlocal(level, 1)
            local z = type(v) == 'table' and zones[v]
            if z then return z end
        end
        level = level + 1
    end
end

-- C's int arithmetic on the 32-bit Year (two's-complement wraparound) and
-- the (int) cast of a double (truncation toward zero)
function T64.i32(v)
    return ((v + 0x80000000) & 0xffffffff) - 0x80000000
end
function T64.int(x)
    return mtointeger(x >= 0 and mfloor(x) or math.ceil(x))
end
-- C's integer division (truncates toward zero)
function T64.div(a, b)
    local q = a // b
    if q < 0 and q * b ~= a then q = q + 1 end
    return q
end

-- IS_LEAP(n): n is a tm_year (years since 1900); 1 for a leap year, else 0
function T64.IS_LEAP(n)
    local y = n + 1900
    return ((y % 400 == 0) or (y % 4 == 0 and y % 100 ~= 0)) and 1 or 0
end

function T64.is_exception_century(year)
    return (year % 100 == 0) and (year % 400 ~= 0)
end

-- S_timegm64: seconds since the epoch for a broken-down UTC date (only the
-- year, mon, mday, hour, min and sec fields; tm_year since 1900)
function T64.timegm64(date)
    local days = 0
    local length_of_year = T64.length_of_year
    if date.tm_year > 70 then
        local year = 70
        while year < date.tm_year do
            days = days + length_of_year[T64.IS_LEAP(year) + 1]
            year = year + 1
        end
    elseif date.tm_year < 70 then
        local year = 69
        repeat
            days = days - length_of_year[T64.IS_LEAP(year) + 1]
            year = year - 1
        until year < date.tm_year
    end

    days = days + T64.julian_days_by_month[T64.IS_LEAP(date.tm_year) + 1][date.tm_mon + 1]
    days = days + date.tm_mday - 1

    -- Avoid overflowing the days integer
    local seconds = days + 0.0
    seconds = seconds * 60 * 60 * 24

    seconds = seconds + date.tm_hour * 60 * 60
    seconds = seconds + date.tm_min * 60
    seconds = seconds + date.tm_sec

    return seconds
end

-- The exceptional centuries without leap years cause the cycle to
-- shift by 16
function T64.cycle_offset(year)
    local start_year = 2000
    local year_diff = T64.i32(year - start_year)

    if year > start_year then year_diff = year_diff - 1 end

    local exceptions = T64.div(year_diff, 100)
    exceptions = exceptions - T64.div(year_diff, 400)

    return T64.i32(exceptions * 16)
end

-- For a given year after 2038, pick the latest possible matching
-- year in the 28 year calendar cycle.
--
-- A matching year...
-- 1) Starts on the same day of the week.
-- 2) Has the same leap year status.
--
-- This is so the calendars match up.
--
-- Also the previous year must match.  When doing Jan 1st you might
-- wind up on Dec 31st the previous year when doing a -UTC time zone.
--
-- Finally, the next year must have the same start day of week.  This
-- is for Dec 31st with a +UTC time zone.
-- It doesn't need the same leap year status since we only care about
-- January 1st.
function T64.safe_year(year)
    local year_cycle = T64.i32(year + T64.cycle_offset(year))

    -- Change non-leap xx00 years to an equivalent
    if T64.is_exception_century(year) then
        year_cycle = T64.i32(year_cycle + 11)
    end

    -- Also xx01 years, since the previous year will be wrong
    if T64.is_exception_century(T64.i32(year - 1)) then
        year_cycle = T64.i32(year_cycle + 17)
    end

    -- (C's %= keeps the dividend's sign, and a negative remainder gets
    -- SOLAR_CYCLE_LENGTH added: together Lua's %)
    year_cycle = year_cycle % T64.SOLAR_CYCLE_LENGTH
    return T64.safe_years[year_cycle + 1]
end

-- Perl_gmtime64_r: the broken-down UTC time of a time (a double), as a
-- struct TM (field names of struct tm, tm_year since 1900); the arithmetic
-- is util.gmtime64 (lexiftool.util), which pp_gmtime below calls directly
T64.gmtime64 = require('lexiftool.util').gmtime64
function T64.gmtime64_r(time)
    local sec, min, hour, mday, mon, year, wday, yday = T64.gmtime64(time)
    return {
        tm_sec = sec, tm_min = min, tm_hour = hour, tm_mday = mday, tm_mon = mon,
        tm_year = year, tm_wday = wday, tm_yday = yday, tm_isdst = 0,
    }
end

-- Perl_localtime64_r: the broken-down local time of a time (a double) as a
-- struct TM, or nil where the system localtime fails
function T64.localtime64_r(time)
    local safe_time, gm_tm, orig_year
    local use_system = time <= T64.SYSTEM_LOCALTIME_MAX and time >= T64.SYSTEM_LOCALTIME_MIN

    -- Use the system localtime() if time_t is small enough
    if use_system then
        safe_time = time
    else
        gm_tm = T64.gmtime64_r(time)

        orig_year = gm_tm.tm_year

        if gm_tm.tm_year > (2037 - 1900) or gm_tm.tm_year < (1970 - 1900) then
            gm_tm.tm_year = T64.safe_year(gm_tm.tm_year + 1900) - 1900
        end

        safe_time = T64.timegm64(gm_tm)
    end

    local local_tm
    local zone = T64.zone()
    if zone then
        -- (port: the localtime of the object's TimeZone, see T64.zone)
        local sec, min, hour, mday, mon, year, wday, yday, isdst = sys.tz_localtime(zone, T64.int(safe_time))
        if sec == nil then return nil end
        local_tm = {
            tm_sec = sec, tm_min = min, tm_hour = hour, tm_mday = mday, tm_mon = mon,
            tm_year = year, tm_wday = wday, tm_yday = yday, tm_isdst = isdst,
        }
    else
        -- (the system localtime: os.date over the C library's localtime)
        local ok, result = pcall(os.date, '*t', T64.int(safe_time))
        if not ok then return nil end

        local_tm = {
            tm_sec = result.sec, tm_min = result.min, tm_hour = result.hour, tm_mday = result.day,
            tm_mon = result.month - 1, tm_year = result.year - 1900, tm_wday = result.wday - 1,
            tm_yday = result.yday - 1,
            -- (Lua leaves isdst out for a negative tm_isdst, "not known")
            tm_isdst = (result.isdst == nil and -1) or (result.isdst and 1) or 0,
        }
    end

    if not use_system then
        local_tm.tm_year = orig_year

        local month_diff = local_tm.tm_mon - gm_tm.tm_mon

        -- When localtime is Dec 31st previous year and
        -- gmtime is Jan 1st next year.
        if month_diff == 11 then
            local_tm.tm_year = local_tm.tm_year - 1
        end

        -- When localtime is Jan 1st, next year and
        -- gmtime is Dec 31st, previous year.
        if month_diff == -11 then
            local_tm.tm_year = local_tm.tm_year + 1
        end

        -- GMT is Jan 1st, xx01 year, but localtime is still Dec 31st
        -- in a non-leap xx00.  There is one point in the cycle
        -- we can't account for which the safe xx00 year is a leap
        -- year.  So we need to correct for Dec 31st coming out as
        -- the 366th day of the year.
        if T64.IS_LEAP(local_tm.tm_year) == 0 and local_tm.tm_yday == 365 then
            local_tm.tm_yday = local_tm.tm_yday - 1
        end
    end

    return local_tm
end

-- pp_gmtime (also used for pp_localtime), list context: the struct TM of
-- the time (now without one) as Perl's nine-element list -- 1-based here:
-- sec, min, hour, mday, mon (0-based), year-1900, wday, yday, isdst --
-- or the empty list where Perl's is empty (see above).
function T64.pp_gmtime(isLocal, time)
    local when
    if time == nil then
        when = os.time() + 0.0
    else
        local input = perl.num(time) + 0.0
        -- (NaN: "too large", then "failed"; a floor that changes nothing
        --  else, since Time64_T is an NV)
        if input ~= input then return { } end
        when = mfloor(input) + 0.0
    end

    local tmbuf
    if T64.TIME_LOWER_BOUND > when or when > T64.TIME_UPPER_BOUND then
        return { }
    elseif isLocal then
        tmbuf = T64.localtime64_r(when)
    else
        -- (the list straight from util.gmtime64, without the struct TM)
        local sec, min, hour, mday, mon, year, wday, yday = T64.gmtime64(when)
        return { sec, min, hour, mday, mon, year, wday, yday, 0 }
    end
    if tmbuf == nil then return { } end

    return { tmbuf.tm_sec, tmbuf.tm_min, tmbuf.tm_hour, tmbuf.tm_mday, tmbuf.tm_mon,
             tmbuf.tm_year, tmbuf.tm_wday, tmbuf.tm_yday, tmbuf.tm_isdst }
end

-- Perl gmtime() in list context - the broken-down UTC time as a 1-based array
-- in Perl's own field order: sec, min, hour, mday, mon (0-based), year-1900,
-- wday, yday, isdst (0). (Perl's list is 0-based; Lua arrays are 1-based, so
-- field N of Perl's `@t` is `t[N+1]` here -- the call sites index it that
-- way.) Empty beyond Perl's bounds (pp_gmtime above).
function perl.gmtime(time)
    return T64.pp_gmtime(false, time)
end

-- Time::Piece->strptime($string, $format) (Time::Piece 1.36, Piece.xs
-- _strptime, a FreeBSD strptime), the strptime library exiftool's
-- InverseDateTime uses when POSIX::strptime is missing.  Time::Piece is a
-- core Perl module, so Perl always has it; this is its parser line for line
-- (names from TP_LOCALE, see perl.TimePieceUseLocale), followed by the
-- normalisation Piece.xs applies to the result (my_mini_mktime).
-- Returns: sec, min, hour, mday, _mon (0-based), _year (year-1900) -- what
-- `$t->sec, $t->min, $t->hour, $t->mday, $t->_mon, $t->_year` give;
-- dies "Error parsing time" like Time::Piece, and warns about garbage after
-- the parsed part.
-- (the locale data of Time::Piece: _default_locale, or what use_locale reads)
local TP_LOCALE = {
    month = { 'January', 'February', 'March', 'April', 'May', 'June', 'July',
              'August', 'September', 'October', 'November', 'December' },
    mon = { 'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec' },
    weekday = { 'Sunday', 'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday' },
    wday = { 'Sun', 'Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat' },
    AM = 'AM', PM = 'PM', am = 'am', pm = 'pm',
}
-- Time::Piece->use_locale(): month/day names and AM/PM from strftime in the
-- locale of the environment (LC_TIME), which Perl adopts at startup and
-- perl.strftime reads into a locale object of its own (the process locale
-- is never switched). Piece.xs _get_localization starts at Sun, 01 Jan 2012
-- 03:00:00 and steps the weekday, then the month; PM is the same at 18:00.
function perl.TimePieceUseLocale()
    local loc = { month = {}, mon = {}, weekday = {}, wday = {} }
    for i = 0, 6 do
        loc.wday[i + 1] = perl.strftime('%a', 0, 0, 3, 1 + i, 0, 112)
        loc.weekday[i + 1] = perl.strftime('%A', 0, 0, 3, 1 + i, 0, 112)
    end
    for i = 0, 11 do
        loc.mon[i + 1] = perl.strftime('%b', 0, 0, 3, 1, i, 112)
        loc.month[i + 1] = perl.strftime('%B', 0, 0, 3, 1, i, 112)
    end
    loc.AM = perl.strftime('%p', 0, 0, 3, 1, 0, 112)
    loc.PM = perl.strftime('%p', 0, 0, 18, 1, 0, 112)
    -- If AM and PM are the same, set both to ''
    if loc.PM == '' or loc.AM == '' or loc.PM == loc.AM then
        loc.PM, loc.AM = '', ''
    end
    loc.pm, loc.am = asciiLower(loc.PM), asciiLower(loc.AM)
    -- Set globals. If anything is weird just use original
    for _, k in ipairs({ 'weekday', 'wday', 'month', 'mon' }) do
        if #loc[k] < (#TP_LOCALE[k]) then loc[k] = TP_LOCALE[k] end
    end
    TP_LOCALE = loc
end
local function tpSpace(c) return c ~= '' and sfind(' \t\n\r\f\v', c, 1, true) ~= nil end
local function tpDigit(c) return c ~= '' and sfind('0123456789', c, 1, true) ~= nil end
-- (case-insensitive prefix compare, strncasecmp(buf, name, strlen(name)))
local function tpPrefix(str, b, name)
    return asciiLower(ssub(str, b, b + #name - 1)) == asciiLower(name)
end
local tpParse
tpParse = function(str, b, fmt, tm, gotGMT)
    local p = 1
    local function ch(i) return ssub(str, i, i) end
    -- read up to len digits at b
    local function digits(len)
        local i = 0
        while len > 0 and tpDigit(ch(b)) do
            i = i * 10 + (sbyte(str, b) - 48)
            b = b + 1
            len = len - 1
        end
        return i
    end
    -- (after a number followed by whitespace, skip the format up to its
    --  next whitespace -- the FreeBSD quirk)
    local function skipFmt()
        if ch(b) ~= '' and tpSpace(ch(b)) then
            while p <= #fmt and not tpSpace(ssub(fmt, p, p)) do p = p + 1 end
        end
    end
    local function sub(f)
        b = tpParse(str, b, f, tm, gotGMT)
        return b ~= nil
    end
    while p <= #fmt do
        if b > #str then break end
        local c = ssub(fmt, p, p)
        p = p + 1
        if c ~= '%' then
            if tpSpace(c) then
                while b <= #str and tpSpace(ch(b)) do b = b + 1 end
            else
                if c ~= ch(b) then return nil end
                b = b + 1
            end
            goto continue
        end
        do
            local Ealternative, Oalternative = 0, 0
            ::label::
            c = ssub(fmt, p, p)
            p = p + 1
            if c == '' or c == '%' then
                if ch(b) ~= '%' then return nil end
                b = b + 1
            elseif c == '+' then
                if not sub('%c') then return nil end
            elseif c == 'C' then
                if not tpDigit(ch(b)) then return nil end
                local i = digits(2)     -- (XXX This will break for 3-digit centuries.)
                if i < 19 then return nil end
                tm.year = i * 100 - 1900
            elseif c == 'c' then
                if not sub('%a %d %b %Y %I:%M:%S %p %Z') then return nil end
            elseif c == 'D' then
                if not sub('%m/%d/%y') then return nil end
            elseif c == 'E' then
                if Ealternative == 0 and Oalternative == 0 then
                    Ealternative = Ealternative + 1
                    goto label
                end
            elseif c == 'O' then
                if Ealternative == 0 and Oalternative == 0 then
                    Oalternative = Oalternative + 1
                    goto label
                end
            elseif c == 'F' then
                if not sub('%Y-%m-%d') then return nil end
            elseif c == 'R' then
                if not sub('%H:%M') then return nil end
            elseif c == 'r' or c == 'X' then
                if not sub('%I:%M:%S %p') then return nil end
            elseif c == 'n' or c == 't' then
                if not tpSpace(ch(b)) then return nil end
                while tpSpace(ch(b)) do b = b + 1 end
            elseif c == 'T' then
                if not sub('%H:%M:%S') then return nil end
            elseif c == 'x' then
                if not sub('%a %d %b %Y') then return nil end
            elseif c == 'j' then
                if not tpDigit(ch(b)) then return nil end
                local i = digits(3)
                if i < 1 or i > 366 then return nil end
                tm.yday = i - 1
                tm.mday = 0
            elseif c == 'M' or c == 'S' then
                if ch(b) ~= '' and not tpSpace(ch(b)) then
                    if not tpDigit(ch(b)) then return nil end
                    local i = digits(2)
                    if c == 'M' then
                        if i > 59 then return nil end
                        tm.min = i
                    else
                        if i > 60 then return nil end
                        tm.sec = i
                    end
                    skipFmt()
                end
            elseif c == 'H' or c == 'I' or c == 'k' or c == 'l' then
                if not tpDigit(ch(b)) then return nil end
                local i = digits(2)
                if c == 'H' or c == 'k' then
                    if i > 23 then return nil end
                elseif i > 12 then
                    return nil
                end
                tm.hour = i
                skipFmt()
            elseif c == 'p' or c == 'P' then
                -- (XXX This is bogus if parsed before hour-related specifiers.)
                -- (strncasecmp with the length of the lower-case name)
                local am, pm = TP_LOCALE.am, TP_LOCALE.pm
                if tpPrefix(str, b, am) or tpPrefix(str, b, ssub(TP_LOCALE.AM, 1, #am)) then
                    if tm.hour > 12 then return nil end
                    if tm.hour == 12 then tm.hour = 0 end
                    b = b + #am
                elseif tpPrefix(str, b, pm) or tpPrefix(str, b, ssub(TP_LOCALE.PM, 1, #pm)) then
                    if tm.hour > 12 then return nil end
                    if tm.hour ~= 12 then tm.hour = tm.hour + 12 end
                    b = b + #pm
                else
                    return nil
                end
            elseif c == 'A' or c == 'a' then
                local names = c == 'A' and TP_LOCALE.weekday or TP_LOCALE.wday
                local i = 1
                while i <= 7 and not tpPrefix(str, b, names[i]) do i = i + 1 end
                if i > 7 then return nil end
                tm.wday = i - 1
                b = b + #names[i]
            elseif c == 'U' or c == 'V' or c == 'W' then
                if not tpDigit(ch(b)) then return nil end
                if digits(2) > 53 then return nil end
                skipFmt()
            elseif c == 'u' or c == 'w' then
                if not tpDigit(ch(b)) then return nil end
                local i = sbyte(str, b) - 48
                if i > 6 + (c == 'u' and 1 or 0) then return nil end
                if i == 7 then i = 0 end
                tm.wday = i
                b = b + 1
                skipFmt()
            elseif c == 'd' or c == 'e' then
                if not tpDigit(ch(b)) then return nil end
                local i = digits(2)
                if i > 31 then return nil end
                tm.mday = i
                skipFmt()
            elseif c == 'B' or c == 'b' or c == 'h' then
                -- (the C locale has no alternative month names: %OB matches nothing)
                local names = c == 'B' and TP_LOCALE.month or TP_LOCALE.mon
                local i = 1
                if Oalternative == 0 then
                    while i <= 12 and not tpPrefix(str, b, names[i]) do i = i + 1 end
                elseif c ~= 'B' then
                    i = 13
                end
                if i > 12 then return nil end
                tm.mon = i - 1
                b = b + (Oalternative == 0 and #names[i] or 0)
            elseif c == 'm' then
                if not tpDigit(ch(b)) then return nil end
                local i = digits(2)
                if i < 1 or i > 12 then return nil end
                tm.mon = i - 1
                skipFmt()
            elseif c == 's' then
                local num = smatch(str, '^[ \t\n\r\f\v]*[-+]?%d+', b)
                if not num then return nil end   -- (strtol converts nothing)
                b = b + #num
                local t = perl.gmtime(tonumber(num))    -- (*got_GMT is never 1 here)
                tm.sec, tm.min, tm.hour, tm.mday, tm.mon, tm.year, tm.wday, tm.yday =
                    t[1], t[2], t[3], t[4], t[5], t[6], t[7], t[8]
            elseif c == 'Y' or c == 'y' then
                if ch(b) ~= '' and not tpSpace(ch(b)) then
                    if not tpDigit(ch(b)) then return nil end
                    local i = digits(c == 'Y' and 4 or 2)
                    if c == 'Y' then i = i - 1900 end
                    if c == 'y' and i < 69 then i = i + 100 end
                    if i < 0 then return nil end
                    tm.year = i
                    skipFmt()
                end
            elseif c == 'Z' then
                local e = b
                while smatch(ch(e), '^[A-Z]$') do e = e + 1 end
                if e > b then
                    if ssub(str, b, e - 1) == 'GMT' then gotGMT[1] = 1 end
                    if gotGMT[1] ~= 1 then return nil end
                    b = e
                end
            elseif c == 'z' then
                local sign = 1
                if ch(b) ~= '+' then
                    if ch(b) == '-' then sign = -1 else return nil end
                end
                b = b + 1
                local i = 0
                for _ = 1, 4 do
                    if not tpDigit(ch(b)) then return nil end
                    i = i * 10 + (sbyte(str, b) - 48)
                    b = b + 1
                end
                tm.hour = tm.hour - sign * (i // 100)
                tm.min = tm.min - sign * (i % 100)
                gotGMT[1] = 1
            end
            -- (any other conversion character is ignored, as in the C switch)
        end
        ::continue::
    end
    return b
end
function perl.TimePieceStrptime(str, fmt)
    str, fmt = perlStr(str), perlStr(fmt)
    -- sensible defaults (the struct is zeroed first)
    local tm = { sec = 0, min = 0, hour = 0, mday = 1, mon = 0, year = 70, wday = 4, yday = 0 }
    local b = tpParse(str, 1, fmt, tm, { 0 })
    if not b then perl.die('Error parsing time at Time/Piece.pm line 584.\n') end
    if b <= #str then
        perl.warn('Garbage at end of string in strptime: ' .. ssub(str, b) .. ' at Time/Piece.pm line 584.\n')
        perl.warn('Perhaps a format flag did not match the actual input? at Time/Piece.pm line 584.\n')
    end
    -- normalise (my_mini_mktime): a given yday with no month & mday dominates
    local days
    if tm.yday >= 0 and tm.mday <= 0 and tm.mon <= 0 then
        days = daysFromCivil(tm.year + 1900, 1, 1) + tm.yday
    else
        days = daysFromCivil(tm.year + 1900 + tm.mon // 12, tm.mon % 12 + 1, tm.mday)
    end
    local secs, sec = 0, tm.sec
    if sec < 0 or sec > 60 then secs, sec = sec, 0 end
    secs = secs + 60 * tm.min + 3600 * tm.hour
    days = days + secs // 86400
    secs = secs % 86400
    local y, m, d = civilFromDays(days)
    return sec + secs % 60, (secs // 60) % 60, secs // 3600, d, m - 1, y - 1900
end

-- Perl time() - the current Unix time in whole seconds.
function perl.time()
    return os.time()
end

-- Perl localtime() in list context - the broken-down local time in Perl's
-- field order, 1-based like perl.gmtime: sec, min, hour, mday, mon (0-based),
-- year-1900, wday, yday, isdst; for any time as in Perl (pp_gmtime and
-- Perl_localtime64_r above: the system localtime within the range Perl's
-- build gives it, the safe-year mapping outside), empty beyond Perl's bounds.
-- Without a time, the current one.
function perl.localtime(time)
    return T64.pp_gmtime(true, time)
end

-- POSIX::strftime($fmt, $sec, $min, $hour, $mday, $mon, $year, $wday, $yday,
-- $isdst) - the platform's own libc strftime (lexiftool.sys, which mirrors
-- Perl 5.42's POSIX.xs/locale.c: mktime normalization with isdst -1, the
-- LC_TIME locale Perl takes from the environment -- read into a locale
-- object of its own, the process locale is never switched -- and its buffer
-- loop), so a conversion
-- the C library knows works as in Perl and one it rejects fails as in Perl
-- -- where os.date would raise for anything outside Lua's own list (on
-- Windows that includes %C and %e). $mon is 0-based, $year is an offset
-- from 1900; $wday and $yday are ignored, as POSIX.xs ignores them, and so
-- is $isdst (upstream never passes it; -1 is the default). On failure the
-- result is the empty string, like POSIX::strftime's (errno is EINVAL then).
-- (port: mktime and %Z in the TimeZone of the calling object, see T64.zone)
function perl.strftime(fmt, sec, min, hour, mday, mon, year)
    return sys.strftime(perl.str(fmt), perl.int(sec), perl.int(min), perl.int(hour),
                        perl.int(mday), perl.int(mon), perl.int(year), T64.zone()) or ''
end
