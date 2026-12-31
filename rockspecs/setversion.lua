#!/usr/bin/lua
-- setversion.lua VERSION - renames lexiftool-X.Y.Z-N.rockspec next to this
-- script to the given X.Y.Z (keeping the file's own -N revision) and rewrites
-- its version field to match. Runs from any directory and needs no rocks;
-- anything but exactly one such rockspec is an error. lexiftool-scm-0.rockspec
-- is not touched (its version is always "scm-0").

local function fail(...)
    io.stderr:write("setversion.lua: ", string.format(...), "\n")
    os.exit(1)
end

local version = ...
if not version then fail("usage: setversion.lua X.Y.Z") end
if not version:match("^%d+%.%d+%.%d+$") then
    fail("invalid version '%s' (expected X.Y.Z)", version)
end

local dir = arg[0]:match("^(.*[/\\])") or "./"

local found = {}
local pipe = assert(io.popen("ls '" .. dir:gsub("'", "'\\''") .. "'"))
for fileName in pipe:lines() do
    if fileName:match("^lexiftool%-%d+%.%d+%.%d+%-%d+%.rockspec$") then
        found[#found+1] = fileName
    end
end
pipe:close()
if #found == 0 then fail("no lexiftool-X.Y.Z-N.rockspec in %s", dir) end
if #found > 1 then fail("more than one rockspec in %s: %s", dir, table.concat(found, ", ")) end

local fileName = found[1]
local newName = "lexiftool-" .. version .. fileName:match("%-%d+%.rockspec$")

local inFile = assert(io.open(dir .. fileName, "r"))
local text = inFile:read("a")
inFile:close()
local count
text, count = ("\n" .. text):gsub('(\n%s*version%s*=%s*")%d+%.%d+%.%d+(%-%d+")',
    function(l1, l2) return l1 .. version .. l2 end)
if count ~= 1 then fail("%s: %d version lines instead of one", fileName, count) end

local newFile = assert(io.open(dir .. newName, "w"))
assert(newFile:write(text:sub(2)))
assert(newFile:close())
if fileName ~= newName then assert(os.remove(dir .. fileName)) end
print(fileName .. " -> " .. newName)
