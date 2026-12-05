--------------------------------------------------------------------------------
-- File:         tools/gen_usage.lua
--
-- Description:  Generates lexiftool's documentation from the vendored Perl
--               exiftool's own POD, using the rules in tools/usage_rules.lua:
--
--                 * src/lexiftool/usage.lua -- the help text lexiftool prints
--                 * doc/lexiftool.1         -- the man page `make install`
--                                              installs
--
--               The text is not maintained by hand: it is the upstream
--               documentation with this port's names substituted, so it stays
--               in sync when the vendored exiftool is updated (`make usage`).
--               Rendering needs perl (tools/pod_render.pl); the generated
--               files are in the repository, so building and installing do
--               not.
--
-- Usage:        make usage
--               (or: lua tools/gen_usage.lua)
--------------------------------------------------------------------------------

local scriptDir = arg[0]:match('^(.*)[/\\][^/\\]+$') or '.'
package.path = scriptDir .. '/?.lua;' .. package.path
local rules = require('usage_rules')

-- Relative to the script, so the tool works from any working directory (and
-- `scriptDir` is plain "tools" when invoked as `lua tools/gen_usage.lua`,
-- which a suffix-strip would miss).
local repoDir = scriptDir .. '/..'
local perlExifTool = repoDir .. '/vendor/exiftool/exiftool'
local renderScript = scriptDir .. '/pod_render.pl'
local podPath = repoDir .. '/build/lexiftool.pod'
local usagePath = repoDir .. '/src/lexiftool/usage.lua'
local manPath = repoDir .. '/doc/lexiftool.1'

local function shquote(s)
    return "'" .. s:gsub("'", [['\'']]) .. "'"
end

local function fail(msg)
    io.stderr:write('gen_usage.lua: ' .. msg .. '\n')
    os.exit(2)
end

local function readFile(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local s = f:read('a')
    f:close()
    return s
end

local function writeFile(path, s)
    local f = assert(io.open(path, 'wb'))
    f:write(s)
    f:close()
end

-- lexiftool's POD, written where the renderer can read it
local script = readFile(perlExifTool) or fail('cannot read ' .. perlExifTool)
local upstreamPod, err = rules.podOf(script)
if not upstreamPod then fail(err) end
local pod
pod, err = rules.transform(upstreamPod)
if not pod then fail(err) end
-- the POD's first line in the script, for the warnings' line numbers
local podLine = select(2, script:sub(1, #script - #upstreamPod):gsub('\n', '')) + 1
for _, w in ipairs(rules.alignmentWarnings(upstreamPod, podLine)) do
    io.stderr:write('gen_usage.lua: WARNING: ' .. perlExifTool .. ': ' .. w .. '\n')
end
os.execute('mkdir -p ' .. shquote(repoDir .. '/build'))
writeFile(podPath, pod)

local function render(...)
    local cmd = { 'perl', shquote(renderScript) }
    for _, a in ipairs({ ... }) do cmd[#cmd + 1] = shquote(a) end
    local pipe = io.popen(table.concat(cmd, ' ') .. ' < /dev/null')
    if not pipe then fail('cannot run perl') end
    local out = pipe:read('a') or ''
    pipe:close()
    if #out < 1000 then
        fail('rendered ' .. (...) .. ' is suspiciously short (' .. #out ..
             ' bytes) -- is perl available?')
    end
    return out
end

local text = render('text', podPath)
local man = render('man', podPath, rules.MAN_NAME, rules.MAN_SECTION)

-- Pick a long-bracket level the text cannot terminate early.
local level = 0
while text:find(']' .. string.rep('=', level) .. ']', 1, true) do
    level = level + 1
end
local eq = string.rep('=', level)

writeFile(usagePath,
    '-- GENERATED FILE -- do not edit.\n' ..
    '--\n' ..
    '-- lexiftool\'s help text, rendered from the vendored exiftool\'s POD by\n' ..
    '-- tools/gen_usage.lua using the rules in tools/usage_rules.lua.\n' ..
    '-- Regenerate with `make usage` after updating vendor/exiftool.\n' ..
    '\nreturn [' .. eq .. '[\n' .. text .. ']' .. eq .. ']\n')
writeFile(manPath, man)

for _, p in ipairs({ { usagePath, text }, { manPath, man } }) do
    io.stdout:write(('gen_usage.lua: wrote %s (%d bytes, %d lines)\n')
        :format(p[1], #p[2], select(2, p[2]:gsub('\n', '\n'))))
end
