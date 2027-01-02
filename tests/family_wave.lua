-- Lua 5.4. No credentials, network or playback.
local f = assert(io.open("main.lua"))
local code = f:read("a")
f:close()
local start = assert(code:find("\nreturn {\n  init = init,", 1, true))
local test = [=[
local scheduled = 0
jarvis = {
  norm = tostring, settings = { ask_wave_profile = true },
  timers = { after = function() scheduled = scheduled + 1 end },
}
state.accounts = {{id="a", label="папа", aliases={"папы"}, voiceprint_id="a"}}
state.default_account_id = "a"
assert(resolve_playback_account({}, "", true).id == "a")
state.accounts[2] = {id="b", label="мама", aliases={"мамы"}, voiceprint_id="b"}
state.accounts[3] = {id="c", label="брат", aliases={"брата"}, voiceprint_id="c"}
state.accounts[4] = {id="d", label="сестра", aliases={"сестры"}, voiceprint_id="d"}
for _, account in ipairs(state.accounts) do
  local who = {id=account.voiceprint_id, confident=true}
  assert(resolve_playback_account({speaker=who}, "", true).id == account.id)
  assert(resolve_playback_account({account=account.aliases[1]}, "", true).id == account.id)
end
for _, speaker in ipairs({{}, {id="a", confident=false}, {id="unknown", confident=true}}) do
  for _, op in ipairs({"play", "account_wave"}) do
    local ok, err = pcall(music, {op=op, args={query="моя волна", speaker=speaker}})
    assert(not ok and err == family_question, tostring(err))
  end
  assert(command("включи мою волну", {speaker=speaker}) == family_question)
end
assert(scheduled == 0)
assert(resolve_playback_account({}, "трек", false).id == "a")
local ctx = {speaker={id="a", confident=true}}
assert(command("включи мою волну для мамы", ctx):find("мама", 1, true))
assert(command("включи мою волну", ctx):find("папа", 1, true))
jarvis.settings.ask_wave_profile = nil
assert(command("включи мою волну", {}):find("папа", 1, true))
assert(scheduled == 3)
print("Family wave tests passed")
]=]
assert(load(code:sub(1, start)..test, "@main.lua"))()
