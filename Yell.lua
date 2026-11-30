-------------------------------------------------------------------------------
--  iZeroth: Yell - something to scroll while the zeppelin is late.
--  Public chatter (Trade, General and other channels, guild, what people and
--  NPCs say and yell near you, achievements) laid out as a feed of posts:
--  newest on top, a like you can leave, a reply that starts a whisper.
--  Chat is only re-drawn here: it is never sent anywhere and never saved, and
--  whispers, party and raid chat are never included.
--  With AzNet installed (optional), Yell is also an app on the AzNet mesh:
--  short yells you write yourself in the composer are published to the mesh,
--  yells from other players arrive in the feed, and the heart is a vote.
--  Scraped chat is NEVER published; only text you type in the composer is.
--  Built only on the iZeroth app interface (iZeroth\SDK.md) and the public
--  AzNet SDK (AzNet\SDK.md).
-------------------------------------------------------------------------------
if not (type(iZeroth) == "table" and iZeroth.RegisterApp) then return end
local Z, K = iZeroth, iZeroth.Kit
local C, SIZE = K.C, K.SIZE
local Quiet, IsSecret = Z.Quiet, Z.IsSecret
local floor, ceil, max = math.floor, math.ceil, math.max

-- AzNet: only a Wave-1 SDK (OnReady + RegisterApp, API 1+). Anything older: no mesh at all.
local A = type(AzNet) == "table" and type(AzNet.OnReady) == "function" and type(AzNet.RegisterApp) == "function"
    and (tonumber(AzNet.API_VERSION) or 0) >= 1 and AzNet or nil

local Y = {}
iZerothYell = Y

local KEEP, SHOWN = 300, 80          -- posts remembered, posts laid out
local BODY_W = Z.SW - 54 - 14        -- text column right of the avatar
local PURPLE = Z.Rgb("8B5CF6")
local posts = {}                     -- oldest first (chat only; mesh yells stay in AzNet's store)
local nextId, unread, pending = 0, 0, 0
local filter = "all"
local ui = { rows = {}, chips = {} }
local dirty = false

-- the mesh
local APP_ID = "yell"
local LIM = A and type(A.LIMITS) == "table" and A.LIMITS or {}
local WINDOW = 24 * 3600             -- mesh yells shown for a day
local FRESH = 600                    -- only a yell this new raises the badge (sync backfills old ones)
local COOLDOWN = 60                  -- seconds between your own yells
local TTL = tonumber(LIM.TTL_SECONDS) or 1209600
local BUDGET = (tonumber(LIM.QUOTA_UNVERIFIED_PER_APP) or 20) - 2   -- yells per rolling TTL
-- Peers that only know our key by gossip also cap us at QUOTA_UNVERIFIED_GLOBAL posts + replies across ALL
-- apps per TTL. The SDK only queries one app at a time and cannot count replies, so this is an estimate
-- over the apps we know of: warn near the cap, refuse once our known posts alone reach it.
local GLOBAL = tonumber(LIM.QUOTA_UNVERIFIED_GLOBAL) or 60
local GLOBAL_WARN = GLOBAL - 10
local KNOWN_APPS = { "yell", "scrolls" }
local MAX_LEN = 200
local mesh, myId                     -- the app handle (nil until registered) and our identity
local meshFailed = false             -- RegisterApp refused: behave as if AzNet were not there

local function db()
    if type(iZerothYellDB) ~= "table" then iZerothYellDB = {} end
    return iZerothYellDB
end
local function now() return GetTime and GetTime() or 0 end
local function onScreen() return Z.IsShown() and Z.App() == "yell" end
local function meshOn() return mesh ~= nil and db().mesh ~= false end
-- the composer and the Mesh chip: AzNet is there, did not refuse us, and the setting is on
local function meshUI() return A ~= nil and not meshFailed and db().mesh ~= false end
local function serverNow()
    if A then
        local ok, t = pcall(A.Now)
        if ok and Z.Num(t) then return t end
    end
    local ok, t = Quiet("GetServerTime", GetServerTime)
    if ok and Z.Num(t) and t > 0 then return t end
    return now()
end
local function myAuthor()
    if not myId and A and A.IsReady() then myId = A.Identity() end
    return myId and myId.author
end
-- mesh rows are cached between repaints (chat lines repaint up to twice a second); this drops the cache
local function meshStale() ui.meshRows = nil end
local function markDirty()
    meshStale()
    if onScreen() then dirty = true end
end

-- Whisper: Forever names are "First Last", which "/w First Last" cannot address. ChatFrameUtil.SendTell
-- (ChatFrame_SendTell on older clients) sets the whisper target directly, as Blizzard's own "Send Message" does.
local function sendTellFn()
    local f = type(ChatFrameUtil) == "table" and ChatFrameUtil.SendTell or nil
    if type(f) == "function" then return f end
    if type(ChatFrame_SendTell) == "function" then return ChatFrame_SendTell end
    return nil
end
local function canWhisper(p)
    if not p or p.npc or p.mine or type(p.who) ~= "string" then return false end
    if string.find(p.who, " ", 1, true) then return sendTellFn() ~= nil end   -- "/w" would cut the name
    return true
end
local function whisper(name)
    local f = sendTellFn()
    if f then
        Quiet("SendTell", f, name, DEFAULT_CHAT_FRAME)
    elseif not string.find(name, " ", 1, true) then
        Quiet("ChatFrame_OpenChat", ChatFrame_OpenChat, "/w " .. name .. " ")
    end
end

-------------------------------------------------------------------------------
--  Collecting posts
-------------------------------------------------------------------------------
-- event -> group (the filter it belongs to), topic shown beside the name
local SOURCES = {
    CHAT_MSG_CHANNEL = { "channels" },
    CHAT_MSG_GUILD = { "guild", "Guild" },
    CHAT_MSG_GUILD_ACHIEVEMENT = { "guild", "Guild", fill = true },
    CHAT_MSG_ACHIEVEMENT = { "nearby", "Achievement", fill = true },
    CHAT_MSG_YELL = { "nearby", "Yell" },
    CHAT_MSG_SAY = { "nearby", "Nearby" },
    CHAT_MSG_EMOTE = { "nearby", "Nearby", emote = true },
    CHAT_MSG_TEXT_EMOTE = { "nearby", "Nearby" },
    CHAT_MSG_MONSTER_YELL = { "nearby", "Yell", npc = true },
    CHAT_MSG_MONSTER_SAY = { "nearby", "Nearby", npc = true },
}

local function classColor(guid)
    if type(guid) ~= "string" or IsSecret(guid) or guid == "" then return nil end
    local ok, _, class = Quiet("GetPlayerInfoByGUID", GetPlayerInfoByGUID, guid)
    local c = ok and type(class) == "string" and type(RAID_CLASS_COLORS) == "table" and RAID_CLASS_COLORS[class]
    if type(c) == "table" and type(c.r) == "number" then return { c.r, c.g, c.b } end
    return nil
end
-- a steady colour for names without a class (NPCs, unknown players)
local function nameColor(name)
    local h = 0
    for i = 1, #name do h = (h * 31 + string.byte(name, i)) % 360 end
    local a = h / 60
    local x = 1 - math.abs(a % 2 - 1)
    local r, g, b = 0, 0, 0
    if a < 1 then r, g = 1, x elseif a < 2 then r, g = x, 1 elseif a < 3 then g, b = 1, x
    elseif a < 4 then g, b = x, 1 elseif a < 5 then r, b = x, 1 else r, b = 1, x end
    return { 0.35 + 0.5 * r, 0.35 + 0.5 * g, 0.35 + 0.5 * b }
end

-- Chat lines only ever land in the local `posts` list. Nothing here talks to the mesh.
function Y.Add(event, text, sender, _, chanString, _, _, _, _, chanBase, _, _, guid)
    local src = SOURCES[event]
    if not src then return end
    if IsSecret(text) or IsSecret(sender) or type(text) ~= "string" or text == "" then return end
    if src.npc and db().npcs == false then return end
    if src[1] == "nearby" and not src.npc and db().nearby == false then return end
    local who = type(sender) == "string" and (string.gsub(sender, "%-.*$", "")) or ""
    if who == "" then who = src.npc and "Someone" or "Unknown" end
    local topic = src[2]
    if not topic then
        local ch = (type(chanBase) == "string" and not IsSecret(chanBase) and chanBase ~= "") and chanBase
            or (type(chanString) == "string" and not IsSecret(chanString) and chanString) or "Channel"
        ch = string.gsub(ch, "^%d+%.%s*", "")
        topic = (string.gsub(ch, "%s+%-.*$", ""))
    end
    if src.fill then text = string.gsub(text, "%%s", who) end
    if src.emote then text = who .. " " .. text end
    -- the same thing said again by the same person (trade spam) counts up instead of adding a post
    for i = #posts, max(1, #posts - 40), -1 do
        local p = posts[i]
        if p.who == who and p.text == text then
            p.times = (p.times or 1) + 1
            p.t = now()
            p.st = serverNow()
            if onScreen() then dirty = true end
            return p
        end
    end
    nextId = nextId + 1
    local p = { id = nextId, who = who, text = text, topic = topic, group = src[1], npc = src.npc, t = now(),
        st = serverNow(), color = (not src.npc and classColor(guid)) or nameColor(who) }
    posts[#posts + 1] = p
    if #posts > KEEP then table.remove(posts, 1) end
    if onScreen() then
        if ui.content and ui.content.offset > 4 then pending = pending + 1 end
        dirty = true
    else
        unread = unread + 1
        Z.SetBadge("yell", unread)
    end
    return p
end

-------------------------------------------------------------------------------
--  The mesh: receiving
-------------------------------------------------------------------------------
-- AzNet fires "post" for every ingest: live yells, old ones backfilled by sync, and our own.
local function onMeshPost(v)
    if not meshOn() or type(v) ~= "table" then return end
    if v.author == myAuthor() then markDirty(); return end
    if A.IsMuted(v.author, v.kid) then return end
    local age = serverNow() - (Z.Num(v.ts) or 0)
    if age > WINDOW then return end
    meshStale()
    if onScreen() then
        dirty = true
        if ui.content and ui.content.offset > 4 then pending = pending + 1 end
    elseif age <= FRESH then
        unread = unread + 1
        Z.SetBadge("yell", unread)
    end
end

-- a mesh PostView as a feed row (not stored: rebuilt from AzNet's store on every render)
local function meshRow(v)
    local who = type(v.shortAuthor) == "string" and v.shortAuthor ~= "" and v.shortAuthor or tostring(v.author or "?")
    local text = (type(v.body) == "string" and v.body ~= "") and v.body or tostring(v.title or "")
    return { mesh = true, id = v.id, who = who, author = v.author, text = text, topic = "Mesh", group = "mesh",
        t = now() - (serverNow() - (Z.Num(v.ts) or 0)), ts = Z.Num(v.ts) or 0, up = Z.Num(v.up) or 0,
        myVote = Z.Num(v.myVote) or 0, verified = v.verified and true or false,
        mine = (v.author ~= nil and v.author == myAuthor()), color = nameColor(who) }
end

-------------------------------------------------------------------------------
--  Drawing
-------------------------------------------------------------------------------
local function ago(t)
    local s = now() - t
    if s < 45 then return "now" end
    if s < 3600 then return floor(s / 60 + 0.5) .. "m" end
    return floor(s / 3600) .. "h"
end

local function paintLike(row)
    local p = row.post
    local liked, count
    if p and p.mesh then
        liked = p.myVote == 1
        count = (p.up or 0) > 0 and tostring(p.up) or ""
    else
        liked = p and p.liked
        count = liked and "1" or ""
    end
    K.Tint(row.heart, liked and Z.RED or C.text2, 1)
    row.likes:SetText(count)
    K.Color(row.likes, liked and Z.RED or C.text2)
end

local function newRow(i)
    local r = CreateFrame("Frame", nil, ui.content)
    r:SetWidth(Z.SW)
    r.avatar = K.Tex(r, "circle", "ARTWORK", 0)
    r.avatar:SetSize(32, 32); r.avatar:SetPoint("TOPLEFT", r, "TOPLEFT", 12, -12)
    r.initial = K.Text(r, 15, C.black, "medium", { justify = "CENTER" })
    r.initial:SetPoint("CENTER", r.avatar, "CENTER", 0, 0)
    r.name = K.Text(r, SIZE.body, C.text, "medium")
    r.name:SetPoint("TOPLEFT", r, "TOPLEFT", 54, -11)
    r.check = K.Icon(r, "check", 12, C.teal, 1)
    r.check:SetPoint("LEFT", r.name, "RIGHT", 3, 0)
    r.meta = K.Text(r, SIZE.small, C.text2, "regular")
    r.body = K.Text(r, SIZE.body, C.text, "regular", { wrap = true, width = BODY_W })
    r.body:SetPoint("TOPLEFT", r, "TOPLEFT", 54, -30)
    Quiet("SetJustifyV", r.body.SetJustifyV, r.body, "TOP")
    Quiet("SetSpacing", r.body.SetSpacing, r.body, 2)
    -- actions under the text: like, reply
    local like = CreateFrame("Button", nil, r)
    like:SetSize(44, 22)
    like:SetPoint("TOPLEFT", r.body, "BOTTOMLEFT", -4, -6)
    r.heart = K.Icon(like, "heart", 15, C.text2, 1)
    r.heart:SetPoint("LEFT", like, "LEFT", 4, 0)
    r.likes = K.Text(like, SIZE.small, C.text2, "regular")
    r.likes:SetPoint("LEFT", r.heart, "RIGHT", 5, 0)
    like:SetScript("OnClick", function()
        local p = r.post
        if not p then return end
        if p.mesh then
            -- a heart on a mesh yell is a vote; the count is the yell's upvotes
            if not meshOn() or type(p.id) ~= "string" then return end
            local score = mesh.Vote(p.id, p.myVote == 1 and 0 or 1)
            if type(score) == "table" then
                p.up = Z.Num(score.up) or p.up
                p.myVote = Z.Num(score.myVote) or p.myVote
            end
        else
            p.liked = not p.liked
        end
        paintLike(r)
        K.Tween(r.heart, "pop", 1.35, 1, 0.18, function(v) r.heart:SetSize(15 * v, 15 * v) end)
    end)
    r.like = like
    local reply = CreateFrame("Button", nil, r)
    reply:SetSize(30, 22)
    reply:SetPoint("LEFT", like, "RIGHT", 16, 0)
    local ri = K.Icon(reply, "reply", 15, C.text2, 1)
    ri:SetPoint("LEFT", reply, "LEFT", 4, 0)
    reply:SetScript("OnClick", function()
        local p = r.post
        if not canWhisper(p) then return end
        whisper(p.who)
    end)
    r.reply = reply
    r.line = K.Divider(r)
    r.line:SetPoint("BOTTOMLEFT", r, "BOTTOMLEFT", 0, 0); r.line:SetPoint("RIGHT", r, "RIGHT", 0, 0)
    ui.rows[i] = r
    return r
end

local function bodyHeight(fs, text)
    local ok, h = pcall(fs.GetStringHeight, fs)
    if ok and type(h) == "number" and h > 0 then return h end
    return ceil(#text * 6.4 / BODY_W) * 17          -- no measuring here: estimate
end

-- "all" shows chat and mesh rows; "mesh" only mesh yells; the others one chat group
local function matches(p) return filter == "all" or p.group == filter end

-- mesh yells from the last WINDOW, newest first (empty when the mesh is off or not there). Cached until a
-- mesh post/vote/delete/mute, the 20 s refresh, a filter change, the setting, a send or the app opening.
local NONE = {}
local function meshPosts()
    if not meshOn() then ui.meshRows = nil; return NONE end
    if not (filter == "all" or filter == "mesh") then return NONE end
    if ui.meshRows then return ui.meshRows end
    local list = mesh.QueryPosts({ since = serverNow() - WINDOW, sort = "new", limit = SHOWN })
    local out = {}
    if type(list) == "table" then
        for _, v in ipairs(list) do
            if type(v) == "table" and type(v.id) == "string" then out[#out + 1] = meshRow(v) end
        end
    end
    ui.meshRows = out
    ui.meshQueries = (ui.meshQueries or 0) + 1
    return out
end

function Y.Render()
    if not ui.content then return end
    dirty = false
    local y, n = 0, 0
    -- merge chat (newest index first, by .st) with mesh yells (newest first, by .ts)
    local mrows, mi, ci = meshPosts(), 1, #posts
    while n < SHOWN do
        while ci >= 1 and not matches(posts[ci]) do ci = ci - 1 end
        local cp, mp = posts[ci], mrows[mi]
        local p
        if cp and (not mp or (cp.st or 0) >= mp.ts) then p = cp; ci = ci - 1
        elseif mp then p = mp; mi = mi + 1
        else break end
        n = n + 1
        local r = ui.rows[n] or newRow(n)
        r.post = p
        K.Tint(r.avatar, p.color, 1)
        r.initial:SetText(string.upper(string.sub(p.who, 1, 1)))
        r.name:SetText(p.who)
        local checked = (p.npc or p.verified) and true or false
        r.check:SetShown(checked)
        r.meta:ClearAllPoints()
        r.meta:SetPoint("LEFT", checked and r.check or r.name, "RIGHT", 4, 0)
        r.meta:SetText("· " .. p.topic .. " · " .. ago(p.t) .. ((p.times or 1) > 1 and ("  ×" .. p.times) or ""))
        r.body:SetText(p.text)
        r.reply:SetShown(canWhisper(p))
        paintLike(r)
        local h = 30 + bodyHeight(r.body, p.text) + 36
        r:SetHeight(h)
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", ui.content, "TOPLEFT", 0, y)
        r:Show()
        y = y - h
    end
    for i = n + 1, #ui.rows do ui.rows[i]:Hide(); ui.rows[i].post = nil end
    ui.content.SetContentHeight(-y + 20)
    ui.empty:SetShown(n == 0)
    ui.shown = n
    if ui.content.offset <= 4 then pending = 0 end
    ui.fresh:SetShown(pending > 0)
    if pending > 0 then ui.freshText:SetText(pending .. (pending == 1 and " new post" or " new posts")) end
end

local function setFilter(f)
    if f == "mesh" and not meshUI() then f = "all" end
    filter = f
    meshStale()
    for id, chip in pairs(ui.chips) do chip:SetSelected(id == f) end
    pending = 0
    if ui.content then ui.content.Reset() end
    Y.Render()
end

-------------------------------------------------------------------------------
--  The mesh: sending
-------------------------------------------------------------------------------
local function setStatus(text, color)
    ui.statusText = text or ""
    if ui.status then
        ui.status:SetText(ui.statusText)
        K.Color(ui.status, color or C.text2)
    end
end

-- our posts + known apps' posts in the last TTL (replies and apps we do not know are not counted)
local function globalUsed(me, nowS)
    local n = 0
    for _, app in ipairs(KNOWN_APPS) do
        local list = A.QueryPosts({ app = app, author = me, since = nowS - TTL, sort = "new", limit = GLOBAL + 1 })
        if type(list) == "table" then n = n + #list end
    end
    return n
end
local function quotaNote(n)
    if n < GLOBAL_WARN then return nil end
    return "Near the mesh limit: " .. n .. "/" .. GLOBAL .. " posts in " .. floor(TTL / 86400) .. " days"
end
-- recomputed when the app opens, the mesh comes up and after a send (not on every repaint)
local function checkQuota()
    local me = meshOn() and myAuthor()
    ui.quotaNote = me and quotaNote(globalUsed(me, serverNow())) or nil
end

-- the composer's state line: why sending would not work right now, else the last send's problem, else a
-- warning about the mesh-wide limit
local function composerStatus()
    if not mesh then
        if not meshFailed and not A.IsReady() then return "Connecting to mesh…", C.text2 end
        return ""
    end
    if not A.IsEnabled() then return "Mesh paused (/aznet on)", C.amber end
    if ui.waitUntil then
        local left = ceil(ui.waitUntil - serverNow())
        if left > 0 then return "Wait " .. left .. "s", C.amber end
        ui.waitUntil = nil
    end
    if ui.note then return ui.note, ui.noteColor end
    if ui.quotaNote then return ui.quotaNote, C.amber end
    return ""
end

local function refreshComposer()
    local row = ui.composer
    if row then
        row:SetShown(meshUI())
        local live = meshOn() and A.IsEnabled()
        Quiet("SetAlpha", ui.input.SetAlpha, ui.input, live and 1 or 0.5)
        Quiet("SetAlpha", ui.sendBtn.SetAlpha, ui.sendBtn, live and 1 or 0.5)
    end
    if not A then return end
    setStatus(composerStatus())
end

-- #tags in the text, as slugs: unique, at most 5
local function tagsOf(body)
    local tags, seen = {}, {}
    for t in string.gmatch(body, "#([%w_%-]+)") do
        local s = A.SanitizeSlug(t, 20)
        if s ~= "" and not seen[s] then
            seen[s] = true
            tags[#tags + 1] = s
            if #tags >= 5 then break end
        end
    end
    return tags
end

-- shows why a send failed; `keep` messages stay until the next send or until the user types
local function fail(msg, color, keep)
    color = color or C.amber
    if keep then ui.note, ui.noteColor = msg, color end
    setStatus(msg, color)
    return nil, msg
end

-- Publishes a yell the user wrote. Returns the PostView, or nil and the reason (also shown in the composer).
-- Checks, in order: mesh on, AzNet enabled, text, cooldown, Yell budget, mesh-wide limit.
function Y.Send(text)
    if not A or meshFailed then return fail("The mesh is not available") end
    if db().mesh == false then return fail("Mesh is off in Settings") end
    if not mesh then return fail("Connecting to mesh…", C.text2) end
    if not A.IsEnabled() then return fail("Mesh paused (/aznet on)") end
    local body = A.SanitizeText(type(text) == "string" and text or "", MAX_LEN, false)
    if body == "" then return fail("Write something to yell", C.text2, true) end
    local me = myAuthor()
    if not me then return fail("Connecting to mesh…", C.text2) end
    local nowS = serverNow()
    local mine = mesh.QueryPosts({ author = me, since = nowS - TTL, sort = "new", limit = BUDGET + 1 })
    mine = type(mine) == "table" and mine or {}
    local last = mine[1] and Z.Num(mine[1].ts)
    if last and nowS - last < COOLDOWN then
        ui.waitUntil = last + COOLDOWN
        return fail("Wait " .. ceil(last + COOLDOWN - nowS) .. "s")
    end
    if #mine >= BUDGET then return fail("Yell budget used — frees up as old yells expire", nil, true) end
    local used = globalUsed(me, nowS)
    if used >= GLOBAL then
        return fail("Mesh limit reached: " .. used .. "/" .. GLOBAL .. " posts in " .. floor(TTL / 86400) .. " days", nil, true)
    end
    local view, err = mesh.PublishPost({ board = "world", title = "", body = body, tags = tagsOf(body) })
    if not view then
        if err == "not_ready" then return fail("Connecting to mesh…", C.text2) end
        return fail(tostring(err), nil, true)
    end
    ui.waitUntil, ui.note = nil, nil
    ui.quotaNote = quotaNote(used + 1)
    setStatus(composerStatus())
    if ui.input then ui.input:SetText(""); ui.input:Blur() end
    pending = 0
    meshStale()
    if ui.content then ui.content.Reset() end
    Y.Render()
    return view
end

-------------------------------------------------------------------------------
--  Layout: chips, the composer, the feed
-------------------------------------------------------------------------------
-- places the chips (wrapped when the Mesh chip makes them too wide), the composer, the feed and its pill
local function layout()
    local body, top, width = ui.body, ui.top, ui.width
    if not body then return end
    local showMesh = ui.chips.mesh ~= nil and meshUI()
    local x, y = 14, top
    for _, chip in ipairs(ui.chipList) do
        if chip == ui.chips.mesh and not showMesh then
            chip:Hide()
        else
            local cw = Z.Num(chip:GetWidth()) or 60
            if showMesh and x > 14 and x + cw > width - 14 then x = 14; y = y - 30 end
            chip:ClearAllPoints()
            chip:SetPoint("TOPLEFT", body, "TOPLEFT", x, y)
            chip:Show()
            x = x + cw + 6
        end
    end
    local below = y - 36                      -- under the chips: v0.1 put the feed here
    if ui.composer then
        ui.composer:ClearAllPoints()
        ui.composer:SetPoint("TOPLEFT", body, "TOPLEFT", 14, below)
        ui.composer:SetShown(showMesh)
        if showMesh then below = below - 52 end
    end
    ui.view:ClearAllPoints()
    ui.view:SetPoint("TOPLEFT", body, "TOPLEFT", 0, below)
    ui.view:SetPoint("BOTTOMRIGHT", body, "BOTTOMRIGHT", 0, 0)
    ui.fresh:ClearAllPoints()
    ui.fresh:SetPoint("TOP", body, "TOP", 0, below - 8)
    ui.emptyHint:SetText(showMesh and "Posts show up as people talk in channels, in your guild and around you, and as players yell to the mesh."
        or "Posts show up as people talk in channels, in your guild and around you. Try a city.")
    if filter == "mesh" and not showMesh then setFilter("all") end
end

-- the mesh came up, went away or was switched in Settings
local function meshChanged()
    meshStale()
    checkQuota()
    layout()
    refreshComposer()
    if ui.content then Y.Render() end
end

-------------------------------------------------------------------------------
--  The app
-------------------------------------------------------------------------------
local FILTERS = { { "all", "For you" }, { "channels", "Channels" }, { "guild", "Guild" }, { "nearby", "Nearby" } }
if A then FILTERS[#FILTERS + 1] = { "mesh", "Mesh" } end

local settings = {
    { "Yell: posts from NPCs", function() return db().npcs ~= false end, function(v) db().npcs = v end },
    { "Yell: what people say nearby", function() return db().nearby ~= false end, function(v) db().nearby = v end },
}
if A then
    settings[#settings + 1] = { "Yell: post & read on the AzNet mesh", function() return db().mesh ~= false end,
        function(v) db().mesh = v and true or false; meshChanged() end }
end

Z.RegisterApp({
    id = "yell", name = "Yell", glyph = "megaphone", color = PURPLE, order = 20,
    Build = function(page, body, width)
        local _, y = Z.Title(body, "Yell")
        ui.body, ui.top, ui.width, ui.chipList = body, y, width, {}
        local x = 14
        for _, f in ipairs(FILTERS) do
            local chip = K.Chip(body, f[2], { height = 26, onClick = function() setFilter(f[1]) end })
            chip:SetPoint("TOPLEFT", body, "TOPLEFT", x, y)
            x = x + chip:GetWidth() + 6
            ui.chips[f[1]] = chip
            ui.chipList[#ui.chipList + 1] = chip
        end
        ui.chips.all:SetSelected(true)
        local view, content = Z.Scroller(body, y - 36, 0)
        ui.view, ui.content = view, content
        -- nothing to show
        ui.empty = CreateFrame("Frame", nil, body)
        ui.empty:SetSize(width - 40, 120)
        ui.empty:SetPoint("TOP", body, "TOP", 0, -190)
        local ei = K.Icon(ui.empty, "megaphone", 40, C.text2, 0.7)
        ei:SetPoint("TOP", ui.empty, "TOP", 0, 0)
        local et = K.Text(ui.empty, 15, C.text, "medium", { justify = "CENTER" })
        et:SetPoint("TOP", ei, "BOTTOM", 0, -12); et:SetText("It's quiet. Too quiet.")
        local es = K.Text(ui.empty, SIZE.small, C.text2, "regular", { justify = "CENTER", wrap = true, width = width - 60 })
        es:SetPoint("TOP", et, "BOTTOM", 0, -6)
        es:SetText("Posts show up as people talk in channels, in your guild and around you. Try a city.")
        ui.emptyHint = es
        -- "3 new posts": shown when posts arrive while you are scrolled down
        local fresh = CreateFrame("Button", nil, body)
        fresh:SetSize(120, 28)
        fresh:SetPoint("TOP", body, "TOP", 0, y - 44)
        local okL, lvl = Quiet("GetFrameLevel", body.GetFrameLevel, body)
        Quiet("SetFrameLevel", fresh.SetFrameLevel, fresh, (okL and Z.Num(lvl) or 1) + 30)
        local fb = K.PillShape(fresh, 28, "BACKGROUND", 0); K.Tint(fb, PURPLE, 1)
        local fi = K.Icon(fresh, "arrow-up", 13, C.white, 1)
        fi:SetPoint("LEFT", fresh, "LEFT", 10, 0)
        ui.freshText = K.Text(fresh, SIZE.small, C.white, "medium")
        ui.freshText:SetPoint("LEFT", fi, "RIGHT", 5, 0)
        fresh:SetScript("OnClick", function() pending = 0; content.Reset(); Y.Render() end)
        fresh:Hide()
        ui.fresh = fresh
        -- the composer: only with AzNet. Without it the page is exactly the chat-only feed.
        if A then
            local row = CreateFrame("Frame", nil, body)
            row:SetSize(width - 28, 48)
            ui.input = K.Input(row, { width = width - 28 - 58, height = 30, maxLetters = MAX_LEN,
                placeholder = "Yell to the mesh…  #tags", onEnter = function(text) Y.Send(text) end,
                onChanged = function(_, user) if user and ui.note then ui.note = nil; refreshComposer() end end })
            ui.input:SetPoint("TOPLEFT", row, "TOPLEFT", 0, 0)
            ui.sendBtn = K.Button(row, "Yell", "primary", { height = 30, onClick = function() Y.Send(ui.input:GetText()) end })
            ui.sendBtn:SetWidth(52)
            ui.sendBtn:SetPoint("TOPRIGHT", row, "TOPRIGHT", 0, 0)
            ui.status = K.Text(row, SIZE.label, C.text2, "regular", { width = width - 32 })
            ui.status:SetPoint("TOPLEFT", row, "TOPLEFT", 4, -35)
            ui.status:SetText(ui.statusText or "")
            ui.composer = row
            layout()
            refreshComposer()
        end
        -- new posts land twice a second at most; times ("2m") refresh every 20 s
        local acc, slow = 0, 0
        page:HookScript("OnUpdate", function(_, dt)
            acc, slow = acc + (dt or 0), slow + (dt or 0)
            if acc < 0.5 then return end
            acc = 0
            if ui.composer then refreshComposer() end
            if slow >= 20 then slow = 0; dirty = true; meshStale() end
            if not dirty then return end
            if content.offset > 4 then           -- reading further down: do not move the page under the reader
                dirty = false
                ui.fresh:SetShown(pending > 0)
                if pending > 0 then ui.freshText:SetText(pending .. (pending == 1 and " new post" or " new posts")) end
            else
                Y.Render()
            end
        end)
    end,
    OnShow = function()
        unread, pending = 0, 0
        if ui.content then ui.content.Reset() end
        meshStale()
        if ui.composer then checkQuota(); refreshComposer() end
        Y.Render()
    end,
    OnHide = function()
        if ui.input then ui.input:Blur() end
    end,
    settings = settings,
})

-------------------------------------------------------------------------------
--  Joining the mesh (AzNet runs this at PLAYER_LOGIN, or at once if it is already up)
-------------------------------------------------------------------------------
if A then
    A.OnReady(function()
        local h, err = A.RegisterApp({ id = APP_ID, name = "Yell", version = 2, boards = { "world" } })
        if not h then
            meshFailed = true
            Z.failures["app yell mesh"] = Z.failures["app yell mesh"] or tostring(err)
            meshChanged()
            return
        end
        mesh = h
        myId = A.Identity()
        mesh.On("post", onMeshPost)
        mesh.On("vote", markDirty)
        mesh.On("delete", markDirty)
        A.On("mute", markDirty)
        dirty = true
        meshChanged()
    end)
end

-- for tests
function Y.State()
    local out = { posts = #posts, shown = ui.shown or 0, filter = filter, unread = unread, pending = pending, rows = {},
        mesh = meshOn(), status = ui.statusText or "", meshQueries = ui.meshQueries or 0 }
    for i = 1, ui.shown or 0 do
        local r = ui.rows[i]
        local p = r.post or {}
        out.rows[i] = { who = r.name:GetText(), meta = r.meta:GetText(), text = r.body:GetText(),
            mesh = p.mesh and true or false, id = p.id, likes = r.likes:GetText(), reply = r.reply:IsShown() }
    end
    return out
end
Y.SetFilter = setFilter
Y.UI = ui

local events = CreateFrame("Frame")
for e in pairs(SOURCES) do pcall(events.RegisterEvent, events, e) end
events:SetScript("OnEvent", function(_, e, ...)
    local ok, err = pcall(Y.Add, e, ...)
    if not ok then Z.failures["app yell collect"] = Z.failures["app yell collect"] or tostring(err) end
end)
