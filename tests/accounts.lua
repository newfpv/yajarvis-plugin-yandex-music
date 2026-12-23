-- Run from the plugin directory with lua tests/accounts.lua (Lua 5.4).
-- jarvis.norm здесь ничего не меняет, поэтому имена сразу строчными.
-- Фразы с «для …»: владелец аккаунта это или просто название плейлиста.
local f = assert(io.open("main.lua", "r"))
local code = f:read("*a")
f:close()
local start = assert(code:find("\nreturn {\n  init = init,", 1, true))
local test = [=[
jarvis = { norm = tostring, status = function() end, md5 = function() return "0123456789" end }
state.accounts = {
  {id="a", token="ta", label="аня", aliases={"анечка"}, voiceprint_id="v1"},
  {id="d", token="td", label="дима", aliases={}, voiceprint_id=""},
}
state.default_account_id = "a"
local function who(phrase)
  local act = parse_fast_command(phrase)
  if not act then return nil end
  local acc = act.matched_acc or (act.account ~= "" and find_account_by_query(act.account)) or nil
  return act.kind, act.query, acc and acc.id or act.account
end
local function check(phrase, kind, query, account)
  local k, q, a = who(phrase)
  assert(k == kind and q == query and (a or "") == (account or ""),
    phrase .. ": " .. tostring(k) .. " / " .. tostring(q) .. " / " .. tostring(a))
end
check("включи мою волну для димы", "wave", nil, "d")
check("включи мою волну для аккаунта дима", "wave", nil, "d")
check("включи мою волну", "wave", nil)
check("включи мою волну для сна", "wave", nil)
check("включи волну для сна", nil, nil)
check("включи волну для ани", "wave", nil, "a")
check("включи на яндекс музыке плейлист для бега", "playlist", "для бега")
check("включи плейлист дорога для димы на яндекс музыке", "playlist", "дорога", "d")
check("включи яндекс музыку", "wave", nil)
check("включи мою волну для аккаунта петя", "wave", nil, "петя")
assert(find_account_by_speaker({id="v1", name="Кто-то", confident=true}).id == "a")
assert(find_account_by_speaker({id="v1", name="аня", confident=false}) == nil)
print("Yandex Music account tests passed")
]=]
assert(load(code:sub(1,start)..test, "@main.lua"))()
