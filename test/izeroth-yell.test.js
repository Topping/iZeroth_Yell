'use strict';
// iZeroth_Yell tests, run against the repo checkouts ../iZeroth and ../AzNet (never the live AddOns folder).
//   (a) no AzNet: chat becomes a feed exactly as in v0.1 (ported from Transit's tools/test/izeroth-yell.test.js)
//   (b) the mesh: a phone node "Tester" (iZeroth + AzNet + Yell) and an AzNet-only node "Thrall" in one guild
//   (c) RegisterApp refused (another addon took the "yell" id): Yell falls back to the chat-only feed
//   (d) sync backfill: an old yell that arrives late shows in the feed without raising the badge
//   (e) the mesh-wide post limit (QUOTA_UNVERIFIED_GLOBAL) across the apps Yell knows
//   (f) two-part "First Last" names: whisper through SendTell, or no reply button
const { describe, test, before, after } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const { createWorld, healthOf, H, IZEROTH_DIR, ADDON_DIR } = require('./mesh-world');

const YELL_LUA = fs.readFileSync(path.join(ADDON_DIR, 'Yell.lua'), 'utf8');

function assertHealthy(node, allowZ = []) {
  const h = healthOf(node);
  const log = (h.log || []).join('\n');
  assert.ok(!/error/i.test(log), `[${node.name}] a Lua error was printed:\n${log}`);
  assert.deepEqual(h.z.filter((k) => !allowZ.some((re) => re.test(k))), [], `[${node.name}] iZeroth app failures`);
  assert.deepEqual(h.a, [], `[${node.name}] AzNet listener/ready failures`);
}

// ---------------------------------------------------------------------------------------------------------
describe('static checks', () => {
  test('Yell.lua compiles', () => {
    const { lua, lauxlib, to_luastring } = H.fengari;
    const L = lauxlib.luaL_newstate();
    const st = lauxlib.luaL_loadbuffer(L, to_luastring(YELL_LUA), null, to_luastring('@Yell.lua'));
    assert.equal(st, lua.LUA_OK, st === lua.LUA_OK ? '' : lua.lua_tojsstring(L, -1));
  });

  test('Yell.lua uses only the public AzNet SDK', () => {
    const m = YELL_LUA.match(/\b(A|AzNet)\.(Store|Wire|Crypto|Sync|DB|RealmDB|Emit|Quiet)\b/g);
    assert.equal(m, null, 'internal AzNet access: ' + m);
  });

  test('Lua 5.1 syntax only (no 5.2+ operators or goto)', () => {
    const code = YELL_LUA.replace(/--.*$/gm, '').replace(/"(?:[^"\\]|\\.)*"/g, '""');
    assert.ok(!/\/\/|\bgoto\b|::\w+::|[^~=<>]~[^=]|<<|>>/.test(code), 'Lua 5.2+ syntax found');
  });
});

// ---------------------------------------------------------------------------------------------------------
describe('(a) iZeroth + Yell without AzNet', () => {
  test('chat becomes a feed', () => {
    const w = createWorld();
    const h = w.addNode('Tester', { phone: true, aznet: false, addons: ['Yell.lua'] });
    h.exec(`
      local function ticks(n) for i = 1, n do __tick(0.05) end end
      __fire("PLAYER_LOGIN")
      ticks(5)
      local Z, Y = iZeroth, iZerothYell
      __out = {}
      __out.noAzNet = AzNet == nil
      __fire("CHAT_MSG_CHANNEL", "WTS [Arcanite Bar] 40g", "Goldie-Realm", "", "2. Trade - City", "", "", 0, 2, "Trade - City", 0, 1, "Player-1")
      __fire("CHAT_MSG_CHANNEL", "WTS [Arcanite Bar] 40g", "Goldie-Realm", "", "2. Trade - City", "", "", 0, 2, "Trade - City", 0, 2, "Player-1")
      __fire("CHAT_MSG_GUILD", "anyone for UBRS?", "Tanky", "", "", "", "", 0, 0, "", 0, 3, "Player-2")
      __fire("CHAT_MSG_MONSTER_YELL", "You are not prepared!", "Illidan", "", "", "", "", 0, 0, "", 0, 4)
      __fire("CHAT_MSG_WHISPER", "secret", "Spy", "", "", "", "", 0, 0, "", 0, 5, "Player-3")
      __out.before = Y.State()
      Z.SetMode(true); ticks(10)
      __out.apps = {}
      for i, a in ipairs(Z.Apps()) do __out.apps[i] = a.id end
      __script(Z.AppButton("yell"), "OnClick"); ticks(10)
      __out.open = Y.State()
      __out.app = Z.App()
      __out.composer = Y.UI.composer == nil
      __out.meshChip = Y.UI.chips.mesh == nil
      __out.settingsCount = #Z.GetApp("yell").settings
      __out.send = __result(Y.Send("hello"))
      Y.SetFilter("guild")
      __out.guild = Y.State()
      Y.SetFilter("mesh")
      __out.meshFilter = Y.State().filter
      Y.SetFilter("all")
      -- the heart on a chat post is a local toggle
      __script(Y.UI.rows[1].like, "OnClick")
      __out.liked = Y.State().rows[1].likes
      __script(Y.UI.rows[1].like, "OnClick")
      __out.unliked = Y.State().rows[1].likes
      Z.Open("settings"); ticks(10)
      __out.settings = Z.App()
      -- gestures: drag the Yell feed up, then swipe up from the home bar
      for i = 1, 40 do __fire("CHAT_MSG_GUILD", "post number " .. i .. " with enough words to take some room in the feed", "Tanky", "", "", "", "", 0, 0, "", 0, 10 + i, "Player-2") end
      Z.Open("yell"); ticks(12)
      local sc = Z.scrollers[1]            -- Yell was built first
      local cx, cy, downNow = 500, 400, false
      function GetCursorPosition() return cx, cy end
      function IsMouseButtonDown() return downNow end
      local hot = { [sc.view] = true, [Z.Screen()] = true }
      local function point(set) hot = set end
      local mt = getmetatable(sc.view)
      local index = mt.__index
      mt.__index = function(t, k)
        if k == "IsMouseOver" then return function(self) return hot[self] or false end end
        if k == "IsVisible" then return function() return true end end
        if k == "GetLeft" then return function() return 100 end end
        return index(t, k)
      end
      downNow = true; ticks(1)
      for i = 1, 6 do cy = cy + 20; ticks(1) end
      __out.dragged = sc.content.offset
      downNow = false; ticks(1)
      ticks(10)
      __out.coasted = sc.content.offset
      point({ [Z.HomeButton()] = true, [Z.Screen()] = true })
      cy = 100; downNow = true; ticks(1)
      for i = 1, 4 do cy = cy + 15; ticks(1) end
      downNow = false; ticks(8)
      __out.swipedHome = Z.App()
      __out.gestureFail = Z.failures["gestures"]
      local used = {}
      for k in pairs(Z.Kit.used) do used[#used + 1] = k end
      __out.used = used
    `);
    const o = h.json('__out');
    assertHealthy(h);
    assert.ok(o.noAzNet);
    assert.equal(o.before.posts, 3, 'three posts: the repeat counts up, the whisper is ignored');
    assert.equal(o.before.unread, 3);
    assert.equal(o.before.mesh, false, 'no mesh without AzNet');
    assert.deepEqual(o.apps, ['yell', 'settings'], 'iZeroth works without Transit');
    assert.equal(o.app, 'yell');
    assert.equal(o.open.shown, 3);
    assert.equal(o.open.rows[0].who, 'Illidan', 'newest first');
    assert.match(o.open.rows[2].meta, /Trade .*×2/, 'trade spam counts up: ' + o.open.rows[2].meta);
    assert.equal(o.open.rows[2].who, 'Goldie', 'realm stripped');
    assert.equal(o.open.rows[2].mesh, false);
    assert.equal(o.open.unread, 0, 'opening clears unread');
    assert.equal(o.open.mesh, false);
    assert.ok(o.composer, 'no composer without AzNet');
    assert.ok(o.meshChip, 'no Mesh chip without AzNet');
    assert.equal(o.settingsCount, 2, 'only the v0.1 settings');
    assert.equal(o.send.ok, false, 'Y.Send refuses without AzNet');
    assert.equal(o.guild.shown, 1);
    assert.equal(o.meshFilter, 'all', 'no mesh filter without AzNet');
    assert.equal(o.liked, '1');
    assert.equal(o.unliked, '');
    assert.equal(o.settings, 'settings');
    assert.equal(o.gestureFail, undefined, 'gesture error: ' + o.gestureFail);
    assert.ok(o.dragged > 100, 'a drag scrolls the feed: ' + o.dragged);
    assert.ok(o.coasted > o.dragged, 'and it coasts after release: ' + o.coasted);
    assert.equal(o.swipedHome, 'home', 'swiping up from the home bar goes home');
    for (const name of o.used) assert.ok(fs.existsSync(path.join(IZEROTH_DIR, 'Media', name + '.tga')), 'missing iZeroth Media\\' + name + '.tga');
  });
});

// ---------------------------------------------------------------------------------------------------------
describe('(b) Yell on the AzNet mesh', () => {
  let w, A, B, thrallPost;
  const state = () => A.json('iZerothYell.State()');
  const meshRows = (s) => s.rows.filter((r) => r.mesh);
  const ticksA = (n) => A.exec(`for i = 1, ${n} do __tick(0.05) end`);

  before(() => {
    w = createWorld();
    A = w.addNode('Tester', { phone: true, addons: ['Yell.lua'] });
    B = w.addNode('Thrall');
  });
  after(() => {
    assertHealthy(A);
    assertHealthy(B);
  });

  test('1. before login: no mesh yet, the composer waits, AzNetDB untouched', () => {
    const o = A.json(`(function()
      local Y, Z = iZerothYell, iZeroth
      local db0 = __json(AzNetDB)
      local out = { state = Y.State(), ready = AzNet.IsReady() }
      out.built = Z.EnsureApp("yell")
      out.hasComposer = Y.UI.composer ~= nil
      out.status = Y.State().status
      out.send = __result(Y.Send("too early"))
      out.settingsCount = #Z.GetApp("yell").settings
      out.meshSetting = Z.GetApp("yell").settings[3][2]()
      out.db = __json(AzNetDB) == db0
      return out
    end)()`);
    assert.equal(o.ready, false);
    assert.equal(o.state.mesh, false);
    assert.equal(o.built, true);
    assert.ok(o.hasComposer, 'AzNet present: the composer is built');
    assert.match(o.status, /Connecting to mesh/);
    assert.equal(o.send.ok, false);
    assert.match(o.send.err, /Connecting to mesh/);
    assert.equal(o.settingsCount, 3, 'the mesh setting is added');
    assert.equal(o.meshSetting, true);
    assert.ok(o.db, 'Yell changed AzNetDB before PLAYER_LOGIN');
    assertHealthy(A);
  });

  test('2. after login: Yell is on the mesh', () => {
    A.login(); B.login();
    w.tickAll(10);
    const s = state();
    assert.equal(s.mesh, true);
    assert.equal(s.status, '', 'connecting status cleared');
    assert.equal(A.exec('return iZerothYell.UI.composer:IsShown()'), true);
    assertHealthy(A); assertHealthy(B);
  });

  test('3. scraped chat is never published', () => {
    A.exec(`
      __fire("CHAT_MSG_CHANNEL", "WTS Xyzzyquux Bar 40g", "Goldie", "", "2. Trade - City", "", "", 0, 2, "Trade - City", 0, 1, "Player-1")
      __fire("CHAT_MSG_GUILD", "Xyzzyquux anyone for UBRS?", "Tanky", "", "", "", "", 0, 0, "", 0, 3, "Player-2")
      __fire("CHAT_MSG_YELL", "Xyzzyquux help at the bridge", "Shouty", "", "", "", "", 0, 0, "", 0, 4, "Player-4")
      __fire("CHAT_MSG_SAY", "Xyzzyquux hello there", "Talky", "", "", "", "", 0, 0, "", 0, 5, "Player-5")
    `);
    w.tickAll(30);
    assert.equal(state().posts, 4, 'chat collected locally');
    assert.deepEqual(B.json('AzNet.QueryPosts({ app = "yell" })'), [], 'Thrall saw no yell');
    assert.deepEqual(A.json('AzNet.QueryPosts({ app = "yell" })'), [], 'nothing published locally either');
    assert.ok(!w.wireLog.some((m) => m.text.includes('Xyzzyquux')), 'chat text went over the wire');
    assertHealthy(A); assertHealthy(B);
  });

  test('4. an inbound yell: badge while hidden, a mesh row once open, the Mesh filter', () => {
    A.exec('iZeroth.SetMode(true); iZeroth.Hide()');
    const before = state().unread;
    const v = B.json('AzNet.PublishPost({ app = "yell", board = "world", body = "anyone for UBRS? #lfg", tags = { "lfg" } })');
    assert.ok(v && v.id, 'Thrall published');
    thrallPost = v.id;
    w.tickAll(90);
    const hidden = state();
    assert.equal(hidden.unread, before + 1, 'unread +1 while the phone is away');
    assert.equal(A.json('iZeroth.GetApp("yell").badge'), before + 1, 'badge shows it');
    A.exec('iZeroth.Open("yell")'); ticksA(10);
    const open = state();
    assert.equal(open.unread, 0);
    const rows = meshRows(open);
    assert.equal(rows.length, 1);
    assert.equal(rows[0].who, 'Thrall');
    assert.equal(rows[0].id, thrallPost);
    assert.equal(rows[0].text, 'anyone for UBRS? #lfg');
    assert.match(rows[0].meta, /Mesh/);
    assert.equal(open.rows[0].mesh, true, 'the newest row is the mesh yell');
    assert.equal(open.shown, 5, 'chat and mesh rows together');
    A.exec('iZerothYell.SetFilter("mesh")');
    const m = state();
    assert.equal(m.filter, 'mesh');
    assert.equal(m.shown, 1);
    assert.equal(m.rows[0].mesh, true);
    A.exec('iZerothYell.SetFilter("guild")');
    assert.equal(meshRows(state()).length, 0, 'chat filters hold no mesh rows');
    A.exec('iZerothYell.SetFilter("all")');
    assertHealthy(A); assertHealthy(B);
  });

  test('5. an outbound yell through the composer, then the cooldown', () => {
    const o = A.json(`(function()
      local Y = iZerothYell
      Y.UI.input:SetText("hello mesh #wow #Wow")
      __script(Y.UI.sendBtn, "OnClick")
      local s = Y.State()
      return { input = Y.UI.input:GetText(), status = s.status, top = s.rows[1] }
    end)()`);
    assert.equal(o.input, '', 'the input clears after a send');
    assert.equal(o.status, '');
    assert.equal(o.top.mesh, true, 'own yell at the top');
    assert.equal(o.top.who, 'Tester');
    w.tickAll(30);
    const seen = B.json('AzNet.QueryPosts({ app = "yell", author = "Tester" })');
    assert.equal(seen.length, 1, 'Thrall got the yell');
    assert.equal(seen[0].body, 'hello mesh #wow #Wow');
    assert.equal(seen[0].title, '');
    assert.equal(seen[0].board, 'world');
    assert.deepEqual(seen[0].tags, ['wow']);
    const again = A.json('__result(iZerothYell.Send("again!"))');
    assert.equal(again.ok, false, 'a second yell right away is refused');
    assert.match(state().status, /^Wait \d+s$/);
    assert.equal(B.json('AzNet.QueryPosts({ app = "yell", author = "Tester" })').length, 1);
    // Enter in the composer sends too, once the cooldown is over
    w.tickAll(61);
    const viaEnter = A.json(`(function()
      local Y = iZerothYell
      Y.UI.input:SetText("second #wow")
      __script(Y.UI.input.edit, "OnEnterPressed")
      return { input = Y.UI.input:GetText(), status = Y.State().status }
    end)()`);
    assert.equal(viaEnter.input, '');
    assert.equal(viaEnter.status, '');
    w.tickAll(30);
    assert.equal(B.json('AzNet.QueryPosts({ app = "yell", author = "Tester" })').length, 2);
    assertHealthy(A); assertHealthy(B);
  });

  test('6. a heart on a mesh yell is a vote', () => {
    const idx = state().rows.findIndex((r) => r.id === thrallPost);
    assert.ok(idx >= 0);
    A.exec(`__script(iZerothYell.UI.rows[${idx + 1}].like, "OnClick")`);
    assert.equal(state().rows[idx].likes, '1', 'the count shows at once');
    w.tickAll(30);
    assert.equal(B.json(`AzNet.GetScore(${JSON.stringify(thrallPost)})`).up, 1, 'Thrall sees the upvote');
    ticksA(12);                         // the vote event drops the cached rows; the feed redraws by itself
    const row = state().rows.find((r) => r.id === thrallPost);
    assert.equal(row.likes, '1');
    assert.equal(A.json(`AzNet.GetScore(${JSON.stringify(thrallPost)})`).myVote, 1);
    assertHealthy(A); assertHealthy(B);
  });

  test('7. a deleted yell disappears; a muted author is hidden', () => {
    assert.equal(B.json(`{ AzNet.Delete(${JSON.stringify(thrallPost)}) }`)[0], true);
    w.tickAll(30);
    assert.ok(!state().rows.some((r) => r.id === thrallPost), 'the deleted yell is gone');
    const v2 = B.json('AzNet.PublishPost({ app = "yell", board = "world", body = "still nobody for UBRS" })');
    w.tickAll(60);
    assert.ok(state().rows.some((r) => r.id === v2.id), 'the new yell arrived');
    A.exec('AzNet.Mute("Thrall", true)');
    ticksA(12);                         // the mute event marks the feed dirty; it redraws within half a second
    assert.ok(!state().rows.some((r) => r.who === 'Thrall'), 'muted: hidden');
    A.exec('AzNet.Mute("Thrall", false)');
    ticksA(12);
    assert.ok(state().rows.some((r) => r.id === v2.id), 'unmuted: back');
    assertHealthy(A); assertHealthy(B);
  });

  test('7b. mesh rows are cached: chat repaints do not re-query, a new mesh yell does', () => {
    const q0 = state().meshQueries;
    for (let i = 0; i < 6; i++) {
      A.exec(`__fire("CHAT_MSG_GUILD", "cache line ${i}", "Tanky", "", "", "", "", 0, 0, "", 0, 3, "Player-2")`);
      ticksA(12);                       // each chat line repaints the feed
    }
    const s1 = state();
    assert.ok(s1.rows.some((r) => r.text === 'cache line 5'), 'chat lines repainted the feed');
    assert.ok(s1.rows.some((r) => r.mesh), 'mesh rows still drawn from the cache');
    assert.ok(s1.meshQueries - q0 <= 1, 'chat repaints did not re-query the mesh: ' + (s1.meshQueries - q0));
    const v = B.json('AzNet.PublishPost({ app = "yell", board = "world", body = "fresh off the mesh" })');
    w.tickAll(30);
    const s2 = state();
    assert.ok(s2.rows.some((r) => r.id === v.id), 'the new mesh yell shows without a manual Render');
    assert.ok(s2.meshQueries > s1.meshQueries, 'the post event re-queried');
    assertHealthy(A); assertHealthy(B);
  });

  test('8. the display window: mesh yells older than a day leave the feed, chat stays', () => {
    const before = state();
    assert.ok(meshRows(before).length >= 2);
    A.advance(25 * 3600); B.advance(25 * 3600);
    ticksA(2);
    assert.equal(meshRows(state()).length, meshRows(before).length, 'cached rows until the next refresh');
    w.tickAll(21);                      // the feed refreshes its mesh rows every 20 s on its own
    const s = state();
    assert.equal(meshRows(s).length, 0, 'no mesh rows after 25 h');
    assert.equal(s.shown, s.posts, 'every chat post still shows');
    // the cooldown and budget still see the old yells (14-day TTL), but the cooldown is long over
    assertHealthy(A); assertHealthy(B);
  });

  test('9. paused mesh: sending is refused', () => {
    A.exec('AzNet.SetEnabled(false)');
    const r = A.json('__result(iZerothYell.Send("is anyone there"))');
    assert.equal(r.ok, false);
    assert.match(r.err, /paused/);
    assert.match(state().status, /paused/);
    A.exec('AzNet.SetEnabled(true)');
    ticksA(12);
    assert.equal(state().status, '', 'status clears when the mesh is back');
    assertHealthy(A); assertHealthy(B);
  });

  test('10. the setting off: no composer, no mesh rows, no badge; on again: back', () => {
    const v3 = B.json('AzNet.PublishPost({ app = "yell", board = "world", body = "new day, new UBRS #lfg" })');
    w.tickAll(60);
    assert.ok(state().rows.some((r) => r.id === v3.id));
    const off = A.json(`(function()
      local Y, Z = iZerothYell, iZeroth
      local set = Z.GetApp("yell").settings[3]
      set[3](false)
      local out = { get = set[2](), state = Y.State(), shown = Y.UI.composer:IsShown(), chip = Y.UI.chips.mesh:IsShown() }
      out.send = __result(Y.Send("hello?"))
      Y.SetFilter("mesh")
      out.filter = Y.State().filter
      Z.Hide()
      return out
    end)()`);
    assert.equal(off.get, false);
    assert.equal(off.state.mesh, false);
    assert.equal(off.shown, false, 'composer hidden');
    assert.equal(off.chip, false, 'Mesh chip hidden');
    assert.equal(meshRows(off.state).length, 0, 'no mesh rows');
    assert.equal(off.send.ok, false);
    assert.equal(off.filter, 'all');
    const unread = state().unread;
    B.json('AzNet.PublishPost({ app = "yell", board = "world", body = "hello? anyone?" })');
    w.tickAll(60);
    assert.equal(state().unread, unread, 'mesh yells raise no badge while the setting is off');
    A.exec('iZeroth.GetApp("yell").settings[3][3](true); iZeroth.Open("yell")');
    ticksA(10);
    const on = state();
    assert.equal(on.mesh, true);
    assert.equal(A.exec('return iZerothYell.UI.composer:IsShown()'), true);
    assert.ok(meshRows(on).length >= 2, 'mesh rows are back');
    A.exec('iZeroth.Open("settings")'); ticksA(10);
    assert.equal(A.exec('return iZeroth.App()'), 'settings');
    // Tester published exactly the two yells it composed: never any chat line
    const mine = B.json('AzNet.QueryPosts({ app = "yell", author = "Tester" })');
    assert.deepEqual(mine.map((p) => p.body).sort(), ['hello mesh #wow #Wow', 'second #wow']);
    assertHealthy(A); assertHealthy(B);
  });

  test('11. the budget: at most QUOTA_UNVERIFIED_PER_APP - 2 yells per TTL', () => {
    const o = A.json(`(function()
      local Y = iZerothYell
      local budget = AzNet.LIMITS.QUOTA_UNVERIFIED_PER_APP - 2
      -- older yells of ours (as if sent over the past days): fill the budget up
      local have = #AzNet.QueryPosts({ app = "yell", author = "Tester" })
      for i = have + 1, budget - 1 do
        local v, err = AzNet.PublishPost({ app = "yell", board = "world", body = "old yell " .. i })
        if not v then return { seedErr = err } end
      end
      local r = {}
      __mock.t = __mock.t + 61                -- past the cooldown
      r.last = __result(Y.Send("the last one that fits"))
      r.lastStatus = Y.State().status
      __mock.t = __mock.t + 61
      r.over = __result(Y.Send("one too many"))
      r.status = Y.State().status
      r.count = #AzNet.QueryPosts({ app = "yell", author = "Tester" })
      r.budget = budget
      return r
    end)()`);
    assert.equal(o.seedErr, undefined, "seeding failed: " + o.seedErr);
    assert.equal(o.last.ok, true, 'yell number BUDGET is accepted: ' + o.last.err);
    assert.equal(o.lastStatus, '');
    assert.equal(o.over.ok, false, 'yell number BUDGET + 1 is refused');
    assert.match(o.status, /budget used/);
    assert.equal(o.count, o.budget, 'nothing published past the budget');
    w.tickAll(5);
    assertHealthy(A); assertHealthy(B);
  });
});

// ---------------------------------------------------------------------------------------------------------
describe('(c) RegisterApp refused', () => {
  test('another addon holds the "yell" id: chat-only feed, no composer', () => {
    const w = createWorld();
    const A = w.addNode('Tester', { phone: true, addons: [] });
    // a squatter that registers "yell" first
    A.exec('AzNet.OnReady(function() AzNet.RegisterApp({ id = "yell", name = "Squatter" }) end)');
    A.file(path.join(ADDON_DIR, 'Yell.lua'), 'iZeroth_Yell/Yell.lua');
    A.login();
    w.tickAll(2);
    const o = A.json(`(function()
      local Y, Z = iZerothYell, iZeroth
      __fire("CHAT_MSG_GUILD", "anyone for UBRS?", "Tanky", "", "", "", "", 0, 0, "", 0, 3, "Player-2")
      Z.SetMode(true); Z.Open("yell")
      for i = 1, 10 do __tick(0.05) end
      local s = Y.State()
      return { state = s, failure = Z.failures["app yell mesh"], composer = Y.UI.composer:IsShown(),
               chip = Y.UI.chips.mesh:IsShown(), send = __result(Y.Send("hi")) }
    end)()`);
    assert.equal(o.failure, 'app_exists');
    assert.equal(o.state.mesh, false);
    assert.equal(o.state.shown, 1);
    assert.equal(o.composer, false);
    assert.equal(o.chip, false);
    assert.equal(o.send.ok, false);
    assertHealthy(A, [/^app yell mesh:/]);
  });
});

// ---------------------------------------------------------------------------------------------------------
describe('(d) sync backfill', () => {
  test('an old yell synced in later shows in the feed but raises no badge', () => {
    const w = createWorld();
    const A = w.addNode('Tester', { phone: true, addons: ['Yell.lua'] });
    const B = w.addNode('Thrall');
    A.login(); B.login();
    w.tickAll(10);
    A.online = false;                   // Tester is out of reach while Thrall yells
    const v = B.json('AzNet.PublishPost({ app = "yell", board = "world", body = "old news" })');
    w.tickAll(5);
    A.advance(1200); B.advance(1200);   // 20 minutes pass
    A.online = true;
    let got = 0;
    for (let i = 0; i < 90 && !got; i++) {
      w.tickAll(10);
      got = A.json('AzNet.QueryPosts({ app = "yell" })').length;
    }
    assert.equal(got, 1, 'the yell was backfilled by sync');
    assert.equal(A.json('iZerothYell.State()').unread, 0, 'no badge for a 20-minute-old yell');
    A.exec('iZeroth.SetMode(true); iZeroth.Open("yell")');
    A.exec('for i = 1, 10 do __tick(0.05) end');
    const s = A.json('iZerothYell.State()');
    assert.ok(s.rows.some((r) => r.mesh && r.id === v.id), 'but it is in the feed');
    assertHealthy(A); assertHealthy(B);
  });
});

// ---------------------------------------------------------------------------------------------------------
describe('(e) the mesh-wide post limit', () => {
  test('warns near QUOTA_UNVERIFIED_GLOBAL across known apps, refuses at it', () => {
    const w = createWorld();
    const A = w.addNode('Tester', { phone: true, addons: ['Yell.lua'], fastSha: true });
    A.login();
    w.tickAll(2);
    const o = A.json(`(function()
      local Y, L = iZerothYell, AzNet.LIMITS
      local global = L.QUOTA_UNVERIFIED_GLOBAL
      local seeded = 0
      local function seed(n)
        for i = 1, n do
          seeded = seeded + 1
          local v, err = AzNet.PublishPost({ app = "scrolls", board = "tavern", title = "scroll " .. seeded, body = "b" })
          if not v then return err end
        end
      end
      local out = { global = global }
      out.seedErr = seed(global - 11)                     -- 49 scrolls: still clear of the warning
      out.first = __result(Y.Send("first yell"))
      out.firstStatus = Y.State().status                  -- 50 of 60: warned
      out.seedErr2 = seed(10)                             -- 59 scrolls + 1 yell = 60
      __mock.t = __mock.t + 61
      out.second = __result(Y.Send("second yell"))
      out.secondStatus = Y.State().status
      out.yells = #AzNet.QueryPosts({ app = "yell", author = "Tester" })
      return out
    end)()`);
    assert.equal(o.seedErr, undefined, 'seeding: ' + o.seedErr);
    assert.equal(o.seedErr2, undefined, 'seeding: ' + o.seedErr2);
    assert.equal(o.first.ok, true, 'accepted under the limit: ' + o.first.err);
    assert.match(o.firstStatus, new RegExp('Near the mesh limit: 50/' + o.global));
    assert.equal(o.second.ok, false, 'refused at the limit');
    assert.match(o.secondStatus, new RegExp('Mesh limit reached: 60/' + o.global));
    assert.equal(o.yells, 1);
    assertHealthy(A);
  });
});

// ---------------------------------------------------------------------------------------------------------
describe('(f) two-part names', () => {
  test('"First Last" authors: whisper through SendTell, never a broken "/w First Last"', () => {
    const w = createWorld();
    const A = w.addNode('Tester', { phone: true, addons: ['Yell.lua'] });
    const V = w.addNode('Varian Wrynn');
    A.login(); V.login();
    w.tickAll(10);
    const v = V.json('AzNet.PublishPost({ app = "yell", board = "world", body = "for the Alliance" })');
    assert.equal(v.author, 'Varian Wrynn');
    w.tickAll(30);
    A.exec(`
      __fire("CHAT_MSG_GUILD", "anyone for UBRS?", "Tanky", "", "", "", "", 0, 0, "", 0, 3, "Player-2")
      iZeroth.SetMode(true); iZeroth.Open("yell")
      for i = 1, 10 do __tick(0.05) end
    `);
    const rowsOf = () => A.json('iZerothYell.State()').rows;
    const idx = (name) => rowsOf().findIndex((r) => r.who === name);
    // a client without ChatFrameUtil.SendTell / ChatFrame_SendTell (the mock): no reply for a two-part name
    assert.ok(idx('Varian Wrynn') >= 0, 'the yell arrived');
    assert.equal(rowsOf()[idx('Varian Wrynn')].reply, false, 'no reply button: "/w Varian Wrynn" would whisper "Varian"');
    assert.equal(rowsOf()[idx('Tanky')].reply, true);
    A.exec(`__script(iZerothYell.UI.rows[${idx('Varian Wrynn') + 1}].reply, "OnClick")`);
    assert.equal(A.json('{ opened = __mock.openedChat }').opened, undefined, 'nothing opened for the two-part name');
    A.exec(`__script(iZerothYell.UI.rows[${idx('Tanky') + 1}].reply, "OnClick")`);
    assert.equal(A.json('{ opened = __mock.openedChat }').opened, '/w Tanky ');
    // with SendTell (WoW Forever has ChatFrameUtil.SendTell): the target is set as one whole name
    A.exec(`
      ChatFrameUtil = { SendTell = function(name, frame) __mock.tell = name; __mock.tellFrame = frame == DEFAULT_CHAT_FRAME end }
      iZerothYell.SetFilter("all")
    `);
    assert.equal(rowsOf()[idx('Varian Wrynn')].reply, true);
    A.exec(`__script(iZerothYell.UI.rows[${idx('Varian Wrynn') + 1}].reply, "OnClick")`);
    assert.deepEqual(A.json('{ tell = __mock.tell, frame = __mock.tellFrame }'), { tell: 'Varian Wrynn', frame: true });
    // and Varian sees Tester's yell
    assert.equal(A.json('__result(iZerothYell.Send("hi Varian"))').ok, true);
    w.tickAll(30);
    assert.equal(V.json('AzNet.QueryPosts({ app = "yell", author = "Tester" })').length, 1);
    assertHealthy(A); assertHealthy(V);
  });
});
