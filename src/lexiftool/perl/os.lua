--------------------------------------------------------------------------------
-- File:         lexiftool/perl/os.lua
--
-- Description:  Perl facade (lexiftool/perl.lua), os part: directories, glob,
--               qx/system, stat and the file tests, file operations,
--               abs_path, binmode, $^O, %ENV, Term::ReadKey, the exit status
--               of a die, the modules the port provides (evalRequire),
--               truncate, pid, rand/srand.
--------------------------------------------------------------------------------

-- Frequently used library functions as local aliases (see lexiftool/perl.lua).
local sbyte = string.byte
local smatch = string.match
local sfind = string.find
local ssub = string.sub
local sgsub = string.gsub
local sgmatch = string.gmatch
local tconcat = table.concat
local tsort = table.sort
local mtointeger = math.tointeger

local core = require('lexiftool.perl.core')
local numeric = require('lexiftool.perl.numeric')
local perl = core.perl
local isCarray, asciiLower = core.isCarray, core.asciiLower
local perlStr, REDIRECT = numeric.perlStr, numeric.REDIRECT
local sys = require('lexiftool.sys')

-- Perl opendir/readdir - the entries of a directory, name-sorted and without
-- '.' and '..'. Returns nil when the path cannot be opened as a directory.
function perl.readdir(path)
    local lfs = require('lfs')
    local ok, iter, obj = pcall(lfs.dir, path)
    if not ok then return nil end
    local names = {}
    for name in iter, obj do
        if name ~= '.' and name ~= '..' then names[#names + 1] = name end
    end
    -- Deliberately NOT sorted: upstream processes directory entries in readdir
    -- order, and -progress numbers the files in exactly that order.
    return names
end

-- File::Glob::bsd_glob(PATTERN) - expand a path with shell wildcards, in the
-- order File::Glob returns it (byte order; case-insensitive on Windows,
-- where exiftool imports ':nocase'). '*' and '?' match within one path
-- component; as the extension Win32::FindFile provides to exiftool, '**'
-- crosses any number of directory levels. exiftool only ever passes a
-- wildcard in the last component (main.lua's FindFileWindows rejects the
-- rest, upstream's HasWildcards check), but the general form is implemented
-- here. As File::Glob does, a wildcard does not match a leading '.' (only a
-- pattern component that itself begins with '.' matches such names), unless
-- matchDot is set -- (port: Win32::FindFile::FindFile matches them, so
-- FindFileWindows passes it). A pattern without any wildcard is resolved
-- like bsd_glob does: the name itself if it exists.
-- Returns a list, never nil -- an empty pattern (or no match) is empty, as
-- bsd_glob() in list context.
function perl.bsd_glob(pattern, matchDot)
    local lfs = require('lfs')
    if type(pattern) ~= 'string' then return {} end
    local nocase = perl.osname() == 'MSWin32'
    if nocase then pattern = sgsub(pattern, '\\', '/') end  -- Windows accepts both separators

    -- split off the root and keep it verbatim in the result: a Windows drive
    -- "C:/", a drive-relative "z:" (the working directory on that drive), a
    -- UNC "//" or POSIX "/"; otherwise the pattern is relative to the current
    -- directory and matching names are relative too
    local root, rest = '', pattern
    if nocase and smatch(rest, '^[A-Za-z]:/') then
        root, rest = ssub(rest, 1, 2) .. '/', ssub(rest, 4)
    elseif nocase and smatch(rest, '^[A-Za-z]:') then
        root, rest = ssub(rest, 1, 2), ssub(rest, 3)
    elseif ssub(rest, 1, 2) == '//' then
        root, rest = '//', ssub(rest, 3)
    elseif ssub(rest, 1, 1) == '/' then
        root, rest = '/', ssub(rest, 2)
    end
    local comps = {}
    for comp in sgmatch(rest, '[^/]+') do comps[#comps + 1] = comp end

    -- one component's glob translated to a PCRE (no '/' in the matches)
    local function globRegex(comp)
        local out = {}
        local i, n = 1, #comp
        while i <= n do
            local c = ssub(comp, i, i)
            if c == '*' then
                out[#out + 1] = '[^/]*'
            elseif c == '?' then
                out[#out + 1] = '[^/]'
            elseif c == '[' then
                local j = sfind(comp, ']', i + 1, true)
                if j then
                    local cls = ssub(comp, i + 1, j - 1)
                    if ssub(cls, 1, 1) == '!' then cls = '^' .. ssub(cls, 2) end
                    out[#out + 1] = '[' .. cls .. ']'
                    i = j
                else
                    out[#out + 1] = '\\['    -- unterminated class: literal '['
                end
            elseif smatch(c, '^[A-Za-z0-9/_%-]$') then
                out[#out + 1] = c
            else
                out[#out + 1] = '\\' .. c
            end
            i = i + 1
        end
        return tconcat(out)
    end

    local function entries(dirpath)
        local dir = dirpath == '' and '.' or dirpath
        local ok, iter, obj = pcall(lfs.dir, dir)
        if not ok then return {} end
        local names = {}
        for name in iter, obj do
            if name ~= '.' and name ~= '..' then names[#names + 1] = name end
        end
        return names
    end

    local out = {}
    local function scan(dirpath, i)
        if i > #comps then
            local cand = dirpath
            if not smatch(cand, '^[A-Za-z]:/$') and cand ~= '/' then cand = sgsub(cand, '/+$', '') end
            if cand ~= '' and lfs.attributes(cand, 'mode') then out[#out + 1] = cand end
            return
        end
        local comp = comps[i]
        if comp == '**' then
            scan(dirpath, i + 1)                        -- matches zero levels
            for _, name in ipairs(entries(dirpath)) do
                local full = dirpath .. name
                if (matchDot or ssub(name, 1, 1) ~= '.') and
                    lfs.attributes(full, 'mode') == 'directory'
                then
                    scan(full .. '/', i)
                end
            end
        elseif not smatch(comp, '[*?[]') then
            local full = dirpath .. comp
            if lfs.attributes(full, 'mode') then scan(full .. '/', i + 1) end
        else
            local re = '^' .. globRegex(comp) .. '$'
            if nocase then re = '(?i)' .. re end
            -- (a leading '.' is matched only explicitly, or with matchDot)
            local dotOk = matchDot or ssub(comp, 1, 1) == '.'
            for _, name in ipairs(entries(dirpath)) do
                if (dotOk or ssub(name, 1, 1) ~= '.') and perl.isMatchDyn(name, re) then
                    scan(dirpath .. name .. '/', i + 1)
                end
            end
        end
    end
    scan(root, 1)
    if nocase then
        tsort(out, function(a, b) return perl.lt(asciiLower(a), asciiLower(b)) end)
    else
        perl.tsort(out)
    end
    return out
end

-- Perl's $? (CHILD_ERROR): the status of the last backtick command or
-- system() call, as Perl encodes it -- the exit code shifted left by 8, the
-- signal number for a killed child, -1 if the program could not be started.
perl.CHILD_ERROR = 0

-- (status triple of io.popen():close() / os.execute() -> Perl's $?)
local function childError(ok, how, code)
    if how == 'signal' then return code end
    if ok and code == nil then return 0 end   -- (Lua 5.1-style true)
    return (code or 0) << 8
end

-- Quote one word for /bin/sh (system LIST runs a program without a shell in
-- Perl; the port has only the shell, so each argument is quoted verbatim).
local function shQuote(word)
    return "'" .. sgsub(perl.str(word), "'", [['\'']]) .. "'"
end

-- Where the standard output and error of a child process go: nil (inherit)
-- or a path. Perl reopens its STDOUT/STDERR (`open(STDOUT, '>', $path)`);
-- Lua cannot reopen the standard handles, and the only writers that matter
-- between such an open and its restore are child processes, so the
-- redirection is carried to the command lines that perl.system builds.
local stdoutPath, stderrPath

-- Perl `open(STDOUT, '>', $out); open(STDERR, '>', $err)` for the child
-- processes started by perl.system; nil restores the inherited handle.
-- Returns: the previous (stdout, stderr) setting, to hand back later like
--          Perl's `open($oldout, ">&STDOUT")` ... `open(STDOUT, ">&", $oldout)`.
function perl.redirectStdio(out, err)
    local oldout, olderr = stdoutPath, stderrPath
    stdoutPath, stderrPath = out, err
    return oldout, olderr
end

-- Perl `cmd` (qx//): runs cmd through /bin/sh and returns its output -- as
-- one string, or with wantarray as the list of lines, each with its "\n"
-- (Perl's list context). Sets perl.CHILD_ERROR like $?.
function perl.qx(cmd, wantarray)
    local fh = io.popen(cmd, 'r')
    if not fh then
        perl.CHILD_ERROR = -1
        if wantarray then return {} end
        return nil
    end
    local out = fh:read('a') or ''
    perl.CHILD_ERROR = childError(fh:close())
    if not wantarray then return out end
    local lines = {}
    for line in sgmatch(out, '[^\n]*\n?') do
        if line ~= '' then lines[#lines + 1] = line end
    end
    return lines
end

-- Port-only helper for the LIST form of perl.system below: resolves a bare
-- program name the way execvp()/CreateProcess() would (PATH, and on
-- Windows PATHEXT), so "the program does not exist" can be told apart from
-- "the program ran and exited non-zero" *before* a shell is ever started --
-- the LIST form never starts one in Perl either, so there is no shell exit
-- code to read, and a shell's own code for "not found" is not portable: sh
-- uses 126/127, cmd.exe (Windows, where perl.system always goes through a
-- shell, see below) has no equivalent convention.
local isWindows = package.config:sub(1, 1) == '\\'
local function programExists(name)
    local lfs = require('lfs')
    local hasDir = isWindows and smatch(name, '[/\\:]') or ssub(name, 1, 1) == '/' or
        smatch(name, '^%.%.?/')
    local exts = { '' }
    if isWindows then
        for ext in sgmatch(perl.str(os.getenv('PATHEXT')) ~= '' and os.getenv('PATHEXT')
            or '.COM;.EXE;.BAT;.CMD', '[^;]+') do
            exts[#exts + 1] = ext
        end
    end
    local function tryDir(dir)
        for _, ext in ipairs(exts) do
            if lfs.attributes((dir and (dir .. (isWindows and '\\' or '/')) or '') .. name .. ext, 'mode') then
                return true
            end
        end
        return false
    end
    if hasDir then return tryDir(nil) end
    for dir in sgmatch(os.getenv('PATH') or '', '[^' .. (isWindows and ';' or ':') .. ']+') do
        if tryDir(dir) then return true end
    end
    return false
end

-- Perl system(LIST): one argument is a shell command line, several are a
-- program and its arguments (quoted for the shell here). Returns the status
-- like Perl ($?, also stored in perl.CHILD_ERROR): 0 on success, -1 if the
-- program could not be started -- POSIX: the shell's 126/127 for a program
-- that is missing or not executable, which Perl reports as -1 for the LIST
-- form; missing is caught before that too (see programExists), since it is
-- the only part of "not started" a shell's exit code cannot portably tell
-- from "ran and failed" (Windows' cmd.exe has nothing like 126/127).
function perl.system(...)
    local args = { ... }
    local cmd
    if #args == 1 then
        cmd = perl.str(args[1])
    else
        if not programExists(perl.str(args[1])) then
            perl.CHILD_ERROR = -1
            return -1
        end
        local words = {}
        for k = 1, #args do words[k] = shQuote(args[k]) end
        cmd = tconcat(words, ' ')
        -- POSIX: the shell replaces itself with the program, as if no shell
        -- were there -- a program killed by a signal then reports the signal
        -- ($? = 6 for SIGABRT, as in Perl) instead of the shell's 128+n exit
        -- status, and no shell prints "Abort trap" on stderr
        if not isWindows then cmd = 'exec ' .. cmd end
    end
    if stdoutPath then cmd = cmd .. ' >' .. shQuote(stdoutPath) end
    if stderrPath then cmd = cmd .. ' 2>' .. shQuote(stderrPath) end
    local status = childError(os.execute(cmd))
    if #args > 1 and (status == 126 << 8 or status == 127 << 8) then status = -1 end
    perl.CHILD_ERROR = status
    return status
end

-- (the lfs type string of the file type bits of an st_mode, for stat on a
--  handle)
local IFMT_NAME = {
    [0x8000] = 'file', [0x4000] = 'directory', [0xa000] = 'link',
    [0xc000] = 'socket', [0x6000] = 'block device', [0x2000] = 'char device',
    [0x1000] = 'named pipe',
}

-- Perl stat() - filesystem attributes for a file path (lexiftool.sys stat)
-- or an open Lua file (stat FILEHANDLE, lexiftool.sys fstat).
-- Returns: nil on failure, otherwise a table with size/mtime/atime/ctime/mode
-- (mode is the lfs type string) and modeNum, the numeric st_mode that
-- FilePermissions stores as its raw value.
-- (port: not lfs.attributes for a path -- it builds its "permissions"
--  string in a static buffer of luafilesystem, which two threads with a
--  session each would share)
function perl.stat(path)
    if io.type(path) == 'file' then
        local st = sys.fstat(path)
        if not st then return nil end
        return {
            size = st.size,
            mtime = st.mtime,
            atime = st.atime,
            ctime = st.ctime,
            mode = IFMT_NAME[st.mode & 0xf000] or 'other',
            modeNum = st.mode,
            dev = st.dev,
            ino = st.ino,
            nlink = st.nlink,
            uid = st.uid,
            gid = st.gid,
            rdev = st.rdev,
            blksize = st.blksize or '',
            blocks = st.blocks or '',
        }
    end
    if type(path) ~= 'string' then return nil end -- (likewise, see perl.filetest)
    local st = sys.stat(path)
    if not st then return nil end
    return {
        size = st.size,
        mtime = st.mtime,
        atime = st.atime,
        ctime = st.ctime,
        mode = IFMT_NAME[st.mode & 0xf000] or 'other',
        modeNum = st.mode,
        -- (stat fields 0, 1, 3-6, 11 and 12 of Perl's list: dev, ino,
        --  nlink, uid, gid, rdev, blksize, blocks; there are no blksize and
        --  blocks on Windows, where Perl's are '' -- defined, so the
        --  FileBlockSize/FileBlockCount tags exist there with an empty value)
        dev = st.dev,
        ino = st.ino,
        nlink = st.nlink,
        uid = st.uid,
        gid = st.gid,
        rdev = st.rdev,
        blksize = st.blksize or '',
        blocks = st.blocks or '',
    }
end

-- Perl file test operators (-e, -f, -d, -p, -S, -r, -s, -l) on a path, and
-- -e/-f/-d/-p/-S/-s on an open Lua file (through stat FILEHANDLE).
-- Inputs: 0) operator letter, 1) path or file
-- Returns: true/false like Perl (-s: the size if non-zero, else false)
function perl.filetest(op, path)
    if io.type(path) == 'file' then
        local st = perl.stat(path)
        if not st then return false end
        if op == 'e' then return true end
        if op == 'f' then return st.mode == 'file' end
        if op == 'd' then return st.mode == 'directory' end
        if op == 'p' then return st.mode == 'named pipe' end
        if op == 'S' then return st.mode == 'socket' end
        if op == 's' then return st.size > 0 and st.size or false end
        error('perl.filetest: unsupported operator -' .. tostring(op) .. ' on a file handle')
    end
    -- (another handle object -- Perl's tied or in-memory handles -- has no
    --  file behind it)
    if type(path) ~= 'string' then return false end
    -- (-l is an lstat test: it must not stat the link's target first, or a
    --  dangling symlink would read as absent)
    if op == 'l' then
        return require('lfs').symlinkattributes(path, 'mode') == 'link'
    end
    -- (the others stat the target of a link: sys.stat follows it on
    --  Windows too, where the CRT's _stat64 would report the link itself)
    local attr = perl.stat(path)
    if not attr then return false end
    if op == 'e' then return true end
    if op == 'f' then return attr.mode == 'file' end
    if op == 'd' then return attr.mode == 'directory' end
    if op == 'p' then return attr.mode == 'named pipe' end
    if op == 'S' then return attr.mode == 'socket' end
    if op == 'r' then
        -- (readable by this process: lfs has no access(2), opening tells)
        local fh = io.open(path, 'rb')
        if not fh then return false end
        fh:close()
        return true
    end
    if op == 's' then return attr.size > 0 and attr.size or false end
    error('perl.filetest: unsupported operator -' .. tostring(op))
end

-- Perl unlink LIST - delete files. Returns the number of files deleted.
function perl.unlink(...)
    local n = 0
    for k = 1, select('#', ...) do
        local file = select(k, ...)
        -- (Windows: DeleteFileW through lexiftool.sys, so Unicode names work)
        if sys.unlink then
            if sys.unlink(file) then n = n + 1 end
        elseif os.remove(file) then
            n = n + 1
        end
    end
    return n
end

-- Perl chmod MODE, LIST - set the permission bits of files. Returns the
-- number of files changed. Lua (and luafilesystem) have no chmod; it is
-- lexiftool.sys.chmod (on Windows only the read-only flag, as in Perl).
function perl.chmod(mode, ...)
    local n = 0
    for k = 1, select('#', ...) do
        if sys.chmod(perl.int(mode), perl.str((select(k, ...)))) then n = n + 1 end
    end
    return n
end

-- Perl getpwuid/getpwnam/getgrgid/getgrnam in scalar context: the user or
-- group name for a numeric id, or the id for a name -- undef when there is
-- none. lexiftool.sys calls the real libc functions (nil on Windows,
-- where Perl does not implement these either, see sys.c); int() because
-- Perl's %systemTags pass the value as ExifTool stored it, which may be a
-- string read back from a tag.
function perl.getpwuid(uid) return sys.getpwuid and sys.getpwuid(perl.int(uid)) end
function perl.getpwnam(name) return sys.getpwnam and sys.getpwnam(perl.str(name)) end
function perl.getgrgid(gid) return sys.getgrgid and sys.getgrgid(perl.int(gid)) end
function perl.getgrnam(name) return sys.getgrnam and sys.getgrnam(perl.str(name)) end

-- Perl chown UID, GID, LIST - change the owner and group of files (-1 leaves
-- that id alone, as in Perl). Returns the number of files changed. Goes
-- through lexiftool.sys (chown(2); a no-op that still counts on Windows,
-- like Perl's), not through chown(1): a child process would inherit the
-- environment of the caller, and the test harness injects a stat shim there.
function perl.chown(uid, gid, ...)
    local n = 0
    for k = 1, select('#', ...) do
        local path = select(k, ...)
        if sys.chown(path, perl.int(uid), perl.int(gid)) then n = n + 1 end
    end
    return n
end

-- Perl rename OLDNAME, NEWNAME - rename (move) a file. Returns true on
-- success, false otherwise (Perl's 1 / '').
function perl.rename(old, new)
    -- (Windows: MoveFileExW through lexiftool.sys, so Unicode names work)
    if sys.rename then
        return sys.rename(old, new) and true or false
    end
    return os.rename(old, new) and true or false
end

-- Perl utime ATIME, MTIME, LIST - set the access and modification times of
-- files (Unix seconds, fractions allowed). Returns the number of files
-- changed. As in Perl, LIST may mix file names and filehandles: an open Lua
-- file is set through its descriptor (Perl's futimes form; sys.futimes:
-- futimens, SetFileTime on Windows), a closed one fails (EBADF), a name
-- goes through luafilesystem. As in Perl, only the integer part of a time
-- counts (sub-second times are Time::HiRes::utime's), and both times undef
-- set the current time.
function perl.utime(atime, mtime, ...)
    local lfs = require('lfs')
    local now = atime == nil and mtime == nil
    local na, nm = perl.num(atime), perl.num(mtime)
    local n = 0
    for k = 1, select('#', ...) do
        local file = select(k, ...)
        local kind = io.type(file)
        if kind == 'file' then
            local ok
            if now then ok = sys.futimes(file) else ok = sys.futimes(file, na, nm) end
            if ok then n = n + 1 end
        elseif kind == nil and type(file) == 'string' then
            local ok
            if now then
                ok = lfs.touch(file)
            else
                ok = lfs.touch(file, perl.int(na), perl.int(nm))
            end
            if ok then n = n + 1 end
        end
    end
    return n
end

-- Perl mkdir PATH, MODE - create a directory. Returns true on success.
function perl.mkdir(path, mode)
    return sys.mkdir(path, mode) and true or false
end

-- Perl's two-argument open FILEHANDLE, EXPR -- EXPR carries the mode:
-- '<NAME' (or a bare NAME) reads, '>NAME' writes, '>>NAME' appends, '+<NAME'
-- updates, 'CMD|' reads from a command, '|CMD' writes to one; '-' with read
-- (or no) mode is STDIN, with '>' STDOUT, and '&=FD' (after a mode) opens an
-- existing file descriptor. As in Perl, whitespace around the name is
-- dropped and the name ends at the first NUL, so " NAME\0" protects leading
-- and trailing spaces (ExifTool::Open builds that). FILEHANDLE is a glob,
-- a table standing for Perl's *FH: the open Lua file goes into its IO field
-- (Perl's *FH{IO}), nil if the open failed. Returns 1 on success, or nil
-- plus the error text.
do
    local OPEN_MODES = { ['<'] = 'rb', [''] = 'rb', ['>'] = 'wb', ['>>'] = 'ab', ['+<'] = 'r+b',
                         ['+>'] = 'w+b', ['+>>'] = 'a+b' }
    local function openExpr(expr)
        local spec = (expr:gsub('[ \t\n\r\f]+$', ''))
        local mode, name = smatch(spec, '^[ \t\n\r\f]*(%+?>>)(.*)$')
        if not mode then mode, name = smatch(spec, '^[ \t\n\r\f]*(%+?[<>]?)(.*)$') end
        if mode == '' then
            local cmd = smatch(name, '^|(.*)$')
            if cmd then return io.popen(cmd, 'w') end
            cmd = smatch(name, '^(.*)|$')
            if cmd then return io.popen(cmd, 'r') end
        end
        name = smatch(name, '^[ \t\n\r\f]*([^\0]*)')
        local cmode = OPEN_MODES[mode]
        local fd = smatch(name, '^&=(%d+)$')
        if fd then return sys.fdopen(tonumber(fd), cmode) end
        if name == '-' then
            if mode == '' or mode == '<' then return io.stdin end
            if mode == '>' then return io.stdout end
        end
        return io.open(name, cmode)
    end
    function perl.open(fh, expr)
        local file, err = openExpr(expr)
        fh.IO = file
        if not file then return nil, err end
        return 1
    end
end

-- Perl link OLDFILE, NEWFILE - create a hard link. Returns true on success.
function perl.link(old, new)
    return require('lfs').link(old, new) and true or false
end

-- Perl symlink OLDFILE, NEWFILE - create a symbolic link. Returns true on
-- success.
function perl.symlink(old, new)
    return require('lfs').link(old, new, true) and true or false
end

-- Perl Cwd::abs_path(PATH) - the absolute path of an existing file, with
-- "." and ".." and (POSIX) symbolic links resolved -- lexiftool.sys's
-- realpath(3), not implemented on Windows (Cwd.pm does not resolve NTFS
-- reparse points there either; the manual "."/".." normalization below is
-- then as good a match). Returns nil if the file does not exist -- except,
-- on POSIX, for a missing last component, which Cwd's bsd_realpath appends
-- to its resolved directory (abs_path("new.jpg") is "$cwd/new.jpg"; a
-- dangling symbolic link resolves to its target the same way).
function perl.abs_path(path, depth)
    local lfs = require('lfs')
    if not lfs.attributes(path, 'mode') then
        if not sys.realpath or (depth or 0) > 32 then return nil end
        local dir, leaf = smatch(path, '^(.*)/([^/]*)$')
        if not dir then dir, leaf = '.', path elseif dir == '' then dir = '/' end
        if leaf == '' or leaf == '.' or leaf == '..' then return nil end
        local target = lfs.symlinkattributes(path, 'mode') == 'link' and lfs.symlinkattributes(path, 'target')
        if target then
            if ssub(target, 1, 1) ~= '/' then target = dir .. '/' .. target end
            return perl.abs_path(target, (depth or 0) + 1)
        end
        local real = sys.realpath(dir)
        if not real or lfs.attributes(real, 'mode') ~= 'directory' then return nil end
        return (real == '/' and '' or real) .. '/' .. leaf
    end
    if sys.realpath then return sys.realpath(path) end
    -- Windows: absolute paths are "D:\..." (a drive letter, no leading
    -- slash) or "\\server\share\..." (UNC); lfs.currentdir() is the same
    -- shape. Splitting/rejoining on '/' only, and always prepending one,
    -- both silently assume the POSIX shape below and corrupt a Windows
    -- path (e.g. "." becomes "/D:\a\lexiftool\lexiftool").
    local sep = package.config:sub(1, 1)
    local drive = ''
    if sep == '\\' then
        if ssub(path, 1, 2) == '\\\\' then
            drive = '\\\\'
            path = ssub(path, 3)
        elseif ssub(path, 2, 2) == ':' then
            drive = ssub(path, 1, 2)
            path = ssub(path, 3)
        else
            path = lfs.currentdir() .. sep .. path
            drive = ssub(path, 1, 2)
            path = ssub(path, 3)
        end
    elseif ssub(path, 1, 1) ~= '/' then
        path = lfs.currentdir() .. '/' .. path
    end
    local parts = {}
    for part in sgmatch(path, '[^/\\]+') do
        if part == '..' then
            parts[#parts] = nil
        elseif part ~= '.' then
            parts[#parts + 1] = part
        end
    end
    return drive .. sep .. tconcat(parts, sep)
end

-- Perl binmode FILEHANDLE[, LAYER] - a Lua file's CRT translation mode on
-- Windows: no LAYER is binary (no translation), ':crlf' is Perl's default
-- text layer ('\n' written as CR/LF). It is a property of the OS file
-- descriptor that no reopening in another io.open mode could change after
-- the fact, hence sys.setmode -- a no-op on POSIX, which has no such
-- distinction, like Perl's own binmode there. ExifTool:Open opens every file
-- binary ('rb'/'wb'), so binmode(FH) after it changes nothing; where upstream
-- writes through an open() WITHOUT binmode -- Perl's text mode, CR/LF line
-- ends on Windows -- the port calls binmode(FH, ':crlf') right after the
-- open (main.lua). STDIN/STDOUT/STDERR start in text mode, as Perl's do. A
-- handle that is no (open) Lua file is not touched: undef, as Perl's
-- binmode on an unopened handle. Nor is a handle that perl.redirect has
-- switched into a buffer (a session of an embedding host, doc/capi.md): its
-- output is kept as written, and the process's own descriptor -- the
-- host's stdout -- keeps its mode.
function perl.binmode(fh, layer)
    if io.type(fh) ~= 'file' then return nil end
    if REDIRECT[fh] then return 1 end   -- (perl.redirect)
    return sys.setmode(fh, layer == ':crlf')
end


-- Perl $^O - the operating system name ('MSWin32', 'linux', 'darwin',
-- 'cygwin', 'freebsd', ...), fixed when lexiftool.sys was compiled, as
-- Perl's is when perl was.
local osname = sys.platform()
function perl.osname()
    return osname
end

-- Perl `$ENV{NAME}` (read) - the process environment, undef for a variable
-- that is not set.  Only for the call sites where upstream itself reads
-- %ENV (CONTRIBUTING.md "Configuration": the .ExifTool_config lookup in
-- lexiftool.lua); lexiftool reads no environment of its own.
function perl.getenv(name)
    return os.getenv(name)
end


-- Term::ReadKey (the two calls the exiftool script makes): ReadMode sets
-- the terminal mode of STDIN by name or number (Term::ReadKey's %modes),
-- ReadKey(0) reads one key in it. Returns the key, or undef at end of input.
-- POSIX: 'cbreak' (3) reads without echo and without waiting for RETURN;
-- lexiftool.sys switches the terminal for the duration of that one read and
-- back (termios, ignored for STDIN that is no terminal, as Term::ReadKey
-- ignores it), so ReadMode(0) ("restore") has nothing left to do there.
-- Windows: as Term::ReadKey's Win32 branch -- ReadMode sets the console mode
-- of STDIN (sys.readmode) and croaks when STDIN is no console
-- ("GetConsoleMode failed, LastError=|N| at FILE line N.": the XS's croak
-- names the line of Term::ReadKey's ReadMode that calls it, so FILE/N are
-- this file's sys.readmode line; uncaught this is a die; "Unknown terminal
-- mode" is Carp's croak, from the caller's line), and ReadKey reads console
-- key events (Win32PeekChar, sys.peekchar) in mode 3 and above, otherwise
-- getc STDIN.
local readModes = { restore = 0, normal = 1, noecho = 2, cbreak = 3, raw = 4, ['ultra-raw'] = 5 }
local currentMode = 0
perl.TermReadKey = {
    ReadMode = function(mode)
        local m = readModes[asciiLower(tostring(mode))]
        if m ~= nil then
            currentMode = m
        elseif sfind(tostring(mode), '^%d') then
            currentMode = math.tointeger(tonumber(smatch(tostring(mode), '^%d+'))) or 0
        else
            local info = debug.getinfo(2, 'Sl')
            perl.die("Unknown terminal mode `" .. tostring(mode) .. "' at " ..
                ssub(info.source, 2) .. ' line ' .. info.currentline .. '.\n')
        end
        if sys.readmode then
            -- (SetReadMode($CurrentMode, $fh): the XS croaks, and Perl_croak
            --  names the Perl line that called it -- Term/ReadKey.pm's own
            --  line, here the one of the sys.readmode call)
            local info, ok, err = debug.getinfo(1, 'Sl'), sys.readmode(currentMode)
            if not ok then
                perl.die(err .. ' at ' .. ssub(info.source, 2) .. ' line ' ..
                    info.currentline .. '.\n')
            end
        end
    end,
    ReadKey = function(delay)
        if sys.peekchar then
            if perl.truthy(delay) or currentMode >= 3 then return sys.peekchar() end
            return io.stdin:read(1)
        end
        if currentMode == 3 then return sys.readkey_noecho() end
        return io.stdin:read(1)
    end,
}

-- The exit status of a die nothing catches (perl.c my_failure_exit): errno
-- if it is set, else the high byte of $? (perl.CHILD_ERROR), else 255.
-- (exiftool's -k without a console usually exits with 2 here: the ENOENT
--  its `require Term::ReadKey` left while searching @INC, whose first
--  entry, exiftool's own lib, never holds that module. Term::ReadKey is
--  built in here and Lua's file reads and writes clear errno, so the same
--  die exits with 255 -- doc/differences.md.)
function perl.dieExitStatus()
    local eno = sys.errno() & 255
    if eno ~= 0 then return eno end
    local exitstatus = (math.tointeger(perl.CHILD_ERROR) or 0) >> 8 & 255
    if exitstatus ~= 0 then return exitstatus end
    return 255
end

-- Perl `eval { require Module::Name }` - true if the module loads, plus the
-- loaded module (where Perl would call Module::Name::func, the Lua calls
-- module.func).  A Perl module name maps to the Lua module of the same name
-- with '.' for '::' (Win32::API -> Win32.API); none of the Perl-only ones
-- exist here.  Exceptions, the modules the port provides itself:
--   Time::Piece    the facade's own (strptime is perl.TimePieceStrptime;
--                  _tzset is perl.setObjectTimeZone, see lexiftool.lua
--                  Options)
--   Term::ReadKey  perl.TermReadKey, over lexiftool.sys
--   Cwd            Cwd::abs_path is perl.abs_path
--   IO::Uncompress::Brotli / IO::Compress::Brotli
--                  unbro / bro over the rock compress.brotli (below), a
--                  required dependency: upstream's `eval { require ... }`
--                  checks always succeed
--   Compress::Raw::Lzma, IO::Uncompress::Bunzip2
--                  the same over compress.lzma / compress.bzip2 (below)
--   Archive::Zip   lexiftool.ArchiveZip, the port's stand-in for the CPAN
--                  module (its prerequisite IO::File is a Lua file handle)
--   IO::String     IO::String->new($buffer): a RandomAccess object reading
--                  the buffer, which is what ArchiveZip reads from
local PROVIDED_MODULES = {
    ['Time::Piece']   = true,
    ['Term::ReadKey'] = true,
    ['Cwd']           = true,
    ['IO::File']      = true,
}
local LOAD = {}     -- (the loaders, by module, see MODULE_LOADERS)

-- IO::Uncompress::Brotli::unbro($buffer [, $max_size]) and
-- IO::Compress::Brotli::bro($buffer [, $quality [, $lgwin]]) of
-- IO-Compress-Brotli, over compress.brotli (https://github.com/osch/lua-compress).
-- $buffer may be a string or a carray (read in place); the result is a
-- string. unbro ignores data after the end of the Brotli stream and fails
-- for output beyond max_size, as the XS does; bro's defaults are the XS's
-- (quality 11, window 22, generic mode). Errors are raised (callers wrap
-- them in pcall as upstream wraps them in eval), with the XS's texts:
-- "Error in BrotliDecoderDecompress" with max_size, otherwise
-- compress.brotli's "Error in BrotliDecoderDecompressStream: <reason>".
-- `version` is the libbrotli version, for -ver -v.
function LOAD.brotli()
    local brotli = require('compress.brotli')
    local decompress, compress = brotli.decompress, brotli.compress
    return {
        unbro = function(buffer, maxSize)
            if maxSize == nil then
                return decompress(buffer, { allowtrailing = true })
            end
            local okD, out = pcall(decompress, buffer, { maxsize = maxSize, allowtrailing = true })
            if not okD then error('Error in BrotliDecoderDecompress', 0) end
            return out
        end,
        bro = function(buffer, quality, lgwin)
            return compress(buffer, { quality = quality or 11, lgwin = lgwin or 22 })
        end,
        version = (brotli.version()),
    }
end
-- Compress::Raw::Lzma over compress.lzma (https://github.com/osch/lua-compress):
-- the raw decoder and the LZMA1 filter object, as 7Z.pm uses them, the
-- LZMA_* status constants and lzma_version_string().
--   Lzma.Filter.Lzma1([opts])  Lzma::Filter::Lzma1(%opts): the filter
--                              object (DictSize, Lc, Lp, Pb; the defaults
--                              are those of preset 6, as in Perl)
--   RawDecoder.new(opts)       Compress::Raw::Lzma::RawDecoder->new(%opts):
--                              returns ($z, $status); Filter (a filter object
--                              or a list of one), Properties, AppendOutput
--                              (default 0), ConsumeInput (default 1)
--   z:code(input, output)      $z->code($in, $out): returns the status.
--                              Perl's in/out semantics on carrays: with
--                              ConsumeInput the consumed bytes are removed
--                              from the input (a Lua string cannot change,
--                              so it is read only), and the output carray is
--                              emptied first unless AppendOutput is set.
--                              The decoded data is also returned as second
--                              value.
function LOAD.lzma()
    local lzma = require('compress.lzma')
    local Filter = {}
    Filter.Lzma1 = function(opts)
        opts = opts or {}
        return { filter = 'lzma1', dictSize = opts.DictSize, lc = opts.Lc, lp = opts.Lp, pb = opts.Pb }
    end
    local RawDecoder = {}
    RawDecoder.__index = RawDecoder
    function RawDecoder.new(opts)
        opts = opts or {}
        local filter = opts.Filter or { filter = 'lzma2' }
        if filter.filter == nil then filter = filter[1] end
        local dopts = { format = 'raw', filter = filter.filter }
        if opts.Properties ~= nil then
            dopts.properties = opts.Properties
        else
            dopts.dictSize, dopts.lc, dopts.lp, dopts.pb = filter.dictSize, filter.lc, filter.lp, filter.pb
        end
        local okD, d = pcall(lzma.decompressor, dopts)
        if not okD then return nil, lzma.LZMA_OPTIONS_ERROR end
        local consume = opts.ConsumeInput
        local self = {
            d = d,
            AppendOutput = opts.AppendOutput ~= nil and perl.truthy(opts.AppendOutput),
            ConsumeInput = consume == nil or perl.truthy(consume),
        }
        return setmetatable(self, RawDecoder), lzma.LZMA_OK
    end
    function RawDecoder:code(input, output)
        local out, status, consumed
        if isCarray(output) then
            if not self.AppendOutput then output:reset() end
            out, status, consumed = self.d:code(input, output)
        else
            out, status, consumed = self.d:code(input)
        end
        if self.ConsumeInput and isCarray(input) and consumed > 0 then
            input:remove(1, consumed)
        end
        return status, out
    end
    return {
        RawDecoder = RawDecoder,
        Lzma = { Filter = Filter },
        LZMA_OK = lzma.LZMA_OK,
        LZMA_STREAM_END = lzma.LZMA_STREAM_END,
        lzma_version_string = function() return (lzma.version()) end,
    }
end
-- IO::Uncompress::Bunzip2::bunzip2($input => $output) over compress.bzip2,
-- with the one-shot defaults of IO::Uncompress::Bunzip2: MultiStream 0
-- (data after the first stream is ignored) and Transparent 1 (input that
-- does not start with a bzip2 signature "BZh0".."BZh9" -- also input
-- shorter than 4 bytes -- is copied unchanged).  $input is a string, a
-- carray or a box { value = ... } (Perl's \$buff); $output is a box, whose
-- value becomes a carray with the output.  Returns 1 on success, else nil
-- with the reason in Bunzip2Error ($IO::Uncompress::Bunzip2::Bunzip2Error).
function LOAD.bunzip2()
    local bzip2 = require('compress.bzip2')
    local carray = require('carray')
    local mod = { Bunzip2Error = '' }
    mod.bunzip2 = function(input, output)
        if type(input) == 'table' then input = input.value end
        local out = carray.new('char')
        output.value = out
        mod.Bunzip2Error = ''
        if not perl.isMatch(perl.substr(input, 0, 4), [[^\x42\x5A\x68[\x30-\x39]$]]) then
            out:append(input)       -- (Transparent: not bzip2 data)
            return 1
        end
        local d = bzip2.decompressor()
        local _, status = d:decompress(input, out)
        if status ~= bzip2.BZ_STREAM_END then
            mod.Bunzip2Error = status == bzip2.BZ_OK and 'unexpected end of file' or perl.str(d:msg())
            return nil
        end
        return 1
    end
    -- (the libbz2 version, for -ver -v)
    mod.version = bzip2.version()
    return mod
end
-- Time::HiRes::gettimeofday() (list context: seconds, microseconds, here as
-- a table { sec, usec } for `@startTime`) and tv_interval(\@start[, \@end])
-- (the seconds between them as a float, to now without an end), over the
-- wall clock of lexiftool.sys.
function LOAD.hiRes()
    if not sys.gettimeofday then return nil end
    local function gettimeofday() return { sys.gettimeofday() } end
    return {
        gettimeofday = gettimeofday,
        tv_interval = function(t0, t1)
            t1 = t1 or gettimeofday()
            return (t1[1] - t0[1]) + (t1[2] - t0[2]) / 1e6
        end,
    }
end

-- Unicode::GCString (of the Unicode::LineBreak distribution), the part
-- exiftool uses: Unicode::GCString->new($str)->columns, the display width
-- of a character string in columns per UAX #11 (East Asian Width) over its
-- grapheme clusters per UAX #29.  The character properties are those of
-- the Perl module's own database (sombok, Unicode 8.0.0), generated into
-- lexiftool.GCStringData by tools/gen_gcstring_data.lua; the clustering and
-- width rules are sombok's _gcinfo (gcstring.c) with the options of a
-- GCString created without a LineBreak object: ambiguous width is narrow,
-- no LegacyCM, no ViramaAsJoiner.  The string is a Perl character string,
-- which in this port is the UTF-8 encoded Lua string; a malformed sequence
-- counts as U+FFFD, as Encode::decode_utf8 makes it.
-- `UNICODE_VERSION` and `VERSION` (the Unicode-LineBreak release whose data
-- it is) are for -ver -v.
function LOAD.gcString()
    local data = require('lexiftool.GCStringData')
    local starts, props = data.starts, data.props
    local nruns = #starts
    -- property kinds (GCStringData's numbering)
    local K_OTHER, K_CR, K_LF, K_CONTROL, K_EXT, K_PREPEND = 0, 1, 2, 3, 4, 5
    local K_L, K_V, K_T, K_LV, K_LVT, K_RI, K_SP = 6, 7, 8, 9, 10, 11, 12
    -- kind and columns of code point c (linebreak_charprop, with sombok's
    -- fixed blocks above the compact array)
    local function charprop(c)
        if c < 0x20000 then
            local lo, hi = 1, nruns
            while lo < hi do
                local mid = (lo + hi + 1) // 2
                if starts[mid] <= c then lo = mid else hi = mid - 1 end
            end
            local p = props[lo]
            return p // 3, p % 3
        elseif c <= 0x2FFFD or (0x30000 <= c and c <= 0x3FFFD) then
            return K_OTHER, 2       -- (Han: ID, wide)
        elseif c == 0xE0001 or (0xE0020 <= c and c <= 0xE007F) then
            return K_CONTROL, 0     -- (tags)
        elseif 0xE0100 <= c and c <= 0xE01EF then
            return K_EXT, 0         -- (variation selectors)
        elseif (0xF0000 <= c and c <= 0xFFFFD) or (0x100000 <= c and c <= 0x10FFFD) then
            return K_OTHER, 1       -- (private use: ambiguous)
        end
        return K_CONTROL, 1         -- (reserved)
    end
    local function isHangulCont(gcb, ngcb)
        return (gcb == K_L and (ngcb == K_L or ngcb == K_V or ngcb == K_LV or ngcb == K_LVT)) or
               ((gcb == K_LV or gcb == K_V) and (ngcb == K_V or ngcb == K_T)) or
               ((gcb == K_LVT or gcb == K_T) and ngcb == K_T)
    end
    -- the code points of a UTF-8 string
    local function decode(str)
        local cps, n, i, len = {}, 0, 1, #str
        while i <= len do
            local c = sbyte(str, i)
            local nexti = i + 1
            if c >= 0x80 then
                local ok, v = pcall(utf8.codepoint, str, i)
                if ok then
                    nexti = i + #utf8.char(v)
                    c = v
                else
                    c = 0xFFFD
                end
            end
            n = n + 1
            cps[n] = c
            i = nexti
        end
        return cps, n
    end
    -- the columns of the grapheme clusters of str (gcstring_columns over
    -- the clusters _gcinfo finds)
    local function columns(str)
        local cps, n = decode(str)
        local col, pos = 0, 1
        while pos <= n do
            local gcb, cols = charprop(cps[pos])
            local isSP = gcb == K_SP
            if isSP then gcb = K_OTHER end
            pos = pos + 1
            local gcol
            if gcb == K_V or gcb == K_T then
                gcol = 2    -- (isolated hangul jamo is wide)
            else
                gcol = cols
            end
            if gcb == K_CR then
                if pos <= n then
                    local ngcb, ncols = charprop(cps[pos])
                    if ngcb == K_LF then
                        pos = pos + 1
                        gcol = gcol + ncols
                    end
                end
            elseif gcb ~= K_LF and gcb ~= K_CONTROL then
                local pcol, ecol = 0, 0
                while pos <= n and not isSP do  -- (SP takes no extenders)
                    local ngcb, ncols = charprop(cps[pos])
                    if ngcb == K_SP then ngcb = K_OTHER end
                    if ngcb == K_CONTROL or ngcb == K_CR or ngcb == K_LF then
                        break                                   -- GB5
                    elseif isHangulCont(gcb, ngcb) then
                        gcol = 2                                -- GB6 - GB8
                    elseif gcb == K_RI and ngcb == K_RI then
                        gcol = gcol + ecol + ncols              -- GB8a
                        ecol = 0
                    elseif ngcb == K_EXT then
                        ecol = ecol + ncols                     -- GB9, GB9a
                    elseif gcb == K_PREPEND then
                        pcol = pcol + gcol                      -- GB9b
                        if ngcb == K_V or ngcb == K_T then gcol = 2 else gcol = ncols end
                    else
                        break                                   -- GB10
                    end
                    pos = pos + 1
                    gcb = ngcb
                end
                gcol = gcol + pcol + ecol
            end
            col = col + gcol
        end
        return col
    end
    local GCString = {}
    GCString.__index = GCString
    function GCString.new(str)
        return setmetatable({ str = perl.str(str) }, GCString)
    end
    function GCString:columns()
        return columns(self.str)
    end
    return {
        new = GCString.new,
        UNICODE_VERSION = data.UNICODE_VERSION,
        VERSION = data.LINEBREAK_VERSION,
    }
end
function LOAD.archiveZip()
    return require('lexiftool.ArchiveZip')
end
function LOAD.ioString()
    local RandomAccess = require('lexiftool.RandomAccess')
    return {
        new = function(buffer) return RandomAccess:new(buffer) end,
    }
end
-- File::Basename's dirname and basename (no suffix list), with the rules
-- fileparse_set_fstype($^O) picks: DOS rules on MSWin32 ('\' and '/'
-- separate, a drive's ':' ends the directory), Unix rules everywhere else
-- ('/' only; darwin, cygwin and msys match no other type).
function LOAD.fileBasename()
    local dos = perl.osname() == 'MSWin32'
    local function fileparse(fullname)
        local dirpath, basename
        if dos then
            dirpath, basename = perl.matches(fullname, [[(?s)^((?:.*[:\\/])?)(.*)]])
            if not perl.isMatch(dirpath, [[[\\/]\z]]) then dirpath = dirpath .. '.\\' end
        else -- Default to Unix semantics.
            dirpath, basename = perl.matches(fullname, [[(?s)^(.*/)?(.*)]])
            if not perl.truthy(dirpath) then dirpath = './' end
        end
        return basename, dirpath
    end
    local function stripTrailingSep(path)
        if dos then
            return (perl.subst(path, [[([^:])[\\/]*\z]], '$1'))
        end
        return (perl.subst(path, [[(?s)(.)/*\z]], '$1'))
    end
    local File_Basename = {}
    function File_Basename.basename(path)
        path = stripTrailingSep(path)
        local basename, dirname = fileparse(path)
        if #basename == 0 then
            basename = dirname
        end
        return basename
    end
    function File_Basename.dirname(path)
        local basename, dirname = fileparse(path)
        dirname = stripTrailingSep(dirname)
        if #basename == 0 then
            local _
            _, dirname = fileparse(dirname)
            dirname = stripTrailingSep(dirname)
        end
        return dirname
    end
    return File_Basename
end
-- Win32API::File (Windows only): the calls ExifTool.pm makes, over
-- lexiftool.sys, and the winbase.h/winnt.h constants they take. As there,
-- CreateFileW returns the handle (a light userdata) or false, and
-- GetFileAttributesW the attribute bits; unlike there, a name is UTF-8
-- (lexiftool.sys widens it), not null-terminated UTF-16LE.
function LOAD.win32APIFile()
    if perl.osname() ~= 'MSWin32' or not sys.create_file then return false end
    return {
        GENERIC_READ             = 0x80000000,
        GENERIC_WRITE            = 0x40000000,
        FILE_APPEND_DATA         = 0x0004,
        FILE_SHARE_READ          = 0x00000001,
        FILE_SHARE_WRITE         = 0x00000002,
        CREATE_ALWAYS            = 2,
        OPEN_EXISTING            = 3,
        OPEN_ALWAYS              = 4,
        FILE_ATTRIBUTE_DIRECTORY = 0x00000010,
        CreateFileW        = function(...) return sys.create_file(...) or false end,
        OsFHandleOpenFd    = sys.os_fhandle_open_fd,
        CloseHandle        = sys.close_handle,
        GetFileAttributesW = sys.get_file_attributes,
    }
end
-- Win32::API (Windows only): Win32::API->new for the kernel32 functions
-- upstream imports is the lexiftool.sys call of the same function, made
-- natively at the call site; loading it only tells that they are there.
function LOAD.win32API()
    if perl.osname() ~= 'MSWin32' or not sys.get_file_time then return false end
    return {}
end
local MODULE_LOADERS = {
    ['Archive::Zip']           = LOAD.archiveZip,
    ['Win32API::File']         = LOAD.win32APIFile,
    ['Win32::API']             = LOAD.win32API,
    ['File::Basename']         = LOAD.fileBasename,
    ['IO::String']             = LOAD.ioString,
    ['Unicode::GCString']      = LOAD.gcString,
    ['Unicode::LineBreak']     = LOAD.gcString,
    ['IO::Uncompress::Brotli'] = LOAD.brotli,
    ['IO::Compress::Brotli']   = LOAD.brotli,
    ['Compress::Raw::Lzma']    = LOAD.lzma,
    ['IO::Uncompress::Bunzip2'] = LOAD.bunzip2,
    ['Time::HiRes']            = LOAD.hiRes,
}
local loadedModules = {}
function perl.evalRequire(name)
    if PROVIDED_MODULES[name] then return true end
    local loader = MODULE_LOADERS[name]
    if loader then
        local mod = loadedModules[name]
        if mod == nil then
            mod = loader() or false
            loadedModules[name] = mod
        end
        if not mod then return false end
        return true, mod
    end
    local ok, mod = pcall(require, (name:gsub('::', '.')))
    if not ok then return false end
    return true, mod
end

-- Perl truncate(FILEHANDLE, LENGTH) - shortens an open file (Lua file
-- handle; its buffer is flushed first).  Returns 1 on success, or nil plus
-- the error text, so upstream's `eval { truncate(...) } or $err = 1` call
-- sites see a false result.
function perl.truncate(fh, len)
    local ok, err = sys.ftruncate(fh, len)
    if not ok then return nil, err end
    return 1
end

-- Perl $$ - the process ID (lexiftool.sys: getpid, GetCurrentProcessId on
-- Windows).
function perl.pid()
    return sys.getpid()
end

-- Perl srand(EXPR) and rand(EXPR), with Perl's own generator (`perl
-- -V:randfunc` says Perl_drand48, the same 48-bit linear congruential
-- generator on every platform), so a seeded sequence -- srand(141) in
-- Plot.pm's Draw, srand(N) in a user's expression -- comes out as Perl's:
--   srand:  state = 0x330e + (seed << 16), seed taken as a 32-bit unsigned
--   rand:   state = (0x5deece66d * state + 0xb) mod 2^48; value state / 2^48
-- (the multiply overflows 64 bits, but Lua wraps modulo 2^64 and the low 48
--  bits -- the only ones the mask keeps -- come out the same).  rand seeds
-- itself on first use, as Perl does when srand was not called.
local randState
-- (Perl's seed(): an unpredictable value)
local function randSeed()
    local t = os.time()
    local c = mtointeger(math.floor(os.clock() * 1000000)) or 0
    return (t * 1000003 + c * 7919 + perl.pid() * 69069) & 0xffffffff
end
-- Perl srand(EXPR): seeds rand with EXPR (an unsigned integer; a value that
-- is not one warns "Integer overflow in srand" and seeds with UV_MAX) or,
-- without EXPR, with an unpredictable value.
-- Returns: the seed ("0 but true" for 0), as Perl does
function perl.srand(seed)
    local anum
    if seed ~= nil then
        -- (Perl's grok_number on the string form: the integer part of an
        --  unsigned decimal number, its sign dropped; the arithmetic wraps
        --  modulo 2^64, so a value above 2^63 keeps its unsigned bits)
        local s = perlStr(seed)
        local int, frac = smatch(s, '^[ \t\n\r\f\v]*[-+]?(%d*)(%.?%d*)[ \t\n\r\f\v]*$')
        local digit = int and smatch(int .. frac, '%d')
        if int then int = smatch(int, '^0*(.*)$') end
        if not digit or #int > 20 or
           (#int == 20 and int > '18446744073709551615') then
            perl.warn('Integer overflow in srand')
            anum = -1   -- (UV_MAX)
        else
            anum = 0
            for k = 1, #int do anum = anum * 10 + (sbyte(int, k) - 48) end
        end
    else
        anum = randSeed()
    end
    randState = 0x330e | ((anum & 0xffffffff) << 16)
    if anum == 0 then return '0 but true' end
    if anum < 0 then return perl.uv(anum) end
    return anum
end
function perl.rand(n)
    if not randState then randState = 0x330e | (randSeed() << 16) end
    n = n and perl.num(n) or 1
    if n == 0 then n = 1 end
    randState = (0x5deece66d * randState + 0xb) & 0xffffffffffff
    return randState / 2 ^ 48 * n
end
