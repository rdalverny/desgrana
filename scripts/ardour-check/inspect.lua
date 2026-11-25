-- Loads /session/<name>/<name>.ardour headless and prints what Ardour sees.
-- Usage: ardour7-lua inspect.lua <dir> <name>
local dir, name = arg[1], arg[2]
AudioEngine:set_backend("None (Dummy)", "", "")
AudioEngine:start(false)

local s = load_session(dir, name)
if not s then
    print("LOAD FAILED")
    os.exit(1)
end

for t in Session:get_tracks():iter() do
    local line = string.format("track %s inputs=%d", t:name(), t:n_inputs():n_audio())
    local pl = t:to_track():playlist()
    if pl then
        for r in pl:region_list():iter() do
            local ar = r:to_audioregion()
            line = line .. string.format(" region=%s channels=%d length=%d",
                r:name(), ar:n_channels(), r:length():samples())
            for i = 0, ar:n_channels() - 1 do
                line = line .. string.format(" src%d=%s", i, r:source(i):name())
            end
        end
    else
        line = line .. " (no playlist)"
    end
    print(line)
end
for l in Session:locations():list():iter() do
    if l:is_mark() then
        print(string.format("marker %s at %d", l:name(), l:start():samples()))
    end
end
close_session()
