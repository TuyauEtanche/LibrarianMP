-- LibrarianMP: Developer tools (dev_mode): the book trace (Ctrl+F9/F10) and discovery dumps (Ctrl+F4, F7).
-- Loaded by main.lua into the mod's shared environment: top-level names here are seen by every
-- module (see main.lua).

-- ------------------------------------------------------------------ book trace (Ctrl+F9, mark Ctrl+F10)
-- Writes LibrarianMP-trace.log next to the game exe: every book message in and out, and 10 times
-- a second the state of each book involved (actor and mesh position, hidden, on ground, physics,
-- what the mesh is attached to), for 15 s after its last event.
TRACE_FILE = "LibrarianMP-trace.log"
trace_f = nil
function short(n) return n and (n:match("([^%.:]+)$") or n) or "?" end
TRACE_MAX = 20 * 1024 * 1024
trace_bytes = 0
function trace(line)
    if not trace_f then return end
    pcall(function()
        local s = ("%8.2f "):format(S.clock) .. line .. "\n"
        trace_f:write(s); trace_f:flush()
        trace_bytes = trace_bytes + #s
    end)
    -- Tracing all game long (trace-on.txt) wrote 231 MB in one evening: start a new file past 20 MB.
    if trace_bytes > TRACE_MAX then
        pcall(function() trace_f:close() end)
        pcall(function() os.remove(TRACE_FILE .. ".old"); os.rename(TRACE_FILE, TRACE_FILE .. ".old") end)
        trace_f, trace_bytes = io.open(TRACE_FILE, "a"), 0
    end
end
function trace_watch(b)
    if not trace_f or not valid(b) then return end
    local n = full_name(b)
    if n then S.watch[n] = { b = b, till = S.clock + 15 } end
end
function fmt3(l) return l and ("%.0f,%.0f,%.0f"):format(l.X, l.Y, l.Z) or "-" end
function book_state(b)
    local aloc, mloc, hid, ground, sim, simbp, attach, coll
    pcall(function() aloc = v3(b:K2_GetActorLocation()) end)
    local mesh = book_mesh(b)
    if mesh then
        pcall(function() mloc = v3(mesh:K2_GetComponentLocation()) end)
        pcall(function() sim = mesh:IsSimulatingPhysics(FName("None")) end)
        pcall(function() attach = short(full_name(mesh:GetAttachParent())) end)
    end
    pcall(function() simbp = b:IsSimulatePhysics() end)
    pcall(function() hid = b.bHidden end)
    pcall(function() ground = b.IsOnGround end)
    pcall(function() coll = b:GetActorEnableCollision() end)
    local tick, tl
    pcall(function() tick = b:IsActorTickEnabled() end)
    pcall(function() tl = b.ToBookCase:IsPlaying() end)
    local case, owner
    pcall(function() case = valid(b.AttachedActor) and short(full_name(b.AttachedActor)) or "none" end)
    pcall(function() owner = valid(b.OwningCharacter) and "yes" or "no" end)
    return ("actor=%s mesh=%s hidden=%s ground=%s sim=%s simBP=%s coll=%s attach=%s tick=%s shelving=%s case=%s owner=%s"):format(fmt3(aloc), fmt3(mloc),
        tostring(hid), tostring(ground), tostring(sim), tostring(simbp), tostring(coll), tostring(attach), tostring(tick), tostring(tl),
        tostring(case), tostring(owner))
end
function trace_start(pawn)
    -- Keep the log from growing without end when tracing is always on: start a fresh one past 5 MB.
    pcall(function()
        local f = io.open(TRACE_FILE, "r")
        if f then
            local size = f:seek("end"); f:close()
            if size and size > 5 * 1024 * 1024 then os.remove(TRACE_FILE .. ".old"); os.rename(TRACE_FILE, TRACE_FILE .. ".old") end
        end
    end)
    trace_f = io.open(TRACE_FILE, "a")
    if not trace_f then log("could not open " .. TRACE_FILE); return end
    trace_bytes = trace_f:seek("end") or 0
    S.watch = {}
    trace(("=== trace start, LibrarianMP %s, map %s, me #%s"):format(VERSION, S.map, tostring(S.my_id)))
    local b = FindFirstOf("BP_GrabbingBook_C")
    if valid(b) then
        local root; pcall(function() root = short(full_name(b:K2_GetRootComponent())) end)
        trace(("sample book %s root=%s mesh=%s"):format(short(full_name(b)), tostring(root), tostring(book_mesh(b) and short(full_name(book_mesh(b))))))
    end
    log("trace on: " .. TRACE_FILE)
end
-- The game's own book and floor-copy calls, logged while the trace is on: what it does when you
-- pick a book up, drop it and it comes to rest is what other players' books should mirror.
BOOK_BP = "/Game/Librarian/Prop/GrabbingItem/BP_GrabbingBook.BP_GrabbingBook_C"
BOOK_FNS = { "SetActorVisible", "SetSimulate", "GrabFromPlayer", "HoldCancel", "DetachActor", "Cancel",
                   "AddImpulse", "MoveToSpaceArea", "SpawnBehindPlayer", "TeleportEffect", "SetBookInfo", "RefreshInfo",
                   "MoveToBookCase", "ToBookCase__FinishedFunc", "Correct", "CorrectEffect__FinishedFunc",
                   "ToggleSameTypeEffect", "ToggleMeshEffectBP", "MoveToCaseWithSkill", "GrabFromSkill",
                   "BezierCurveMove__FinishedFunc", "GoToPath__FinishedFunc", "ToCenterPoint__FinishedFunc",
                   "RotateFromCenter__FinishedFunc" }
-- Shelving: how the game animates a book into its slot is what a shelving from another player
-- must reproduce.
CASE_FNS = { "InsertBook", "BookDetached", "SetPlacingBookInfo", "BookDonePlace_Event", "BackToCorrectPlace",
                   "ToggleCorrectBookCaseEffect", "Shelve", "ReturnBookToCase", "Looking", "EndLooking" }
-- Spells (Auto-Shelving): which of these the game calls, and in what order with the book calls.
CHAR_FNS = { "AutoShelve", "TryExecuteSkillBySlot", "MajorSkillUsed", "FinalSkillUsed" }
HISM_FNS = { "UpdateInstance", "UpdateWPO", "SetCustomData" }
trace_hooked, trace_hook_asked = false, false
info_fields = nil -- field names of the Info struct the floor-copy manager takes

function arg_str(a)
    local v = a
    pcall(function() if type(a) == "userdata" and a.get then v = a:get() end end)
    if type(v) ~= "userdata" then return tostring(v) end
    local l = v3(v); if l then return fmt3(l) end
    local tr; pcall(function() tr = v3(v.Translation) end); if tr then return "T=" .. fmt3(tr) end
    if info_fields then
        local parts = {}
        for _, f in ipairs(info_fields) do
            local fv; pcall(function() fv = v[f] end)
            if type(fv) ~= "userdata" then parts[#parts + 1] = f .. "=" .. tostring(fv) end
        end
        if #parts > 0 then return "{" .. table.concat(parts, " ") .. "}" end
    end
    local n = full_name(v); if n then return short(n) end
    return "?"
end

function hism_class_path()
    local m = FindFirstOf("BP_HISM_Manager_C")
    if not valid(m) then return nil end -- calling into a null object crashes the game, pcall or not
    local n; pcall(function() n = m:GetClass():GetFullName() end)
    return n and n:match("^%S+%s+(.+)$")
end

function register_trace_hooks()
    if trace_hooked then return end
    trace_hooked = true
    local hp = hism_class_path()
    -- Field names of the Info struct (from UpdateInstance's parameter), for printing.
    pcall(function()
        local fn = hp and StaticFindObject(hp .. ":UpdateInstance")
        if not valid(fn) then return end
        fn:ForEachProperty(function(prop)
            if prop:GetFName():ToString() == "Info" then
                info_fields = {}
                prop:GetStruct():ForEachProperty(function(f) info_fields[#info_fields + 1] = f:GetFName():ToString() end)
            end
        end)
    end)
    trace(("floor-copy manager %s, Info fields: %s"):format(tostring(hp), info_fields and table.concat(info_fields, ",") or "?"))
    local function hook(path, label, is_book)
        local ok, err = pcall(function()
            RegisterHook(path, perf_wrap("trace " .. label, function(self, ...)
                if not trace_f then return end
                local args = {}
                for i, a in ipairs({ ... }) do args[i] = arg_str(a) end
                local o; pcall(function() o = self:get() end)
                local extra = ""
                if is_book == "case" and valid(o) then
                    pcall(function() extra = (" | AutoShelving=%s AutoShelveNum=%s"):format(tostring(o.AutoShelving), tostring(o.AutoShelveNum)) end)
                elseif is_book == "char" and valid(o) then
                    pcall(function() extra = " | IsAutoShelving=" .. tostring(o.IsAutoShelving) end)
                elseif is_book and valid(o) then
                    extra = " | " .. book_state(o)
                end
                trace(("game %s(%s) %s%s"):format(label, table.concat(args, ", "), short(full_name(o)), extra))
            end))
        end)
        if not ok then trace("could not hook " .. label .. ": " .. tostring(err)) end
    end
    for _, f in ipairs(BOOK_FNS) do hook(BOOK_BP .. ":" .. f, f, true) end
    for _, f in ipairs(CASE_FNS) do hook(CASE_BP .. ":" .. f, "case." .. f, "case") end
    for _, f in ipairs(CHAR_FNS) do hook("/Script/Librarian.LibrarianCharacter:" .. f, "char." .. f, "char") end
    if hp then for _, f in ipairs(HISM_FNS) do hook(hp .. ":" .. f, "HISM." .. f, false) end end
    trace("game calls hooked")
end

function trace_stop()
    if trace_f then trace("=== trace stop"); pcall(function() trace_f:close() end) end
    trace_f = nil; S.watch = {}
    log("trace off")
end
function trace_tick(pawn)
    if S.want_trace then S.want_trace = false; if trace_f then trace_stop() else trace_start(pawn) end end
    if not trace_f then return end
    -- Hook the game's functions only once the level has settled: done right as it loads (trace
    -- on from the start, 0.3.19) both games crashed at that moment.
    if not trace_hook_asked and S.clock - (S.world_t or S.clock) > 3 then
        trace_hook_asked = true; ExecuteInGameThread(register_trace_hooks)
    end
    if S.want_mark then S.want_mark = false; trace("=== MARK (Ctrl+F10)") end
    -- Tracing started by itself (trace-on.txt): say so once per level, so it isn't left on unnoticed
    -- (one was left on for days and wrote 231 MB in an evening; the trace costs frame time).
    if S.trace_auto and S.trace_warned ~= S.world_key and S.world_t and S.clock - S.world_t > 8 then
        S.trace_warned = S.world_key
        notice(("book trace is on (%s): it slows the game. %s"):format(S.trace_auto,
            S.trace_auto == "trace-on.txt" and "Delete Mods/LibrarianMP/trace-on.txt to stop it." or "Set \"trace\": false to stop it."), 8.0)
    end
    S.trace_acc = (S.trace_acc or 0) + 1
    if S.clock - (S.trace_t or -1) < 0.1 then return end
    S.trace_t = S.clock
    local me; pcall(function() me = v3(pawn:K2_GetActorLocation()) end)
    for n, w in pairs(S.watch) do
        if S.clock > w.till or not valid(w.b) then S.watch[n] = nil
        else trace(("  %s %s me=%s"):format(short(n), book_state(w.b), fmt3(me))) end
    end
end

-- ------------------------------------------------------------------ discovery dump (Ctrl+F7)
function dump_class(out, cls, label)
    if not valid(cls) then out[#out + 1] = "## " .. label .. ": not found"; return end
    out[#out + 1] = "## " .. label .. "  (" .. tostring(full_name(cls)) .. ")"
    local c, depth = cls, 0
    while valid(c) and depth < 6 do
        local cname = "?"; pcall(function() cname = c:GetFName():ToString() end)
        if cname == "Actor" or cname == "Object" or cname == "ActorComponent" or cname == "Pawn" then break end
        out[#out + 1] = "  [" .. cname .. "]"
        pcall(function()
            c:ForEachProperty(function(prop)
                local pn, pc = "?", "?"
                pcall(function() pn = prop:GetFName():ToString() end)
                pcall(function() pc = prop:GetClass():GetFName():ToString() end)
                if pc == "StructProperty" then
                    pcall(function() pc = pc .. "<" .. prop:GetStruct():GetFName():ToString() .. ">" end)
                end
                out[#out + 1] = "    prop " .. pn .. " : " .. pc
            end)
        end)
        pcall(function()
            c:ForEachFunction(function(fn)
                local fname = "?"; pcall(function() fname = fn:GetFName():ToString() end)
                local params = {}
                pcall(function()
                    fn:ForEachProperty(function(prop)
                        local pn, pc = "?", "?"
                        pcall(function() pn = prop:GetFName():ToString() end)
                        pcall(function() pc = prop:GetClass():GetFName():ToString() end)
                        if pc == "StructProperty" then
                            pcall(function() pc = pc .. "<" .. prop:GetStruct():GetFName():ToString() .. ">" end)
                        end
                        params[#params + 1] = pn .. ":" .. pc
                    end)
                end)
                out[#out + 1] = "    func " .. fname .. "(" .. table.concat(params, ", ") .. ")"
            end)
        end)
        local sup; pcall(function() sup = c:GetSuperStruct() end)
        c = sup; depth = depth + 1
    end
end

function discovery_dump(pawn)
    local out = { "LibrarianMP " .. VERSION .. " discovery dump " .. os.date() }
    local function inst_class(name)
        local o = FindFirstOf(name); local c
        if valid(o) then pcall(function() c = o:GetClass() end) end
        return c
    end
    local targets = {
        { "/Script/Librarian.BookCaseBase", "BookCaseBase" },
        { "/Script/Librarian.GameManager", "GameManager" },
        { "/Script/Librarian.ItemBagComponent", "ItemBagComponent" },
        { "/Script/Librarian.LibrarianCharacter", "LibrarianCharacter" },
        { "/Script/Librarian.LibrarianGameMode", "LibrarianGameMode" },
        { "/Script/Librarian.LibrarianPlayerInfo", "LibrarianPlayerInfo" },
    }
    for _, t in ipairs(targets) do dump_class(out, StaticFindObject(t[1]), t[2]) end
    for _, n in ipairs({ "BP_GrabbingBook_C", "BP_BookCase_C", "BP_HISM_Manager_C" }) do
        dump_class(out, inst_class(n), n)
    end
    -- One live bookcase and one book, with values.
    pcall(function()
        local c = FindFirstOf("BP_BookCase_C")
        if valid(c) then
            local pbi, rs = c.PlacingBookInfo, c.RowStatus
            out[#out + 1] = ("## sample case %s: PlacingBookInfo=%d RowStatus=%d")
                :format(tostring(full_name(c)), #pbi, #rs)
        end
    end)
    pcall(function()
        local b = FindFirstOf("BP_GrabbingBook_C")
        if valid(b) then
            out[#out + 1] = ("## sample book %s key=%s"):format(tostring(full_name(b)), tostring(book_key(b)))
        end
    end)
    local f = io.open(ROOT .. "/discovery.txt", "w")
    if f then f:write(table.concat(out, "\n")); f:close() end
    log(("discovery dump written to %s/discovery.txt (%d lines)"):format(ROOT, #out))
end

-- Save system dump (for the save sync work): the game instance's save/load functions and the save
-- classes, written once per game session to save-discovery.txt shortly after a level loads.
function save_dump(pawn)
    local out = { "LibrarianMP " .. VERSION .. " save discovery " .. os.date() }
    local gi
    pcall(function() gi = pawn:GetWorld():GetGameInstance() end)
    if not valid(gi) then pcall(function() gi = FindFirstOf("LibrarianGameInstanceBase") end) end
    out[#out + 1] = "game instance: " .. tostring(full_name(gi))
    local gic; if valid(gi) then pcall(function() gic = gi:GetClass() end) end
    dump_class(out, gic, "GameInstance")
    for _, n in ipairs({ "LibrarianGameInstanceBase", "LibrarianSaveGame", "LibrarianSlotSaveGame",
        "SystemSaveGame", "LibrarianSaveData", "LibrarianSaveMetadata", "BookSaveInfo", "GameProgressData",
        "SaveSlotInfo", "LibrarianSlotInfo", "SlotInfo", "AutoSaveSlotInfo" }) do
        dump_class(out, StaticFindObject("/Script/Librarian." .. n), n)
    end
    -- A few live values.
    for _, pn in ipairs({ "MaxSaveSlots", "MaxAutoSaveSlots", "SaveGameName", "SelectedLevel" }) do
        pcall(function() out[#out + 1] = ("value %s = %s"):format(pn, tostring(gi[pn])) end)
    end
    pcall(function()
        local nl = gi.NextLoadSlotInfo
        out[#out + 1] = "value NextLoadSlotInfo = " .. tostring(nl)
        for _, f in ipairs({ "SlotIndex", "MapIndex", "IsAutoSave", "isAutoSave", "SlotNum", "AutoSave", "LevelIdx" }) do
            pcall(function() out[#out + 1] = ("  .%s = %s"):format(f, tostring(nl[f])) end)
        end
    end)
    local f = io.open("LibrarianMP-save-discovery.txt", "w")
    if f then f:write(table.concat(out, "\n")); f:close() end
    log(("save discovery written to LibrarianMP-save-discovery.txt (%d lines)"):format(#out))
end

-- Menu discovery (Ctrl+F4, press it on the title screen or with the pause menu open): lists the live
-- widgets and the tree of the menu-like ones, to find where a "Join player" button can go.
-- Read-only; it runs on the game thread (ExecuteInGameThread), since the character's tick does not
-- run on the title screen.
function widget_tree(out, w, depth, seen)
    if depth > 8 or not valid(w) or seen[w] then return end
    seen[w] = true
    local cname, label = "?", ""
    pcall(function() cname = w:GetClass():GetFName():ToString() end)
    pcall(function() label = (" text=%q"):format(w:GetText():ToString()) end)
    local vis = ""
    pcall(function() vis = " vis=" .. tostring(w:GetVisibility()) end)
    out[#out + 1] = ("%s%s [%s]%s%s"):format(("  "):rep(depth), tostring(full_name(w)):match("([^%.:]+)$") or "?", cname, label, vis)
    local n = 0
    pcall(function() n = w:GetChildrenCount() end)
    for i = 0, math.min(n, 40) - 1 do
        local c; pcall(function() c = w:GetChildAt(i) end)
        widget_tree(out, c, depth + 1, seen)
    end
    pcall(function()
        local inner = w.WidgetTree
        if valid(inner) and valid(inner.RootWidget) then widget_tree(out, inner.RootWidget, depth + 1, seen) end
    end)
    pcall(function()
        local content = w:GetContent()
        if valid(content) then widget_tree(out, content, depth + 1, seen) end
    end)
end

function menu_dump()
    local out = { "LibrarianMP " .. VERSION .. " menu discovery " .. os.date() }
    local all = FindAllOf("UserWidget") or {}
    out[#out + 1] = ("## %d live widgets"):format(#all)
    local menus = {}
    for _, w in pairs(all) do
        if valid(w) then
            local cname = "?"; pcall(function() cname = w:GetClass():GetFName():ToString() end)
            local shown = "?"; pcall(function() shown = tostring(w:IsInViewport()) end)
            out[#out + 1] = ("%s [%s] inViewport=%s"):format(tostring(full_name(w)), cname, shown)
            local lc = cname:lower()
            if lc:find("title", 1, true) or lc:find("menu", 1, true) or lc:find("main", 1, true) or lc:find("pause", 1, true) then
                menus[#menus + 1] = w
            end
        end
    end
    for _, w in ipairs(menus) do
        out[#out + 1] = "## tree of " .. tostring(full_name(w))
        widget_tree(out, w, 0, {})
        local c; pcall(function() c = w:GetClass() end)
        if valid(c) then dump_class(out, c, "class of " .. tostring(full_name(w))) end
    end
    local f = io.open("LibrarianMP-menu-discovery.txt", "w")
    if f then f:write(table.concat(out, "\n")); f:close() end
    log(("menu discovery written to LibrarianMP-menu-discovery.txt (%d lines)"):format(#out))
end
