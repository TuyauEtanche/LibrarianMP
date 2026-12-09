-- Fake UE4SS + game environment to run Scripts/main.lua outside the game.
-- usage: luatex --luaonly harness.lua <scripts_dir> <role: A|B> <seconds>
local scripts, role, secs = arg[1], arg[2], tonumber(arg[3])
package.path = scripts .. "/?.lua;" .. package.path

local function obj(name, fields)
    local o = fields or {}
    o.__name = name
    o.IsValid = function(self) return not self.__dead end
    o.GetFullName = function(self) return self.__name end
    return o
end

-- world: 6 books, one bookcase with 8 slots (book 6 only goes on the second bookcase, below)
-- The bookcase's slots sit on a top shelf, too high above the floor's navigation mesh: as in the
-- game (BP_GrabbingBook SetSimulate), a book put to rest there that isn't attached to a bookcase is
-- sent back to where it spawned ("The book went past the boundaries of the map").
local SLOT_Z, NAV_Z = 700, 400
local map_resets = 0
local same_type_off = {} -- book name -> ToggleSameTypeEffect(false) calls
local books = {}
local hooks = {} -- RegisterHook targets, by function path
for i = 1, 6 do
    books[i] = obj("BP_GrabbingBook_C /Game/Maps/L_Library.L_Library:PersistentLevel.BP_GrabbingBook_C_" .. i, {
        ItemInfo = { AssetIdx = 10, Chapter = i - 1 },
        loc = { X = i * 100, Y = 0, Z = 0 }, hidden = false,
        -- Like the game: the actor (aloc) and its mesh SM_Book_1 (loc, what you see). While the mesh
        -- simulates physics it moves on its own and the actor stays behind.
        aloc = { X = i * 100, Y = 0, Z = 0 }, sim = false,
        spawn = { X = i * 100, Y = 0, Z = 0 },
        -- The bookcase it belongs to (set by the game's MoveToBookCase and SetPlacingBookInfo, cleared
        -- by its DetachActor when a player grabs it).
        AttachedActor = nil,
        K2_GetActorLocation = function(self) return self.aloc end,
        K2_GetActorRotation = function() return { Pitch = 0, Yaw = 90, Roll = 0 } end,
        K2_SetActorLocationAndRotation = function(self, l)
            self.modmoves = (self.modmoves or 0) + 1 -- only the mod calls this here
            if self.spellf then self.modmoves_spell = (self.modmoves_spell or 0) + 1 end -- during the game's spell flight
            if self.sim then self.modmoves_fall = (self.modmoves_fall or 0) + 1 end -- while physics moves it
            self.aloc = { X = l.X, Y = l.Y, Z = l.Z }
            if not self.sim then self.loc = { X = l.X, Y = l.Y, Z = l.Z } end
        end,
        SetActorHiddenInGame = function(self, h) self.hidden = h; self.bHidden = h end,
        ToggleSameTypeEffect = function(self, on)
            if not on then local n = self:GetFullName(); same_type_off[n] = (same_type_off[n] or 0) + 1 end
        end,
        -- The game's own switch: a still book is drawn as a floor copy (copy=true); the actor is
        -- shown only while it moves. SetSimulate(true) lets it fall and turn back into the copy.
        copy = true,
        -- As traced in the game: SetActorVisible swaps actor and floor copy; SetSimulate(false)
        -- puts the book to rest (physics off, then SetActorVisible(false)).
        SetActorVisible = function(self, v)
            if not v and not self.copy then self.copyloc = { X = self.loc.X, Y = self.loc.Y, Z = self.loc.Z } end
            self.copy = not v; self.hidden = not v; self.bHidden = not v
            -- UE4SS runs a blueprint function's hook after the call, as seen in the game's trace.
            local h = hooks["/Game/Librarian/Prop/GrabbingItem/BP_GrabbingBook.BP_GrabbingBook_C:SetActorVisible"]
            if h then h({ get = function() return self end }, { get = function() return v end }) end
        end,
        -- As decompiled: SetSimulate(false) on a book attached to a bookcase only stops physics. A loose
        -- book is put to rest where it is if the navigation mesh is near (actor hidden, floor copy
        -- shown), else it goes back to its spawn point with a notice.
        SetSimulate = function(self, on)
            self.sim = on; self.simf = 0
            if on then return end
            if self.AttachedActor and self.AttachedActor:IsValid() then return end
            if self.loc.Z > NAV_Z then
                map_resets = map_resets + 1
                self.loc = { X = self.spawn.X, Y = self.spawn.Y, Z = self.spawn.Z }; self.aloc = self.loc
                return
            end
            if not self.copy then self:SetActorVisible(false) end
        end,
        IsSimulatePhysics = function(self) return self.sim end,
        coll = true, SetActorEnableCollision = function(self, c) self.coll = c end,
        K2_GetRootComponent = function() return { SetSimulatePhysics = function() end } end,
        -- As traced (0.3.27): InsertBook calls Correct(IsAbsCorrect) at once, which only sets the
        -- verdict; the glow (timeline CorrectEffect) starts when the shelving animation ends
        -- (ToBookCase__FinishedFunc). glows lists the colours played (true: yellow, false: orange).
        glows = {},
        Correct = function(self, abs)
            self.NeedPlayCorrectEffect = true; self["Is Abs Correct"] = abs
            local h = hooks["/Game/Librarian/Prop/GrabbingItem/BP_GrabbingBook.BP_GrabbingBook_C:Correct"]
            if h then h({ get = function() return self end }, { get = function() return abs end }) end
        end,
        ToBookCase__FinishedFunc = function(self)
            self.coll = true
            if self.NeedPlayCorrectEffect then self.CorrectEffect:PlayFromStart() else self:SetActorVisible(false) end
            local h = hooks["/Game/Librarian/Prop/GrabbingItem/BP_GrabbingBook.BP_GrabbingBook_C:ToBookCase__FinishedFunc"]
            if h then h({ get = function() return self end }) end
        end,
    })
    local b = books[i]
    b.CorrectEffect = {
        PlayFromStart = function() b.glows[#b.glows + 1] = tostring(b["Is Abs Correct"]); b.NeedPlayCorrectEffect = false; b.glowf = 0 end,
        IsPlaying = function() return b.glowf ~= nil and b.glowf < 30 end,
    }
    -- Physics is off until something turns it on: a thrown book must get it back where it lands.
    b.SM_Book_1 = obj("SM_Book_1", {
        K2_GetComponentLocation = function() return b.loc end,
        K2_GetComponentRotation = function() return { Pitch = 0, Yaw = 90, Roll = 0 } end,
        K2_SetWorldLocationAndRotation = function(_, l) b.loc = { X = l.X, Y = l.Y, Z = l.Z } end,
        SetSimulatePhysics = function(_, on) b.sim = on end,
        IsSimulatingPhysics = function() return b.sim end,
        -- Launch speed under physics (units/s, degrees/s), read by the thrower, set by the others.
        GetPhysicsLinearVelocity = function() return b.vel or { X = 0, Y = 0, Z = 0 } end,
        GetPhysicsAngularVelocityInDegrees = function() return b.avel or { X = 0, Y = 0, Z = 0 } end,
        SetPhysicsLinearVelocity = function(_, v) b.vel = { X = v.X, Y = v.Y, Z = v.Z }; b.vel_set = (b.vel_set or 0) + 1 end,
        SetPhysicsAngularVelocityInDegrees = function(_, v) b.avel = { X = v.X, Y = v.Y, Z = v.Z } end,
    })
end
local CASE_HOOK = "/Game/Librarian/Gimmick/G01/Blueprint/BP_BookCase.BP_BookCase_C:InsertBook"
local empty = obj("empty"); empty.__dead = true
local case = obj("BP_BookCase_C /Game/Maps/L_Library.L_Library:PersistentLevel.BP_BookCase_C_7",
    { PlacingBookInfo = { empty, empty, empty, empty, empty, empty, empty, empty }, RowStatus = { false }, inserts = 0 })
case.InsertBook = function(self, idx, b)
    if hooks[CASE_HOOK] then
        hooks[CASE_HOOK]({ get = function() return self end }, { get = function() return idx end }, { get = function() return b end })
    end
    -- As decompiled, in this order: MoveToBookCase, the slot, the counters, the verdict.
    -- MoveToBookCase does nothing for a book the local player doesn't own (OwningCharacter); for
    -- one it owns, it attaches it to the bookcase, clears the owner and slides it in over 0.5 s
    -- (timeline ToBookCase), whose end plays the glow or shows the floor copy.
    local owned = b.grabbed or (b.OwningCharacter ~= nil and b.OwningCharacter:IsValid())
    if owned then
        b.OwningCharacter = nil; b.AttachedActor = self; b.coll = false
        b.tobc = { from = { X = b.loc.X, Y = b.loc.Y, Z = b.loc.Z }, to = { X = 900, Y = 10, Z = SLOT_Z + idx }, f = 0 }
        if self == case then self.slides = (self.slides or 0) + 1 end
    end
    b.grabbed = false
    self.PlacingBookInfo[idx + 1] = b
    self.inserts = self.inserts + 1
    -- The game's verdict: here this case is book 2's, and slot 3 (idx 2) is its exact place.
    b.NeedPlayCorrectEffect = false
    b:Correct(idx == 2)
end
-- Slot positions (as SpawnPoints components) and the spell's way of sending a book to a slot,
-- as decompiled: ReturnBookToCase starts the book's spell flight (MoveToCaseWithSkill: attached,
-- shown, a Bezier flight with a trail) and gives the verdict; when the flight ends, the book's
-- BookDonePlace fills the slot and counts it, and the glow plays.
case.SpawnPoints = {}
for i = 1, 8 do
    case.SpawnPoints[i] = obj("SpawnPoint" .. i, { K2_GetComponentLocation = function() return { X = 900, Y = 10, Z = SLOT_Z + i - 1 } end })
end
case.ReturnBookToCase = function(self, idx, b, pop)
    self.returns = (self.returns or 0) + 1
    b.MovingIndex = idx; b.AttachedActor = self
    b:SetActorVisible(true)
    b.spellf = { from = { X = b.loc.X, Y = b.loc.Y, Z = b.loc.Z }, to = { X = 900, Y = 10, Z = SLOT_Z + idx }, f = 0, case = self }
    b:Correct(idx == 2)
end
case.BookDetached = function(self, b)
    self.preview = true -- as decompiled: BookDetached shows the green slot preview
    self.taken = (self.taken or 0) + 1 -- the game lowers its counters here (GameManager:BookTaken)
    for i, x in ipairs(self.PlacingBookInfo) do if x == b then self.PlacingBookInfo[i] = empty end end
end
-- Placement previews: the game's Looking shows a green preview; only EndLooking clears it.
case.EndLooking = function(self) self.ended = (self.ended or 0) + 1; self.preview = false end
case.LookingIdx = -1
case.ToggleCorrectBookCaseEffect = function() end
-- As decompiled: it ignores anything but a book (a nil does nothing), and attaches the book.
case.SetPlacingBookInfo = function(self, idx, b)
    if not b then return end
    self.PlacingBookInfo[idx + 1] = b; b.AttachedActor = self
end
-- A player grabbing a book (the game's Interact): physics off first, then DetachActor, which tells
-- the book's bookcase only if the book is attached to it, and clears the attachment.
local function grab_book(bk)
    bk:SetSimulate(false)
    local ac = bk.AttachedActor
    if ac and ac.BookDetached then ac:BookDetached(bk) end
    bk.AttachedActor = nil; bk.grabbed = true
end
-- A second bookcase nobody shelves into: clearing another player's placement highlights must leave
-- it alone (0.3.52 cleared every bookcase and all 3,072 books, a 0.3 s freeze each time).
local other_case = obj("BP_BookCase_C /Game/Maps/L_Library.L_Library:PersistentLevel.BP_BookCase_C_8",
    { PlacingBookInfo = { empty, empty, empty, empty }, RowStatus = { false }, inserts = 0 })
other_case.EndLooking = function(self) self.ended = (self.ended or 0) + 1 end
other_case.ToggleCorrectBookCaseEffect = function() end

-- Stack mode (LMP_TEST_STACK=1): A picks up every book at once and carries the stack, all in
-- view, for the rest of the run; B counts the game work its mod does each second.
STACK = os.getenv("LMP_TEST_STACK") == "1"
local work = { n = 0 } -- game calls on books and bookcases (B: the receiver's work)
-- Stack mode adds 60 more bookcases (30 empty slots each): a lookup that reads every slot of every
-- bookcase per picked-up book shows in B's game work (0.3.53: 0.21 s for a stack of 9 in the game).
local more_cases = {}
if STACK then
    for i = 1, 60 do
        local slots = {}
        for j = 1, 30 do slots[j] = empty end
        local c = obj("BP_BookCase_C /Game/Maps/L_Library.L_Library:PersistentLevel.BP_BookCase_C_" .. (100 + i),
            { RowStatus = { false }, inserts = 0, EndLooking = function() end, ToggleCorrectBookCaseEffect = function() end })
        setmetatable(c, { __index = function(_, k) if k == "PlacingBookInfo" then work.n = work.n + 1; return slots end end })
        more_cases[i] = c
    end
end
if STACK then
    local pbi = case.PlacingBookInfo
    case.PlacingBookInfo = nil
    setmetatable(case, { __index = function(_, k) if k == "PlacingBookInfo" then work.n = work.n + 1; return pbi end end })
    for _, b in ipairs(books) do
        for _, fn in ipairs({ "SetSimulate", "SetActorVisible", "SetActorHiddenInGame", "SetActorEnableCollision" }) do
            local f = b[fn]
            b[fn] = function(...) work.n = work.n + 1; return f(...) end
        end
    end
end

local spawned = {}
local gi -- the game instance, made below
local world = obj("World /Game/Maps/L_Library.L_Library", {
    SpawnActor = function(self, cls, loc)
        local a = obj(cls.__name .. "_spawn" .. (#spawned + 1), {
            SkeletalMeshComponent = { SetSkeletalMeshAsset = function() end, SetAnimInstanceClass = function() end },
            TextRender = { K2_SetText = function() end, SetHorizontalAlignment = function() end,
                           SetWorldSize = function() end, SetTextRenderColor = function() end },
            SetActorEnableCollision = function() end,
            SetActorScale3D = function(self, sc) self.scale = sc end,
            K2_SetActorLocationAndRotation = function(self, l, r) self.loc = l; self.rot = r end,
            K2_DestroyActor = function(self) self.__dead = true end,
        })
        -- Static mesh actors (stand-in bodies, billboards) take a mesh and a material instance.
        a.StaticMeshComponent = { SetMobility = function() end, SetCollisionEnabled = function() end,
            SetStaticMesh = function(_, m) a.mesh = m end, SetCastShadow = function() end,
            CreateDynamicMaterialInstance = function(_, idx, parent)
                local mid = obj("MID_" .. parent.__name, { params = {} })
                mid.SetTextureParameterValue = function(self, n, t) self.params[n] = t end
                mid.SetScalarParameterValue = function(self, n, v) self.params[n] = v end
                mid.SetVectorParameterValue = function(self, n, v) self.params[n] = v end
                a.mid = mid
                return mid
            end }
        spawned[#spawned + 1] = a
        return a
    end,
})
-- Save system: a game instance that saves into LAD/Librarian/Saved/SaveGames like the game does
-- (Map01/AutoSave01/GameData.sav, ...). Each game's save says whose it is.
local real_execute = os.execute
local real_getenv = os.getenv
os.getenv = function(k) if k == "LOCALAPPDATA" then return "LAD" end return real_getenv(k) end
local SAVES = "LAD/Librarian/Saved/SaveGames"
local function wfile(path, data)
    real_execute('mkdir -p "' .. path:match("^(.*)/[^/]*$") .. '"')
    local f = io.open(path, "wb"); f:write(data); f:close()
end
local function slot_rel(map, slot, auto) return ("Map%02d/%s%02d"):format(map, auto and "AutoSave" or "Save", slot) end
-- My own manual save, which a joiner must back up before taking the host's.
wfile(SAVES .. "/Map01/Save01/GameData.sav", "OWN-" .. role)
wfile(SAVES .. "/Map01/Save01/SlotData.sav", "OWNSLOT-" .. role)
local opened = {}
gi = obj("BP_LibrarianGameInstance_C", {
    SelectedLevel = 1, StartNewGame = true, NextLoadSlotInfo = { SlotNum = -1, AutoSave = false },
    ScanAutoSaveSlots = function() return { NewestSlot = 2, FirstEmptySlot = 3 } end,
    SaveGameData = function(self, slot, auto)
        -- Large enough to need many chunks, with a marker of whose it is.
        local big = ("GAME-" .. role .. "|"):rep(20000)
        wfile(SAVES .. "/" .. slot_rel(1, slot, auto) .. "/GameData.sav", big)
        wfile(SAVES .. "/" .. slot_rel(1, slot, auto) .. "/SlotData.sav", "SLOT-" .. role)
    end,
    GetSaveDataPath = function(self, map, slot, typ, auto) return slot_rel(map, slot, auto) .. "/GameData" end,
    GetPlayLevelName = function(self, map) return "L_Library" end,
    GetNewestSaveSlot = function() return { SlotNum = 1, AutoSave = false } end,
})
local bag = { Items = {} }
local pawn = obj("BP_LibrarianCharacter_C /Game/Maps/L_Library.L_Library:PersistentLevel.Char_1", {
    loc = { X = role == "A" and 0 or 500, Y = 0, Z = 90 },
    ItemBagComponent = bag,
    GetWorld = function() return world end,
    K2_GetActorLocation = function(self) return self.loc end,
    GetController = function() return { PlayerCameraManager = { GetCameraRotation = function() return { Pitch = 0, Yaw = 0, Roll = 0 } end } } end,
})
pawn.Mesh = {
    SkeletalMeshAsset = obj("SK_Librarian"), AnimClass = obj("ABP_Librarian"),
    K2_GetComponentLocation = function() return { X = pawn.loc.X, Y = pawn.loc.Y, Z = pawn.loc.Z - 90 } end,
    K2_GetComponentRotation = function() return { Pitch = 0, Yaw = -90, Roll = 0 } end,
}

-- UE4SS API
-- Like UE4SS, several hooks on one function all run.
function RegisterHook(path, fn)
    local prev = hooks[path]
    hooks[path] = prev and function(...) prev(...); return fn(...) end or fn
end
-- Pause menu with the parts the Join Player row is made from (see the 0.3.37 menu dump).
local function widget(name, f) return obj(name, f) end
local pause_children, pause_spacer = {}, nil
local pausew
do
    local qtext = widget("TextBlock_1")
    local quit = widget("Button_QuitGame", { GetChildAt = function() return qtext end })
    pausew = widget("WBP_PauseMenu_C /Engine/Transient.GI.WBP_PauseMenu_C_1", {
        IsInViewport = function() return true end, MenuList = {}, resumed = false,
        Button_QuitGame = quit, Spacer0 = widget("Spacer0"), WidgetTree = widget("WidgetTree"),
        Resume = function(self) self.resumed = true end,
    })
    pausew.VerticalBox_168 = widget("VerticalBox_168", {
        AddChildToVerticalBox = function(_, c) pause_children[#pause_children + 1] = c; return widget("Slot") end })
end
joinshelve_done, book6_done = false, false
local loopfn
function LoopAsync(ms, fn) loopfn = fn end
function StaticConstructObject(cls, outer, name, a, b, c, d, template)
    local o = widget(name)
    o.SetText = function(self, t) self.label = t end
    o.AddChild = function(self, ch) self.content = ch end
    o.IsPressed = function(self) return self.pressed == true end
    o.IsHovered = function() return true end
    return o
end
local keybinds = {}
function RegisterKeyBind(key, mods, fn) keybinds[key] = fn end
local loadmap_hooks = {}
function RegisterLoadMapPostHook(fn) loadmap_hooks[#loadmap_hooks + 1] = fn end
function ExecuteInGameThread(fn) fn() end
Key = { F2 = 12, F3 = 13, F4 = 14, F5 = 15, F6 = 0, F7 = 1, F8 = 2, F9 = 3, F10 = 4, F11 = 16, F12 = 17 }; ModifierKey = { CONTROL = 1 }
function FText(s) return s end
function FName(s) return s end
function StaticFindObject(path)
    local o = obj(path:match("([^%.]+)$"))
    if path:find("GameplayStatics") then
        -- The level loads again: the game's load-map hooks run (the character keeps its name).
        o.OpenLevel = function(_, ctx, name)
            opened[#opened + 1] = name
            -- B loads A's save: in it, book 6 rests in the second bookcase (A shelved it before B
            -- joined), drawn as its floor copy, as the game sets it up on a load (SetPlacingBookInfo).
            if role == "B" and not STACK then
                local b6 = books[6]
                other_case.PlacingBookInfo[2] = b6; b6.AttachedActor = other_case
                b6.loc = { X = 950, Y = 10, Z = SLOT_Z + 1 }; b6.aloc = b6.loc
                b6.copy = true; b6.hidden = true; b6.bHidden = true
            end
            for _, h in ipairs(loadmap_hooks) do h() end
        end
    end
    if path:find("KismetRenderingLibrary") then
        -- Loads a picture from disk, as the engine does: only if the file is there.
        o.ImportFileAsTexture2D = function(_, w, file)
            local f = io.open(file, "rb"); if not f then return nil end; f:close()
            return obj("Texture2D " .. file, { Blueprint_GetSizeX = function() return 256 end,
                                                Blueprint_GetSizeY = function() return 512 end })
        end
    end
    return o
end
function FindFirstOf(n)
    -- UWorld:GetGameInstance is not callable from Lua in the real game; the instance is found by class.
    if n == "BP_LibrarianGameInstance_C" then return gi end
    if n == "BP_LibrarianCharacter_C" then return pawn end
    if n == "BP_BookCase_C" then return case end
    if n == "BP_GrabbingBook_C" then return books[1] end
end
function FindAllOf(n)
    work.n = work.n + 1
    if n == "BP_GrabbingBook_C" then return books end
    if n == "BookCaseBase" or n == "BP_BookCase_C" then
        local all = { case, other_case }
        for _, c in ipairs(more_cases) do all[#all + 1] = c end
        return all
    end
    if n == "WBP_PauseMenu_C" then return { pausew } end
end
os.execute = function(cmd)
    print("[harness] os.execute: " .. cmd)
    -- The save backup makes folders with cmd's mkdir: make them here too.
    for d in cmd:gmatch('mkdir "([^"]+)"') do real_execute('mkdir -p "' .. d:gsub("\\", "/") .. '"') end
end

-- The mod's log goes through print: note when this game sees the other one (see the warm-up below).
other_seen = false
do
    local real_print = print
    print = function(...)
        local line = table.concat({ ... }, " ")
        if line:match("%] %S+ joined\n?$") or line:match("session as #%d+, [1-9]%d* other") then other_seen = true end
        return real_print(...)
    end
end
-- The UI pak (docs/ui-kit.md): a fake ModActor whose LMP_Create makes fake widgets, and the custom
-- events the mod listens to, fired as the real ModActor does (LMP_Ready once, LMP_Tick every frame).
local custom = {}
function RegisterCustomEvent(name, fn) custom[name] = fn end
function LoadAsset(path) return nil end
local ui_made, status_widgets = 0, nil
local function fake_widget(kind)
    local w = obj("WBP_" .. kind, { vis = 0 })
    w.Label = { SetText = function(self, t) self.text = t end, SetAutoWrapText = function() end }
    w.Box = { kids = {}, AddChild = function(self, c) self.kids[#self.kids + 1] = c end }
    w.Img = { SetColorAndOpacity = function(self, c) self.color = c end }
    w.Input = { SetText = function(self, t) self.text = t end }
    w.RemoveFromParent = function(self) self.in_viewport = false end
    w.SetVisibility = function(self, v) self.vis = v end
    w.AddToViewport = function(self) self.in_viewport = true end
    w.SetAnchorsInViewport = function() end
    w.SetAlignmentInViewport = function() end
    w.SetPositionInViewport = function() end
    return w
end
local mod_actor = obj("ModActor_C /Game/Maps/L_Library.L_Library:PersistentLevel.ModActor_C_1", {
    PakVersion = 1,
    GetAddress = function() return 4096 end,
    LMP_Create = function(self, kind, uid, out)
        ui_made = ui_made + 1
        local w = fake_widget(kind); w.Uid = uid
        return w
    end,
})
local function ctx(v) return { get = function() return v end } end
-- A click, or text typed, in one of the mod's widgets: the ModActor's LMP_Event(Uid, Event, Value).
local function fire(w, ev, v)
    custom.LMP_Event(ctx(mod_actor), ctx(w.Uid), ctx({ ToString = function() return ev end }),
        ctx({ ToString = function() return v or "" end }))
end
local warned = {}
setmetatable(_G, { __index = function(_, k)
    if not warned[k] then warned[k] = true; print("[harness] WARNING: undefined global read: " .. tostring(k)) end
end })
dofile(scripts .. "/main.lua")
hooks["/Script/Engine.PlayerController:ClientRestart"]()
local tickfn = hooks["/Game/Librarian/Blueprints/Character/BP_LibrarianCharacter.BP_LibrarianCharacter_C:ReceiveTick"]
assert(tickfn, "tick not hooked")
assert(custom.LMP_Ready and custom.LMP_Tick and custom.LMP_Event, "UI events not registered")
custom.LMP_Ready(ctx(mod_actor))
do
    local char_tick = tickfn
    tickfn = function(self_, dt_)
        char_tick(self_, dt_)
        custom.LMP_Tick(ctx(mod_actor), ctx(1 / 30))
    end
end

local function lerp(a, b, t) return a + (b - a) * t end
-- Real-time pacing through the bridge DLL (LMP_TEST_LIB): os.clock counts this process's CPU
-- time, and with the bridge's threads inside the process it runs ahead unevenly.
local lmp_t = os.getenv("LMP_TEST_LIB") and package.loadlib(os.getenv("LMP_TEST_LIB"), "luaopen_lmpnet")
local frame_next
local function sleep(s)
    if not lmp_t then local t = os.clock() + s; while os.clock() < t do end; return end
    local now = lmp_t("now")
    -- Frames are kept on a fixed real-time grid: a slow frame is followed by a shorter wait.
    frame_next = (frame_next and math.abs(frame_next - now) < 1000) and frame_next + s * 1000 or now + s * 1000
    local wait = math.floor(frame_next - now + 0.5)
    if wait > 0 then lmp_t("sleep", tostring(math.min(wait, 1000))) end
end
local track_x0, track_x1                -- B: where A's avatar was at frame 440 and at the end
local self_w = { get = function() return pawn end }
local dt_w = { get = function() return 1 / 30 end }
local frames = math.floor(secs * 30)
local fall_z, fall_seen = {}, 0      -- B: heights book 3 is shown at while A's copy falls
local glow_copy, shelved_by_a -- book 2 shelved by A, as B sees it
local midair_copy = 0                  -- B: swaps that left book 3's floor copy showing mid-flight
local SKILL_HOOK = "/Game/Librarian/Prop/GrabbingItem/BP_GrabbingBook.BP_GrabbingBook_C:MoveToCaseWithSkill"
local spell_seen = { {}, {} }          -- B: distinct spots books 4 and 5 are shown at while A's spell shelves them
local spell_n = { 0, 0 }
local spell_from = {}                  -- A: where each spell book leaves the hand
local max_step, max_step_f
local steps = {}                     -- B: per-frame movement of A's avatar while A walks
local prev_av
-- LMP_TEST_CAP (the cap, build, dup and cap12 sims in scripts/test.sh): no book scenario. Role A hosts a
-- private room and writes its code to LMP_TEST_CODEFILE; every other role (J1, J2...) joins it by
-- code, one after another 3 s apart, once (it stops after a refusal), and reports what happened.
if os.getenv("LMP_TEST_CAP") then
    local function rt() return lmp_t and lmp_t("now") / 1000 or os.clock() end
    local E, t0 = LMP_ENV, rt()
    local codefile = os.getenv("LMP_TEST_CODEFILE")
    local n = tonumber(role:match("^J(%d+)$") or "0")
    local code_written, last_try, refusal = false, -1e9, nil
    local stagger = tonumber(os.getenv("LMP_TEST_STAGGER") or "") or 3 -- seconds between joiners (0: all at once)
    while rt() - t0 < secs do
        if role == "A" then
            if E.S.room_code and not code_written then
                code_written = true
                local f = assert(io.open(codefile, "w")); f:write(E.S.room_code); f:close()
            end
        else
            local nt = E.S.last_notice
            if nt and nt.text:find("could not join") then refusal = nt.text end
            if not refusal and E.S.role == "host" and E.S.my_id and rt() - t0 > stagger * (n - 1) + 2 and rt() - last_try > 4 then
                local f = io.open(codefile, "r")
                local code = f and f:read("a"); if f then f:close() end
                if code and code ~= "" then last_try = rt(); E.join_game(nil, code) end
            end
        end
        tickfn(self_w, dt_w); sleep(1 / 30)
    end
    local peers = 0
    for _ in pairs(E.S.peers) do peers = peers + 1 end
    local P = E.UI and E.UI.panel
    print(("[harness %s] cap: joined=%s peers=%d opened=%d refusal=%s"):format(role, tostring(E.S.role == "client" and E.S.joined and true or false),
        peers, #opened, tostring(refusal)))
    print(("[harness %s] cap state: role=%s started=%s notice=%s tries=%s"):format(role, tostring(E.S.role), tostring(E.S.started),
        tostring(E.S.last_notice and E.S.last_notice.text), tostring(last_try > 0)))
    print(("[harness %s] cap panel: %s | %s"):format(role, tostring(P and P.line.Label.text), tostring(P and P.detail.Label.text)))
    print(("[harness %s] cap done"):format(role))
    return
end
-- Both games host their own library when the level loads (the first tick). B then joins A's game
-- with Ctrl+F3, as a player would (again every 2 s while it finds nothing: A may not be listed yet).
-- Tick, without running the script, until this game sees the other one and B has loaded A's save
-- and got the replay (at most 25 s): A hears that B joined only then, so both scripts start together.
do
    -- Real seconds (os.clock is CPU time, which barely moves while the harness sleeps).
    local function rt() return lmp_t and lmp_t("now") / 1000 or os.clock() end
    local t0, pressed = rt(), -1e9
    local closed_secs, closed_at = tonumber(os.getenv("LMP_TEST_CLOSED_SECS") or ""), nil
    -- LMP_TEST_CODEFILE (the "code" sim): A's room is private. A writes its room code to the file; B
    -- first asks for any game (a private room is not listed), then opens the Multiplayer menu and
    -- joins by code: a wrong one, then A's (typed in lower case, as a player might).
    local codefile, code_step, code_written = os.getenv("LMP_TEST_CODEFILE"), 0, false
    local E = LMP_ENV
    while not (other_seen and E.S.joined) and rt() - t0 < 25 do
        -- LMP_TEST_CLOSED_SECS (A): the host stops accepting players for that long once it hosts,
        -- then opens the door again: B's joins meanwhile must be refused, and B must get in after.
        if role == "A" and closed_secs and E.S.role == "host" then
            if not closed_at then
                closed_at = rt(); E.net_set(nil, false); print("[harness A] not accepting new players")
            elseif closed_at > 0 and rt() - closed_at > closed_secs then
                closed_at = 0; E.net_set(nil, true); print("[harness A] accepting new players again")
            end
        end
        -- Before B joins, A shelves book 6 in the second bookcase: it is in the save B loads, and the
        -- replay's "shelved" for it must leave B's copy as the save drew it (floor copy, actor hidden).
        if role == "A" and not STACK and not book6_done and E.S.role == "host" and E.S.my_id then
            book6_done = true
            case.InsertBook(other_case, 1, books[6])
            print("[harness A] shelved book6 before PlayerB joined")
        end
        -- While B loads A's save, A shelves book 1 (after its save point): B must get it from the
        -- replay, shelved once.
        if role == "A" and not STACK and not joinshelve_done and E.S.save.out then
            joinshelve_done = true
            case:InsertBook(7, books[1])
            print("[harness A] shelved book1 while PlayerB is joining")
        end
        if codefile and role == "A" and E.S.room_code and not code_written then
            code_written = true
            local f = assert(io.open(codefile, "w")); f:write(E.S.room_code); f:close()
            print(("[harness A] room is %s, code written"):format(E.S.room_privacy or "?"))
        end
        if role == "B" and E.S.role == "host" and rt() - pressed > 2 then
            pressed = rt()
            local f = codefile and io.open(codefile, "r")
            local code = f and f:read("a"); if f then f:close() end
            local M = E.MENU
            if not codefile then
                keybinds[Key.F3]()
                print("[harness B] pressed Ctrl+F3 (join a game)")
            elseif code_step == 0 then
                code_step = 1; keybinds[Key.F3]()
                print("[harness B] pressed Ctrl+F3 (join a game; a private room is not listed)")
            elseif code_step == 1 then
                code_step = 2; status_widgets = ui_made -- the menu's widgets are not the status panel's
                keybinds[Key.F2]() -- opens the Multiplayer menu on the next tick
                print("[harness B] pressed Ctrl+F2 (Multiplayer menu)")
            elseif code_step == 2 and M.open then
                code_step = 3
                fire(M.w.tabs.code, "click"); fire(M.w.code_field, "change", "zzzZZZ"); fire(M.w.join, "click")
                print(("[harness B] menu: wrong code typed, field shows %s"):format(M.shown))
            elseif code_step == 3 and M.open and not M.joining then
                code_step = 4
                print(("[harness B] menu: wrong code says: %s"):format(M.msg))
            elseif code_step == 4 and M.open and code and code ~= "" then
                fire(M.w.code_field, "change", code:sub(1, 3):lower() .. code:sub(4):lower())
                fire(M.w.join, "click")
                print(("[harness B] menu: joined with A's room code, field shows %s"):format(M.shown))
            end
        end
        tickfn(self_w, dt_w); sleep(1 / 30)
    end
    if codefile and role == "B" then print(("[harness B] menu open after joining=%s"):format(tostring(E.MENU.open))) end
    print(("[harness %s] other game seen=%s role=%s joined=%s after %.1f s"):format(role, tostring(other_seen),
        tostring(E.S.role), tostring(E.S.joined), rt() - t0))
    -- A spell's flight in a replay is skipped like a throw's (its "shelved" follows): fed one as the
    -- replay would, B's game must not fly the book.
    -- Both games tick 0.7 s more, so the replay has finished on B and both scripts still start together.
    if not STACK then for _ = 1, 21 do tickfn(self_w, dt_w); sleep(1 / 30) end end
    if role == "B" and not STACK then
        -- How book 6 is drawn once the replay is applied (before the spell below can touch it).
        if E.S.in_replay then print("[harness B] the replay was still running") end
        local b6 = books[6]
        print(("[harness B] book6 shelved before the join slot=%s floorcopy=%s hidden=%s"):format(
            tostring(other_case.PlacingBookInfo[2] == b6), tostring(b6.copy), tostring(b6.hidden)))
        local r0, was = case.returns or 0, E.S.in_replay
        E.S.in_replay = true
        E.handle(pawn, { t = "book", from = E.S.host_id or 1, key = "book:10|5", st = "spell", obj = "BP_GrabbingBook_C_6",
                         case = case:GetFullName(), idx = 3, x = 600, y = 0, z = 50, p = 0, yw = 0, r = 0 })
        E.S.in_replay = was
        print(("[harness B] spell in a replay flown=%d"):format((case.returns or 0) - r0))
    end
end
-- Stack mode counters, per second: book lines B handled, B's game calls, lines A sent.
local per_sec = { msgs = {}, work = {}, sent = {}, maxframe = {} }
local sec_msgs, sec_sent = 0, 0
if STACK then
    local h = LMP_ENV.handle
    LMP_ENV.handle = function(p, m) if m.t == "book" then sec_msgs = sec_msgs + 1 end return h(p, m) end
    local sd = LMP_ENV.send
    LMP_ENV.send = function(m) if m.t == "book" then sec_sent = sec_sent + 1 end return sd(m) end
end
local function stack_frame(f)
    if role == "A" then
        pawn.loc.X = pawn.loc.X + 3
        if f == 30 then
            bag.Items = { books[1], books[2], books[3], books[4], books[5] }
            for _, bk in ipairs(bag.Items) do bk.grabbed = true; bk:SetSimulate(false); bk:SetActorVisible(true) end
        end
        -- 5 s before the end, the top book goes into the bag: the game hides it there.
        if f == frames - 150 then books[5]:SetActorHiddenInGame(true) end
        -- Like the game with several books in hand: a stack in front of the player, every book shown.
        for i, bk in ipairs(bag.Items) do
            bk.aloc = { X = pawn.loc.X + 30, Y = 30, Z = pawn.loc.Z + 25 + 10 * i }; bk.loc = bk.aloc
        end
    end
    local w0 = work.n
    tickfn(self_w, dt_w)
    local w = work.n - w0
    local s = math.floor((f - 1) / 30) + 1
    per_sec.maxframe[s] = math.max(per_sec.maxframe[s] or 0, w)
    if f % 30 == 0 then
        per_sec.work[s] = (per_sec.work[s] or 0) + w
        per_sec.msgs[s], per_sec.sent[s] = sec_msgs, sec_sent
        sec_msgs, sec_sent = 0, 0
    else
        per_sec.work[s] = (per_sec.work[s] or 0) + w
    end
end
for f = 1, frames do
    local t = f / 30
    if STACK then stack_frame(f); sleep(1 / 30); goto next_frame end
    -- Both games connect by themselves when the level loads (the first tick).
    if role == "B" and f == 5 then keybinds[Key.F4]() end -- menu discovery must not fail with no widgets
    -- A bug report (checked by scripts/test.sh), after the avatar-smoothness window (frames 45-200):
    -- on a 2-core test machine the zip written beside the game can cost a frame.
    if role == "B" and f == 210 then keybinds[Key.F12]() end
    if role == "A" then
        pawn.loc.X = pawn.loc.X + 3          -- A walks
        -- Like the game: a picked-up book is shown in front of the player and moves with them.
        for _, bk in ipairs(bag.Items) do
            bk.aloc = { X = pawn.loc.X + 30, Y = 30, Z = pawn.loc.Z + 25 }; bk.loc = bk.aloc
        end
        if f == 60 then bag.Items = { books[2] }; books[2].grabbed = true; books[2]:SetSimulate(false); books[2]:SetActorVisible(true) end -- picks book 2 up
        if f == 120 then bag.Items = {}; case:InsertBook(2, books[2]) end   -- shelves it in slot 3 (idx 2)
        if f == 240 then bag.Items = { books[3] }; books[3]:SetSimulate(false); books[3]:SetActorVisible(true) end -- picks book 3 up
        if f == 255 then bag.Items = {}; books[3]:SetActorVisible(true); books[3].sim = true -- throws it: physics
            books[3].vel, books[3].avel = { X = 60, Y = 0, Z = 100 }, { X = 0, Y = 90, Z = 0 } -- the arc below, at its start
            books[3].aloc = { X = 300, Y = 0, Z = 250 } end                -- moves the mesh only
        if f == 290 then books[3]:SetSimulate(false) end                  -- at rest: floor copy
        -- Auto-Shelving: A picks books 4 and 5 up (4 in hand, 5 in the bag, hidden), then casts the
        -- spell. Each book flies to its slot. Book 4 is shown flying and inserted when it arrives;
        -- book 5 is inserted at once (the spell's flag is up), then flies hidden.
        if f == 290 then bag.Items = { books[4], books[5] }
            for _, bk in ipairs(bag.Items) do bk.grabbed = true; bk:SetSimulate(false); bk:SetActorVisible(true) end
            books[5]:SetActorHiddenInGame(true) end
        if f == 300 then
            bag.Items = {}
            -- (MoveToCaseWithSkill attaches each book to its bookcase as the spell starts.)
            for i = 4, 5 do local bk = books[i]; spell_from[i] = { X = bk.loc.X, Y = bk.loc.Y, Z = bk.loc.Z }; bk.grabbed = false; bk.AttachedActor = case end
            local h = hooks[SKILL_HOOK]
            -- The hook gets MoveToCaseWithSkill's parameters: target, bookcase, Bezier offset, pop.
            local function spell(i)
                if not h then return end
                local tf = { Translation = { X = 900, Y = 10, Z = SLOT_Z + i }, Rotation = { X = 0, Y = 0, Z = 0, W = 1 } }
                h({ get = function() return books[i] end }, { get = function() return tf end }, { get = function() return case end },
                  { get = function() return 0 end }, { get = function() return false end })
            end
            spell(4)
            pawn.IsAutoShelving = true
            case:InsertBook(5, books[5])
            spell(5)
        end
        if f == 301 then pawn.IsAutoShelving = false end
        if f > 300 and f <= 318 then
            local u = (f - 300) / 18
            for i = 4, 5 do
                local bk, a = books[i], spell_from[i]
                bk.loc = { X = lerp(a.X, 900, u), Y = lerp(a.Y, 10, u), Z = lerp(a.Z, SLOT_Z + i, u) + 60 * math.sin(math.pi * u) }
                bk.aloc = bk.loc
            end
        end
        if f == 318 then case:InsertBook(4, books[4]); books[4]:SetSimulate(false); books[5]:SetSimulate(false) end
        if f >= 255 and f <= 285 then                                     -- 1 s arc, then it rests
            local u = (f - 255) / 30
            books[3].loc = { X = 300 + 60 * u, Y = 0, Z = 250 + 100 * u - 330 * u * u }
        end
    end
    if role == "B" then
        -- (Printed at the end: the floor copy is placed when the placement glow ends, after 1 s.)
        if f == 168 then shelved_by_a = ("book2 loc=%d,%d,%d"):format(books[2].loc.X, books[2].loc.Y, books[2].loc.Z) end
        if f == 170 then grab_book(books[2]); bag.Items = { books[2] } end  -- B takes it off the shelf
        -- and shelves it in slot 1 (through the bookcase's Interact, which hides its preview first)
        if f == 220 then bag.Items = {}; case.preview = false; case:InsertBook(0, books[2]) end
    end
    if f == 200 then print(("[harness %s] t=6.7s book2 hidden=%s slot3=%s"):format(role, tostring(books[2].hidden), tostring(case.PlacingBookInfo[3] == books[2]))) end
    -- A spell flight started here by ReturnBookToCase (0.6 s), then BookDonePlace and the glow.
    for _, bk in ipairs(books) do
        local t = bk.spellf
        if t then
            t.f = t.f + 1
            local u = math.min(1, t.f / 18)
            bk.loc = { X = lerp(t.from.X, t.to.X, u), Y = lerp(t.from.Y, t.to.Y, u), Z = lerp(t.from.Z, t.to.Z, u) + 60 * math.sin(math.pi * u) }; bk.aloc = bk.loc
            if u >= 1 then
                bk.spellf = nil
                t.case.PlacingBookInfo[bk.MovingIndex + 1] = bk; t.case.inserts = t.case.inserts + 1
                if bk.NeedPlayCorrectEffect then bk.CorrectEffect:PlayFromStart() end
            end
        end
    end
    -- The game's slide into a slot (ToBookCase, 0.5 s), then its end.
    for _, bk in ipairs(books) do
        local t = bk.tobc
        if t then
            t.f = t.f + 1
            local u = math.min(1, t.f / 15)
            bk.loc = { X = lerp(t.from.X, t.to.X, u), Y = lerp(t.from.Y, t.to.Y, u), Z = lerp(t.from.Z, t.to.Z, u) }; bk.aloc = bk.loc
            if u >= 1 then bk.tobc = nil; bk:ToBookCase__FinishedFunc() end
        end
    end
    -- The placement glow lasts 1 s; its end turns the book into its floor copy (CorrectEffect's end).
    for _, bk in ipairs(books) do
        if bk.glowf then
            bk.glowf = bk.glowf + 1
            if bk.glowf == 30 then
                bk:SetActorVisible(false)
                if bk == books[2] and not glow_copy then glow_copy = ("%.0f,%.0f,%.0f"):format(bk.copyloc.X, bk.copyloc.Y, bk.copyloc.Z) end
            end
        end
    end
    -- The game's physics on B (A's throw is scripted): falls to the floor (z 12 here), and the game puts
    -- a book that has lain still for a second to rest.
    if role == "B" then
        for _, bk in ipairs(books) do
            if bk.sim then
                -- B's floor there is 8 lower than A's: "snap" must still end at A's rest pose
                if bk.vel then -- launched: a ballistic flight (gravity 660 units/s/s), stopped by the floor
                    local dt = 1 / 30
                    bk.loc = { X = bk.loc.X + bk.vel.X * dt, Y = bk.loc.Y + bk.vel.Y * dt, Z = math.max(12, bk.loc.Z + bk.vel.Z * dt) }
                    bk.vel.Z = bk.vel.Z - 660 * dt
                    if bk.loc.Z <= 12 then bk.vel = { X = 0, Y = 0, Z = 0 } end
                    bk.aloc = bk.loc
                else
                    bk.loc = { X = bk.loc.X, Y = bk.loc.Y, Z = math.max(12, bk.loc.Z - 4) }
                end
                bk.simf = (bk.simf or 0) + 1
                if bk.simf > 45 then bk:SetSimulate(false) end
            end
        end
    end
    -- The game swaps still books near the crosshair back to their floor copy on its own.
    if f % 15 == 0 then
        local in_hand = {}
        for _, bk in ipairs(bag.Items) do in_hand[bk] = true end
        if role == "B" and f > 120 and f < 166 then in_hand[books[2]] = true end -- leave A's shelving to the one swap below
        for _, bk in ipairs({ books[2], books[3] }) do if not bk.sim and not in_hand[bk] then bk:SetActorVisible(false) end end
        -- A book the other player throws must not leave its floor copy hanging in mid-air.
        if role == "B" and f >= 262 and f <= 285 and books[3].copy then midair_copy = midair_copy + 1 end
    end
    tickfn(self_w, dt_w)
    if role == "B" then
        for i = 4, 5 do
            local bk = books[i]
            if f >= 290 and not bk.hidden and not bk.copy then
                local k = ("%.0f,%.0f,%.0f"):format(bk.loc.X, bk.loc.Y, bk.loc.Z)
                if not spell_seen[i - 3][k] then spell_seen[i - 3][k] = true; spell_n[i - 3] = spell_n[i - 3] + 1 end
            end
        end
        if f >= 250 and f <= 330 and not books[3].hidden then
            local z = books[3].loc.Z
            if z > 21 and z < 349 and not fall_z[z] then fall_z[z] = true; fall_seen = fall_seen + 1 end
        end
        local av
        for _, x in ipairs(spawned) do if x.__name:find("TextRenderActor") and not x.__dead then av = x end end
        if av and av.loc then
            if f == 440 then track_x0 = av.loc.X end
            track_x1 = av.loc.X
        end
        if av and av.loc and f >= 45 and f <= 200 then
            if prev_av then
                steps[#steps + 1] = math.abs(av.loc.X - prev_av)
                if steps[#steps] > (max_step or 0) then max_step, max_step_f = steps[#steps], f end
            end
            prev_av = av.loc.X
        end
    end
    if f == 100 then
        local tag
        for _, x in ipairs(spawned) do if x.__name:find("TextRenderActor") and not x.__dead then tag = x end end
        local near = tag and tag.loc and math.abs(books[2].loc.X - tag.loc.X) < 80 and math.abs(books[2].loc.Y - tag.loc.Y) < 80
        print(("[harness %s] t=%.1fs book2 hidden=%s carried=%s floorcopy=%s"):format(role, t, tostring(books[2].hidden),
            tostring(near), tostring(books[2].copy)))
    end
    sleep(1 / 30)
    ::next_frame::
end
if STACK then
    local function list(t) local o = {}; for i = 1, #t do o[#o + 1] = tostring(t[i] or 0) end; return table.concat(o, " ") end
    if role == "A" then print(("[harness A] stack sent/s: %s"):format(list(per_sec.sent))) end
    if role == "B" then
        print(("[harness B] stack msgs/s: %s"):format(list(per_sec.msgs)))
        print(("[harness B] stack work/s: %s"):format(list(per_sec.work)))
        print(("[harness B] stack max work in a frame/s: %s"):format(list(per_sec.maxframe)))
        local cs = LMP_ENV.S.carry_stats or { held = -1, fast = -1 }
        print(("[harness B] stack pickups applied=%d poses only=%d"):format(cs.held, cs.fast))
        local shown, zs = 0, {}
        for _, bk in ipairs(books) do
            if not bk.hidden and not bk.copy and math.abs(bk.loc.X - (frames * 3 + 30)) < 120 then shown = shown + 1; zs[bk.loc.Z] = true end
        end
        print(("[harness B] stack book put in the bag hidden=%s"):format(tostring(books[5].hidden)))
        local nz = 0; for _ in pairs(zs) do nz = nz + 1 end
        print(("[harness B] stack shown in A's hands=%d heights=%d"):format(shown, nz))
    end
end
print(("[harness %s] preview cleared=%s"):format(role, tostring(not case.preview)))
do
    local n, names = 0, {}
    for k in pairs(same_type_off) do n = n + 1; names[#names + 1] = k:match("([^.]+)$") end
    table.sort(names)
    print(("[harness %s] highlight clears: other bookcase=%d, books touched=%d (%s)"):format(role,
        other_case.ended or 0, n, table.concat(names, ",")))
end
if not STACK then
    print(("[harness %s] book1 shelved during the join slot8=%s"):format(role, tostring(case.PlacingBookInfo[8] == books[1])))
end
print(("[harness %s] placement glows on book2=%s"):format(role, table.concat(books[2].glows, ",")))
if role == "B" then
    print(("[harness B] shelved by A: %s copy=%s game slides=%d"):format(shelved_by_a or "?", glow_copy or "none", case.slides or 0))
end
print(("[harness %s] map boundary resets=%d, taken off shelves=%d"):format(role, map_resets, case.taken or 0))
print(("[harness %s] book2 hidden=%s loc=%d,%d,%d slot1=%s slot3=%s inserts=%d"):format(role, tostring(books[2].hidden),
    books[2].loc.X, books[2].loc.Y, books[2].loc.Z, tostring(case.PlacingBookInfo[1] == books[2]), tostring(case.PlacingBookInfo[3] == books[2]), case.inserts))
if role == "B" then
    local mx, sum = 0, 0
    for _, d in ipairs(steps) do mx = math.max(mx, d); sum = sum + d end
    local mean = #steps > 0 and sum / #steps or 0
    print(("[harness B] book3 fall frames=%d hidden=%s loc=%d,%d,%d physics=%s solid=%s floorcopy=%s launched=%d mod moves=%d"):format(fall_seen, tostring(books[3].hidden),
        books[3].loc.X, books[3].loc.Y, books[3].loc.Z, tostring(books[3].sim), tostring(books[3].coll), tostring(books[3].copy),
        books[3].vel_set or 0, books[3].modmoves_fall or 0))
    print(("[harness B] midair floor copies=%d"):format(midair_copy))
    print(("[harness B] spell: book4 slot=%s at=%.0f,%.0f,%.0f moves=%d | book5 slot=%s at=%.0f,%.0f,%.0f moves=%d | inserts=%d game flights=%d mod moves=%d,%d"):format(
        tostring(case.PlacingBookInfo[5] == books[4]), books[4].loc.X, books[4].loc.Y, books[4].loc.Z, spell_n[1],
        tostring(case.PlacingBookInfo[6] == books[5]), books[5].loc.X, books[5].loc.Y, books[5].loc.Z, spell_n[2], case.inserts,
        case.returns or 0, books[4].modmoves_spell or 0, books[5].modmoves_spell or 0))
    print(("[harness B] avatar steps mean=%.2f max=%.2f smooth=%s (largest at frame %s)"):format(mean, mx, tostring(mean > 2 and mx < mean * 1.3), tostring(max_step_f)))
    if track_x0 and os.getenv("LMP_TEST_TRACK") then
        print(("[harness B] A kept moving: dx=%.0f expected=%d"):format(track_x1 - track_x0, (frames - 440) * 3))
    end
end
for _, a in ipairs(spawned) do
    if a.mid and a.mid.params.SlateUI and not a.__dead then
        local r = a.rot or {}
        print(("[harness %s] billboard tex=%s mesh=%s scale=%.1f,%.1f pitch=%.0f roll=%.0f z=%.0f"):format(role,
            tostring(a.mid.params.SlateUI.__name:match("[^/]+$")), tostring(a.mesh and a.mesh.__name),
            a.scale and a.scale.X or 0, a.scale and a.scale.Y or 0, r.Pitch or 0, r.Roll or 0, a.loc and a.loc.Z or 0))
    end
    if a.loc then print(("[harness %s] %s at %.0f,%.0f,%.0f dead=%s"):format(role, a.__name, a.loc.X, a.loc.Y, a.loc.Z, tostring(a.__dead))) end
end
do
    local function rd(p) local f = io.open(p, "rb"); if not f then return "none" end; local d = f:read("a"); f:close(); return d end
    local coop = rd(SAVES .. "/Map01/Save30/GameData.sav")
    local p = io.popen('ls Mods/LibrarianMP/save-backups 2>/dev/null'); local bdir = p:read("l"); p:close()
    local own = bdir and rd("Mods/LibrarianMP/save-backups/" .. bdir .. "/Map01/Save01/GameData.sav") or "none"
    print(("[harness %s] save sync: coop=%s size=%d slot=%s backup=%s opened=%s next=%s"):format(role, coop:sub(1, 7), #coop,
        rd(SAVES .. "/Map01/Save30/SlotData.sav"), own, table.concat(opened, ","), tostring(gi.NextLoadSlotInfo.SlotNum)))
end
do
    local P = LMP_ENV and LMP_ENV.UI and LMP_ENV.UI.panel
    print(("[harness %s] status panel: %s | widgets=%d shown=%s"):format(role,
        tostring(P and P.line.Label.text), status_widgets or ui_made, tostring(P and P.shown)))
end
