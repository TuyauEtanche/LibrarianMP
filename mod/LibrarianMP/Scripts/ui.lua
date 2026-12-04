-- LibrarianMP: On-screen messages. The UI pak (docs/PLAN.md) will live here.
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).

-- A short message on screen, logged too unless quiet (game thread only).
function notice(text, secs, quiet)
    if not quiet then log(text) end
    pcall(function()
        local gm = FindFirstOf("LibrarianGameMode")
        if valid(gm) then gm:ShowNotification(FText("LibrarianMP: " .. text), secs or 4.0) end
    end)
end

-- A short message on screen (game thread only).
function notify_net(text)
    log("connect: " .. text)
    pcall(function()
        local gm = FindFirstOf("LibrarianGameMode")
        if valid(gm) then gm:ShowNotification(FText("LibrarianMP: " .. text), 4.0) end
    end)
end
