-- Read the position from the player, including for direct files and live HLS.
local progress_file = os.getenv("LOBSTER_PROGRESS_FILE")
if not progress_file then return end

local position, duration = 0, 0
local function record(reason)
    position = mp.get_property_number("time-pos") or position
    duration = mp.get_property_number("duration") or duration
    local file = io.open(progress_file, "wb")
    if file then
        file:write(string.format("%d %d %s\n", math.floor(position), math.floor(duration), reason))
        file:close()
    end
end

mp.add_periodic_timer(1, function() record("playing") end)
mp.register_event("end-file", function(event) record(event.reason or "stop") end)
