--------------------------------------------------------------------------------
-- File:         tools/usage_rules.lua
--
-- Description:  The single definition of how lexiftool's documentation
--               differs from the upstream exiftool documentation.
--
--               lexiftool ships the same documentation as upstream, with the
--               tool and library names adapted to this port plus a header and
--               a copyright note. Rather than maintaining that text by hand,
--               it is DERIVED from the original: the search-and-replace rules
--               below turn the POD of the vendored exiftool script into
--               lexiftool's POD, and Perl's own POD renderers
--               (tools/pod_render.pl) turn that into both forms the port
--               ships:
--
--                 * src/lexiftool/usage.lua -- the help text lexiftool prints,
--                   rendered by Pod::Text (what upstream's -h shows through
--                   perldoc when the output is not a terminal),
--                 * doc/lexiftool.1 -- the man page `make install` installs,
--                   rendered by Pod::Man.
--
--               tools/gen_usage.lua (`make usage`) writes both,
--               src/test/test_usage.lua checks that they are current. So
--               when the vendored exiftool is updated and its documentation
--               changes, the test turns red and `make usage` regenerates
--               them. Without this the divergence would go unnoticed, since a
--               hand-written help text never fails.
--
-- Usage:        local rules = require('usage_rules')  -- from tools/
--               local pod, err = rules.transform(rules.podOf(scriptText))
--------------------------------------------------------------------------------

local M = {}

-- The arguments of tools/pod_render.pl's man mode, in one place so the
-- generator and the freshness test render alike.
M.MAN_NAME = 'LEXIFTOOL'
M.MAN_SECTION = '1'

-- Prepended to the POD: names the port, since every other mention of
-- "exiftool" in the body is rewritten to "lexiftool" and the reader would
-- otherwise have no hint that this is a port at all.
M.PREAMBLE = [[
=head1 LEXIFTOOL

lexiftool is a Lua port of exiftool, the Perl application by Phil Harvey
(https://exiftool.org/). It aims to be a drop-in replacement: same
command-line syntax, same output, byte for byte.

The documentation below is the original exiftool documentation with the
tool and library names adapted to this port.

]]

-- Appended to the AUTHOR section, right after upstream's licence sentence.
M.COPYRIGHT_ANCHOR = [[
This is free software; you can redistribute it and/or modify it under the
same terms as Perl itself.
]]

M.COPYRIGHT_NOTE = [[

Copyright 2026, Oliver Schmidt -- lexiftool, the Lua port, is derived from
that work and is distributed under the same terms. All credit for exiftool
itself belongs to Phil Harvey.

lexiftool home page: https://github.com/blitzview-org/lexiftool
]]

-- Replacements applied in order. They are all literal (no patterns), so the
-- rules stay readable and cannot misfire on magic characters.
--
-- Order matters, hence the placeholder: rewriting "exiftool" to "lexiftool"
-- first would make later rules match the RESULT again ("lexiftool" contains
-- "exiftool"), turning it into "llexiftool". Every rule therefore produces a
-- placeholder, and only the final pass turns those into the real name.
local LEX = '\1LEX\1'
local LEX_UPPER = '\1LEXUP\1'
local URL = '\1URL\1'

M.RULES = {
    -- 0. The config file: lexiftool's is Lua (doc/configuration.md), an
    --    exiftool config file is Perl code it does not run, so the pointer to
    --    upstream's syntax description is replaced.
    { from = 'See L<https://exiftool.org/config.html> and\n' ..
             'config_files/example.config in the full ExifTool distribution for details\n' ..
             'about the configuration file syntax.\n',
      to   = 'The config file is Lua (a Perl config file is not run), see\n' ..
             'doc/configuration.md in the ' .. LEX .. ' distribution for its syntax.\n' },
    -- 1. Protect the project's URLs -- exiftool.org is the upstream site and
    --    must not become "lexiftool.org", which does not exist.
    { from = 'https://exiftool.org', to = URL },
    -- 2. The Perl module name. "Image::ExifTool::TagNames" becomes
    --    "lexiftool.TagNames", matching how the Lua modules are required.
    { from = 'Image::ExifTool::', to = LEX .. '.' },
    { from = 'Image::ExifTool', to = LEX },
    -- 3. The distribution is named with a hyphen in the install instructions.
    { from = 'Image-ExifTool', to = LEX },
    -- 4. Section headings are upper case.
    { from = 'EXIFTOOL', to = LEX_UPPER },
    -- 5. The product name and the command name.
    { from = 'ExifTool', to = LEX },
    { from = 'exiftool', to = LEX },
    -- 6. Resolve the placeholders.
    { from = LEX_UPPER, to = 'LEXIFTOOL' },
    { from = LEX, to = 'lexiftool' },
    { from = URL, to = 'https://exiftool.org' },
}

-- Literal (non-pattern) replace-all.
local function replaceLiteral(s, needle, repl)
    local out, i = {}, 1
    while true do
        local a, b = s:find(needle, i, true)
        if not a then
            out[#out + 1] = s:sub(i)
            break
        end
        out[#out + 1] = s:sub(i, a - 1)
        out[#out + 1] = repl
        i = b + 1
    end
    return table.concat(out)
end

-- The documentation of the exiftool script: its POD, which starts with the
-- NAME heading after the script's __END__ (the POD renderers skip the code
-- before it anyway; cutting it off keeps the rules away from the Perl code).
M.POD_START = '\n__END__\n'

function M.podOf(script)
    local a, b = script:find(M.POD_START, 1, true)
    if not a then return nil, 'no __END__ line in the exiftool script' end
    return script:sub(b + 1)
end

-- Upstream closes with a SEE ALSO section listing its Perl manpages
-- (Image::ExifTool(3pm) and friends). Those do not exist for this port and
-- renaming them would only invent references, so the section is dropped
-- entirely -- everything from the heading to the end of the POD.
M.DROP_FROM = '\n=head1 SEE ALSO\n'

-- The name rules alone, on any piece of text.
local function applyRules(s)
    for _, rule in ipairs(M.RULES) do
        s = replaceLiteral(s, rule.from, rule.to)
    end
    return s
end

-- Verbatim blocks (code examples, tables) are not reflowed by the renderers,
-- so a rule that changes the length of a name shifts whatever follows it on
-- the line. That is harmless when every aligned line of a block shifts by
-- the same amount (a name at the start of each line, or only in the last
-- column), and breaks a column when they shift by different amounts. Returns
-- one message per such block of the UPSTREAM POD, for the generator to warn
-- about (the fix is a rule for that block, or a new layout of the table).
-- `firstLine` is the line number of the POD's first line in its file.
function M.alignmentWarnings(pod, firstLine)
    local warnings = {}
    local lineNo = firstLine or 1
    for block, sep in (pod .. '\n\n'):gmatch('(.-)(\n\n+)') do
        if block:match('^[ \t]') then
            local shifts, first = {}, nil
            for line in (block .. '\n'):gmatch('([^\n]*)\n') do
                -- the text in front of the last alignment gap of the line
                local prefix
                for p in line:gmatch('()[^ \t]  +[^ \t]') do prefix = line:sub(1, p) end
                if prefix then
                    local shift = #applyRules(prefix) - #prefix
                    shifts[shift] = true
                    first = first or shift
                end
            end
            for shift in pairs(shifts) do
                if shift ~= first then
                    warnings[#warnings + 1] = ('verbatim block at line %d: aligned columns ' ..
                        'shift by different amounts after the name rules'):format(lineNo)
                    break
                end
            end
        end
        lineNo = lineNo + select(2, (block .. sep):gsub('\n', ''))
    end
    return warnings
end

-- Turn upstream's POD into lexiftool's. Returns the POD plus an error message
-- when an anchor is missing, which means upstream reworded the passage and
-- the rules need a new one.
function M.transform(pod)
    local out = pod
    local cut = out:find(M.DROP_FROM, 1, true)
    if not cut then
        return nil, 'SEE ALSO heading not found in upstream POD'
    end
    out = applyRules(out:sub(1, cut) .. '\n=cut\n')
    -- The anchor survives the rules unchanged (it mentions Perl, not exiftool),
    -- so it can be searched for verbatim.
    local anchor = M.COPYRIGHT_ANCHOR
    if not out:find(anchor, 1, true) then
        return nil, 'copyright anchor not found in upstream POD'
    end
    out = replaceLiteral(out, anchor, anchor .. M.COPYRIGHT_NOTE)
    return M.PREAMBLE .. out, nil
end

return M
