-- Run from the plugin directory with lua tests/collections.lua (Lua 5.4).
-- Substitute only the audio and network boundaries, never contact a service.
local f = assert(io.open("main.lua", "r"))
local code = f:read("*a")
f:close()
local start = assert(code:find("\nreturn {\n  init = init,", 1, true))
local test = [=[
jarvis = {
  now = function() return 0 end,
  json = {decode = function() return {} end, encode = function() return "" end},
  urlencode = tostring,
  norm = function(s) local text = tostring(s):lower():gsub("Ё", "е"):gsub("ё", "е")
    return (text:gsub(utf8.charpattern, function(c)
      local cp = utf8.codepoint(c)
      if cp >= 0x410 and cp <= 0x42F then return utf8.char(cp + 32) end
      return c
    end)) end,
  audio = {play = function() return {} end, stop = function() end},
  log = function() end,
}
state.accounts = {{id="a", token="fixture", label="", aliases={}, voiceprint_id=""}}
state.default_account_id = "a"
resolve_stream_url = function() return "fixture" end

for _, phrase in ipairs({"новогодние песни", "любовные песни", "песни для сна", "музыка для сна", "музыка для тренировки", "песни из фильмов", "песни о любви", "подборка для сна", "хиты 90-х", "хиты 80-х", "зарубежные хиты", "джаз", "детские", "новогодние", "русский рок"}) do
  assert(collection_query(phrase), phrase)
end
for _, phrase in ipairs({"новогодняя песня", "любимая песня", "песня", "песню", "песню для сна", "трек", "музыка", "альбом группа крови", "кино группа крови", "кино", "новогодние игрушки", "летний дождь", "лучший день", "зимняя сказка", "звезда по имени солнце", "я для тебя", "девочка из города", "рокет", "metallica"}) do
  assert(not collection_query(phrase), phrase)
end

local asked = {}
local playlist_available = true
local workout = true
local found_track = {id=99, title="Просто трек", artists={{name="Кино"}}}
api_request = function(_, path)
  asked[#asked + 1] = path
  if path:find("/search?type=playlist", 1, true) then
    if not playlist_available or path:find("text=музыка для тренировки&", 1, true) then return {playlists={results={}}} end
    if workout and path:find("text=для тренировки&", 1, true) then
      return {playlists={results={{title="Фитнес для тренировки",kind=9,owner={uid=123}}}}}
    end
    return {playlists={results={{title="Новогодние песни", kind=5, owner={uid=123, name="Яндекс Музыка"}}}}}
  elseif path == "/users/123/playlists/9" then
    return {title="Фитнес для тренировки", tracks={{id=4, title="Бег", artists={{name="А"}}}}}
  elseif path == "/users/123/playlists/5" then
    return {title="Новогодние песни", tracks={
      {id=1, title="Новогодняя", artists={{name="А"}}},
      {id=2, title="Зимняя", artists={{name="Б"}}},
      {id=3, title="Ёлка", artists={{name="В"}}},
    }}
  elseif path:find("/search?type=track", 1, true) then
    return {tracks={results={found_track}}}
  end
  return {}
end
local function call(op, args) return music({op=op, args=args}).value end

local r = call("play", {query="новогодние песни"})
assert(r.Title == "Новогодняя", tostring(r.Title))
assert(r.playlist == "Новогодние песни")
assert(state.track.ID == "1" and state.playlist and #state.queue == 2 and not state.wave_mode)
assert(#asked == 2, "должны быть только поиск подборок и загрузка плейлиста: " .. table.concat(asked, " | "))
advance_next(false)
assert(state.track.ID == "2")

-- Если подборок нет — возвращаемся к поиску трека.
asked = {}
playlist_available = false
r = call("play", {query="редкие песни"})
assert(#asked >= 3, "должен быть поиск подборок по запросу и теме, затем трек")
local saw_track = false
for _, p in ipairs(asked) do if p:find("/search?type=track", 1, true) then saw_track = true end end
assert(saw_track, table.concat(asked, " | "))
assert(state.track.ID == "99" and not state.playlist)

-- Тема подборки ищется и без слова «песни».
asked = {}
playlist_available = true
r = call("play", {query="музыка для тренировки"})
assert(r.playlist == "Фитнес для тренировки" and state.track.ID == "4")
local saw_topic = false
for _, p in ipairs(asked) do
  if p:find("text=для тренировки&", 1, true) then saw_topic = true end
end
assert(saw_topic, "должен искаться плейлист по теме без слова «музыка»")

-- Если сервис вернул только посторонний плейлист, не открываем его.
asked = {}
workout = false
r = call("play", {query="музыка для тренировки"})
assert(state.track.ID == "99" and not state.playlist)
for _, path in ipairs(asked) do assert(not path:find("/playlists/", 1, true), path) end

-- Обычная песня в единственном числе — сразу поиск трека, без поиска подборок.
asked = {}
r = call("play", {query="новогодняя песня"})
assert(asked[1] and asked[1]:find("/search?type=track", 1, true), asked[1] or "")
for _, p in ipairs(asked) do assert(not p:find("/search?type=playlist", 1, true), p) end
assert(state.track.ID == "99")
print("Yandex Music collection tests passed")
]=]
assert(load(code:sub(1,start)..test, "@main.lua"))()
