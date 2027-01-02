-- Lua 5.4. Проверяем собранный плагин без сети, реального аккаунта и аудиоустройств.
local json = json or dofile("tests/codec.lua")

local now, serial, gen, pos = 1700000000000, 0, 0, 0
local calls, closed, out, store, timers = {}, {}, {}, {}, {}
jarvis = {
  json = json,
  fetch = function()
    error("Unexpected network request")
  end,
  md5 = function()
    return "dummy"
  end,
  now = function()
    return now
  end,
  random = math.random,
  normalize = function(s)
    return s
  end,
  norm = function(s)
    return s
  end,
  settings = {},
  urlencode = function(s)
    return s
  end,
  log = print,
  status = function() end,
  audio = {
    state = function()
      return { generation = gen, pos = pos, playing = true }
    end,
    play = function(url, opt)
      gen = gen + 1
      pos = opt.start_sec
      return { ok = true, generation = gen }
    end,
    stop = function() end,
  },
  timers = {
    every = function(t, f)
      timers[t] = f
      return t
    end,
    after = function() end,
    cancel = function(t)
      timers[t] = nil
    end,
  },
  store = {
    get = function(k)
      return store[k]
    end,
    set = function(k, v)
      store[k] = v
    end,
  },
  ws = {
    open = function(url, h, cb)
      serial = serial + 1
      calls[serial] = { url = url, h = h.headers, cb = cb }
      return serial
    end,
    send = function(id, s, k)
      assert(id == serial and not closed[id])
      if k ~= "ping" then
        out[#out + 1] = json.decode(s)
      end
      return true
    end,
    close = function(id)
      closed[id] = true
    end,
  },
}

store.accounts = { { id = "101", token = "test-only" }, { id = "102", token = "test-second" } }
local code = assert(io.open("main.lua")):read("a")
local stop = assert(code:find("\nreturn {\n  init = init,", 1, true))
local plugin = assert(load(code:sub(1, stop) .. [=[
api_track_by_id = function(id)
  if id=="999" then error("missing") end
  return {ID=id,Title="Title",Author="",Duration=210,AlbumID="66",Art=""}
end
resolve_stream_url = function(id) if id=="998" then error("stream unavailable") end return "local/"..id end
api_similar = function() return {} end
api_request = function(method,path)
  if path:find("/users/44/playlists/42",1,true) then
    local ts={}
    for i=10,14 do ts[#ts+1]={id=tostring(i),title="T",durationMs=210000} end
    return {tracks=ts}
  end
  if path:find("/rotor/session/",1,true) then return {sequence={{id="909",title="T",durationMs=210000}}} end
  if path:find("/rotor/station/",1,true) then return {sequence={{id="910",title="T",durationMs=210000},{id="911",title="T",durationMs=210000}}} end
  return {}
end
]=] .. code:sub(stop + 1), "@plugin"))()
plugin.init()
assert(not timers[650] and serial == 0)
assert(plugin.command("как включи синхронизацию яндекс музыки") == nil)
assert(plugin.command("включи синхронизацию яндекс музыки"))
assert(timers[650] and store.ynison_requested)
plugin.configure()
assert(timers[650])
assert(plugin.command("выключи синхронизацию яндекс музыки"))
assert(not timers[650] and not store.ynison_requested)
local ws = jarvis.ws
jarvis.settings.ynison_enabled = true
jarvis.ws = nil
plugin.configure()
assert(not timers[650] and plugin.music({ op = "snapshot" }).value.ynison.state == "unsupported")
assert(not plugin.music({ op = "play_id", args = { id = "40" } }).error)
assert(plugin.music({ op = "snapshot" }).value.track.ID == "40")
assert(not plugin.music({ op = "stop" }).error)
gen = 0
jarvis.ws = ws
plugin.configure()
plugin.configure()
assert(plugin.page_render().fields.ynison_status.value:find("YaJarvis", 1, true))
local function tick()
  now = now + 650
  timers[650]()
end
local function evt(kind, m, sid)
  sid = sid or serial
  calls[sid].cb({ type = kind, id = sid, data = m and json.encode(m) })
end
local function get()
  return plugin.music({ op = "snapshot" }).value
end
tick()
assert(serial == 1 and calls[1].h.Authorization == "OAuth test-only")
evt("text", { host = "music.yandex.ru.unauthorized.example.org", redirectTicket = "test" })
assert(serial == 1 and closed[1] and get().ynison.state == "host")
now = now + 10000
tick()
evt("text", { host = "server.music.yandex.net:443", redirect_ticket = "test", session_id = "42" })
assert(closed[2] and serial == 3)
evt("open")
local hello = out[#out].updateFullState
assert(hello.device.capabilities.volumeGranularity == 0)
assert(hello.isCurrentlyActive == false and json.encode(hello.playerState.playerQueue.playableList) == "[]")
local id = hello.device.info.deviceId
local n = 0
local function frame(ids, idx, paused, position)
  n = n + 1
  local q = {
    entityType = "PLAYLIST",
    entityId = "44:42",
    playableList = {},
    currentPlayableIndex = idx - 1,
    version = { deviceId = "iphone", version = tostring(n), timestampMs = now },
  }
  for _, v in ipairs(ids) do
    q.playableList[#q.playableList + 1] = { playableId = v, playableType = "TRACK" }
  end
  return {
    devices = {
      { info = { deviceId = id } },
      { info = { deviceId = "i", type = "IOS" }, capabilities = { canBeRemoteController = true } },
    },
    activeDeviceIdOptional = id,
    timestampMs = now,
    playerState = {
      playerQueue = q,
      status = { version = q.version, paused = paused, progressMs = position or 0 },
    },
  }
end
local m = frame({ "11", "12", "13" }, 2, false)
evt("text", m)
evt("text", m)
assert(gen == 0 and get().ynison.state == "connected", "must not play at registration")
m = frame({ "11", "12", "13" }, 2, false, 4000)
evt("text", m)
assert(gen == 1 and get().track.ID == "12" and pos == 4 and get().ynison.metrics.loads == 1)
evt("text", m)
assert(gen == 1)
tick()
assert(get().ynison.metrics.phone_size == 5)
evt("text", frame({ "11", "12", "13" }, 2, true))
assert(get().paused)
evt("text", frame({ "11", "12", "13" }, 2, false))
assert(not get().paused)
evt("text", frame({ "11", "12", "13" }, 2, false, 30000))
assert(pos == 30)
evt("text", frame({ "11", "12", "13" }, 3, false))
assert(get().track.ID == "13")
evt("text", frame({ "11", "12", "13" }, 2, false))
assert(get().track.ID == "12")
evt("text", frame({ "11", "12", "13" }, 3, false))
assert(get().track.ID == "13")
assert(not plugin.music({ op = "next" }).error)
tick()
local published = out[#out].updatePlayerState.playerState
local q = published.playerQueue
assert(q.playableList[q.currentPlayableIndex + 1].playableId == "14")
evt("text", { activeDeviceIdOptional = id, playerState = published })
assert(get().ynison.metrics.ack)
local stale = frame({ "15" }, 1, false)
stale.timestampMs = now + 25000
evt("text", stale)
assert(get().track.ID == "14")
local bad = frame({ "11", "17" }, 2, false)
bad.playerState.playerQueue.shuffleOptional = { playableIndices = { 1, 1 } }
evt("text", bad)
assert(get().track.ID == "14")
evt("text", frame({ "999" }, 1, false))
assert(get().track.ID == "14")
evt("text", frame({ "18" }, 1, false))
assert(get().track.ID == "18")

-- При отключении даже запоздавшие события старого сокета не должны менять трек.
jarvis.settings.ynison_enabled = false
plugin.configure()
assert(
  plugin.command("включи синхронизацию яндекс музыки"):find("настройках")
)
assert(closed[3] and not timers[650] and get().ynison == nil)
evt("text", frame({ "11" }, 1, false), 3)
assert(get().track.ID == "18")
jarvis.settings.ynison_enabled = true
jarvis.settings.ynison_name = "Плеер"
plugin.configure()
tick()
evt("text", { host = "test.music.yandex.ru", redirectTicket = "ok" })
evt("open")
local info = out[#out].updateFullState.device.info
assert(info.deviceId == id and info.title == "Плеер")
evt("error")
local attempts = serial
tick()
assert(serial == attempts)
now = now + 60000
tick()
assert(serial == attempts + 1)
-- Смена аккаунта завершает старое соединение. Поздний ответ с прежнего сокета игнорируется.
local previous = serial
plugin.music({ op = "account_remove", args = { id = "101" } })
tick()
assert(closed[previous] and serial == previous + 1)
assert(calls[serial].h.Authorization == "OAuth test-second")
evt("text", { host = "test.music.yandex.ru", redirectTicket = "old" }, previous)
assert(serial == previous + 1)
evt("text", { host = "test.music.yandex.ru", redirectTicket = "new" })
evt("open")
evt("text", frame({ "15" }, 1, false))
assert(get().track.ID == "")
local ids = {}
for i = 1, 640 do
  ids[i] = tostring(i + 1000)
end
evt("text", frame(ids, 602, false))
assert(get().track.ID == "1602" and get().ynison.metrics.phone_size == 640)
local shuffled = frame({ "22", "23", "24" }, 3, false)
shuffled.playerState.playerQueue.shuffleOptional = { playableIndices = { 1, 2, 0 } }
evt("text", shuffled)
assert(get().track.ID == "24")
assert(not plugin.music({ op = "next" }).error and get().track.ID == "22")
evt("text", frame({ "900", "998", "902" }, 1, false))
local savedGen = gen
assert(not pcall(plugin.music, { op = "next" }))
assert(get().track.ID == "900" and get().next[1].ID == "998" and gen == savedGen)
evt("text", frame({ "901", "998", "903" }, 2, false))
assert(get().track.ID == "900" and get().next[1].ID == "998" and gen == savedGen)
plugin.music({ op = "queue_remove", args = { index = 0, expected = "998" } })
plugin.music({ op = "next" })
assert(get().track.ID == "902")
plugin.music({ op = "prev" })
assert(get().track.ID == "900" and get().next[1].ID == "902")
print("Unavailable track, local queue edit, next and previous OK")
print("Ynison OK")
-- Large incoming queue and boundaries of the WebSocket representation.
local large = {}
for i = 1, 2000 do
  large[i] = tostring(3000 + i)
end
evt("text", frame(large, 1800, false))
assert(get().track.ID == "4800")
local largeMsg = out[#out]
local exposed = largeMsg.updatePlayerState.playerState.playerQueue
assert(#exposed.playableList == 1536 and #json.encode(largeMsg) < 256 * 1024)
assert(exposed.playableList[exposed.currentPlayableIndex + 1].playableId == "4800")
local invalid = frame({ "22", "24" }, 1, false)
invalid.playerState.playerQueue.playableList[1].playableType = "VIDEO"
evt("text", invalid)
assert(get().track.ID == "4800")
local beforegen = gen
assert(not plugin.music({ op = "pause" }).error)
assert(not plugin.music({ op = "seek", args = { abs = true, delta = 26 } }).error)
assert(get().paused and get().pos == 26 and gen == beforegen)
assert(not plugin.music({ op = "resume" }).error and pos == 26)
print("Large list, unsupported media and paused seek OK")
local function radioFrame(first, second)
  local m = frame({ first, second }, 1, false)
  local q = m.playerState.playerQueue
  q.entityType, q.entityId = "RADIO", "user:onyourwave"
  return m, q
end
local radio1, w1 = radioFrame("500", "501")
w1.queue = {
  waveQueue = {
    entityOptions = { waveEntityOptional = { sessionId = "fromPhone", seeds = { "user:onyourwave" } } },
    recommendedPlayableList = { { playableId = "501" }, { playableId = "502" }, { playableId = "503" } },
  },
}
evt("text", radio1)
assert(get().wave and #get().next == 3 and get().next[2].ID == "502")
now = now + 1800
timers[500]()
tick()
assert(#get().next == 4)
local short, qshort = radioFrame("500", "501")
qshort.entityType, qshort.entityId = "VARIOUS", ""
evt("text", short)
assert(#get().next == 4, "phone preview trimmed wave")
for _, id in ipairs({ "501", "502", "503", "909" }) do
  assert(not plugin.music({ op = "next" }).error and get().track.ID == id)
  tick()
end
local normal = frame({ "901", "902" }, 1, false)
evt("text", normal)
assert(not get().wave and get().track.ID == "901")
local legacy = radioFrame("504", "505")
evt("text", legacy)
now = now + 1800
timers[500]()
tick()
assert(get().wave and #get().next > 2)
print("Wave, previews and fallback OK")
local keep = #get().next
local function mobile(kind, sid, device)
  return {
    info = { deviceId = device or "phone", type = kind },
    session = { id = sid },
    capabilities = { canBePlayer = true, canBeRemoteController = true },
  }
end
local function devices(...)
  evt("text", { activeDeviceIdOptional = id, devices = { { info = { deviceId = id } }, ... } })
end
local function step(n)
  for _ = 1, n do
    tick()
  end
end
local function metrics()
  return get().ynison.metrics
end
local function check_join(name, kind, number)
  devices()
  step(5)
  local oldGen, start = gen, metrics()[name .. "_resyncs"]
  local function count()
    return metrics()[name .. "_resyncs"] - start
  end
  devices(mobile(kind, 2))
  tick()
  devices(mobile(number, 2))
  pos = 17
  tick()
  assert(count() == 1 and metrics()[name] == "remote")
  local refresh = out[#out]
  assert(refresh.activityInterceptionType == "DO_NOT_INTERCEPT_BY_DEFAULT" and refresh.playerActionTimestampMs == "0")
  local sync = refresh.updatePlayerState.playerState
  assert(tonumber(sync.status.progressMs) == 17000 and #sync.playerQueue.playableList >= keep + 1 and gen == oldGen)
  evt("text", { playerState = sync, activeDeviceIdOptional = id })
  assert(metrics().ack)
  for _ = 1, 6 do
    devices(mobile(kind, 2))
    tick()
  end
  assert(count() == 1)
  devices(mobile(number, 3))
  step(2)
  assert(count() == 2 and gen == oldGen)
  devices(mobile(kind, 4))
  devices()
  step(6)
  assert(count() == 2)
  devices(mobile(kind, 5))
  plugin.music({ op = "pause" })
  step(2)
  assert(count() == 2 and get().paused)
  plugin.music({ op = "resume" })
  tick()
  devices(mobile(kind, 6))
  evt("text", { activeDeviceIdOptional = "phone" })
  step(2)
  assert(count() == 2 and get().paused)
  plugin.music({ op = "resume" })
  tick()
  print(kind .. " first open, session replacement, ack, no repeats, pause and remote priority OK")
end
check_join("ios", "IOS", 3)
check_join("android", "ANDROID", 2)
local total = metrics().mobile_resyncs
devices(mobile("ANDROID_TV", 7, "tv"), mobile("ANDROID_WEAR", 8, "watch"), mobile(6, 9), mobile(8, 10))
step(6)
assert(metrics().mobile_resyncs == total and metrics().android == "absent")
devices(mobile("IOS", 11), mobile("ANDROID", 12, "second"))
step(2)
assert(metrics().mobile_resyncs == total + 1)
devices(mobile("IOS", 11), mobile("ANDROID", 13, "second"))
step(2)
assert(metrics().mobile_resyncs == total + 1)
step(4)
assert(metrics().mobile_resyncs == total + 2)
print("Mixed phones, delayed second join, Android TV and Wear exclusion OK")

local api = {
  id = id,
  last = function()
    return out[#out]
  end,
  pos = function()
    return pos
  end,
}
local function put(m)
  evt("text", m)
end
local function title(id, name)
  return {
    info = { deviceId = id, title = name, type = "IOS" },
    capabilities = {
      canBePlayer = true,
      canBeRemoteController = true,
    },
  }
end
local function transfer(kind, label, to, from)
  local devices = { title("phone", label), title("other", "Other"), title("tv", "Android TV") }
  devices[1].info.type = kind
  devices[2].info.type = kind
  devices[3].info.type = "ANDROID_TV"
  put({ devices = devices, activeDeviceIdOptional = api.id })
  assert(plugin.command("перенеси музыку на телефон"):find("Уточни"))
  assert(plugin.command(to):find("Уточни"))
  devices[2].isOffline = true
  put({ devices = devices, activeDeviceIdOptional = api.id })
  local before = get().track.ID
  assert(plugin.command(to):find("Запросил"))
  assert(api.last().updateActiveDevice.deviceIdOptional == "phone" and not get().paused)
  local other = frame({ "27", "23" }, 2, false, 8000)
  other.activeDeviceIdOptional, other.devices = "phone", devices
  put(other)
  assert(get().paused and get().track.ID == before)
  assert(plugin.command(from):find("Запросил"))
  assert(api.last().updateActiveDevice.deviceIdOptional == api.id)
  put({ devices = devices, activeDeviceIdOptional = api.id })
  assert(get().track.ID == "23" and api.pos() == 8)
end
transfer(
  "IOS",
  "iPhone",
  "перенеси музыку на айфон",
  "продолжи музыку с айфона"
)
transfer(
  "ANDROID",
  "Pixel",
  "перенеси музыку на андроид",
  "продолжи музыку с андроида"
)
transfer(
  2,
  "Galaxy",
  "перенеси музыку на телефон",
  "продолжи музыку с телефона"
)
plugin.stop()
assert(not timers[650] and closed[serial])
print("Handoff and shutdown OK")
