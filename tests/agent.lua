local f=assert(io.open("main.lua","r"))
local src=f:read("*a")
f:close()
local marker=assert(src:find("\nreturn {\n  init = init,",1,true))
assert(load(src:sub(1,marker)..[=[
local diff
jarvis={norm=function(s)return s end, urlencode=function(s)return s end,
 json={decode=function()return {}end,encode=function(t)diff=t[1];return "data" end}}
local tools={}
for _,t in ipairs(make_tools()) do tools[t.name]=t.handler end
assert(music({op="radio_resolve",args={query="русское радио"}}).value.station_id=="rusradio")
assert(music({op="radio_resolve",args={query="новое радио"}}).value.station_id=="new_radio")
assert(not music({op="radio_resolve",args={query="радио"}}).value.station_id)
assert(type(tools.ym_player({view="current"}))=="string")
local acc={id="home",uid=123}
current_playback_account=function() return acc end
resolve_playback_account=current_playback_account
account_status=current_playback_account
local track={ID="10",AlbumID="30",Title="music",Url="private"}
api_search=function()return {track} end
api_liked_tracks=function()return {tracks={track}} end
local item=tools.ym_search({kind="track",query="x"}).items[1]
assert(item.title=="music" and item.album_id=="30" and not item.Url)
assert(tools.ym_library({view="tracks"}).items[1].id=="10")
local writes=0
api_request=function(method,path,body)
 if path:find("/rotor/stations") then return {{station={name="style",id={type="genre",tag="sample"}}}} end
 if path:find("/rotor/session") then error("unavailable") end
 if method=="GET" then return {kind=7,uid=123,revision=3,trackCount=1,tracks={{id=10}}} end
 assert(method=="POST")
 if path:find("/create") then assert(body=="visibility=private&title=demo")
 else assert(path=="/users/123/playlists/7/change" and body:find("revision=3")) end
 writes=writes+1
 return {kind=7,revision=4}
end
assert(resolve_seed({seed="genre"},"style")=="genre:sample")
assert(not pcall(resolve_seed,{seed="genre"},"unknown"))
local options={station="genre:sample",mood="calm",language="russian",diversity="discover"}
local seeds=wave_seeds(options)
assert(seeds[1]=="genre:sample" and #seeds==4)
assert(not pcall(api_wave_start,options))
local edit=tools.ym_playlist_edit
assert(edit({action="create",title="demo"}).playlist=="7")
local a={playlist="7",action="append",revision=2,id="10",album_id="30"}
edit(a)
assert(writes==1)
a.revision=3
edit(a)
assert(writes==2 and diff.at==1 and diff.tracks[1].albumId=="30")
a.action="remove";a.position=1;a.id="20"
edit(a)
assert(writes==2)
a.id="10"
edit(a)
assert(writes==3 and diff.from==0 and diff.to==1)
state.queue={track}
tools.ym_queue({action="remove",position=1,id="8"})
assert(#state.queue==1)
local likes=0
api_like_track=function()likes=likes+1 end
is_active=function()return true end
state.track=track
tools.ym_preferences({action="like",kind="track",id="9"})
assert(likes==0)
tools.ym_preferences({action="like",kind="track",id="10"})
assert(likes==1)
jarvis.now=function() return 10000 end
jarvis.fetch=function(url)
 if url:find("radio.yandex.ru",1,true) then
   return {ok=true,body='"slug":"test-fm","name":"test fm","cardInfo":{}'}
 end
 assert(url:match("/radio%-stream/test_fm$"))
 return {ok=true,body="card"}
end
jarvis.json.decode=function(s)
 if s=="card" then return {result={active=true,available=true,title="test fm",radioId="test_fm",streamUrl="https://radio.invalid/main.m3u8"}} end
 return {}
end
local generation=0
jarvis.audio={play=function(url)
 assert(url=="https://radio.invalid/main.m3u8")
 generation=generation+1
 return {generation=generation}
end,stop=function()end,state=function()return {generation=generation,playing=true}end}
assert(tools.ym_radio_search({query="test"}).stations[1]=="test fm")
assert(music({op="play",args={station_id="test_fm",query="test fm"}}).value.live_generation==1)
assert(music({op="radio_status",args={generation=1}}).value.status=="playing")
music({op="pause"})
assert(state.phase=="paused")
music({op="resume"})
assert(generation==2)
music({op="stop"})
assert(state.phase=="idle")
print("Agent tools, radio and custom wave tests passed")
]=],"@main.lua"))()
