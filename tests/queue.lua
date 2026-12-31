-- Run from the plugin directory with lua tests/queue.lua (Lua 5.4).
-- Substitute only the audio and network boundaries, never contact a service.
local f = assert(io.open("main.lua", "r"))
local code = f:read("*a")
f:close()
local start = assert(code:find("\nreturn {\n  init = init,", 1, true))
local test = [=[
local clock = 0
jarvis = {
  now = function() return clock end,
  json = {decode = function() return {} end, encode = function() return "" end},
  urlencode = tostring,
  norm = tostring,
  audio = {play = function() return {} end, stop = function() end},
}
state.accounts = {{id="a", token="fixture", label="", aliases={}, voiceprint_id=""}}
state.default_account_id = "a"
local function tracks(first, last)
  local list = {}
  for i = first, last do list[#list+1] = { ID=tostring(i), Title="Track "..i, Author="Band" } end
  return list
end
resolve_stream_url = function() return "fixture" end
api_wave_feedback = function() end
api_liked_tracks = function() return {tracks = tracks(1,63)} end
local function call(op, args) return music({op=op, args=args}).value end

local album = parse_album_item({id=1,title="Album",artists={{name="Artist"}}})
assert(album.Author=="Artist")
call("play_liked", {index=62})
assert(state.track.ID=="63" and #state.queue==0)
call("repeat", {mode="all",on=false})
call("next")
assert(state.track.ID=="1" and #call("snapshot").next==50)
call("repeat", {mode="one",on=true})
advance_next(false)
assert(state.track.ID=="1")
call("repeat", {mode="off",on=false})
advance_next(false)
assert(state.track.ID=="2")

api_wave_start = function()
  state.wave_session="session"
  return "first", tracks(91,95)
end
api_request = function() return {sequence=tracks(93,150),batchId="second"} end
start_wave()
assert(#state.queue==0 and state.track.ID=="91")
call("repeat", {mode="all"})
call("repeat", {mode="one"})
call("repeat", {mode="off"})
assert(state.wave_mode and not state.playlist and #state.related==4)
clock = clock+2000
fill_wave()
local q = call("snapshot").next
assert(#q==50 and q[1].ID=="92" and q[50].ID=="141")
local cmd = {index=4,to=0,expected="96",target="92"}
call("queue_move",cmd)
assert(not pcall(call,"queue_move",cmd))
call("queue_play",{index=0,expected="96"})
assert(state.wave_batch_id=="second")
call("next")
assert(state.wave_batch_id=="first" and state.track.ID=="92")

api_search = function() return tracks(10,10) end
api_similar = function(id)
  if id=="10" then return tracks(10,30) end
  return tracks(10,70)
end
call("play",{query="band"})
assert(not state.wave_mode and #state.related==20)
for _, mode in ipairs({"all", "one", "off"}) do
  call("repeat", {mode=mode})
  assert(call("snapshot").repeat_mode==mode)
end
assert(not state.playlist and #state.related==20 and #state.queue==0)
call("unqueue",{index=0,expected="11"})
clock=clock+2000
fill_similar()
q=call("snapshot").next
assert(#q==50 and q[1].ID=="12" and q[50].ID=="61")
call("repeat", {mode="all"})
for i = 12,61 do
  advance_next(false)
  assert(state.track.ID==tostring(i))
end
advance_next(false)
assert(state.track.ID=="10" and #state.queue==50)
-- Даже при выпадении исходного порядка не оставляем ту же песню следующей.
jarvis.random=function(_,hi) return hi end
state.playlist=false
state.wave_mode=true
state.queue=tracks(1,3)
state.related=tracks(5,7)
state.pos=17
local current,gen=state.track,state.audio_gen
assert(call("queue_shuffle"):find("Перемешал"))
assert(state.track==current and state.audio_gen==gen and state.pos==17)
assert(state.queue[1].ID=="2" and state.related[1].ID=="6")
assert(#state.queue==3 and #state.related==3)
local agent={}
for _,t in ipairs(make_tools()) do agent[t.name]=t.handler end
assert(agent.ym_queue({action="shuffle"}):find("Перемешал"))
state.related={}
state.queue=tracks(1,1)
assert(call("queue_shuffle"):find("два разных"))
state.queue={}
assert(call("queue_shuffle"):find("активен. Очередь"))
local q=agent.ym_player({view="queue"})
assert(q.current.id==current.ID and #q.items==0)
state.phase="paused"
assert(call("queue_shuffle"):find("на паузе"))
state.track.live_id="test"
assert(call("queue_shuffle"):find("прямой эфир"))
print("Yandex Music queue tests passed")
]=]
assert(load(code:sub(1,start)..test, "@main.lua"))()
