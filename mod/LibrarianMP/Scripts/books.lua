-- LibrarianMP: Books: picking up, carrying, dropping, throwing and shelving, sent and applied.
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).

-- ------------------------------------------------------------------ books
function book_key(book)
    local aidx, ch
    pcall(function()
        local info = book.ItemInfo
        aidx, ch = tonumber(info.AssetIdx), tonumber(info.Chapter)
    end)
    if aidx == nil or ch == nil then return nil end
    return ("book:%d|%d"):format(aidx, ch)
end

--- key -> list of book actors, rebuilt at most every 5 s on a miss.
function find_books(key, allow_rebuild)
    if (not S.book_index) or (allow_rebuild and S.clock - S.book_index_t > 5) then
        S.book_index, S.book_index_t = {}, S.clock
        local all = FindAllOf("BP_GrabbingBook_C") or {}
        for _, b in pairs(all) do
            local k = valid(b) and book_key(b)
            if k then
                local l = S.book_index[k]; if not l then l = {}; S.book_index[k] = l end
                l[#l + 1] = b
            end
        end
    end
    local l = S.book_index[key]
    if l then
        local out = {}
        for _, b in ipairs(l) do if valid(b) then out[#out + 1] = b end end
        if #out > 0 or not allow_rebuild then return out end
    end
    if allow_rebuild and S.clock - S.book_index_t > 5 then return find_books(key, false) end
    return {}
end

function bag_items(pawn)
    local list = {}
    pcall(function()
        local items = pawn.ItemBagComponent.Items
        local n = #items
        for i = 1, math.min(n, 64) do
            local b = items[i]
            pcall(function() if b.get then b = b:get() end end)
            if valid(b) then list[#list + 1] = b end
        end
    end)
    return list
end

--- Every bookcase by full name, rebuilt once per world (bookcases are placed in the level, so
--- their names match on every player's machine).
function cases_by_name(rebuild)
    if S.cases and not rebuild then return S.cases end
    S.cases = {}
    pcall(function()
        for _, c in pairs(FindAllOf("BookCaseBase") or {}) do
            local n = valid(c) and full_name(c)
            if n then S.cases[n] = c end
        end
    end)
    return S.cases
end

--- Where each shelved book is: book full name -> { case=, cname=, idx= } (0-based slot). Looking
--- through every slot of every bookcase (73 bookcases, ~3,000 slots) for each book another player
--- picked up froze the game when they grabbed a stack (0.21 s for 9 books, 0.3.53 trace), and a
--- flying book was looked up that way every 0.2 s. So the slots are read once per world, then kept
--- up to date: the InsertBook hook records every shelving here (the game's and ours), a detach
--- removes the entry, and a quiet pass re-reads one bookcase every 0.25 s in case a slot changed
--- some other way. Each lookup checks the slot still holds the book.
function scan_case(cname, c)
    local idx = S.slot_of
    pcall(function()
        local pbi = c.PlacingBookInfo
        for i = 1, #pbi do
            local b = pbi[i]
            local n = valid(b) and full_name(b)
            if n then idx[n] = { case = c, cname = cname, idx = i - 1 } end
        end
    end)
end

function slot_index()
    if S.slot_of then return S.slot_of end
    S.slot_of, S.slot_scan = {}, nil
    for cname, c in pairs(cases_by_name(false)) do
        if valid(c) then scan_case(cname, c) end
    end
    return S.slot_of
end

--- Record a shelving seen by the InsertBook hook (any book, any player, spells too).
function note_slot(case, idx, b)
    local n, cn = valid(b) and full_name(b), valid(case) and full_name(case)
    if n and cn and type(idx) == "number" then slot_index()[n] = { case = case, cname = cn, idx = idx } end
end

--- One bookcase per call, round robin (from the tick, every 0.25 s).
function slot_refresh_tick()
    if not S.slot_of then return end
    local cases = cases_by_name(false)
    local cname, c = next(cases, S.slot_scan)
    if cname == nil then cname, c = next(cases) end
    S.slot_scan = cname
    if cname and valid(c) then scan_case(cname, c) end
end

--- Which bookcase slot holds this book, if any: case object, its full name, and the 0-based slot.
function find_case_slot(book)
    local name = full_name(book)
    if not name then return nil end
    local idx = slot_index()
    local e = idx[name]
    if not e then return nil end
    local here = valid(e.case) and slot_book(e.case, e.idx)
    if here and full_name(here) == name then return e.case, e.cname, e.idx end
    idx[name] = nil -- it left that slot (picked up, or the entry is old)
    return nil
end

function slot_book(case, idx)
    local b
    pcall(function() b = case.PlacingBookInfo[idx + 1] end)
    if valid(b) then return b end
    return nil
end

function set_book_hidden(b, hidden)
    pcall(function() b:SetActorHiddenInGame(hidden) end)
    pcall(function() b:SetActorEnableCollision(not hidden) end)
end

--- The part of a book that physics moves. A dropped book's mesh (SM_Book_1) simulates on its
--- own and leaves the actor behind at hand height, so its pose is the mesh's, not the actor's.
function book_mesh(b)
    local m
    pcall(function() m = b.SM_Book_1 end)
    if valid(m) then return m end
    pcall(function() m = b:K2_GetRootComponent() end)
    if valid(m) then return m end
    return nil
end

function near_origin(loc) return math.abs(loc.X) + math.abs(loc.Y) + math.abs(loc.Z) < 1 end

--- World location and rotation of a book as seen on screen; nil if unknown or not a real place.
function book_pose(b)
    local loc, r
    local mesh = book_mesh(b)
    if mesh then pcall(function() loc = v3(mesh:K2_GetComponentLocation()); r = rot(mesh:K2_GetComponentRotation()) end) end
    if not (loc and r) then pcall(function() loc = v3(b:K2_GetActorLocation()); r = rot(b:K2_GetActorRotation()) end) end
    if loc and r and not near_origin(loc) then return loc, r end
    return nil
end

--- Put a book at a world pose: the actor, then the mesh (which may be detached by physics).
function set_book_pose(b, loc, r)
    pcall(function() b:K2_SetActorLocationAndRotation(loc, r, false, {}, true) end)
    local mesh = book_mesh(b)
    if mesh then pcall(function() mesh:K2_SetWorldLocationAndRotation(loc, r, false, {}, true) end) end
end

-- Books lying still are drawn by the game as instances of BP_HISM_Manager (a cheap floor copy);
-- the book actor itself is shown only while it is in use. From the game's own calls (trace):
--   SetActorVisible(true)  shows the actor and hides its floor copy (UpdateInstance at 0,0,0);
--   SetActorVisible(false) hides the actor and puts the floor copy where the actor is;
--   SetSimulate(false)     puts the book to rest: physics off, then SetActorVisible(false);
--   SetSimulate(true)      physics on (a drop).
-- The game picks a book up with SetSimulate(false) then SetActorVisible(true), and it also swaps
-- books near the crosshair back and forth on its own, so a book we move is kept visible each tick.

-- A book's bookcase (decompiled BP_GrabbingBook/BP_BookCase, 0.3.56): the book's AttachedActor is
-- the bookcase holding it. The game sets it in MoveToBookCase (which does nothing for a book the
-- local player doesn't hold, so never for another player's shelving), in MoveToCaseWithSkill and
-- in the bookcase's SetPlacingBookInfo (save load), and clears it in DetachActor when a player
-- grabs the book; DetachActor tells the bookcase (BookDetached: empties the slot, lowers the
-- counters) only if the book is attached to it. And SetSimulate(false) on a book that isn't
-- attached checks the navigation mesh under it: a book resting far above the floor (a top shelf)
-- is sent back to its spawn point with "The book went past the boundaries of the map".
function unattach_book(b)
    pcall(function() b.AttachedActor = nil end)
    local still; pcall(function() still = b.AttachedActor end)
    if valid(still) then log("could not clear a book's bookcase: " .. short(full_name(b) or "?")) end
end

--- Whether physics moves the book now (nil if that can't be read).
function book_simulating(b)
    local sim; pcall(function() sim = b:IsSimulatePhysics() end)
    if type(sim) ~= "boolean" then
        local mesh = book_mesh(b)
        if mesh then pcall(function() sim = mesh:IsSimulatingPhysics(FName("None")) end) end
    end
    if type(sim) ~= "boolean" then return nil end
    return sim
end

--- Take a book over so we can move it (someone else carries or throws it), in the game's order:
--- stop physics if it falls (which rests it), then show the actor and hide its floor copy. Then
--- move it. A book at rest needs no SetSimulate(false), and for one off the floor (on a shelf it
--- was just taken from) that call would send it back to its spawn point (see above).
function freeze_and_move(b, loc, r)
    if book_simulating(b) ~= false then
        local ok = pcall(function() b:SetSimulate(false) end)
        if not ok then
            local mesh = book_mesh(b)
            if mesh then pcall(function() mesh:SetSimulatePhysics(false) end) end
        end
    end
    pcall(function() b:SetActorVisible(true) end)
    if loc and not near_origin(loc) then set_book_pose(b, loc, r) end
end

--- While we move a book, keep it shown: the game may have swapped it back to its floor copy.
function keep_shown(b)
    local h; pcall(function() h = b.bHidden end)
    if h == true then pcall(function() b:SetActorVisible(true) end); pcall(function() b:SetActorHiddenInGame(false) end) end
end

--- Make a book a normal loose book again where it now is: solid, and under physics, so it
--- settles on the floor here (even if the floor is a little lower than for the thrower) and can
--- be bumped and picked up.
--- (The game's SetSimulate also lets the book turn back into its floor copy once it rests.)
function unfreeze(b)
    pcall(function() b:SetActorVisible(true) end)
    pcall(function() b:SetActorHiddenInGame(false) end)
    pcall(function() b:SetActorEnableCollision(true) end)
    local ok = pcall(function() b:SetSimulate(true) end)
    if not ok then
        local mesh = book_mesh(b)
        if mesh then
            pcall(function() mesh:SetCollisionEnabled(3) end) -- QueryAndPhysics
            pcall(function() mesh:SetSimulatePhysics(true) end)
        end
    end
end

--- Leave a book at rest where it is, as the game does once a book has stopped: SetSimulate(false)
--- (actor hidden, floor copy placed here). If that call is missing, let physics settle it.
function settle_here(b)
    pcall(function() b:SetActorEnableCollision(true) end)
    local ok = pcall(function() b:SetSimulate(false) end)
    if not ok then unfreeze(b) end
end

function in_my_bag(pawn, b)
    local n = full_name(b)
    for _, it in ipairs(bag_items(pawn)) do if full_name(it) == n then return true end end
    return false
end

--- Run a game call that would otherwise fire our own hooks and echo the change back.
function applying(fn)
    S.applying = true
    local ok, err = pcall(fn)
    S.applying = false
    return ok, err
end

--- Take a book off whatever shelf holds it here, the way the game does when a player grabs it.
function detach_here(b)
    local case, cname, idx = find_case_slot(b)
    if not case then return false end
    -- The game's own detach empties the slot and lowers the counters; then the book is loose here
    -- (as the game's DetachActor leaves it). (SetPlacingBookInfo can't empty a slot: the game
    -- ignores anything but a book there.)
    local looking; pcall(function() looking = case.LookingIdx end)
    local ok = applying(function() case:BookDetached(b) end)
    unattach_book(b)
    -- BookDetached also shows the bookcase's green slot preview, which only the local player's own
    -- aim (Looking / EndLooking) hides again. Hide it now unless I'm aiming at this bookcase.
    if type(looking) ~= "number" or looking < 0 then pcall(function() case:EndLooking() end) end
    if slot_book(case, idx) and full_name(slot_book(case, idx)) == full_name(b) then
        log("BookDetached left " .. short(full_name(b) or "?") .. " in its slot")
    end
    if S.slot_of then S.slot_of[full_name(b) or ""] = nil end
    return ok
end

--- Shelve another player's book in my game with the game's own calls, so it does everything as
--- for my own: the slide into the slot (MoveToBookCase, timeline ToBookCase), the book attached to
--- its bookcase, the counters, the placement glow and then the floor copy. MoveToBookCase does
--- nothing for a book my character doesn't hold, so the book is lent to my character for the
--- call (MoveToBookCase clears OwningCharacter at once). If the slide still didn't start, the
--- bookcase's SetPlacingBookInfo puts the book in its slot at once (what a save load does).
function game_shelve(pawn, case, idx, b)
    -- A verdict from an earlier shelving must not glow this one (InsertBook gives the new one).
    pcall(function() b.NeedPlayCorrectEffect = false end)
    pcall(function() b["Is Abs Correct"] = false end)
    local ok, err = applying(function()
        if valid(pawn) then b.OwningCharacter = pawn end
        case:InsertBook(idx, b)
    end)
    if not ok then
        pcall(function() b.OwningCharacter = nil end)
        log("InsertBook failed: " .. tostring(err))
        return false
    end
    if not cfg.shelve_glow then pcall(function() b.NeedPlayCorrectEffect = false end) end
    local owner, attached
    pcall(function() owner = b.OwningCharacter end)
    pcall(function() attached = b.AttachedActor end)
    if valid(owner) or not valid(attached) then
        -- MoveToBookCase didn't take the book: don't leave it in my character's hands.
        pcall(function() b.OwningCharacter = nil end)
        applying(function() case:SetPlacingBookInfo(idx, b) end)
        pcall(function() b:SetActorVisible(false) end)
        trace("shelving: the game's slide did not start for " .. short(full_name(b) or "?") .. ", placed it in its slot")
    end
    return true
end

--- Where a bookcase's slots are (its SpawnPoints, in slot order), read once per world: a spell
--- names its target slot by transform only.
function slot_spots(cname, case)
    S.slot_spots = S.slot_spots or {}
    local spots = S.slot_spots[cname]
    if spots then return spots end
    spots = {}
    pcall(function()
        local sp = case.SpawnPoints
        for i = 1, #sp do
            local c = sp[i]
            spots[i] = (valid(c) and v3(c:K2_GetComponentLocation())) or false
        end
    end)
    S.slot_spots[cname] = spots
    return spots
end

--- The slot (0-based) of a bookcase at a world location, or nil.
function slot_at(cname, case, loc)
    local best, bd
    for i, l in ipairs(slot_spots(cname, case)) do
        if l then
            local d = math.abs(l.X - loc.X) + math.abs(l.Y - loc.Y) + math.abs(l.Z - loc.Z)
            if not bd or d < bd then best, bd = i - 1, d end
        end
    end
    if bd and bd < 5 then return best end
    return nil
end

--- A spell of mine (Auto-Shelving) sends one of my books to a slot (the game's MoveToCaseWithSkill,
--- hooked): tell the others once, so their games fly it there with their own spell flight
--- (BP_BookCase ReturnBookToCase) instead of being streamed its path. Its "shelved" follows when
--- it lands here (follow_drops), as before.
function send_spell(b, tfp, casep, popp)
    local tf, case, pop
    pcall(function() tf = tfp:get() end)
    pcall(function() case = casep:get() end)
    pcall(function() pop = popp:get() end)
    local n, k = full_name(b), book_key(b)
    local cname = valid(case) and full_name(case)
    local loc
    pcall(function() loc = v3(tf.Translation) end)
    local idx = cname and loc and slot_at(cname, case, loc)
    if not (n and k and idx) then
        trace("spell " .. short(n or "?") .. ": target slot not found, its flight is streamed")
        return
    end
    local m = { t = "book", key = k, st = "spell", obj = n:match("([^%.:]+)$"), case = cname, idx = idx,
                pop = pop == true or nil }
    -- Where it leaves from: the book if it is shown, else my hands.
    local hidden; pcall(function() hidden = b.bHidden end)
    local l, r
    if hidden ~= true then l, r = book_pose(b) end
    if not l then l, r = hand_pose() end
    if l then m.x, m.y, m.z, m.p, m.yw, m.r = r1(l.X), r1(l.Y), r1(l.Z), r1(r.Pitch), r1(r.Yaw), r1(r.Roll) end
    send_book(m)
    local st = S.settling[n]
    if st then st.spell_sent = true end
end

--- Stop the game's spell flight of a book here (someone took it mid-flight).
function cancel_spell(b, bname)
    S.spelling[bname] = nil
    pcall(function() b.BezierCurveMove:Stop() end)
    pcall(function() b.NS_MagicTrail_01:SetActive(false, false) end)
end

--- Others' spell flights here: the game fills the slot when the book arrives. If it hasn't after
--- 12 s, shelve it the usual way (every 0.5 s, only while there is one).
function spell_tick(pawn)
    for n, sp in pairs(S.spelling) do
        local b = sp.b
        local here = valid(sp.case) and slot_book(sp.case, sp.idx)
        if not valid(b) or not valid(sp.case) then
            S.spelling[n] = nil
        elseif here and full_name(here) == n then
            S.spelling[n] = nil
            note_slot(sp.case, sp.idx, b)
        elseif S.clock - sp.t > 12 then
            cancel_spell(b, n)
            if not here then
                local ok = game_shelve(pawn, sp.case, sp.idx, b)
                trace(("spell flight of %s never arrived: shelved it (%s)"):format(short(n), tostring(ok)))
            end
        end
    end
end

function pick_book(m)
    local books = find_books(m.key, true)
    if #books == 0 then return nil end
    if m.obj then
        for _, c in ipairs(books) do
            local n = full_name(c) or ""
            if n:sub(-#m.obj) == m.obj then return c end
        end
    end
    return books[1]
end

function apply_book(pawn, m)
    if not cfg.sync_books then return end
    local b = pick_book(m)
    if not b then
        log(("book %s from #%s: no such book here (different save?)"):format(m.key, tostring(m.from)))
        return
    end
    local bname = full_name(b) or ""
    -- "carry" for a book already shown in this player's hands: only the new pose. A player can
    -- hold a stack of books, all in view, each streamed at pose rate; each line used to run the
    -- whole pick-up again (shelf search, physics, show/hide), because only one book per player was
    -- remembered, and the other games slowed down until unplayable (0.3.48).
    if m.st == "carry" then
        local c = S.carried[bname]
        if c and c.from == m.from and c.b == b then
            if m.x and not near_origin({ X = m.x, Y = m.y or 0, Z = m.z or 0 }) then
                c.tr = c.tr or track_new(nil, { "P", "Yw", "R" })
                track_push(c.tr, m.ts, { X = m.x, Y = m.y, Z = m.z, P = m.p or 0, Yw = m.yw or 0, R = m.r or 0 })
                c.rx, c.bagged = S.clock, nil
            end
            S.carry_stats.fast = S.carry_stats.fast + 1
            return
        end
    end
    if in_my_bag(pawn, b) then
        log(("book %s: #%s has it too, but it is in your bag; keeping yours"):format(m.key, tostring(m.from)))
        return
    end
    if trace_f then
        trace(("<- #%s %s %s %s | before: %s"):format(tostring(m.from), m.st, short(bname),
            m.x and ("%.0f,%.0f,%.0f"):format(m.x, m.y or 0, m.z or 0) or "", book_state(b)))
        trace_watch(b)
    end
    -- While my own dropped book is still falling, my game's physics is the authority. A "fly" or
    -- "placed" for it can only be an echo of my own messages (two bridges attached at once):
    -- applying it would freeze my book in mid-air, and I would then report it resting there.
    if S.settling[bname] and (m.st == "fly" or m.st == "throw" or m.st == "placed") then return end
    -- "carry": where the holder's game shows the book in their hands, streamed while it moves.
    -- The first one (e.g. after joining) also does what "held" does.
    if m.st == "carry" then
        apply_book(pawn, { t = "book", key = m.key, obj = m.obj, from = m.from, st = "held" })
        local c = S.carried[bname]
        if c and c.from == m.from and m.x and not near_origin({ X = m.x, Y = m.y or 0, Z = m.z or 0 }) then
            c.tr = c.tr or track_new(nil, { "P", "Yw", "R" })
            track_push(c.tr, m.ts, { X = m.x, Y = m.y, Z = m.z, P = m.p or 0, Yw = m.yw or 0, R = m.r or 0 })
            c.rx = S.clock
        end
        return
    end
    local hand -- the streamed path of this book while it was carried, if any
    do
        local c = S.carried[bname]
        if c then
            hand = c.tr; S.carried[bname] = nil
            if S.carry_last[c.from] == bname then S.carry_last[c.from] = nil end
        end
    end
    local function pose_of(mm) return { X = mm.x, Y = mm.y, Z = mm.z }, { Pitch = mm.p or 0, Yaw = mm.yw or 0, Roll = mm.r or 0 } end

    if m.st == "fly" then
        -- Someone dropped or threw this book: show it falling. The first frame takes it off any
        -- shelf here and shows it; the tick moves it along the interpolated path (move_flying).
        if not (cfg.live_drops and m.x) or near_origin({ X = m.x, Y = m.y or 0, Z = m.z or 0 }) then return end
        S.remote_held[m.key] = nil
        local f = S.flying[bname]
        if not f or f.b ~= b then
            detach_here(b)
            local tr = track_new(nil, { "P", "Yw", "R" })
            if hand and #hand.list > 0 then
                -- Thrown from the hands we were showing: the flight continues the carried path
                -- (same clock), so it leaves the hand where it was instead of hopping.
                tr.list, tr.off, tr.target, tr.at = hand.list, hand.off, hand.target, hand.at
                freeze_and_move(b, nil)
            else
                freeze_and_move(b, pose_of(m))
            end
            set_book_hidden(b, false)
            f = { b = b, tr = tr }
            S.flying[bname] = f
        end
        f.t = S.clock
        track_push(f.tr, m.ts, { X = m.x, Y = m.y, Z = m.z, P = m.p or 0, Yw = m.yw or 0, R = m.r or 0 })
        return
    end
    local was_flying = S.flying[bname] ~= nil
    S.flying[bname] = nil -- any other state ends a flight
    S.landing[bname] = nil
    if S.spelling[bname] and m.st ~= "shelved" and m.st ~= "spell" then cancel_spell(b, bname) end

    if m.st == "throw" and m.x then
        -- Someone threw or dropped this book: my game's own physics flies it from where it left
        -- their hands, at their launch speed. Their "placed" (or "shelved") follows when it rests
        -- for them; land_tick then puts it on exactly that spot ("snap").
        S.remote_held[m.key] = nil
        if near_origin({ X = m.x, Y = m.y or 0, Z = m.z or 0 }) then return end
        detach_here(b)
        freeze_and_move(b, pose_of(m))
        set_book_hidden(b, false)
        pcall(function() b:SetActorEnableCollision(true) end)
        local ok = pcall(function() b:SetSimulate(true) end)
        local mesh = book_mesh(b)
        if not ok and mesh then
            pcall(function() mesh:SetCollisionEnabled(3) end) -- QueryAndPhysics
            pcall(function() mesh:SetSimulatePhysics(true) end)
        end
        if mesh then
            pcall(function() mesh:SetPhysicsLinearVelocity({ X = m.vx or 0, Y = m.vy or 0, Z = m.vz or 0 }, false, FName("None")) end)
            pcall(function() mesh:SetPhysicsAngularVelocityInDegrees({ X = m.ax or 0, Y = m.ay or 0, Z = m.az or 0 }, false, FName("None")) end)
        end
        trace(("throw of %s by #%s through the game's physics: v=%s,%s,%s"):format(short(bname), tostring(m.from),
            tostring(m.vx), tostring(m.vy), tostring(m.vz)))
        return
    end

    if m.st == "spell" and m.case and m.idx then
        -- Another player's spell sends this book to a slot: the game flies it there (with its
        -- trail), fills the slot when it arrives, counts it and plays the glow.
        S.remote_held[m.key] = nil
        local case = cases_by_name(false)[m.case]
        if not valid(case) then case = cases_by_name(true)[m.case] end
        local here = valid(case) and slot_book(case, m.idx)
        if not valid(case) or here then return end -- the "shelved" that follows settles it
        detach_here(b)
        set_book_hidden(b, false)
        if not (hand and book_pose(b)) and m.x then
            freeze_and_move(b, { X = m.x, Y = m.y, Z = m.z }, { Pitch = m.p or 0, Yaw = m.yw or 0, Roll = m.r or 0 })
        else
            freeze_and_move(b, nil)
        end
        if m.pop then game_shelve(pawn, case, m.idx, b); return end
        local ok, err = applying(function() case:ReturnBookToCase(m.idx, b, false) end)
        if ok then
            S.spelling[bname] = { b = b, case = case, cname = m.case, idx = m.idx, t = S.clock }
        else
            log("ReturnBookToCase failed: " .. tostring(err))
            game_shelve(pawn, case, m.idx, b)
        end
        trace(("spell flight of %s for #%s through the game: %s"):format(short(bname), tostring(m.from), tostring(ok)))
        return
    end

    if m.st == "held" then
        S.carry_stats.held = S.carry_stats.held + 1
        S.remote_held[m.key] = m.from
        detach_here(b)
        -- The book they picked up is carried in front of them (move_carried). One they picked up
        -- before goes into their bag, out of sight, unless their game streams it too (a stack of
        -- books in their hands: each stays shown where it is streamed).
        local prev = S.carried[S.carry_last[m.from] or ""]
        if prev and prev.name ~= bname and not (prev.tr and #prev.tr.list > 0) and valid(prev.b) then
            set_book_hidden(prev.b, true)
        end
        freeze_and_move(b, nil) -- also hides the floor copy, carried or not
        if cfg.show_carried then
            set_book_hidden(b, false)
            pcall(function() b:SetActorEnableCollision(false) end)
            S.carried[bname] = { b = b, name = bname, from = m.from }
            S.carry_last[m.from] = bname
        else
            set_book_hidden(b, true)
        end

    elseif m.st == "shelved" and m.case and m.idx then
        S.remote_held[m.key] = nil
        -- Its spell flight here fills that slot when it arrives.
        local sp = S.spelling[bname]
        if sp and sp.cname == m.case and sp.idx == m.idx and S.clock - sp.t < 12 then return end
        if sp then cancel_spell(b, bname) end
        local case = cases_by_name(false)[m.case]
        if not valid(case) then case = cases_by_name(true)[m.case] end
        local here = valid(case) and slot_book(case, m.idx)
        -- Already in that slot (the usual case in a join's replay: the host's fresh save had it
        -- there). The game draws a shelved book at rest as its floor copy with the actor hidden;
        -- showing the actor here drew the book twice, for every book shelved that session (0.3.61).
        if here and full_name(here) == full_name(b) then return end
        set_book_hidden(b, false)
        local inserted = false
        if valid(case) and not here then
            detach_here(b)
            -- The flight starts where the shelver held it. A book shown flying here (a spell's
            -- flight, streamed) goes on from where it is now, without a hop.
            if was_flying and book_pose(b) then freeze_and_move(b, nil)
            elseif m.x then freeze_and_move(b, { X = m.x, Y = m.y, Z = m.z }, { Pitch = m.p or 0, Yaw = m.yw or 0, Roll = m.r or 0 }) end
            inserted = game_shelve(pawn, case, m.idx, b)
            trace(("shelving %s for #%s through the game: %s"):format(short(bname), tostring(m.from), tostring(inserted)))
        end
        if not inserted and m.x then
            freeze_and_move(b, { X = m.x, Y = m.y, Z = m.z }, { Pitch = m.p or 0, Yaw = m.yw or 0, Roll = m.r or 0 })
            log(("book %s shelved by #%s: shown in place, not counted here (%s)"):format(m.key, tostring(m.from),
                not valid(case) and "bookcase not found" or (here and "that slot is taken here" or "shelving call failed")))
        end

    elseif m.st == "placed" and m.x then
        S.remote_held[m.key] = nil
        detach_here(b)
        set_book_hidden(b, false)
        local loc, r = pose_of(m)
        if near_origin(loc) then return end -- a bad report (older version): leave the book where it is
        -- Still flying here under the game's physics (a "throw"): let it land, then land_tick
        -- puts it where it rests for the thrower.
        if book_simulating(b) == true then
            S.landing[bname] = { b = b, t = S.clock, loc = loc, r = r }
            return
        end
        -- Finish the landing with the game's own physics, as for a book you drop yourself: from a
        -- hair above where it came to rest for the thrower, it settles on whatever lies there here
        -- (other books included) instead of sinking into it. The game puts it to rest itself once
        -- it stops (SetSimulate(false)); land_tick does it after 6 s if the game has not.
        -- If the replayed flight already ended there (the usual case), it doesn't need lifting:
        -- "snap" just leaves it at rest on that spot, "physics" lets it settle from a hair above.
        local now = book_pose(b)
        local close = now and math.abs(now.X - loc.X) + math.abs(now.Y - loc.Y) + math.abs(now.Z - loc.Z) < 3
        if close and cfg.landing == "snap" then
            freeze_and_move(b, loc, r)
            settle_here(b)
            return
        end
        freeze_and_move(b, { X = loc.X, Y = loc.Y, Z = loc.Z + (close and 1 or 8) }, r)
        local ok = pcall(function() b:SetSimulate(true) end)
        if ok then S.landing[bname] = { b = b, t = S.clock, loc = loc, r = r } else settle_here(b) end
    end
end

--- Books landing under physics: once at rest (the game's SetSimulate(false), or ours after 6 s),
--- with landing = "snap" move them to exactly where they rest for the thrower.
function land_tick()
    for n, l in pairs(S.landing) do
        local sim; pcall(function() sim = l.b:IsSimulatePhysics() end)
        if not valid(l.b) then
            S.landing[n] = nil
        elseif sim == false or S.clock - l.t > 6 then
            S.landing[n] = nil
            if cfg.landing == "snap" then
                local now = book_pose(l.b)
                if not now or math.abs(now.X - l.loc.X) + math.abs(now.Y - l.loc.Y) + math.abs(now.Z - l.loc.Z) > 1 then
                    freeze_and_move(l.b, l.loc, l.r)
                end
                settle_here(l.b)
            elseif sim ~= false then
                settle_here(l.b)
            end
        end
    end
end

--- Move the books others are dropping along their interpolated path (every tick).
function move_flying()
    for n, f in pairs(S.flying) do
        if not valid(f.b) or S.clock - f.t > 10 then
            S.flying[n] = nil -- the thrower left or the final pose never came: let it fall here
            if valid(f.b) then unfreeze(f.b) end
        else
            local v = track_sample(f.tr)
            keep_shown(f.b)
            if v then
                pcall(function()
                    set_book_pose(f.b, { X = v.X, Y = v.Y, Z = v.Z }, { Pitch = v.P, Yaw = v.Yw, Roll = v.R })
                end)
            end
        end
    end
end

--- Keep each book another player is carrying in front of their avatar, at hand height (every tick).
function move_carried()
    for n, c in pairs(S.carried) do
        local p = S.peers[c.from]
        if not valid(c.b) then
            S.carried[n] = nil
            if S.carry_last[c.from] == n then S.carry_last[c.from] = nil end
        elseif c.tr and #c.tr.list > 0 then
            -- Streamed from the holder's game: exactly where it is in their hands.
            local v = track_sample(c.tr)
            -- The holder's game only streams books it shows, and only while they move. One that
            -- stopped while its holder walked off went into their bag: hide it, as their game does,
            -- instead of leaving it in mid-air (it shows again if it is streamed again).
            local cx, cy = p and p.cur and (p.cur.tx or p.cur.x), p and p.cur and (p.cur.ty or p.cur.y)
            if v and cx and S.clock - (c.rx or S.clock) > 1
                and math.abs(cx - v.X) + math.abs(cy - v.Y) > 200 then
                set_book_hidden(c.b, true)
                c.tr, c.bagged = nil, true
            else
                keep_shown(c.b)
                if v then set_book_pose(c.b, { X = v.X, Y = v.Y, Z = v.Z }, { Pitch = v.P, Yaw = v.Yw, Roll = v.R }) end
            end
        elseif S.carry_last[c.from] == n and not c.bagged and p and p.cur and p.pose and p.pose.map == S.map then
            local face = math.rad((p.cur.yaw or 0) + 90) -- the mesh faces 90 degrees off the actor
            local x, y = (p.cur.tx or p.cur.x), (p.cur.ty or p.cur.y)
            local z = (p.cur.tz or p.cur.z) - 105 + 15     -- tag is 105 above the actor centre
            keep_shown(c.b)
            set_book_pose(c.b, { X = x + math.cos(face) * 45, Y = y + math.sin(face) * 45, Z = z },
                { Pitch = 0, Yaw = (p.cur.yaw or 0) + 180, Roll = 0 })
        end
    end
end

--- Show again the books a player was carrying when they left or the connection dropped.
function release_held(pawn, who)
    for n, c in pairs(S.carried) do
        if who == nil or c.from == who then
            S.carried[n] = nil
            if valid(c.b) then unfreeze(c.b) end -- it drops where they stood
        end
    end
    for id in pairs(S.carry_last) do if who == nil or id == who then S.carry_last[id] = nil end end
    for k, holder in pairs(S.remote_held) do
        if who == nil or holder == who then
            S.remote_held[k] = nil
            if pawn then
                for _, b in ipairs(find_books(k, false)) do
                    if not in_my_bag(pawn, b) then set_book_hidden(b, false); unfreeze(b) end
                end
            end
        end
    end
end

--- Send a book's state, skipping exact repeats (the shelve hook and the settle check both report).
function send_book(m)
    -- Until the host's save is loaded here, my books are not the shared ones: keep them to myself.
    if S.save.phase == "ask" or S.save.phase == "receiving" or S.save.phase == "loading" then return end
    S.sent_state = S.sent_state or {}
    local sig = table.concat({ m.st, tostring(m.case), tostring(m.idx),
        (m.st == "placed" or m.st == "fly" or m.st == "carry") and table.concat({ tostring(m.x), tostring(m.y), tostring(m.z),
            tostring(m.p), tostring(m.yw), tostring(m.r) }, ",") or "" }, "|")
    if S.sent_state[m.key] == sig then return end
    S.sent_state[m.key] = sig
    send(m)
    if trace_f then
        trace(("-> %s %s %s"):format(m.st, short(m.obj), m.x and ("%.0f,%.0f,%.0f"):format(m.x, m.y, m.z) or ""))
        for _, c in ipairs(find_books(m.key, false)) do if m.obj and (full_name(c) or ""):sub(-#m.obj) == m.obj then trace_watch(c) end end
    end
end

function shelved_msg(b, case_name, idx)
    local k = book_key(b)
    if not k then return nil end
    local m = { t = "book", key = k, st = "shelved", obj = (full_name(b) or ""):match("([^%.:]+)$"),
                case = case_name, idx = idx }
    pcall(function()
        local loc, r = book_pose(b)
        if loc and r then
            m.x, m.y, m.z, m.p, m.yw, m.r = r1(loc.X), r1(loc.Y), r1(loc.Z), r1(r.Pitch), r1(r.Yaw), r1(r.Roll)
        end
    end)
    return m
end

--- Where my hands are: the start of a spell's flight that the others can't be shown.
function hand_pose()
    local pawn = S.pawn
    if not valid(pawn) then return nil end
    local loc, r
    pcall(function()
        local c = pawn:GetGrabItemPositionComp()
        if valid(c) then loc = v3(c:K2_GetComponentLocation()); r = rot(c:K2_GetComponentRotation()) end
    end)
    if not loc then pcall(function() loc = v3(pawn:K2_GetActorLocation()) end) end
    if loc and not near_origin(loc) then return loc, r or { Pitch = 0, Yaw = 0, Roll = 0 } end
    return nil
end

--- Whether one of the book's own animations (a spell's flight, the slide into a slot) is playing.
SKILL_TIMELINES = { "ToBookCase", "BezierCurveMove", "GoToPath", "ToCenterPoint", "RotateFromCenter" }
function skill_moving(b)
    for _, tl in ipairs(SKILL_TIMELINES) do
        local playing = false
        pcall(function()
            local c = b[tl]
            if valid(c) and c:IsPlaying() == true then playing = true end
        end)
        if playing then return true end
    end
    return false
end

--- A book of mine that a spell (Auto-Shelving) sends to a shelf: it flies there on its own, so it
--- is followed like a dropped book (its flight streamed as "fly", "shelved" once it rests in its
--- slot) instead of being reported shelved the moment the game inserts it.
function mark_skill(b)
    local n, k = full_name(b), book_key(b)
    if not (n and k) then return end
    S.skill[n] = S.clock
    S.shelve_queue[n] = nil
    -- Already reported shelved (the spell's calls came in another order): let the final
    -- "shelved" through again once it lands.
    if S.sent_state then S.sent_state[k] = nil end
    local st = S.settling[n]
    if not (st and st.skill) then
        local hl, hr = hand_pose()
        S.settling[n] = { key = k, t0 = S.clock, b = b, skill = true, hand = hl, handr = hr }
    end
end

function auto_shelving(case)
    local on = false
    pcall(function() if S.pawn and S.pawn.IsAutoShelving == true then on = true end end)
    pcall(function() if case.AutoShelving == true then on = true end end)
    return on
end

--- Hook target: the local player (or their skill) shelving a book. Sent a moment later, from the
--- tick (flush_shelves): the spell may call MoveToCaseWithSkill on the book just after.
function on_insert_book(case, idx, b)
    note_slot(case, idx, b) -- every shelving, ours and the game's, before anything else
    if S.applying or not S.my_id or not S.joined or not cfg.sync_books then return end
    if not (valid(case) and valid(b)) then return end
    local n = full_name(b)
    if not n then return end
    if (S.skill[n] and S.clock - S.skill[n] < 10) or auto_shelving(case) then
        mark_skill(b)
        trace("spell shelving " .. short(n) .. ": following its flight")
        return
    end
    local m = shelved_msg(b, full_name(case), idx)
    -- Shelved while hidden: it came out of the bag, not from my hand (a spell the hooks above
    -- didn't recognise). The others slide it in from my hands.
    local hidden; pcall(function() hidden = b.bHidden end)
    if m and hidden == true then
        local h, hr = hand_pose()
        if h then m.x, m.y, m.z, m.p, m.yw, m.r = r1(h.X), r1(h.Y), r1(h.Z), r1(hr.Pitch), r1(hr.Yaw), r1(hr.Roll) end
    end
    if m then
        S.settling[n] = nil
        S.just_shelved[n] = S.clock
        S.shelve_queue[n] = { m = m, t = S.clock }
    end
end

function flush_shelves()
    for n, q in pairs(S.shelve_queue) do
        if S.clock - q.t >= 0.04 then
            S.shelve_queue[n] = nil
            send_book(q.m)
        end
    end
end

function track_my_books(pawn)
    if not cfg.sync_books then return end
    local now_bag = {}
    for _, b in ipairs(bag_items(pawn)) do
        local n, k = full_name(b), book_key(b)
        if n and k then
            now_bag[n] = k
            if not S.bag[n] then
                S.settling[n] = nil
                send_book({ t = "book", key = k, st = "held", obj = n:match("([^%.:]+)$") })
            end
        end
    end
    for n, k in pairs(S.bag) do
        -- Shelved straight from the bag: the shelve hook already reported it, nothing falls.
        local js = S.just_shelved[n]
        local sk = S.settling[n] and S.settling[n].skill
        if not now_bag[n] and not (js and S.clock - js < 1) and not sk then S.settling[n] = { key = k, t0 = S.clock } end
    end
    S.bag = now_bag
end

--- Follow the books I just dropped or threw (runs at pose rate): while one moves, stream its pose
--- ("fly") so the others see it fall; once it rests (or after 6 s), send where it ended up.
--- Stream where the book in my hands is (runs at pose rate), so others show it exactly there and
--- a throw leaves from the same spot. Books in the bag but not in hand are hidden: skipped.
function follow_carry(pawn)
    if not cfg.show_carried then return end
    S.carry_sent = S.carry_sent or {}
    local seen = {}
    for _, b in ipairs(bag_items(pawn)) do
        local n, k = full_name(b), book_key(b)
        local hidden; pcall(function() hidden = b.bHidden end)
        local js = S.just_shelved[n]
        local sk = n and S.skill[n] and S.clock - S.skill[n] < 10
        if n and k and hidden ~= true and not (js and S.clock - js < 2) and not sk then
            seen[n] = true
            local loc, r = book_pose(b)
            local sent = S.carry_sent[n]
            if loc and r and (not sent
                or math.abs(loc.X - sent.X) + math.abs(loc.Y - sent.Y) + math.abs(loc.Z - sent.Z) > 0.5
                or math.abs(r.Pitch - sent.P) + math.abs(r.Yaw - sent.Yw) + math.abs(r.Roll - sent.R) > 1) then
                S.carry_sent[n] = { X = loc.X, Y = loc.Y, Z = loc.Z, P = r.Pitch, Yw = r.Yaw, R = r.Roll }
                send_book({ t = "book", key = k, st = "carry", obj = n:match("([^%.:]+)$"),
                            ts = math.floor(S.clock * 1000 + 0.5) / 1000,
                            x = r1(loc.X), y = r1(loc.Y), z = r1(loc.Z), p = r1(r.Pitch), yw = r1(r.Yaw), r = r1(r.Roll) })
            end
        end
    end
    for n in pairs(S.carry_sent) do if not seen[n] then S.carry_sent[n] = nil end end
end

--- A book's launch under the game's physics: linear velocity and angular velocity (degrees/s) of
--- its mesh, or nil when physics doesn't move it.
function throw_velocity(b)
    local mesh = book_mesh(b)
    if not mesh or book_simulating(b) ~= true then return nil end
    local v, av
    pcall(function() v = v3(mesh:GetPhysicsLinearVelocity(FName("None"))) end)
    pcall(function() av = v3(mesh:GetPhysicsAngularVelocityInDegrees(FName("None"))) end)
    if not v then return nil end
    return v, av or { X = 0, Y = 0, Z = 0 }
end

function follow_drops()
    for n, st in pairs(S.settling) do
        local b = st.b
        if not valid(b) then
            b = nil
            for _, c in ipairs(find_books(st.key, false)) do if full_name(c) == n then b = c end end
            st.b = b
        end
        local loc, r
        if b then loc, r = book_pose(b) end
        if not b then
            S.settling[n] = nil
        elseif not (loc and r) then
            -- No usable pose this time (e.g. at the origin while the game moves it): try again.
            if S.clock - st.t0 > (st.skill and 10 or 6) then S.settling[n] = nil end
        else
            local obj = n:match("([^%.:]+)$")
            local age = S.clock - st.t0
            local hidden; pcall(function() hidden = b.bHidden end)
            -- A book my game throws or drops under physics: tell the others once where it leaves
            -- from and how fast, and their games' own physics fly it (0.3.59). Its path is streamed
            -- only when it moves some other way (no physics within 0.3 s).
            if cfg.live_drops and hidden ~= true and not st.skill and not st.sent and st.throw == nil then
                local v, av = throw_velocity(b)
                if v then
                    st.throw = true
                    send_book({ t = "book", key = st.key, st = "throw", obj = obj, ts = math.floor(S.clock * 1000 + 0.5) / 1000,
                                x = r1(loc.X), y = r1(loc.Y), z = r1(loc.Z), p = r1(r.Pitch), yw = r1(r.Yaw), r = r1(r.Roll),
                                vx = r1(v.X), vy = r1(v.Y), vz = r1(v.Z), ax = r1(av.X), ay = r1(av.Y), az = r1(av.Z) })
                elseif age > 0.3 then
                    st.throw = false
                end
            end
            local sent = st.sent
            if cfg.live_drops and hidden ~= true and not st.spell_sent and st.throw == false and (not sent
                or math.abs(loc.X - sent.X) + math.abs(loc.Y - sent.Y) + math.abs(loc.Z - sent.Z) > 0.5
                or math.abs(r.Pitch - sent.P) + math.abs(r.Yaw - sent.Yw) + math.abs(r.Roll - sent.R) > 1) then
                st.sent = { X = loc.X, Y = loc.Y, Z = loc.Z, P = r.Pitch, Yw = r.Yaw, R = r.Roll }
                send_book({ t = "book", key = st.key, st = "fly", obj = obj, ts = math.floor(S.clock * 1000 + 0.5) / 1000,
                            x = r1(loc.X), y = r1(loc.Y), z = r1(loc.Z),
                            p = r1(r.Pitch), yw = r1(r.Yaw), r = r1(r.Roll) })
            end
            -- At rest: under 0.5 units of movement over 0.2 s, checked from 0.8 s after the drop.
            if S.clock - (st.chk or -1e9) >= 0.2 then
                local still = st.last and math.abs(loc.X - st.last.X) + math.abs(loc.Y - st.last.Y)
                    + math.abs(loc.Z - st.last.Z) < 0.5
                st.last, st.chk = loc, S.clock
                st.still_n = still and (st.still_n or 0) + 1 or 0
                local _, cname, idx = find_case_slot(b)
                -- A spell's flight can pause on the way (books gather before they fly): it is
                -- over once the book rests in a slot (or after 4 s still, 10 s in all).
                local done
                if st.skill then
                    done = (st.still_n >= 2 and not skill_moving(b) and (cname or age > 4)) or age > 10
                else done = (still and age > 0.8) or age > 6 end
                if done then
                    if cname then
                        local m = shelved_msg(b, cname, idx)
                        -- Never shown flying (hidden all the way): the others slide it in from
                        -- my hands, where they last saw it.
                        if m and st.skill and not st.sent and st.hand then
                            local h, hr = st.hand, st.handr or {}
                            m.x, m.y, m.z = r1(h.X), r1(h.Y), r1(h.Z)
                            m.p, m.yw, m.r = r1(hr.Pitch or 0), r1(hr.Yaw or 0), r1(hr.Roll or 0)
                        end
                        if m then S.just_shelved[n] = S.clock; send_book(m) end
                    else
                        send_book({ t = "book", key = st.key, st = "placed", obj = obj,
                                    x = r1(loc.X), y = r1(loc.Y), z = r1(loc.Z),
                                    p = r1(r.Pitch), yw = r1(r.Yaw), r = r1(r.Roll) })
                    end
                    S.settling[n] = nil
                    S.skill[n] = nil
                end
            end
        end
    end
end
