local callbacks, json = {}, json or dofile("tests/codec.lua")
jarvis = {
  json = json,
  norm = tostring,
  settings = { ynison_enabled = true },
  store = { get = function() end, set = function() end },
  log = print,
  status = function() end,
  now = function()
    return 100000
  end,
  timers = {
    every = function(t, cb)
      callbacks[t] = cb
      return t
    end,
    cancel = function(t)
      callbacks[t] = nil
    end,
  },
  ws = {
    open = function()
      error("Unexpected connection")
    end,
  },
  audio = { stop = function() end },
}
local plugin = dofile("main.lua")
plugin.init()
assert(plugin.command("включи синхронизацию яндекс музыки"):find("войдите"))
callbacks[650]()
assert(plugin.music({ op = "snapshot" }).value.ynison.state == "signed_out")
assert(plugin.page_render().fields.ynison_status.value:find("Войдите", 1, true))
plugin.stop()
assert(not callbacks[650])
print("Signed out OK")
