'use strict';
// mesh-world.js - a small multi-node AzNet world for testing iZeroth_Yell against the real AzNet SDK.
//
// Every node is its own fengari Lua state running wow-mock.lua, the repo checkout of AzNet (../AzNet) and,
// on a phone node, the repo checkout of iZeroth (../iZeroth) plus this addon. Nodes share one simulated
// guild: GUILD addon messages reach every other node, WHISPER messages reach the named node. A message sent
// during a step is delivered on the next step, never re-entrantly.
//
// Paths: AZNET_DIR and IZEROTH_DIR override the sibling checkouts. Nothing under AzNet is written to.
// Modelled on AzNet/test/aznet-sdk.test.js (createSdkWorld).
const fs = require('node:fs');
const path = require('node:path');

const AZNET_DIR = process.env.AZNET_DIR ? path.resolve(process.env.AZNET_DIR) : path.resolve(__dirname, '../../AzNet');
const H = require(path.join(AZNET_DIR, 'test/harness-env'));
const IZEROTH_DIR = process.env.IZEROTH_DIR ? path.resolve(process.env.IZEROTH_DIR) : path.resolve(__dirname, '../../iZeroth');
const ADDON_DIR = path.resolve(__dirname, '..');
const IZEROTH_FILES = ['Base.lua', 'Kit.lua', 'Phone.lua', 'Apps.lua'];
const { lua, lauxlib, lualib, to_luastring, to_jsstring } = H.fengari;

// WoW runs Lua 5.1; fengari is 5.3. The shims give it the 5.1 / WoW globals the addons use.
const PRELUDE = `
unpack = unpack or table.unpack
loadstring = loadstring or load
math.pow = math.pow or function(a, b) return a ^ b end
math.fmod = math.fmod
table.getn = table.getn or function(t) return #t end
function issecretvalue(v) return false end
function wipe(t) for k in pairs(t) do t[k] = nil end return t end
tinsert, tremove = table.insert, table.remove
format = string.format
strlower, strupper, strfind, strsub, strmatch, gsub = string.lower, string.upper, string.find, string.sub, string.match, string.gsub
function strtrim(s) return (string.gsub(s or "", "^%s*(.-)%s*$", "%1")) end
date = date or os.date
bit = bit or { band = function(a, b) return a & b end, bor = function(a, b) return a | b end }
local function enc(v, out)
  local t = type(v)
  if v == nil then out[#out + 1] = "null"
  elseif t == "boolean" then out[#out + 1] = tostring(v)
  elseif t == "number" then
    if v ~= v or v == math.huge or v == -math.huge then out[#out + 1] = "null" else out[#out + 1] = string.format("%.17g", v) end
  elseif t == "string" then out[#out + 1] = '"' .. v:gsub('[%c"\\\\]', function(c) return string.format("\\\\u%04x", c:byte()) end) .. '"'
  elseif t == "table" then
    local n = #v
    local isArr = n > 0 or next(v) == nil
    if isArr then for k in pairs(v) do if type(k) ~= "number" or k < 1 or k > n or k % 1 ~= 0 then isArr = false break end end end
    if isArr then
      out[#out + 1] = "["
      for i = 1, n do if i > 1 then out[#out + 1] = "," end enc(v[i], out) end
      out[#out + 1] = "]"
    else
      out[#out + 1] = "{"
      local first = true
      local keys = {}
      for k in pairs(v) do if type(k) == "string" or type(k) == "number" then keys[#keys + 1] = k end end
      table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
      for _, k in ipairs(keys) do
        local val = v[k]
        if type(val) ~= "function" and type(val) ~= "userdata" and type(val) ~= "thread" then
          if not first then out[#out + 1] = "," end
          first = false
          out[#out + 1] = string.format("%q", tostring(k)); out[#out + 1] = ":"; enc(val, out)
        end
      end
      out[#out + 1] = "}"
    end
  else out[#out + 1] = "null" end
end
function __json(v) local out = {} enc(v, out) return table.concat(out) end
-- test helper: a (value | nil, err) return as { ok, err }
function __result(v, err) return { ok = v ~= nil, err = err } end
`;

// Node overrides on top of wow-mock.lua: a Forever character ("First" or "First Last", no realm part) in a
// guild, solo, out of combat, with no friends; addon messages go to the host queue.
function overrides(name, seed) {
  const sp = name.indexOf(' ');
  const first = sp < 0 ? name : name.slice(0, sp);
  const last = sp < 0 ? '' : name.slice(sp + 1);
  return `
math.randomseed(${seed})
function UnitName(u) if u == nil or u == "player" then return ${JSON.stringify(first)}, ${JSON.stringify(last)} end return nil end
function UnitFullName(u) if u == nil or u == "player" then return ${JSON.stringify(first)}, ${JSON.stringify(last)} end return nil end
function GetRealmName() return "" end
function GetCurrentRegion() return 1 end
function IsInGuild() return true end
function IsInGroup() return false end
function IsInRaid() return false end
function IsInInstance() return false end
function InCombatLockdown() return false end
function IsEncounterInProgress() return false end
function GetNumGuildMembers() return 0 end
function BNGetNumFriends() return 0 end
C_BattleNet = {
  GetFriendAccountInfo = function() return nil end,
  GetFriendNumGameAccounts = function() return 0 end,
  GetFriendGameAccountInfo = function() return nil end,
  GetGameAccountInfoByID = function() return nil end,
  SendGameData = function() return false end,
}
function BNSendGameData() return false end
C_FriendList = {
  ShowFriends = function() end,
  GetNumFriends = function() return 0 end,
  GetFriendInfoByIndex = function() return nil end,
  GetFriendInfo = function() return nil end,
  IsIgnored = function() return false end,
}
function ChatFrame_AddMessageEventFilter() end
function ChatFrame_OpenChat(text) __mock.openedChat = text end
C_ChatInfo = {
  RegisterAddonMessagePrefix = function() return true end,
  SendAddonMessage = function(p, t, c, tgt) return __hostSend(p, t, c or "GUILD", tgt or "") end,
}
`;
}

function createWorld(opts = {}) {
  const nodes = new Map();
  let outbox = [];          // messages sent during the current step, delivered on the next one
  const wireLog = [];

  function addNode(name, nodeOpts = {}) {
    const L = lauxlib.luaL_newstate();
    lualib.luaL_openlibs(L);
    const node = { name, L, phone: !!nodeOpts.phone, online: true };   // offline: out of reach (sends and receives nothing), the clock still runs

    const exec = (code, chunkName = '=exec') => {
      if (lauxlib.luaL_loadbuffer(L, to_luastring(code), null, to_luastring(chunkName)) !== lua.LUA_OK) {
        const m = lua.lua_tojsstring(L, -1); lua.lua_pop(L, 1);
        throw new Error(`[${name}] load ${chunkName}: ${m}`);
      }
      if (lua.lua_pcall(L, 0, 1, 0) !== lua.LUA_OK) {
        const m = lua.lua_tojsstring(L, -1); lua.lua_pop(L, 1);
        throw new Error(`[${name}] runtime ${chunkName}: ${m}`);
      }
      let out;
      const t = lua.lua_type(L, -1);
      if (t === lua.LUA_TSTRING) out = to_jsstring(lua.lua_tostring(L, -1));
      else if (t === lua.LUA_TBOOLEAN) out = lua.lua_toboolean(L, -1);
      else if (t === lua.LUA_TNUMBER) out = lua.lua_tonumber(L, -1);
      lua.lua_pop(L, 1);
      return out;
    };
    node.exec = exec;
    node.json = (expr) => JSON.parse(exec(`return __json(${expr})`));
    node.file = (p, chunk) => exec(fs.readFileSync(p, 'utf8'), '@' + (chunk || path.basename(p)));

    // C_ChatInfo.SendAddonMessage -> host queue. Frames are raw bytes: carried as latin1 strings.
    lua.lua_pushcfunction(L, (Ls) => {
      const prefix = lua.lua_tojsstring(Ls, 1);
      const text = H.latin1(lua.lua_tostring(Ls, 2));
      const chan = lua.lua_tojsstring(Ls, 3);
      const target = lua.lua_isstring(Ls, 4) ? lua.lua_tojsstring(Ls, 4) : '';
      if (text.length > 255) throw new Error(`[${name}] addon frame over 255 bytes (${text.length})`);
      const msg = { from: name, prefix, text, chan, target };
      outbox.push(msg);
      wireLog.push(msg);
      lua.lua_pushinteger(Ls, 0);
      return 1;
    });
    lua.lua_setglobal(L, '__hostSend');

    exec(PRELUDE, '=prelude');
    exec(H.readWowMock(), '@wow-mock.lua');
    exec(overrides(name, (opts.seed || 2) + nodes.size * 7919), '=node-overrides');

    if (node.phone) {
      for (const f of IZEROTH_FILES) node.file(path.join(IZEROTH_DIR, f), 'iZeroth/' + f);
    }
    if (nodeOpts.aznet !== false) {
      for (const f of H.AZNET_FILES) exec(H.readAddonFile(f), '@AzNet/' + f);
      if (nodeOpts.fastSha) {
        // Test code only: SHA-256 on the host instead of pure Lua, as AzNet/test/aznet-sdk.test.js does by default.
        // Makes proof-of-work cheap for tests that publish dozens of posts on one node.
        lua.lua_pushcfunction(L, (Ls) => {
          const raw = lua.lua_tostring(Ls, 1);
          const d = require('node:crypto').createHash('sha256').update(raw ? Buffer.from(raw) : Buffer.alloc(0)).digest();
          lua.lua_pushlstring(Ls, d, d.length);
          return 1;
        });
        lua.lua_setglobal(L, '__fastShaRaw');
        exec('AzNet.Crypto.SHA256Raw = function(m) return __fastShaRaw(tostring(m or "")) end');
      }
      if (opts.fastWire) {
        // Test code only (never in addon code): raise the wire budget so a publish crosses the mesh in a
        // few simulated seconds instead of a minute (see AzNet/test/aznet-sdk.test.js).
        exec('local W = AzNet.Wire; W.RATE_BYTES_PER_SEC = 600; W.BURST_BYTES = 1200');
      }
    }
    for (const f of nodeOpts.addons || []) node.file(path.join(ADDON_DIR, f), 'iZeroth_Yell/' + f);

    node.login = () => exec('__fire("PLAYER_LOGIN")');
    node.advance = (sec) => exec(`__mock.t = __mock.t + ${Number(sec)}`);
    node.fire = (ev, ...args) => H.fire(L, ev, ...args);
    nodes.set(name, node);
    return node;
  }

  // one step: every node ticks, then the messages sent during the previous step are delivered
  function step(dt) {
    const due = outbox;
    outbox = [];
    for (const m of due) {
      if (!nodes.get(m.from).online) continue;
      if (m.chan === 'GUILD') {
        for (const dest of nodes.values()) if (dest.name !== m.from && dest.online) dest.fire('CHAT_MSG_ADDON', m.prefix, m.text, 'GUILD', m.from);
      } else if (m.chan === 'WHISPER') {
        const dest = nodes.get(String(m.target)) || nodes.get(String(m.target).replace(/ .*$/, ''));
        if (dest && dest.online) dest.fire('CHAT_MSG_ADDON', m.prefix, m.text, 'WHISPER', m.from);
      }
    }
    for (const n of nodes.values()) n.exec(`__tick(${dt})`);
  }

  function tickAll(seconds, dt = 0.25) {
    const steps = Math.max(1, Math.round(seconds / dt));
    for (let i = 0; i < steps; i++) step(dt);
  }

  return { nodes, addNode, tickAll, step, wireLog };
}

// The checks every test makes on a node: no printed Lua error, no app failure, no AzNet listener failure.
function healthOf(node) {
  return node.json(`(function()
    local out = { log = __mock.log, z = {}, a = {} }
    if type(iZeroth) == "table" then
      for k, v in pairs(iZeroth.failures or {}) do
        if string.find(k, "^app ") or string.find(k, "phone") then out.z[#out.z + 1] = k .. ": " .. tostring(v) end
      end
    end
    if type(AzNet) == "table" then
      for k, v in pairs(AzNet.failures or {}) do
        if string.find(k, "^listener:") or k == "ready" then out.a[#out.a + 1] = k .. ": " .. tostring(v) end
      end
    end
    return out
  end)()`);
}

module.exports = { createWorld, healthOf, H, AZNET_DIR, IZEROTH_DIR, ADDON_DIR, IZEROTH_FILES, PRELUDE };
