-------------------------------------------------------------------------------
--  iZeroth: Yell - something to scroll while the zeppelin is late.
--  Public chatter (Trade, General and other channels, guild, what people and
--  NPCs say and yell near you, achievements) laid out as a feed of posts:
--  newest on top, a like you can leave, a reply that starts a whisper.
--  Nothing is sent anywhere and nothing is saved; it only re-draws chat the
--  game already showed you. Whispers, party and raid chat are never included.
--  Built only on the iZeroth app interface (iZeroth\SDK.md).
-------------------------------------------------------------------------------
if not (type(iZeroth) == "table" and iZeroth.RegisterApp) then return end
local Z, K = iZeroth, iZeroth.Kit
local C, SIZE = K.C, K.SIZE
local Quiet, IsSecret = Z.Quiet, Z.IsSecret
local floor, ceil, max = math.floor, math.ceil, math.max

local Y = {}
iZerothYell = Y

local KEEP, SHOWN = 300, 80          -- posts remembered, posts laid out
local BODY_W = Z.SW - 54 - 14        -- text column right of the avatar
local PURPLE = Z.Rgb("8B5CF6")
local posts = {}                     -- oldest first
local nextId, unread, pending = 0, 0, 0
local filter = "all"
local ui = { rows = {}, chips = {} }
local dirty = false

local function db()
    if type(iZerothYellDB) ~= "table" then iZerothYellDB = {} end
    return iZerothYellDB
end
local function now() return GetTime and GetTime() or 0 end
local function onScreen() return Z.IsShown() and Z.App() == "yell" end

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
            if onScreen() then dirty = true end
            return p
        end
    end
    nextId = nextId + 1
    local p = { id = nextId, who = who, text = text, topic = topic, group = src[1], npc = src.npc, t = now(),
        color = (not src.npc and classColor(guid)) or nameColor(who) }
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
    K.Tint(row.heart, p and p.liked and Z.RED or C.text2, 1)
    row.likes:SetText(p and p.liked and "1" or "")
    K.Color(row.likes, p and p.liked and Z.RED or C.text2)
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
        if not r.post then return end
        r.post.liked = not r.post.liked
        paintLike(r)
        K.Tween(r.heart, "pop", 1.35, 1, 0.18, function(v) r.heart:SetSize(15 * v, 15 * v) end)
    end)
    local reply = CreateFrame("Button", nil, r)
    reply:SetSize(30, 22)
    reply:SetPoint("LEFT", like, "RIGHT", 16, 0)
    local ri = K.Icon(reply, "reply", 15, C.text2, 1)
    ri:SetPoint("LEFT", reply, "LEFT", 4, 0)
    reply:SetScript("OnClick", function()
        local p = r.post
        if not p or p.npc then return end
        Quiet("ChatFrame_OpenChat", ChatFrame_OpenChat, "/w " .. p.who .. " ")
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

local function matches(p) return filter == "all" or p.group == filter end

function Y.Render()
    if not ui.content then return end
    dirty = false
    local y, n = 0, 0
    for i = #posts, 1, -1 do
        local p = posts[i]
        if matches(p) then
            n = n + 1
            local r = ui.rows[n] or newRow(n)
            r.post = p
            K.Tint(r.avatar, p.color, 1)
            r.initial:SetText(string.upper(string.sub(p.who, 1, 1)))
            r.name:SetText(p.who)
            r.check:SetShown(p.npc and true or false)
            r.meta:ClearAllPoints()
            r.meta:SetPoint("LEFT", p.npc and r.check or r.name, "RIGHT", 4, 0)
            r.meta:SetText("· " .. p.topic .. " · " .. ago(p.t) .. ((p.times or 1) > 1 and ("  ×" .. p.times) or ""))
            r.body:SetText(p.text)
            r.reply:SetShown(not p.npc)
            paintLike(r)
            local h = 30 + bodyHeight(r.body, p.text) + 36
            r:SetHeight(h)
            r:ClearAllPoints()
            r:SetPoint("TOPLEFT", ui.content, "TOPLEFT", 0, y)
            r:Show()
            y = y - h
            if n >= SHOWN then break end
        end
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
    filter = f
    for id, chip in pairs(ui.chips) do chip:SetSelected(id == f) end
    pending = 0
    if ui.content then ui.content.Reset() end
    Y.Render()
end

-------------------------------------------------------------------------------
--  The app
-------------------------------------------------------------------------------
Z.RegisterApp({
    id = "yell", name = "Yell", glyph = "megaphone", color = PURPLE, order = 20,
    Build = function(page, body, width)
        local _, y = Z.Title(body, "Yell")
        local x = 14
        for _, f in ipairs({ { "all", "For you" }, { "channels", "Channels" }, { "guild", "Guild" }, { "nearby", "Nearby" } }) do
            local chip = K.Chip(body, f[2], { height = 26, onClick = function() setFilter(f[1]) end })
            chip:SetPoint("TOPLEFT", body, "TOPLEFT", x, y)
            x = x + chip:GetWidth() + 6
            ui.chips[f[1]] = chip
        end
        ui.chips.all:SetSelected(true)
        local _, content = Z.Scroller(body, y - 36, 0)
        ui.content = content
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
        -- new posts land twice a second at most; times ("2m") refresh every 20 s
        local acc, slow = 0, 0
        page:HookScript("OnUpdate", function(_, dt)
            acc, slow = acc + (dt or 0), slow + (dt or 0)
            if acc < 0.5 then return end
            acc = 0
            if slow >= 20 then slow = 0; dirty = true end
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
        Y.Render()
    end,
    settings = {
        { "Yell: posts from NPCs", function() return db().npcs ~= false end, function(v) db().npcs = v end },
        { "Yell: what people say nearby", function() return db().nearby ~= false end, function(v) db().nearby = v end },
    },
})

-- for tests
function Y.State()
    local out = { posts = #posts, shown = ui.shown or 0, filter = filter, unread = unread, pending = pending, rows = {} }
    for i = 1, ui.shown or 0 do
        local r = ui.rows[i]
        out.rows[i] = { who = r.name:GetText(), meta = r.meta:GetText(), text = r.body:GetText() }
    end
    return out
end
Y.SetFilter = setFilter

local events = CreateFrame("Frame")
for e in pairs(SOURCES) do pcall(events.RegisterEvent, events, e) end
events:SetScript("OnEvent", function(_, e, ...)
    local ok, err = pcall(Y.Add, e, ...)
    if not ok then Z.failures["app yell collect"] = Z.failures["app yell collect"] or tostring(err) end
end)
