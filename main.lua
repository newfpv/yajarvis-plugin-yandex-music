-- Яндекс Музыка: официальный лёгкий Lua-плагин для воспроизведения без Алисы.
-- Сетевые запросы и декодирование MP3 выполняются ядром через jarvis.fetch / jarvis.md5 / jarvis.audio.

local API_BASE = "https://api.music.yandex.net"
local CLIENT_HEADER = "YandexMusicAndroid/24023621"
local DOWNLOAD_SALT = "XGRlBW9FXlekgbPrRHuSiA"
local AUTH_URL = "https://oauth.yandex.ru/authorize?response_type=token&client_id=23cabbbdc6cd418abb4b39c32c41195d"

local function arr(t)
  if type(t) ~= "table" or #t == 0 then
    return jarvis.json.decode("[]")
  end
  return t
end

local function trim(s)
  return tostring(s or ""):match("^%s*(.-)%s*$")
end

local function norm(s)
  return jarvis.norm(tostring(s or ""))
end

local function utf8_char_len(s)
  local n = utf8.len(s)
  if n then return n end
  return #s
end

local function utf8_slice(s, first, last)
  local len = utf8.len(s)
  if not len then
    return s:sub(first, last)
  end
  if first < 1 then first = 1 end
  if not last or last > len then last = len end
  if first > last then return "" end
  local b_start = utf8.offset(s, first)
  if not b_start then return "" end
  local b_end = utf8.offset(s, last + 1)
  if b_end then
    return s:sub(b_start, b_end - 1)
  end
  return s:sub(b_start)
end

local RU_CASE_SUFFIXES = {
  "ой", "ей", "ом", "ем", "ам", "ям", "ов", "ев",
  "а", "я", "е", "и", "у", "ю", "о", "ы", "ь", "й",
}

local RU_POSSESSIVE_SUFFIXES = {
  "иной", "ины", "ину", "ина", "ин",
}

local function strip_suffix_list(word, suffixes)
  local wlen = utf8_char_len(word)
  if wlen < 3 then return word end
  local min_stem = wlen <= 4 and 2 or 3
  for _, suf in ipairs(suffixes) do
    local slen = utf8_char_len(suf)
    if wlen - slen >= min_stem and word:sub(-#suf) == suf then
      return utf8_slice(word, 1, wlen - slen)
    end
  end
  return word
end

local function ru_stem(word)
  return strip_suffix_list(word, RU_CASE_SUFFIXES)
end

local function ru_word_matches(q_word, c_word)
  if q_word == "" or c_word == "" then return false end
  if q_word == c_word then return true end
  local cs = ru_stem(c_word)
  local qs = ru_stem(q_word)
  if utf8_char_len(qs) >= 2 and qs == cs then
    return true
  end
  return false
end

local function ru_word_possessive_matches(q_word, c_word)
  if q_word == "" or c_word == "" then return false end
  local qp = strip_suffix_list(q_word, RU_POSSESSIVE_SUFFIXES)
  if qp ~= q_word and utf8_char_len(qp) >= 2 then
    if qp == ru_stem(c_word) then return true end
  end
  return false
end

local function split_words(s)
  local out = {}
  for w in s:gmatch("%S+") do
    out[#out + 1] = w
  end
  return out
end

local function ru_name_matches(query_norm, cand_norm, allow_possessive)
  local q = trim(query_norm)
  local c = trim(cand_norm)
  if q == "" or c == "" then return false end
  if q == c then return true end
  local qw = split_words(q)
  local cw = split_words(c)
  if #qw ~= #cw then return false end
  for i = 1, #qw do
    if ru_word_matches(qw[i], cw[i]) then
      -- ok
    elseif allow_possessive and #qw == 1 and ru_word_possessive_matches(qw[i], cw[i]) then
      -- ok
    else
      return false
    end
  end
  return true
end

local function parse_aliases(raw)
  local out = {}
  local seen = {}
  local function push(item)
    local s = trim(item)
    local k = norm(s)
    if s ~= "" and k ~= "" and not seen[k] then
      seen[k] = true
      out[#out + 1] = s
    end
  end
  if type(raw) == "table" then
    for _, v in ipairs(raw) do push(v) end
  elseif type(raw) == "string" then
    for part in raw:gmatch("[^,;\n]+") do
      push(part)
    end
  end
  return out
end

local function extract_token(raw)
  local s = trim(raw)
  if s == "" then return "" end
  local after = s:match("access_token=([^&#%s]+)")
  if after and after ~= "" then
    return trim(after)
  end
  for _, prefix in ipairs({ "^OAuth%s+", "^oauth%s+", "^Bearer%s+", "^bearer%s+" }) do
    local stripped = s:match(prefix .. "(.+)$")
    if stripped then
      return trim(stripped)
    end
  end
  return s
end

local function cover_url(raw)
  local s = trim(raw)
  if s == "" then return "" end
  local sized = s:gsub("%%%%", "400x400")
  if sized:match("^https?://") then
    return sized
  end
  return "https://" .. sized:gsub("^/+", "")
end

local function value_id_str(v)
  if type(v) == "string" then
    local head = v:match("^([^:]+)") or v
    return trim(head)
  elseif type(v) == "number" then
    return tostring(math.floor(v))
  end
  return ""
end

local function parse_track(v)
  if type(v) ~= "table" then return nil end
  local inner = type(v.track) == "table" and v.track or v
  local id = value_id_str(inner.id or inner.ID)
  if id == "" then return nil end
  if inner.available == false then return nil end
  local base_title = trim(inner.title or inner.Title)
  if base_title == "" then return nil end
  local version = trim(inner.version)
  local title = version ~= "" and (base_title .. " (" .. version .. ")") or base_title
  local authors = {}
  local artists_list = {}
  local raw_artists = inner.artists or inner.Artists
  if type(raw_artists) == "table" then
    for _, a in ipairs(raw_artists) do
      if type(a) == "table" then
        local name = trim(a.name or a.Name)
        if name ~= "" then
          authors[#authors + 1] = name
          artists_list[#artists_list + 1] = { ID = value_id_str(a.id or a.ID), Name = name }
        end
      end
    end
  end
  local author = #authors > 0 and table.concat(authors, ", ") or trim(inner.Author or inner.author)
  local first_album = type(inner.albums) == "table" and inner.albums[1] or nil
  local album = type(first_album) == "table" and trim(first_album.title) or trim(inner.Album or inner.album)
  local album_id = type(first_album) == "table" and value_id_str(first_album.id) or ""
  local art_raw = trim(inner.coverUri)
  if art_raw == "" then art_raw = trim(inner.ogImage) end
  if art_raw == "" and type(first_album) == "table" then art_raw = trim(first_album.coverUri) end
  if art_raw == "" then art_raw = trim(inner.Art or inner.art) end
  local art = cover_url(art_raw)
  local dur_ms = tonumber(inner.durationMs)
  local duration = dur_ms and math.floor(dur_ms / 1000) or math.floor(tonumber(inner.Duration or inner.duration) or 0)
  local url = album_id ~= "" and ("https://music.yandex.ru/album/" .. album_id .. "/track/" .. id)
    or ("https://music.yandex.ru/track/" .. id)
  return {
    ID = id,
    AlbumID = album_id,
    Title = title,
    Author = author,
    Artists = arr(artists_list),
    Album = album,
    Art = art,
    Url = url,
    Duration = duration,
  }
end

local function empty_track()
  return {
    ID = "",
    Title = "",
    Author = "",
    Artists = (jarvis and jarvis.json) and arr({}) or {},
    Album = "",
    Art = "",
    Url = "",
    Duration = 0,
  }
end

local function shuffle_list(list)
  local n = #list
  for i = n, 2, -1 do
    local j = jarvis.random(1, i)
    list[i], list[j] = list[j], list[i]
  end
end

local cfg = {
  token = "",
  high_quality = true,
  account = nil,
  -- «Настроить волну» как в приложении: характер, настроение, язык
  wave_diversity = "default",
  wave_mood = "all",
  wave_language = "any",
}

local state = {
  phase = "idle", -- idle | loading | buffering | playing | paused
  track = empty_track(),
  pos = 0,
  dur = 0,
  queue = {},
  related = {},
  prev_stack = {},
  history = {},
  liked_ids = {},
  blocked = { tracks = {}, artists = {} },
  radio = true,
  is_repeat = false,
  repeat_all = false,
  playlist = false,
  played = {},
  wave_fill_at = 0,
  similar_seen = {},
  similar_requests = 0,
  wave_batches = {},
  wave_mode = false,
  wave_batch_id = "",
  -- сессия «Моей волны» нового API (/rotor/session); пусто — старый /rotor/station
  wave_session = "",
  wave_played = {},
  liked_cache = nil,
  -- очередь, в которую по мере загрузки добавляется остаток «Мне нравится»
  liked_follow = nil,
  audio_gen = 0,
  consecutive_errors = 0,
  error = "",
  accounts = {},
  default_account_id = "",
  playback_account_id = "",
}

local function find_account_by_id(id)
  local target = trim(id)
  if target == "" then return nil, nil end
  for i, acc in ipairs(state.accounts) do
    if acc.id == target then return acc, i end
  end
  return nil, nil
end

local function find_account_by_token(tok)
  local t = trim(tok)
  if t == "" then return nil, nil end
  for i, acc in ipairs(state.accounts) do
    if acc.token == t then return acc, i end
  end
  return nil, nil
end

local function default_account()
  local acc = find_account_by_id(state.default_account_id)
  if acc then return acc end
  return state.accounts[1]
end

local function current_playback_account()
  local acc = find_account_by_id(state.playback_account_id)
  if acc then return acc end
  return default_account()
end

local function account_display_label(acc)
  if not acc then return "" end
  if trim(acc.label) ~= "" then return trim(acc.label) end
  if trim(acc.display_name) ~= "" then return trim(acc.display_name) end
  if trim(acc.login) ~= "" then return trim(acc.login) end
  if (tonumber(acc.uid) or 0) > 0 then return "UID " .. tostring(math.floor(tonumber(acc.uid))) end
  return "Аккаунт"
end

local function account_public(acc)
  local is_active_now = state.phase ~= "idle"
  return {
    id = acc.id,
    label = trim(acc.label),
    aliases = arr(acc.aliases),
    voiceprint_id = trim(acc.voiceprint_id),
    uid = tonumber(acc.uid) or 0,
    login = trim(acc.login),
    display_name = trim(acc.display_name),
    has_plus = acc.has_plus == true,
    verified = acc.verified == true,
    active = (acc.id == state.default_account_id),
    playing = (acc.id == state.playback_account_id and is_active_now),
  }
end

local function accounts_public_list()
  local out = {}
  for _, acc in ipairs(state.accounts) do
    out[#out + 1] = account_public(acc)
  end
  return out
end

local function refresh_status_badge()
  local count = #state.accounts
  if count == 0 then
    jarvis.status("Нужен OAuth-токен")
    return
  end
  local def = default_account()
  if count == 1 and def then
    local who = (trim(def.display_name) ~= "" and def.display_name ~= def.login)
      and (def.display_name .. " (" .. def.login .. ")")
      or (trim(def.label) ~= "" and def.label
        or (trim(def.login) ~= "" and def.login
          or ((tonumber(def.uid) or 0) > 0 and ("UID " .. tostring(math.floor(tonumber(def.uid)))) or "")))
    if who == "" then
      jarvis.status("")
    elseif def.verified then
      jarvis.status(who .. (def.has_plus and " · Плюс" or " · без Плюса"))
    else
      jarvis.status(who)
    end
    return
  end
  local label = account_display_label(def)
  jarvis.status(label .. " · " .. tostring(count) .. " акк.")
end

local function save_accounts()
  if not jarvis.store then return end
  pcall(jarvis.store.set, "accounts", arr(state.accounts))
  pcall(jarvis.store.set, "active_account_id", state.default_account_id)
end

local function blocked_store_key()
  local acc_id = trim(state.playback_account_id)
  if acc_id == "" then acc_id = trim(state.default_account_id) end
  if acc_id == "" then acc_id = "default" end
  return "dont_recommend_" .. acc_id
end

local function load_blocked()
  state.blocked = { tracks = {}, artists = {} }
  if not jarvis.store then return end
  local ok, saved = pcall(jarvis.store.get, blocked_store_key())
  if ok and type(saved) == "table" then
    if type(saved.tracks) == "table" then state.blocked.tracks = saved.tracks end
    if type(saved.artists) == "table" then state.blocked.artists = saved.artists end
  end
end

local function save_blocked()
  local data
  if #state.blocked.tracks > 0 or #state.blocked.artists > 0 then
    data = { tracks = arr(state.blocked.tracks), artists = arr(state.blocked.artists) }
  end
  local ok = pcall(jarvis.store.set, blocked_store_key(), data)
  if not ok then
    load_blocked()
    error("Не удалось сохранить исключения на колонке. Проверьте свободное место.")
  end
end

local function is_blocked_track(tr)
  if type(tr) ~= "table" then return false end
  local tid = trim(tr.ID)
  local tnorm = norm(tr.Title)
  for _, bt in ipairs(state.blocked.tracks) do
    if type(bt) == "table" then
      local bid = trim(bt.id)
      if bid ~= "" and tid ~= "" and bid == tid then return true end
      if bid == "" and trim(bt.norm_title) ~= "" and bt.norm_title == tnorm then return true end
    end
  end
  local artists = type(tr.Artists) == "table" and tr.Artists or {}
  local author_norm = norm(tr.Author)
  for _, ba in ipairs(state.blocked.artists) do
    if type(ba) == "table" then
      local bid = trim(ba.id)
      local bnorm = trim(ba.norm)
      if #artists > 0 then
        for _, a in ipairs(artists) do
          if type(a) == "table" then
            local aid = trim(a.ID or a.id)
            local anorm = norm(a.Name or a.name)
            if (bid ~= "" and aid ~= "" and bid == aid) or ((bid == "" or aid == "") and bnorm ~= "" and bnorm == anorm) then
              return true
            end
          end
        end
      elseif bnorm ~= "" and author_norm ~= "" and author_norm == bnorm then
        return true
      end
    end
  end
  return false
end

local function filter_unblocked(list)
  local out = {}
  for _, t in ipairs(list) do
    if not is_blocked_track(t) then
      out[#out + 1] = t
    end
  end
  return out
end

local function purge_blocked_from_related()
  state.related = filter_unblocked(state.related)
end

local function add_blocked_track(id, title, author)
  local tid = trim(id)
  local tnorm = norm(title)
  if tid == "" and tnorm == "" then return end
  for _, bt in ipairs(state.blocked.tracks) do
    if (tid ~= "" and bt.id == tid) or (tid == "" and bt.norm_title == tnorm) then
      return
    end
  end
  table.insert(state.blocked.tracks, 1, {
    id = tid,
    title = trim(title),
    author = trim(author),
    norm_title = tnorm,
  })
  save_blocked()
end

local function add_blocked_artists(artists)
  if type(artists) ~= "table" or #artists == 0 then return end
  local changed = false
  for _, a in ipairs(artists) do
    if type(a) == "table" then
      local aid = trim(a.ID or a.id)
      local aname = trim(a.Name or a.name)
      local anorm = norm(aname)
      if aid ~= "" or anorm ~= "" then
        local found = nil
        for _, ba in ipairs(state.blocked.artists) do
          if (aid ~= "" and ba.id == aid) or ((aid == "" or trim(ba.id) == "") and anorm ~= "" and ba.norm == anorm) then
            found = ba
            break
          end
        end
        if found then
          if trim(found.id) == "" and aid ~= "" then
            found.id = aid
            changed = true
          end
        else
          table.insert(state.blocked.artists, 1, {
            id = aid,
            name = aname ~= "" and aname or aid,
            norm = anorm,
          })
          changed = true
        end
      end
    end
  end
  if changed then save_blocked() end
end

local function find_blocked_item(kind, id, name)
  local list = kind == "artist" and state.blocked.artists or state.blocked.tracks
  local target = norm(name)
  local match
  for index, item in ipairs(list) do
    local label = kind == "artist" and item.norm or item.norm_title
    if (id ~= "" and trim(item.id) == id) or (id == "" and target ~= "" and label == target) then
      if match then error("Несколько совпадений. Выберите нужное в плеере.") end
      match = index
    end
  end
  if not match then error("Такого исключения нет в этом аккаунте.") end
  return list, match
end

local function reset_account_caches()
  state.wave_session = ""
  state.wave_batch_id = ""
  state.wave_batches = {}
  state.wave_played = {}
  state.liked_ids = {}
  state.liked_cache = nil
  state.liked_follow = nil
  state.related = {}
  state.queue = {}
  state.played = {}
  state.similar_seen = {}
  state.similar_requests = 0
  state.playlist = false
  state.repeat_all = false
  cfg.account = nil
end

local function normalize_account_entry(raw)
  if type(raw) ~= "table" then return nil end
  local tok = extract_token(raw.token)
  if tok == "" then return nil end
  local id = trim(raw.id)
  if id == "" then
    id = "acc_" .. jarvis.md5(tok):sub(1, 8)
  end
  return {
    id = id,
    token = tok,
    label = trim(raw.label),
    aliases = parse_aliases(raw.aliases),
    voiceprint_id = trim(raw.voiceprint_id),
    uid = tonumber(raw.uid) or 0,
    login = trim(raw.login),
    display_name = trim(raw.display_name),
    has_plus = raw.has_plus == true,
    verified = raw.verified == true,
  }
end

local function load_accounts()
  state.accounts = {}
  state.default_account_id = ""
  state.playback_account_id = ""
  if not jarvis.store then return end
  local ok_list, saved_list = pcall(jarvis.store.get, "accounts")
  if ok_list and type(saved_list) == "table" then
    local seen_ids = {}
    for _, item in ipairs(saved_list) do
      local acc = normalize_account_entry(item)
      if acc and not seen_ids[acc.id] then
        seen_ids[acc.id] = true
        state.accounts[#state.accounts + 1] = acc
      end
    end
  end
  local ok_active, active_id = pcall(jarvis.store.get, "active_account_id")
  if ok_active and type(active_id) == "string" and find_account_by_id(active_id) then
    state.default_account_id = trim(active_id)
  elseif state.accounts[1] then
    state.default_account_id = state.accounts[1].id
  end
  local def = default_account()
  if def then
    state.playback_account_id = def.id
    cfg.token = def.token
  else
    cfg.token = ""
  end
end

local function upsert_account(token_raw, opts)
  opts = type(opts) == "table" and opts or {}
  local tok = extract_token(token_raw)
  if tok == "" then
    error("Укажите OAuth-токен Яндекс Музыки")
  end
  local existing = find_account_by_token(tok)
  local acc
  if existing then
    acc = existing
    if opts.label ~= nil and trim(opts.label) ~= "" then
      acc.label = trim(opts.label)
    end
    if opts.aliases ~= nil then
      acc.aliases = parse_aliases(opts.aliases)
    end
    if opts.voiceprint_id ~= nil then
      acc.voiceprint_id = trim(opts.voiceprint_id)
    end
  else
    local id = "acc_" .. jarvis.md5(tok):sub(1, 8)
    while find_account_by_id(id) do
      id = id .. tostring(jarvis.random(0, 9))
    end
    acc = {
      id = id,
      token = tok,
      label = trim(opts.label),
      aliases = parse_aliases(opts.aliases),
      voiceprint_id = trim(opts.voiceprint_id),
      uid = 0,
      login = "",
      display_name = "",
      has_plus = false,
      verified = false,
    }
    state.accounts[#state.accounts + 1] = acc
  end
  if acc.voiceprint_id ~= "" then
    for _, other in ipairs(state.accounts) do
      if other.id ~= acc.id and other.voiceprint_id == acc.voiceprint_id then
        other.voiceprint_id = ""
      end
    end
  end
  local should_select = (state.default_account_id == "") or (opts.select ~= false)
  if should_select then
    state.default_account_id = acc.id
    if state.phase == "idle" or state.playback_account_id == "" then
      state.playback_account_id = acc.id
      reset_account_caches()
      load_blocked()
    end
    cfg.token = acc.token
    cfg.account = nil
  end
  save_accounts()
  refresh_status_badge()
  return acc
end

local function activate_playback_account(acc)
  if not acc then return nil end
  if state.playback_account_id ~= acc.id then
    state.playback_account_id = acc.id
    reset_account_caches()
    load_blocked()
  end
  cfg.token = acc.token
  return acc
end

local function available_account_names()
  local names = {}
  for _, acc in ipairs(state.accounts) do
    names[#names + 1] = "«" .. account_display_label(acc) .. "»"
  end
  return table.concat(names, ", ")
end

local function account_candidates(acc)
  local list = {}
  local function add(v)
    local n = norm(v)
    if n ~= "" then list[#list + 1] = n end
  end
  add(acc.label)
  add(acc.display_name)
  add(acc.login)
  if type(acc.aliases) == "table" then
    for _, a in ipairs(acc.aliases) do add(a) end
  end
  return list
end

local function find_account_by_query(query)
  local q = trim(query)
  if q == "" then
    return nil, "Не указан аккаунт."
  end
  if #state.accounts == 0 then
    return nil, "Укажите OAuth-токен Яндекс Музыки в разделе «Подключения»."
  end
  local q_lower = q:lower()
  for _, acc in ipairs(state.accounts) do
    if acc.id:lower() == q_lower
      or (trim(acc.login) ~= "" and acc.login:lower() == q_lower)
      or ((tonumber(acc.uid) or 0) > 0 and tostring(math.floor(tonumber(acc.uid))) == q)
    then
      return acc, nil
    end
  end
  local nq = norm(q)
  local exact = {}
  for _, acc in ipairs(state.accounts) do
    for _, cand in ipairs(account_candidates(acc)) do
      if cand == nq then
        exact[#exact + 1] = acc
        break
      end
    end
  end
  if #exact == 1 then return exact[1], nil end
  if #exact > 1 then
    local names = {}
    for _, a in ipairs(exact) do names[#names + 1] = "«" .. account_display_label(a) .. "»" end
    return nil, "Найдено несколько аккаунтов: " .. table.concat(names, ", ") .. ". Уточните имя."
  end
  local stemmed = {}
  for _, acc in ipairs(state.accounts) do
    for _, cand in ipairs(account_candidates(acc)) do
      if ru_name_matches(nq, cand, false) then
        stemmed[#stemmed + 1] = acc
        break
      end
    end
  end
  if #stemmed == 1 then return stemmed[1], nil end
  if #stemmed > 1 then
    local names = {}
    for _, a in ipairs(stemmed) do names[#names + 1] = "«" .. account_display_label(a) .. "»" end
    return nil, "Найдено несколько аккаунтов: " .. table.concat(names, ", ") .. ". Уточните имя."
  end
  local poss = {}
  for _, acc in ipairs(state.accounts) do
    for _, cand in ipairs(account_candidates(acc)) do
      if ru_name_matches(nq, cand, true) then
        poss[#poss + 1] = acc
        break
      end
    end
  end
  if #poss == 1 then return poss[1], nil end
  if #poss > 1 then
    local names = {}
    for _, a in ipairs(poss) do names[#names + 1] = "«" .. account_display_label(a) .. "»" end
    return nil, "Найдено несколько аккаунтов: " .. table.concat(names, ", ") .. ". Уточните имя."
  end
  return nil, "Аккаунт «" .. q .. "» не найден. Доступны: " .. available_account_names() .. "."
end

local function match_configured_account_silent(phrase)
  local nq = norm(phrase)
  if nq == "" or #state.accounts == 0 then return nil end
  local acc, err = find_account_by_query(phrase)
  if acc and not err then return acc end
  return nil
end

local function find_account_by_speaker(speaker)
  if type(speaker) ~= "table" or speaker.confident ~= true then
    return nil
  end
  local sp_id = trim(speaker.id)
  if sp_id ~= "" then
    for _, acc in ipairs(state.accounts) do
      if trim(acc.voiceprint_id) == sp_id then
        return acc
      end
    end
  end
  local sp_name = norm(speaker.name)
  if sp_name ~= "" then
    local hits = {}
    for _, acc in ipairs(state.accounts) do
      if trim(acc.voiceprint_id) == "" then
        for _, cand in ipairs(account_candidates(acc)) do
          if ru_name_matches(sp_name, cand, false) then
            hits[#hits + 1] = acc
            break
          end
        end
      end
    end
    if #hits == 1 then return hits[1] end
  end
  return nil
end

local function extract_account_from_query(raw_q)
  local q = trim(raw_q)
  if q == "" or #state.accounts == 0 then
    return q, nil
  end
  local explicit_patterns = {
    "^(.-)%s+для%s+аккаунта%s+(.+)$",
    "^(.-)%s+для%s+(.+)$",
    "^(.-)%s+аккаунта%s+(.+)$",
    "^(.-)%s+аккаунт%s+(.+)$",
    "^(.-)%s+от%s+(.+)$",
    "^аккаунта%s+(%S+)%s+(.+)$",
    "^аккаунт%s+(%S+)%s+(.+)$",
  }
  local n = norm(q)
  for idx, pat in ipairs(explicit_patterns) do
    local a, b = n:match(pat)
    if a and b then
      local head, tail = a, b
      if idx >= 6 then
        head, tail = b, a
      end
      local acc_raw = trim(tail)
      for _, suf in ipairs({ " на яндекс музыке", " в яндекс музыке", " через яндекс музыку", " яндекс музыка", " яндекс музыку", " яндекс", " вперемешку", " перемешай" }) do
        if #acc_raw > #suf and acc_raw:sub(-#suf) == suf then
          acc_raw = trim(acc_raw:sub(1, #acc_raw - #suf))
        end
      end
      local matched = match_configured_account_silent(acc_raw)
      if matched then
        return trim(head), matched
      end
    end
  end
  local words = split_words(n)
  if #words >= 2 then
    local last = words[#words]
    local rest_last = table.concat(words, " ", 1, #words - 1)
    if rest_last:find("волн", 1, true)
      or rest_last:find("лайк", 1, true)
      or rest_last:find("любим", 1, true)
      or rest_last:find("нравит", 1, true)
      or rest_last:find("избран", 1, true)
      or rest_last:find("понравивш", 1, true)
      or rest_last:find("плейлист", 1, true)
    then
      local matched = match_configured_account_silent(last)
      if matched then
        return trim(rest_last), matched
      end
    end
    local first = words[1]
    local rest_first = table.concat(words, " ", 2, #words)
    if rest_first:find("волн", 1, true)
      or rest_first:find("лайк", 1, true)
      or rest_first:find("любим", 1, true)
      or rest_first:find("нравит", 1, true)
      or rest_first:find("избран", 1, true)
      or rest_first:find("понравивш", 1, true)
      or rest_first:find("плейлист", 1, true)
    then
      local matched = match_configured_account_silent(first)
      if matched then
        return trim(rest_first), matched
      end
    end
  end
  return q, nil
end

local family_question = "Чью волну включить? Повторите команду с профилем, например: включи мою волну для папы."
local function ask_before_wave()
  return (jarvis.settings or {}).ask_wave_profile == true and #state.accounts > 1
end

local function resolve_playback_account(args, query_for_fallback, personal)
  args = type(args) == "table" and args or {}
  local explicit = trim(args.account)
  if explicit ~= "" then
    local acc, err = find_account_by_query(explicit)
    if not acc then error(err) end
    return acc, trim(query_for_fallback)
  end
  if query_for_fallback and trim(query_for_fallback) ~= "" then
    local cleaned, matched = extract_account_from_query(query_for_fallback)
    if matched then
      return matched, cleaned
    end
  end
  if type(args.speaker) == "table" then
    local matched = find_account_by_speaker(args.speaker)
    if matched then
      return matched, trim(query_for_fallback)
    end
  end
  if personal and ask_before_wave() then error(family_question, 0) end
  local def = default_account()
  if not def then
    error("Укажите OAuth-токен Яндекс Музыки в разделе «Подключения»")
  end
  return def, trim(query_for_fallback)
end

local function load_history()
  if not jarvis.store then return end
  local ok, saved = pcall(jarvis.store.get, "history")
  if ok and type(saved) == "table" then
    local out = {}
    for _, t in ipairs(saved) do
      if type(t) == "table" and trim(t.ID) ~= "" and trim(t.Title) ~= "" then
        out[#out + 1] = {
          ID = trim(t.ID),
          Title = trim(t.Title),
          Author = trim(t.Author),
          Artists = arr(type(t.Artists) == "table" and t.Artists or {}),
          Album = trim(t.Album),
          Art = trim(t.Art),
          Url = trim(t.Url),
          Duration = tonumber(t.Duration) or 0,
          Updated = tonumber(t.Updated) or 0,
        }
        if #out >= 40 then break end
      end
    end
    state.history = out
  end
end

local function save_history()
  if not jarvis.store then return end
  pcall(jarvis.store.set, "history", state.history)
end

local function record_history(track)
  if not track or trim(track.ID) == "" then return end
  local entry = {
    ID = trim(track.ID),
    Title = trim(track.Title),
    Author = trim(track.Author),
    Artists = arr(type(track.Artists) == "table" and track.Artists or {}),
    Album = trim(track.Album),
    Art = trim(track.Art),
    Url = trim(track.Url),
    Duration = tonumber(track.Duration) or 0,
    Updated = jarvis.now(),
  }
  local next_hist = { entry }
  for _, old in ipairs(state.history) do
    if old.ID ~= entry.ID then
      next_hist[#next_hist + 1] = old
      if #next_hist >= 40 then break end
    end
  end
  state.history = next_hist
  save_history()
end

local function apply_settings(s)
  s = type(s) == "table" and s or {}
  local tok = extract_token(s.token)
  if tok ~= "" then
    local existing = find_account_by_token(tok)
    if not existing then
      upsert_account(tok, { select = true })
    elseif state.default_account_id == "" then
      state.default_account_id = existing.id
      if state.playback_account_id == "" then
        state.playback_account_id = existing.id
        load_blocked()
      end
      cfg.token = existing.token
      save_accounts()
    end
  end
  cfg.high_quality = trim(s.quality) ~= "normal"
  local function pick(v, allowed, default)
    v = trim(v)
    for _, a in ipairs(allowed) do
      if v == a then return v end
    end
    return default
  end
  cfg.wave_diversity = pick(s.wave_diversity, { "default", "favorite", "popular", "discover" }, "default")
  cfg.wave_mood = pick(s.wave_mood, { "all", "active", "fun", "calm", "sad" }, "all")
  cfg.wave_language = pick(s.wave_language, { "any", "russian", "not-russian" }, "any")
  refresh_status_badge()
end

local function is_playing()
  return state.phase == "playing" or state.phase == "buffering"
end

local function is_active()
  return state.phase ~= "idle"
end

local function remote_state()
  local active = is_active()
  local status_text
  if state.phase == "idle" then
    status_text = state.error ~= "" and state.error or "Сейчас ничего не играет"
  elseif state.phase == "loading" then
    status_text = "Загружаю Яндекс Музыку"
  elseif state.phase == "paused" then
    status_text = "На паузе «" .. state.track.Title .. "»"
  else
    status_text = "Играет «" .. state.track.Title .. "»"
  end
  return {
    playing = is_playing(),
    active = active,
    paused = state.phase == "paused",
    proposal = false,
    personal_search = false,
    ["repeat"] = state.is_repeat,
    cur = active and state.track or empty_track(),
    pos = active and (math.floor((state.pos or 0) * 10 + 0.5) / 10) or 0,
    status = status_text,
  }
end

local ynison
local function build_snapshot()
  local active = is_active()
  local next_list = {}
  for _, t in ipairs(state.queue) do
    next_list[#next_list + 1] = t
    if #next_list >= 50 then break end
  end
  if #next_list < 50 and (state.radio or state.wave_mode) then
    for _, t in ipairs(state.related) do
      next_list[#next_list + 1] = t
      if #next_list >= 50 then break end
    end
  end
  local liked_list = {}
  for id, yes in pairs(state.liked_ids) do
    if yes then liked_list[#liked_list + 1] = id end
  end
  local hist = {}
  for i = 1, math.min(30, #state.history) do
    hist[i] = state.history[i]
  end
  local tr = active and state.track or empty_track()
  local dur = 0
  if active then
    dur = (state.dur and state.dur > 0) and state.dur or (tr.Duration or 0)
  end
  local active_acc = current_playback_account()
  return {
    source = "yandex-music",
    source_name = "Яндекс Музыка",
    ynison = ynison and ynison.stats(),
    playing = is_playing(),
    paused = state.phase == "paused",
    loading = state.phase == "loading" or state.phase == "buffering",
    track = tr,
    album = active and tr.Album or "",
    cover = active and tr.Art or "",
    link = active and tr.Url or "",
    pos = active and (state.pos or 0) or 0,
    dur = dur,
    next = arr(next_list),
    queue = #state.queue,
    wave = state.wave_mode,
    can_reorder = true,
    repeat_mode = state.is_repeat and "one" or state.repeat_all and "all" or "off",
    radio = state.radio,
    ["repeat"] = state.is_repeat,
    liked = active and tr.ID ~= "" and (state.liked_ids[tr.ID] == true) or false,
    can_like = true,
    liked_ids = arr(liked_list),
    history = arr(hist),
    blocked = { artists = arr(state.blocked.artists), tracks = arr(state.blocked.tracks) },
    error = state.error,
    account_id = active_acc and active_acc.id or "",
    account_name = active_acc and account_display_label(active_acc) or "",
    accounts = arr(accounts_public_list()),
  }
end

local function ok_reply(value)
  return { state = remote_state(), value = value }
end

local function auth_headers(tok)
  return {
    ["Authorization"] = "OAuth " .. tok,
    ["X-Yandex-Music-Client"] = CLIENT_HEADER,
    ["Accept-Language"] = "ru",
  }
end

local function api_request(method, path, body, extra_headers, custom_timeout_ms, acc_override)
  local acc = acc_override or current_playback_account()
  local tok = acc and acc.token or cfg.token
  if tok == "" then
    error("Укажите OAuth-токен Яндекс Музыки в разделе «Подключения»")
  end
  local headers = auth_headers(tok)
  if type(extra_headers) == "table" then
    for k, v in pairs(extra_headers) do headers[k] = v end
  end
  local resp = jarvis.fetch(API_BASE .. path, {
    method = method,
    headers = headers,
    body = body,
    timeout_ms = custom_timeout_ms or 8000,
  })
  if resp.status == 401 or resp.status == 403 then
    error("Токен Яндекс Музыки отклонён (HTTP " .. tostring(resp.status) .. "). Обновите OAuth-токен.")
  elseif not resp.ok then
    error("Яндекс Музыка: HTTP " .. tostring(resp.status))
  end
  local ok_dec, data = pcall(jarvis.json.decode, resp.body or "")
  if not ok_dec or type(data) ~= "table" then
    error("Яндекс Музыка: неверный формат ответа JSON")
  end
  if data.error and data.error ~= false then
    local msg = type(data.error) == "table" and trim(data.error.message or data.error.name) or tostring(data.error)
    if msg ~= "" then error("Яндекс Музыка: " .. msg) end
  end
  return data.result ~= nil and data.result or data
end

local function account_status(acc_override, force)
  local acc = acc_override or current_playback_account()
  if not acc or acc.token == "" then
    error("Укажите OAuth-токен Яндекс Музыки в разделе «Подключения»")
  end
  if not force and acc.verified and (tonumber(acc.uid) or 0) > 0 then
    return {
      uid = acc.uid,
      login = acc.login,
      display_name = acc.display_name,
      has_plus = acc.has_plus,
      account = acc,
    }
  end
  local r = api_request("GET", "/account/status", nil, nil, 7000, acc)
  local raw_acc = type(r.account) == "table" and r.account or {}
  local uid = tonumber(raw_acc.uid) or 0
  if uid <= 0 then
    error("Яндекс Музыка не вернула uid аккаунта")
  end
  local has_plus = false
  if type(r.plus) == "table" and r.plus.hasPlus == true then
    has_plus = true
  elseif type(r.subscription) == "table" and type(r.subscription.autoRenewable) == "table" and #r.subscription.autoRenewable > 0 then
    has_plus = true
  end
  local login = trim(raw_acc.login)
  local display_name = trim(raw_acc.displayName or raw_acc.fullName)
  local dup = nil
  for i, other in ipairs(state.accounts) do
    if other.id ~= acc.id and (tonumber(other.uid) or 0) == uid then
      dup = { idx = i, acc = other }
      break
    end
  end
  if dup then
    local target = dup.acc
    target.token = acc.token
    target.login = login
    target.display_name = display_name
    target.has_plus = has_plus
    target.verified = true
    if trim(target.label) == "" then
      target.label = trim(acc.label) ~= "" and trim(acc.label) or (display_name ~= "" and display_name or login)
    end
    if trim(acc.voiceprint_id) ~= "" then
      target.voiceprint_id = trim(acc.voiceprint_id)
    end
    if state.default_account_id == acc.id then state.default_account_id = target.id end
    if state.playback_account_id == acc.id then
      state.playback_account_id = target.id
      load_blocked()
    end
    for i, item in ipairs(state.accounts) do
      if item.id == acc.id then
        table.remove(state.accounts, i)
        break
      end
    end
    acc = target
  else
    acc.uid = uid
    acc.login = login
    acc.display_name = display_name
    acc.has_plus = has_plus
    acc.verified = true
    if trim(acc.label) == "" then
      acc.label = display_name ~= "" and display_name or login
    end
  end
  cfg.account = { token = acc.token, info = { uid = acc.uid, login = acc.login, display_name = acc.display_name, has_plus = acc.has_plus } }
  save_accounts()
  refresh_status_badge()
  return {
    uid = acc.uid,
    login = acc.login,
    display_name = acc.display_name,
    has_plus = acc.has_plus,
    account = acc,
  }
end

local function parse_tracks_array(arr_in)
  local out = {}
  if type(arr_in) ~= "table" then return out end
  for _, v in ipairs(arr_in) do
    local tr = parse_track(v)
    if tr then out[#out + 1] = tr end
  end
  return out
end

local function track_count_label(n)
  local count = math.floor(tonumber(n) or 0)
  if count <= 0 then return "" end
  local mod100 = count % 100
  local mod10 = count % 10
  local word = "треков"
  if mod100 < 11 or mod100 > 19 then
    if mod10 == 1 then word = "трек"
    elseif mod10 >= 2 and mod10 <= 4 then word = "трека" end
  end
  return tostring(count) .. " " .. word
end

local function parse_artists(artists)
  local authors = {}
  if type(artists) == "table" then
    for _, a in ipairs(artists) do
      if type(a) == "table" then
        local an = trim(a.name)
        if an ~= "" then authors[#authors + 1] = an end
      end
    end
  end
  return table.concat(authors, ", ")
end

local function editorial(v)
  local owner = type(v.owner) == "table" and v.owner or {}
  local login = trim(owner.login):lower()
  return value_id_str(owner.uid or v.uid) == "103372440" or login == "music-blog"
    or login == "yandex-music" or login == "yamusic"
    or (login == "" and norm(owner.name) == norm("Яндекс Музыка"))
end

local function parse_album_item(v)
  if type(v) ~= "table" then return nil end
  local id = value_id_str(v.id or v.ID)
  if id == "" then return nil end
  if v.available == false then return nil end
  local base_title = trim(v.title or v.Title)
  if base_title == "" then return nil end
  local version = trim(v.version)
  local title = version ~= "" and (base_title .. " (" .. version .. ")") or base_title
  local author = parse_artists(v.artists)
  if author == "" then author = trim(v.Author or v.author) end
  local art_raw = trim(v.coverUri)
  if art_raw == "" then art_raw = trim(v.ogImage) end
  local art = cover_url(art_raw)
  local year = tonumber(v.year)
  return {
    kind = "album",
    ID = id,
    Title = title,
    Author = editorial(v) and "Яндекс Музыка" or author,
    Count = track_count_label(v.trackCount),
    Single = v.type == "single",
    Year = (year and year > 0) and tostring(math.floor(year)) or "",
    Art = art,
    Thumb = art,
    Url = "https://music.yandex.ru/album/" .. id,
  }
end

local function playlist_cover(v)
  local cover = type(v.cover) == "table" and v.cover or {}
  local items = type(cover.itemsUri) == "table" and cover.itemsUri or {}
  local first = type(v.tracks) == "table" and v.tracks[1] or nil
  local track = type(first) == "table" and (first.track or first) or {}
  for _, raw in ipairs({ cover.uri or "", v.coverUri or "", v.ogImage or "",
      items[1] or "", cover.customCoverUri or "", type(v.cover) == "string" and v.cover or "",
      type(track) == "table" and track.coverUri or "" }) do
    if type(raw) == "string" and trim(raw) ~= "" then return cover_url(raw) end
  end
  return ""
end

local function parse_playlist_item(v)
  if type(v) ~= "table" then return nil end
  local owner = value_id_str(type(v.owner) == "table" and v.owner.uid or v.uid)
  local kind_str = value_id_str(v.kind)
  if owner == "" or kind_str == "" then return nil end
  local title = trim(v.title or v.Title)
  if title == "" then return nil end
  local author = type(v.owner) == "table" and trim(v.owner.name ~= "" and v.owner.name or v.owner.login) or ""
  local art = playlist_cover(v)
  local id = owner .. ":" .. kind_str
  return {
    kind = "playlist",
    ID = id,
    Title = title,
    Author = author,
    Count = track_count_label(v.trackCount),
    Art = art,
    Thumb = art,
    Url = "https://music.yandex.ru/users/" .. owner .. "/playlists/" .. kind_str,
  }
end

local function api_search(query, limit, kind)
  local q = trim(query)
  if q == "" then return {} end
  local search_type = trim(kind):lower()
  if search_type == "video" or search_type == "tracks" or search_type == "" then
    search_type = "track"
  elseif search_type ~= "album" and search_type ~= "playlist" and search_type ~= "all" then
    search_type = "track"
  end
  local path = "/search?type=" .. jarvis.urlencode(search_type) .. "&text=" .. jarvis.urlencode(q) .. "&page=0&nocorrect=false"
  local r = api_request("GET", path)
  local cap = limit or 20
  local out = {}
  local is_all = search_type == "all"
  local track_cap = is_all and 8 or cap
  local album_cap = is_all and 6 or cap
  local pl_cap = is_all and 6 or cap
  if search_type == "track" or is_all then
    local tracks = r.tracks and r.tracks.results or {}
    local added = 0
    for _, tr in ipairs(parse_tracks_array(tracks)) do
      tr.kind = "track"
      tr.Thumb = tr.Art
      out[#out + 1] = tr
      added = added + 1
      if added >= track_cap or #out >= cap then break end
    end
  end
  if search_type == "album" or is_all then
    local albums = r.albums and r.albums.results or {}
    if type(albums) == "table" then
      local added = 0
      for _, raw in ipairs(albums) do
        local item = parse_album_item(raw)
        if item then
          out[#out + 1] = item
          added = added + 1
          if added >= album_cap or #out >= cap then break end
        end
      end
    end
  end
  if search_type == "playlist" or is_all then
    local pls = r.playlists and r.playlists.results or {}
    if type(pls) == "table" then
      -- Сохраняем исходную релевантность внутри каждой группы до применения лимита.
      local curated, other = {}, {}
      for _, raw in ipairs(pls) do
        local item = parse_playlist_item(raw)
        if item then
          local dest = editorial(raw) and curated or other
          dest[#dest + 1] = item
        end
      end
      local added = 0
      for _, group in ipairs({ curated, other }) do
        for _, item in ipairs(group) do
          if added >= pl_cap or #out >= cap then break end
          out[#out + 1] = item
          added = added + 1
        end
      end
    end
  end
  return out
end

-- «Моя волна». Как приложение Яндекс Музыки: сессия /rotor/session/new (seeds user:onyourwave и
-- настройки волны), следующие треки — по очереди уже сыгранных, обратная связь — события
-- radioStarted / trackStarted / trackFinished / skip / like / dislike. Без события старта и без
-- обратной связи Яндекс отдаёт в основном лайкнутые треки. Нет сессии — старый /rotor/station.
local WAVE_STATION = "user:onyourwave"

local function wave_key(track_id, album_id)
  track_id = trim(track_id)
  album_id = trim(album_id)
  if album_id == "" and state.track and state.track.ID == track_id then
    album_id = trim(state.track.AlbumID)
  end
  if album_id ~= "" then return track_id .. ":" .. album_id end
  return track_id
end

-- Время в ISO 8601 (UTC) без os.date — его может не быть в песочнице.
local function iso_now()
  local ms = math.floor(jarvis.now())
  local secs = math.floor(ms / 1000)
  local days = math.floor(secs / 86400)
  local rem = secs - days * 86400
  local z = days + 719468
  local era = math.floor(z / 146097)
  local doe = z - era * 146097
  local yoe = math.floor((doe - math.floor(doe / 1460) + math.floor(doe / 36524) - math.floor(doe / 146096)) / 365)
  local y = yoe + era * 400
  local doy = doe - (365 * yoe + math.floor(yoe / 4) - math.floor(yoe / 100))
  local mp = math.floor((5 * doy + 2) / 153)
  local d = doy - math.floor((153 * mp + 2) / 5) + 1
  local m = mp < 10 and mp + 3 or mp - 9
  if m <= 2 then y = y + 1 end
  return string.format("%04d-%02d-%02dT%02d:%02d:%02d.%03dZ", y, m, d,
    math.floor(rem / 3600), math.floor(rem % 3600 / 60), rem % 60, ms % 1000)
end

local function wave_seeds()
  local seeds = { WAVE_STATION }
  if cfg.wave_diversity ~= "default" then seeds[#seeds + 1] = "settingDiversity:" .. cfg.wave_diversity end
  if cfg.wave_mood ~= "all" then seeds[#seeds + 1] = "settingMoodEnergy:" .. cfg.wave_mood end
  if cfg.wave_language ~= "any" then seeds[#seeds + 1] = "settingLanguage:" .. cfg.wave_language end
  return seeds
end

local JSON_HEADERS = { ["Content-Type"] = "application/json" }

-- Настройки волны для старого API (как «Настроить волну» в приложении).
local function apply_station_settings()
  local form = "moodEnergy=" .. jarvis.urlencode(cfg.wave_mood)
    .. "&diversity=" .. jarvis.urlencode(cfg.wave_diversity)
    .. "&language=" .. jarvis.urlencode(cfg.wave_language)
    .. "&type=rotor"
  pcall(api_request, "POST", "/rotor/station/" .. WAVE_STATION .. "/settings3", form,
    { ["Content-Type"] = "application/x-www-form-urlencoded" }, 4000)
end

local function station_tracks(last_key)
  local path = "/rotor/station/" .. WAVE_STATION .. "/tracks?settings2=true"
  if last_key and trim(last_key) ~= "" then
    path = path .. "&queue=" .. jarvis.urlencode(trim(last_key))
  end
  local r = api_request("GET", path)
  return trim(r.batchId), parse_tracks_array(r.sequence)
end

local function api_wave_feedback(batch_id, ev_type, track_id, total_played_s)
  if cfg.token == "" then return end
  local key = (track_id and trim(track_id) ~= "") and wave_key(track_id) or nil
  if state.wave_session ~= "" then
    local event = { type = ev_type, timestamp = iso_now() }
    if key then event.trackId = key end
    if total_played_s then event.totalPlayedSeconds = total_played_s end
    if ev_type == "radioStarted" then event.from = "radio-mobile-user-onyourwave-default" end
    pcall(api_request, "POST", "/rotor/session/" .. jarvis.urlencode(state.wave_session) .. "/feedback",
      jarvis.json.encode({ event = event, batchId = batch_id ~= "" and batch_id or nil }), JSON_HEADERS, 4000)
    return
  end
  if not batch_id or batch_id == "" then return end
  local payload = { type = ev_type, timestamp = tostring(math.floor(jarvis.now() / 1000)) }
  if key then payload.trackId = key end
  if total_played_s then payload.totalPlayedSeconds = total_played_s end
  if ev_type == "radioStarted" then payload.from = "user-onyourwave" end
  pcall(api_request, "POST",
    "/rotor/station/" .. WAVE_STATION .. "/feedback?batch-id=" .. jarvis.urlencode(batch_id),
    jarvis.json.encode(payload), JSON_HEADERS, 4000)
end

-- Начать волну: новая сессия, при ошибке — старая станция.
local function api_wave_start()
  state.wave_played = {}
  local ok, r = pcall(api_request, "POST", "/rotor/session/new", jarvis.json.encode({
    seeds = wave_seeds(),
    includeTracksInResponse = true,
    includeWaveModel = false,
    interactive = true,
  }), JSON_HEADERS)
  if ok and type(r) == "table" and trim(r.radioSessionId) ~= "" then
    local tracks = parse_tracks_array(r.sequence)
    if #tracks > 0 then
      state.wave_session = trim(r.radioSessionId)
      local bid = trim(r.batchId)
      api_wave_feedback(bid, "radioStarted", nil, nil)
      jarvis.log("Яндекс Музыка: Моя волна (сессия, " .. #tracks .. " треков)")
      return bid, tracks
    end
  end
  jarvis.log("Яндекс Музыка: сессия волны недоступна (" .. (ok and "пустой ответ" or tostring(r)) .. "), старый API станции")
  state.wave_session = ""
  apply_station_settings()
  local bid, tracks = station_tracks(nil)
  if #tracks == 0 then
    error("Яндекс Музыка: «Моя волна» не вернула треки")
  end
  api_wave_feedback(bid, "radioStarted", nil, nil)
  return bid, tracks
end

-- Следующая порция волны после трека `last_id`.
local function api_wave_tracks(last_track_id)
  local last_key = last_track_id and wave_key(last_track_id) or ""
  if last_key ~= "" then
    local played = state.wave_played
    if played[#played] ~= last_key then played[#played + 1] = last_key end
    while #played > 20 do table.remove(played, 1) end
  end
  if state.wave_session ~= "" then
    local ok, r = pcall(api_request, "POST", "/rotor/session/" .. jarvis.urlencode(state.wave_session) .. "/tracks",
      jarvis.json.encode({ queue = arr(state.wave_played) }), JSON_HEADERS)
    if ok and type(r) == "table" then
      local tracks = parse_tracks_array(r.sequence)
      if #tracks > 0 then return trim(r.batchId), tracks end
    end
    jarvis.log("Яндекс Музыка: сессия волны не отдала треки, перехожу на станцию")
    state.wave_session = ""
  end
  local bid, tracks = station_tracks(last_key)
  if #tracks == 0 then
    error("Яндекс Музыка: «Моя волна» не вернула треки")
  end
  return bid, tracks
end

local function api_similar(track_id)
  local id = trim(track_id)
  if id == "" then return {} end
  local ok, r = pcall(api_request, "GET", "/tracks/" .. jarvis.urlencode(id) .. "/similar", nil, nil, 2200)
  if not ok or type(r) ~= "table" then return {} end
  return parse_tracks_array(r.similarTracks)
end

-- id лайкнутых треков в порядке раздела «Мне нравится» (новые сверху).
local function api_liked_ids()
  local acc = account_status()
  local r = api_request("GET", "/users/" .. tostring(acc.uid) .. "/likes/tracks")
  local raw_likes = r.library and r.library.tracks or {}
  local ids = {}
  local id_set = {}
  for _, v in ipairs(raw_likes) do
    local id = value_id_str(type(v) == "table" and (v.id or v.ID) or v)
    if id ~= "" and not id_set[id] then
      id_set[id] = true
      ids[#ids + 1] = id
    end
  end
  state.liked_ids = id_set
  return ids
end

local LIKED_MAX = 3000
local LIKED_TTL_MS = 5 * 60 * 1000

local LIKED_BATCH = 100
-- Сколько частей грузить сразу, пока панель или голос ждут ответа.
local LIKED_FIRST = 5
local LIKED_WAIT_MS = 4000

-- Следующая часть списка. Не вышло — та же часть ещё раз, после третьей неудачи пропуск.
local function liked_step(load)
  local slice = {}
  local last = math.min(load.next + LIKED_BATCH - 1, load.count)
  for j = load.next, last do slice[#slice + 1] = load.ids[j] end
  local ok, res = pcall(api_request, "POST", "/tracks",
    "track-ids=" .. jarvis.urlencode(table.concat(slice, ",")),
    { ["Content-Type"] = "application/x-www-form-urlencoded" }, 12000)
  if not ok then
    load.tries = load.tries + 1
    load.error = res
    if load.tries < 3 then return {} end
    jarvis.log("«Мне нравится»: пропущены треки " .. load.next .. "–" .. last .. ": " .. tostring(res))
  end
  load.tries = 0
  load.next = last + 1
  local added = ok and parse_tracks_array(res) or {}
  for _, t in ipairs(added) do load.tracks[#load.tracks + 1] = t end
  if load.next > load.count then load.ids = nil end
  return added
end

-- Остаток большого списка грузится по таймеру: ядро прерывает вызов плагина через 20 секунд.
local function liked_rest(load)
  if not load.ids then return end
  jarvis.timers.after(load.tries > 0 and 1500 or 100, function()
    local follow = state.liked_follow
    if follow and follow.load ~= load then follow = nil end
    if state.liked_cache ~= load and not follow then return end
    local added = liked_step(load)
    if follow and is_active() then
      for _, t in ipairs(added) do
        local at = #state.queue + 1
        table.insert(state.queue, follow.shuffle and jarvis.random(1, at) or at, t)
      end
    end
    liked_rest(load)
  end)
end

-- Раздел «Мне нравится» (до 3000 треков); кеш на 5 минут, чтобы номер трека в панели совпадал
-- с порядком при воспроизведении. Большой список сначала приходит не весь: `ids` в ответе
-- остаётся, пока догружается остальное, а `tracks` растёт только с конца.
local function api_liked_tracks(refresh)
  local cache = state.liked_cache
  if cache and (cache.ids or not refresh) and jarvis.now() - cache.at < LIKED_TTL_MS then return cache end
  local from = jarvis.now()
  local ids = api_liked_ids()
  local load = { at = from, ids = ids, count = math.min(#ids, LIKED_MAX), next = 1, tries = 0, tracks = {} }
  if load.count == 0 then load.ids = nil end
  for _ = 1, LIKED_FIRST do
    if not load.ids or jarvis.now() - from > LIKED_WAIT_MS then break end
    liked_step(load)
  end
  if #load.tracks == 0 and load.error then error(load.error, 0) end
  state.liked_cache = load
  liked_rest(load)
  return load
end

local function api_like_track(track_id, liked)
  state.liked_cache = nil
  local acc = account_status()
  local op = liked and "add-multiple" or "remove"
  local form = "track-ids=" .. jarvis.urlencode(track_id)
  api_request(
    "POST",
    "/users/" .. tostring(acc.uid) .. "/likes/tracks/" .. op,
    form,
    { ["Content-Type"] = "application/x-www-form-urlencoded" }
  )
  state.liked_ids[track_id] = liked or nil
  if liked and state.wave_mode then
    api_wave_feedback(state.wave_batch_id, "like", track_id, nil)
  end
end

local function api_dislike_track(track_id, played_s)
  local acc = account_status()
  local form = "track-ids=" .. jarvis.urlencode(track_id)
  api_request(
    "POST",
    "/users/" .. tostring(acc.uid) .. "/dislikes/tracks/add-multiple",
    form,
    { ["Content-Type"] = "application/x-www-form-urlencoded" }
  )
  state.liked_ids[track_id] = nil
  if state.wave_mode and track_id == state.track.ID then
    api_wave_feedback(state.wave_batch_id, "dislike", track_id, math.floor(played_s or 0))
  end
end

local function api_dislike_track_remove(track_id)
  local acc = account_status()
  local form = "track-ids=" .. jarvis.urlencode(track_id)
  api_request(
    "POST",
    "/users/" .. tostring(acc.uid) .. "/dislikes/tracks/remove",
    form,
    { ["Content-Type"] = "application/x-www-form-urlencoded" }
  )
end

local function api_dislike_artists(artist_ids, remove)
  if type(artist_ids) ~= "table" or #artist_ids == 0 then return end
  local acc = account_status()
  local op = remove and "remove" or "add-multiple"
  local joined = table.concat(artist_ids, ",")
  local form = "artist-ids=" .. jarvis.urlencode(joined)
  api_request(
    "POST",
    "/users/" .. tostring(acc.uid) .. "/dislikes/artists/" .. op,
    form,
    { ["Content-Type"] = "application/x-www-form-urlencoded" }
  )
end

local function api_search_artist(query)
  local q = trim(query)
  local qn = norm(q)
  if qn == "" then return nil end
  local path = "/search?type=artist&text=" .. jarvis.urlencode(q) .. "&page=0&nocorrect=false"
  local r = api_request("GET", path)
  local list = r.artists and r.artists.results or {}
  local exact
  if type(list) == "table" then
    for i = 1, #list do
      local item = list[i]
      if type(item) == "table" then
        local aid = value_id_str(item.id)
        local aname = trim(item.name)
        if aid ~= "" and aname ~= "" and norm(aname) == qn then
          if exact and exact.ID ~= aid then return nil end
          exact = { ID = aid, Name = aname }
        end
      end
    end
  end
  return exact
end

local function api_playlists()
  local acc = account_status()
  local out = {}
  local seen = {}
  local ok_list, list_res = pcall(api_request, "GET", "/users/" .. tostring(acc.uid) .. "/playlists/list")
  if ok_list and type(list_res) == "table" then
    for _, pl in ipairs(list_res) do
      if type(pl) == "table" then
        local owner = type(pl.owner) == "table" and tonumber(pl.owner.uid) or tonumber(pl.uid) or acc.uid
        local kind = tonumber(pl.kind)
        local title = trim(pl.title)
        local count = tonumber(pl.trackCount) or 0
        if kind and title ~= "" and count > 0 then
          local key = tostring(owner) .. ":" .. tostring(kind)
          if not seen[key] then
            seen[key] = #out + 1
            local art = playlist_cover(pl)
            out[#out + 1] = {
              Art = art, Thumb = art,
              ID = key,
              Title = title,
              Count = tostring(count),
              owner_uid = owner,
              kind = kind,
              track_count = count,
            }
          end
        end
      end
    end
  end
  local ok_feed, feed_res = pcall(api_request, "GET", "/feed")
  if ok_feed and type(feed_res) == "table" and type(feed_res.generatedPlaylists) == "table" then
    for _, item in ipairs(feed_res.generatedPlaylists) do
      local pl = type(item) == "table" and type(item.data) == "table" and item.data or nil
      if pl then
        local owner = type(pl.owner) == "table" and tonumber(pl.owner.uid) or tonumber(pl.uid) or acc.uid
        local kind = tonumber(pl.kind)
        local title = trim(pl.title)
        local count = tonumber(pl.trackCount) or 0
        if kind and title ~= "" then
          local key = tostring(owner) .. ":" .. tostring(kind)
          local art = playlist_cover(pl)
          if art == "" then art = playlist_cover(item) end
          local existing = out[seen[key]]
          if existing then
            if existing.Art == "" then existing.Art, existing.Thumb = art, art end
          else
            seen[key] = #out + 1
            out[#out + 1] = {
              Art = art, Thumb = art,
              ID = key,
              Title = title,
              Count = tostring(count),
              owner_uid = owner,
              kind = kind,
              track_count = count,
              Generated = true,
            }
          end
        end
      end
    end
  end
  return out
end

local function api_playlist_tracks(owner_uid, kind)
  local path = "/users/" .. jarvis.urlencode(tostring(owner_uid)) .. "/playlists/" .. jarvis.urlencode(tostring(kind))
  local r = api_request("GET", path)
  return parse_tracks_array(r.tracks), trim(r.title)
end

local function api_playlist_tracks_by_uuid(uuid)
  local path = "/playlist/" .. jarvis.urlencode(tostring(uuid))
  local r = api_request("GET", path)
  return parse_tracks_array(r.tracks), trim(r.title)
end

local function api_album_tracks(album_id)
  local path = "/albums/" .. jarvis.urlencode(tostring(album_id)) .. "/with-tracks"
  local r = api_request("GET", path)
  local out = {}
  if type(r.volumes) == "table" then
    for _, vol in ipairs(r.volumes) do
      if type(vol) == "table" then
        for _, v in ipairs(vol) do
          local tr = parse_track(v)
          if tr then out[#out + 1] = tr end
        end
      end
    end
  end
  return out, trim(r.title)
end

local function parse_artist_item(v)
  if type(v) ~= "table" then return nil end
  if type(v.artist) == "table" then v = v.artist end
  local id = value_id_str(v.id)
  local name = trim(v.name)
  if id == "" or name == "" then return nil end
  local art_raw = type(v.cover) == "table" and trim(v.cover.uri) or ""
  if art_raw == "" then art_raw = trim(v.ogImage) end
  local art = cover_url(art_raw)
  local n = type(v.counts) == "table" and tonumber(v.counts.tracks) or nil
  return {
    kind = "artist",
    ID = "artist:" .. id,
    Title = name,
    Count = track_count_label(n),
    Art = art,
    Thumb = art,
    Url = "https://music.yandex.ru/artist/" .. id,
  }
end

-- Альбомы и исполнители из «Коллекции» (лайкнутые).
local function api_liked_albums()
  local acc = account_status()
  local r = api_request("GET", "/users/" .. tostring(acc.uid) .. "/likes/albums?rich=true")
  local out = {}
  if type(r) == "table" then
    for _, v in ipairs(r) do
      local al = parse_album_item(type(v) == "table" and (v.album or v) or nil)
      if al then
        al.ID = "album:" .. al.ID
        out[#out + 1] = al
      end
    end
  end
  return out
end

local function api_liked_artists()
  local acc = account_status()
  local r = api_request("GET", "/users/" .. tostring(acc.uid) .. "/likes/artists?with-timestamps=false")
  local out = {}
  if type(r) == "table" then
    for _, v in ipairs(r) do
      local a = parse_artist_item(v)
      if a then out[#out + 1] = a end
    end
  end
  return out
end

local function api_artist_tracks(artist_id)
  local r = api_request("GET", "/artists/" .. jarvis.urlencode(tostring(artist_id)) .. "/tracks?page=0&page-size=100")
  local title = ""
  local b = api_request("GET", "/artists/" .. jarvis.urlencode(tostring(artist_id)) .. "/brief-info")
  if type(b) == "table" and type(b.artist) == "table" then title = trim(b.artist.name) end
  return parse_tracks_array(type(r) == "table" and r.tracks or nil), title
end

local function api_chart_tracks()
  local r = api_request("GET", "/landing3/chart")
  local list = {}
  local chart = type(r) == "table" and r.chart or nil
  if type(chart) == "table" and type(chart.tracks) == "table" then
    for _, v in ipairs(chart.tracks) do
      if type(v) == "table" then list[#list + 1] = v.track or v end
    end
  end
  return parse_tracks_array(list), "Чарт Яндекс Музыки"
end

-- объявлена ниже, но нужна уже здесь: без этого play_track_batch зовёт пустую глобальную
local begin_batch

local function play_track_batch(tracks, title_key, title_val, empty_err, shuffle, queue_only)
  if #tracks == 0 then
    error(empty_err)
  end
  if shuffle then shuffle_list(tracks) end
  if queue_only and is_active() then
    for _, t in ipairs(tracks) do state.queue[#state.queue + 1] = t end
    local res = { track = tracks[1], queued = true }
    if title_val ~= "" then res[title_key] = title_val end
    return res
  end
  local first = begin_batch(tracks, false, "", true)
  local res = { track = first }
  if title_val ~= "" then res[title_key] = title_val end
  return res
end

local function api_track_by_id(track_id)
  local form = "track-ids=" .. jarvis.urlencode(track_id)
  local r = api_request("POST", "/tracks", form, {
    ["Content-Type"] = "application/x-www-form-urlencoded",
  })
  local list = parse_tracks_array(r)
  if #list == 0 then
    error("Трек #" .. tostring(track_id) .. " не найден")
  end
  return list[1]
end

local function xml_tag(body, tag)
  return body:match("<" .. tag .. ">%s*(.-)%s*</" .. tag .. ">")
end

local function resolve_stream_url(track_id)
  local list = api_request("GET", "/tracks/" .. jarvis.urlencode(track_id) .. "/download-info")
  if type(list) ~= "table" then
    error("Нет ссылок на скачивание трека")
  end
  local max_br = cfg.high_quality and 320 or 192
  local best = nil
  local best_score = -1
  for _, item in ipairs(list) do
    if type(item) == "table" and trim(item.codec) == "mp3" and trim(item.downloadInfoUrl) ~= "" then
      local br = tonumber(item.bitrateInKbps) or 0
      local score = (br <= max_br) and (1000 + br) or br
      if score > best_score then
        best_score = score
        best = item
      end
    end
  end
  if not best then
    error("Яндекс Музыка не отдала MP3-поток для этого трека (нужна подписка Плюс или регион РФ)")
  end
  local dl_url = trim(best.downloadInfoUrl)
  if not dl_url:match("^https://") then
    error("Некорректный downloadInfoUrl")
  end
  local sep = dl_url:find("?", 1, true) and "&" or "?"
  local resp = jarvis.fetch(dl_url .. sep .. "format=json", {
    method = "GET",
    timeout_ms = 7000,
  })
  if not resp.ok then
    error("Ошибка download-info: HTTP " .. tostring(resp.status))
  end
  local body = trim(resp.body)
  local host, path, ts, s
  if body:sub(1, 1) == "{" then
    local ok, obj = pcall(jarvis.json.decode, body)
    if ok and type(obj) == "table" then
      host = trim(obj.host)
      path = trim(obj.path)
      ts = trim(obj.ts)
      s = trim(obj.s)
    end
  end
  if not host or host == "" then
    host = trim(xml_tag(body, "host"))
    path = trim(xml_tag(body, "path"))
    ts = trim(xml_tag(body, "ts"))
    s = trim(xml_tag(body, "s"))
  end
  if host == "" or path == "" or ts == "" or s == "" then
    error("Не удалось разобрать ссылку аудиопотока Яндекс Музыки")
  end
  local clean_path = path:gsub("^/+", "")
  local sign = jarvis.md5(DOWNLOAD_SALT .. clean_path .. s)
  return "https://" .. host .. "/get-mp3/" .. sign .. "/" .. ts .. "/" .. clean_path
end

local function push_prev(track)
  if not track or trim(track.ID) == "" then return end
  local last = state.prev_stack[#state.prev_stack]
  if not last or last.ID ~= track.ID then
    state.prev_stack[#state.prev_stack + 1] = track
    if #state.prev_stack > 30 then
      table.remove(state.prev_stack, 1)
    end
  end
end

local function stop_audio_only()
  if jarvis.audio then
    jarvis.audio.stop()
  end
  state.audio_gen = state.audio_gen + 1
end

local function start_track(track, start_sec)
  start_sec = tonumber(start_sec) or 0
  if start_sec < 0 then start_sec = 0 end
  if track.ynison_pending then
    local actual = api_track_by_id(track.ID)
    if actual.ID ~= track.ID then error("Трек недоступен") end
    track = actual
  end
  local stream_url = resolve_stream_url(track.ID)
  local res = jarvis.audio.play(stream_url, {
    start_sec = start_sec,
    duration = track.Duration or 0,
  })
  if res == false or (type(res) == "table" and res.ok == false) then error("Не удалось запустить поток") end
  state.audio_gen = tonumber(type(res) == "table" and res.generation or nil) or (state.audio_gen + 1)
  if is_active() and state.track.ID ~= "" and state.track.ID ~= track.ID then
    push_prev(state.track)
  end
  state.track_owner = state.playback_account_id
  state.track = track
  state.pos = start_sec
  state.dur = track.Duration or 0
  state.phase = "buffering"
  state.error = ""
  record_history(track)

  if state.radio and not state.playlist and not state.repeat_all and not state.wave_mode and start_sec < 0.5 then
    state.similar_requests = 0
    state.wave_fill_at = jarvis.now() + 1500
    if #state.related == 0 then
      state.similar_seen = { [track.ID] = true }
      for _, t in ipairs(api_similar(track.ID)) do
        if not state.similar_seen[t.ID] and not is_blocked_track(t) then
          state.similar_seen[t.ID] = true
          state.related[#state.related + 1] = t
          if #state.related >= 50 then break end
        end
      end
    end
  end

  if state.wave_mode and start_sec < 0.5 then
    state.wave_batch_id = state.wave_batches[track.ID] or state.wave_batch_id
    state.wave_batches[track.ID] = nil
    -- всё сыгранное в волне уходит Яндексу в queue следующего запроса
    local key = wave_key(track.ID, track.AlbumID)
    local played = state.wave_played
    if played[#played] ~= key then played[#played + 1] = key end
    while #played > 20 do table.remove(played, 1) end
    api_wave_feedback(state.wave_batch_id, "trackStarted", track.ID, nil)
  end
  return track
end

begin_batch = function(tracks, wave_mode, batch_id, replace_queue)
  local first = table.remove(tracks, 1)
  if not first then error("Список треков пуст") end
  state.played = tracks.prefix or {}
  state.playlist = replace_queue
  state.liked_follow = nil
  if not replace_queue then state.repeat_all = false end
  state.wave_batches = {}
  state.wave_fill_at = jarvis.now() + 1500
  if replace_queue then
    state.related = {}
    state.queue = {}
    for _, t in ipairs(tracks) do
      state.queue[#state.queue + 1] = t
    end
  else
    -- Волна: старая очередь («Мне нравится», плейлист) больше не должна играть
    -- раньше треков волны, иначе после первого трека волны шли лайкнутые.
    state.queue = {}
    state.related = {}
    for _, t in ipairs(tracks) do
      if wave_mode then state.wave_batches[t.ID] = batch_id end
      state.related[#state.related + 1] = t
    end
  end
  state.wave_mode = wave_mode
  if not wave_mode then state.wave_session = "" end
  if batch_id then state.wave_batch_id = batch_id end
  state.consecutive_errors = 0
  return start_track(first, 0)
end

local function halt(pause)
  stop_audio_only()
  if pause and is_active() and state.track.ID ~= "" then
    state.phase = "paused"
  else
    state.phase = "idle"
    state.track = empty_track()
    state.pos = 0
    state.dur = 0
    state.wave_mode = false
  end
  if not pause then
    state.error = ""
  end
end

local function advance_next(skip_feedback)
  if state.wave_mode and skip_feedback and state.track.ID ~= "" then
    api_wave_feedback(state.wave_batch_id, "skip", state.track.ID, state.pos or 0)
  end
  if state.is_repeat and not skip_feedback and state.track.ID ~= "" then
    return start_track(state.track, 0)
  end
  -- Не сдвигаем очередь и историю, пока выбранный трек не открылся.
  local previous = state.track
  if #state.queue > 0 then
    local started = start_track(state.queue[1], 0)
    table.remove(state.queue, 1)
    if (state.playlist or state.repeat_all) and previous.ID ~= "" then
      state.played[#state.played + 1] = previous
    end
    return started
  end
  if state.repeat_all and #state.related == 0 and previous.ID ~= "" then
    local started = start_track(state.played[1] or previous, 0)
    state.played[#state.played + 1] = previous
    table.remove(state.played, 1)
    state.queue, state.played = state.played, {}
    return started
  end
  if state.playlist then halt(false) return nil end
  if (state.radio or state.wave_mode) and #state.related > 0 then
    while #state.related > 0 do
      local nxt = table.remove(state.related, 1)
      if not is_blocked_track(nxt) then
        local started = start_track(nxt, 0)
        if state.repeat_all and previous.ID ~= "" then state.played[#state.played + 1] = previous end
        return started
      end
    end
  end
  if (state.radio or state.wave_mode) and state.track.ID ~= "" then
    local prev_id = state.track.ID
    local bid, list = api_wave_tracks(prev_id)
    if bid ~= "" then state.wave_batch_id = bid end
    local filtered = {}
    for _, t in ipairs(list) do
      if t.ID ~= prev_id and not is_blocked_track(t) then filtered[#filtered + 1] = t end
    end
    if #filtered > 0 then
      local head = table.remove(filtered, 1)
      for _, t in ipairs(filtered) do
        state.related[#state.related + 1] = t
      end
      return start_track(head, 0)
    end
  end
  halt(false)
  return nil
end

local function is_wave_query(q)
  local n = norm(q)
  if n == "" then return true end
  if n:find("моя волна", 1, true) or n:find("мою волну", 1, true) then
    return true
  end
  for _, p in ipairs({
    "моя волна", "мою волну", "яндекс музыка", "яндекс музыку", "яндекс",
    "музыка", "музыку", "что нибудь", "посоветуй", "рекомендации",
    "что нибудь интересное из моих рекомендаций",
  }) do
    if n == p or n == ("включи " .. p) or n == ("поставь " .. p) or n == ("запусти " .. p) or n == ("подбери " .. p) then
      return true
    end
  end
  return false
end

local LIKED_QUERY_SET = {
  ["мне нравится"] = true,
  ["мое любимое"] = true,
  ["любимое"] = true,
  ["твое любимое"] = true,
  ["мои любимые"] = true,
  ["любимые"] = true,
  ["любимые треки"] = true,
  ["любимые песни"] = true,
  ["любимую музыку"] = true,
  ["мои любимые треки"] = true,
  ["мои любимые песни"] = true,
  ["мою любимую музыку"] = true,
  ["мои лайки"] = true,
  ["лайки"] = true,
  ["лайкнутые"] = true,
  ["лайкнутые треки"] = true,
  ["лайкнутые песни"] = true,
  ["понравившиеся"] = true,
  ["понравившиеся треки"] = true,
  ["понравившиеся песни"] = true,
  ["понравившуюся музыку"] = true,
  ["мои понравившиеся"] = true,
  ["избранное"] = true,
  ["мое избранное"] = true,
  ["избранные треки"] = true,
  ["избранные песни"] = true,
}

local function is_liked_query(q)
  local n = norm(q)
  if n == "" then return false end
  local changed = true
  while changed do
    changed = false
    for _, pref in ipairs({ "мой плейлист ", "плейлист ", "включи ", "поставь ", "запусти " }) do
      if n:sub(1, #pref) == pref then
        n = trim(n:sub(#pref + 1))
        changed = true
      end
    end
    for _, suf in ipairs({ " вперемешку", " перемешай", " на яндекс музыке", " в яндекс музыке", " яндекс музыка", " яндекс" }) do
      if #n > #suf and n:sub(-#suf) == suf then
        n = trim(n:sub(1, #n - #suf))
        changed = true
      end
    end
  end
  return LIKED_QUERY_SET[n] == true
end

local function start_wave()
  local bid, tracks = api_wave_start()
  state.is_repeat = false
  state.repeat_all = false
  local list_copy = filter_unblocked(tracks)
  if #list_copy == 0 and #tracks > 0 then
    local ok_more, bid2, more = pcall(api_wave_tracks, tracks[#tracks].ID)
    if ok_more and type(more) == "table" then
      local filtered_more = filter_unblocked(more)
      if #filtered_more > 0 then
        bid = bid2 ~= "" and bid2 or bid
        list_copy = filtered_more
      end
    end
  end
  if #list_copy == 0 then
    error("В этой подборке все треки исключены из рекомендаций")
  end
  return begin_batch(list_copy, true, bid, false)
end

local function play_liked(shuffle, queue_only, index)
  local load = api_liked_tracks()
  local all = load.tracks
  if #all == 0 then
    error("В разделе «Мне нравится» пока нет треков")
  end
  -- копия: очередь забирает треки из списка, а кеш должен остаться целым
  local tracks = {}
  local from = math.max(1, math.floor(tonumber(index) or 0) + 1)
  if from > #all then from = 1 end
  tracks.prefix = {}
  for k = 1, from - 1 do tracks.prefix[k] = all[k] end
  for k = from, #all do tracks[#tracks + 1] = all[k] end
  if shuffle then shuffle_list(tracks) end
  if queue_only and is_active() then
    for _, t in ipairs(tracks) do state.queue[#state.queue + 1] = t end
    state.liked_follow = load.ids and { load = load, shuffle = shuffle } or nil
    return { track = tracks[1], queued = true }
  end
  local first = begin_batch(tracks, false, "", true)
  state.liked_follow = load.ids and { load = load, shuffle = shuffle } or nil
  return { track = first, playlist = "Мне нравится" }
end

local function match_playlist(playlists, query)
  local nq = norm(query)
  if nq == "" then return playlists[1] end
  for _, pl in ipairs(playlists) do
    if norm(pl.Title) == nq then return pl end
  end
  for _, pl in ipairs(playlists) do
    local nt = norm(pl.Title)
    if nt:find(nq, 1, true) or nq:find(nt, 1, true) then return pl end
  end
  local best, best_hits = nil, 0
  for _, pl in ipairs(playlists) do
    local nt = norm(pl.Title)
    local hits = 0
    for w in nq:gmatch("%S+") do
      if nt:find(w, 1, true) then hits = hits + 1 end
    end
    if hits > best_hits then
      best_hits = hits
      best = pl
    end
  end
  return best
end

local function play_playlist(query, shuffle, queue_only)
  if is_liked_query(query) then
    return play_liked(shuffle, queue_only)
  end
  local pls = api_playlists()
  if #pls == 0 then
    error("Не найдено ни одного плейлиста Яндекс Музыки")
  end
  local pl = match_playlist(pls, query)
  if not pl then
    error("Плейлист «" .. tostring(query) .. "» не найден")
  end
  local tracks = api_playlist_tracks(pl.owner_uid, pl.kind)
  if #tracks == 0 then
    error("В плейлисте «" .. pl.Title .. "» нет доступных треков")
  end
  if shuffle then shuffle_list(tracks) end
  if queue_only and is_active() then
    for _, t in ipairs(tracks) do state.queue[#state.queue + 1] = t end
    return { track = tracks[1], playlist = pl.Title, queued = true }
  end
  local first = begin_batch(tracks, false, "", true)
  return { track = first, playlist = pl.Title }
end

local function parse_playlist_id(raw_id)
  local owner, kind = tostring(raw_id or ""):match("^(%d+):(%d+)$")
  if owner and kind then
    return tonumber(owner), tonumber(kind)
  end
  return nil, nil
end

-- «Новогодние песни», «любовные песни», «музыка для сна», «хиты 90-х», «песни из фильмов»,
-- «джаз», «детские» — это подборка, а не один трек. Одиночные «песню», «трек», «композицию»
-- и альбомы остаются поиском трека/альбома.
local SINGLE_TRACK_WORDS = {
  ["песню"] = true, ["песня"] = true, ["песне"] = true, ["песней"] = true,
  ["трек"] = true, ["трека"] = true, ["треке"] = true,
  ["композицию"] = true, ["композиция"] = true,
}
local COLLECTION_WORDS = {
  ["песни"] = true, ["песен"] = true, ["песням"] = true, ["песнями"] = true, ["песнях"] = true,
  ["треки"] = true, ["треков"] = true, ["трекам"] = true, ["треками"] = true, ["треках"] = true,
  ["хиты"] = true, ["хитов"] = true, ["хитам"] = true, ["хитами"] = true, ["хитах"] = true,
  ["мелодии"] = true, ["мелодий"] = true, ["мелодиям"] = true, ["мелодиями"] = true,
  ["композиции"] = true, ["композиций"] = true, ["композициям"] = true, ["композициями"] = true,
  ["саундтреки"] = true, ["саундтреков"] = true, ["саундтрекам"] = true, ["саундтреками"] = true,
  ["подборка"] = true, ["подборку"] = true, ["подборки"] = true, ["подборок"] = true,
  ["подборке"] = true, ["подборкам"] = true,
  ["сборник"] = true, ["сборника"] = true, ["сборники"] = true, ["сборников"] = true,
  ["плейлист"] = true, ["плейлиста"] = true, ["плейлисты"] = true, ["плейлистов"] = true,
  ["микс"] = true, ["микса"] = true, ["миксы"] = true, ["миксов"] = true,
  ["новинки"] = true, ["новинок"] = true, ["новинками"] = true,
  ["музыка"] = true, ["музыку"] = true, ["музыки"] = true, ["музыкой"] = true, ["музыке"] = true,
  ["songs"] = true, ["tracks"] = true, ["hits"] = true, ["music"] = true,
  ["playlist"] = true, ["playlists"] = true, ["mix"] = true, ["collection"] = true,
}
local TOPIC_FILLER_WORDS = {
  ["включи"] = true, ["поставь"] = true, ["запусти"] = true, ["сыграй"] = true,
  ["мне"] = true, ["пожалуйста"] = true, ["вперемешку"] = true, ["перемешай"] = true,
}
-- Темы, жанры и настроения: запрос без «песни/музыка» тоже просит подборку.
local THEME_STEMS = {
  "рок", "джаз", "блюз", "шансон", "классик", "рэп", "реп", "хип-хоп", "электрон",
  "танцевальн", "клубн", "фолк", "инди", "метал", "панк", "регги", "соул", "фанк",
  "диско", "ретро", "эстрад", "бард", "авторск", "инструментальн", "оркестр", "колыбельн",
  "лаунж", "чилл", "lofi", "lo-fi", "ambient", "house", "techno", "trance", "rock", "pop",
  "jazz", "blues", "rap", "hip-hop", "metal", "punk", "indie", "disco", "funk", "soul",
  "reggae", "country", "folk", "новогодн", "рождественск", "зимн", "весенн", "летн", "осенн",
  "любовн", "романтическ", "веселы", "грустн", "спокойн", "бодр", "лирическ", "медленн",
  "быстр", "популярн", "лучш", "зарубежн", "русск", "советск", "отечественн", "кавказск",
  "военн", "патриотическ", "спортивн", "школьн", "выпускн", "свадебн", "праздничн",
  "корпоративн", "народн", "душевн", "детск",
}

local function word_is_theme(w)
  for _, stem in ipairs(THEME_STEMS) do
    if w == stem or (utf8_char_len(stem) >= 5 and not stem:match("^%a+$") and w:sub(1, #stem) == stem) then return true end
  end
  return false
end

local function theme_query(n, words)
  if n:match("^ для %S") or n:match("^ под %S")
    or n:find(" нового года ", 1, true) or n:find(" новый год ", 1, true)
    or n:find("%d%d%-х") or n:find("%d%d%-е") or n:find("%d%d%d%d%-х")
    or n:find("нулев", 1, true) or n:find("восьмидесят", 1, true) or n:find("девяност", 1, true)
    or n:find("семидесят", 1, true) or n:find("шестидесят", 1, true) or n:find("двухтысячн", 1, true) then
    return true
  end
  -- «джаз», «новогодние», «русский рок» — подборка, только если в запросе нет других слов:
  -- «новогодние игрушки» или «летний дождь» остаются поиском песни.
  local saw_theme = false
  for _, w in ipairs(words) do
    if word_is_theme(w) then
      saw_theme = true
    elseif not COLLECTION_WORDS[w] and not TOPIC_FILLER_WORDS[w] then
      return false
    end
  end
  return saw_theme
end

local function collection_query(q)
  local n = " " .. norm(q):gsub("%s+", " ") .. " "
  if n:match("^%s*$") then return false end
  local words = {}
  for w in n:gmatch("%S+") do words[#words + 1] = w end
  local collection = false
  for _, w in ipairs(words) do
    if SINGLE_TRACK_WORDS[w] then return false end
    if COLLECTION_WORDS[w] then collection = true end
  end
  -- Само по себе «включи музыку» — не подборка (ядро превращает это в волну/лайки).
  if #words == 1 and (words[1] == "музыка" or words[1] == "музыку") then return false end
  if collection then return true end
  return theme_query(n, words)
end

-- Убрать из запроса слова «песни/треки/хиты/подборка/музыка», чтобы поискать подборку по теме.
local function collection_topic(q)
  local n = norm(q)
  local out = {}
  for w in n:gmatch("%S+") do
    if not COLLECTION_WORDS[w] and not TOPIC_FILLER_WORDS[w] then out[#out + 1] = w end
  end
  return table.concat(out, " ")
end

-- Совпадение общего слова «песни» или предлога не делает подборку подходящей.
local function playlist_title_score(title, q, topic)
  local nt = norm(title)
  if nt == "" then return 0 end
  if nt == norm(q) then return 3 end
  if topic == "" then return 0 end
  local padded = " " .. nt .. " "
  if padded:find(" " .. topic .. " ", 1, true) then return 2 end
  local hits = 0
  for w in topic:gmatch("%S+") do
    if w ~= "для" and w ~= "про" and w ~= "под" and w ~= "из" and w ~= "на" and w ~= "о" then
      if not padded:find(" " .. w .. " ", 1, true) then return 0 end
      hits = hits + 1
    end
  end
  return hits > 0 and 1 or 0
end

local function play_search_playlist(q, shuffle)
  local queries = { trim(q) }
  local topic = collection_topic(q)
  if topic ~= "" and topic ~= norm(q) then queries[#queries + 1] = topic end
  for _, query in ipairs(queries) do
    local best, owner, kind, score = nil, nil, nil, 0
    for _, pl in ipairs(api_search(query, 8, "playlist")) do
      local rank = playlist_title_score(pl.Title, q, topic)
      if rank > score then
        local uid, id = parse_playlist_id(pl.ID)
        if uid and id then best, owner, kind, score = pl, uid, id, rank end
      end
    end
    if best then
      -- За один запрос загружаем не больше одного списка.
      local tracks = api_playlist_tracks(owner, kind)
      if #tracks == 0 then return nil end
      if shuffle then shuffle_list(tracks) end
      local first = begin_batch(tracks, false, "", true)
      first.playlist = best.Title
      return first
    end
  end
  return nil
end

-- «альбом Группа крови», «альбом группы Кино», «Кино альбом Группа крови» → что искать среди альбомов.
-- «группы» остаётся: с ним поиск находит КИНО, а по одному «кино» — чужие синглы.
-- nil — альбом не просили («песню из альбома …», «трек альбом»).
local function album_query(q)
  local n = " " .. norm(q):gsub("%s+", " ") .. " "
  if not n:find(" альбом ", 1, true) and n:sub(1, 7) ~= " album " then return nil end
  for _, w in ipairs({ " песн", " трек", " плейлист" }) do
    if n:find(w, 1, true) then return nil end
  end
  local changed = true
  while changed do
    changed = false
    for _, lead in ipairs({ " включи ", " поставь ", " запусти ", " сыграй ", " мне ", " весь ", " целиком ",
        " альбом ", " album " }) do
      if n:sub(1, #lead) == lead then
        n = " " .. n:sub(#lead + 1)
        changed = true
      end
    end
  end
  -- в конце слово остаётся: «Чёрный альбом» — это название
  local head, tail = n:match("^(.-) альбом (.+)$")
  if head then n = head .. " " .. tail end
  return trim(n)
end

local function find_album(query)
  if query == "" then error("Не указано название альбома") end
  local albums = api_search(query, 10, "album")
  local best = albums[1]
  if not best then error("Не нашёл альбом «" .. query .. "» в Яндекс Музыке") end
  -- сингл часто назван так же, как альбом; просили альбом
  if best.Single then
    for _, al in ipairs(albums) do
      if not al.Single and norm(al.Title) == norm(best.Title) then return al end
    end
  end
  return best
end

local function play_album(query, queue_only)
  local al = find_album(query)
  local res = play_track_batch(api_album_tracks(al.ID), "album", al.Title,
    "В альбоме «" .. al.Title .. "» нет доступных треков", false, queue_only)
  -- ядро произносит Title: «Включил (Яндекс Музыка): альбом «…» — …»
  res.Title = "альбом «" .. al.Title .. "»" .. (al.Author ~= "" and (" — " .. al.Author) or "")
  res.Author, res.Art, res.Url = al.Author, al.Art, al.Url
  return res
end

-- Треки «коллекции» по id из медиатеки: album:<id>, artist:<id>, chart, owner:kind.
local function collection_tracks(id)
  id = trim(id)
  local album_id = id:match("^album:(.+)$")
  if album_id then return api_album_tracks(album_id) end
  local artist_id = id:match("^artist:(.+)$")
  if artist_id then return api_artist_tracks(artist_id) end
  if id == "chart" then return api_chart_tracks() end
  local owner, kind = parse_playlist_id(id)
  if not owner then return nil end
  return api_playlist_tracks(owner, kind)
end


-- Подгружаем по одной порции после старта звука. Передаём Яндексу очередь
-- отдельно от истории, не посылая события прослушивания для будущих треков.
local function fill_wave()
  -- Некоторые клиенты при передаче волны присылают только две позиции без sessionId.
  if state.wave_mode and state.wave_session == "" and not state.playlist and
     #state.queue+#state.related < 5 and jarvis.now() >= state.wave_fill_at then
    state.wave_fill_at = jarvis.now()+15000
    local ok, bid, tracks = pcall(station_tracks, wave_key(state.track.ID, state.track.AlbumID))
    if not ok then return end
    local seen = {[state.track.ID]=true}
    for _,key in ipairs(state.wave_played) do seen[key:match("^[^:]+")] = true end
    for _,list in ipairs({state.queue,state.related}) do
      for _,t in ipairs(list) do seen[t.ID] = true end
    end
    for _,t in ipairs(tracks) do
      if not seen[t.ID] and #state.related < 50 then
        seen[t.ID], state.wave_batches[t.ID] = true, bid
        state.related[#state.related+1] = t
      end
    end
    return
  end
  if not state.wave_mode or state.playlist or state.repeat_all or state.wave_session == "" or
    #state.related + #state.queue >= 50 or jarvis.now() < state.wave_fill_at then return end
  state.wave_fill_at = jarvis.now() + 5000
  local keys, seen = {}, { [state.track.ID] = true }
  for _, key in ipairs(state.wave_played) do
    keys[#keys + 1] = key
    seen[key:match("^[^:]+")] = true
  end
  for _, list in ipairs({state.queue, state.related}) do
    for _, tr in ipairs(list) do
      seen[tr.ID] = true
      keys[#keys + 1] = wave_key(tr.ID, tr.AlbumID)
    end
  end
  local ok, r = pcall(api_request, "POST", "/rotor/session/" .. jarvis.urlencode(state.wave_session) .. "/tracks",
    jarvis.json.encode({ queue = arr(keys) }), JSON_HEADERS, 2000)
  local before = #state.related
  if ok and type(r) == "table" then
    for _, tr in ipairs(parse_tracks_array(r.sequence)) do
      if #state.related + #state.queue >= 50 then break end
      if not seen[tr.ID] and not is_blocked_track(tr) then
        seen[tr.ID] = true
        state.wave_batches[tr.ID] = trim(r.batchId)
        state.related[#state.related + 1] = tr
      end
    end
  end
  if before == #state.related then state.wave_fill_at = jarvis.now() + 60000 end
end

-- Похожие треки от сервиса приходят небольшими порциями. Дополняем
-- только автоматическую очередь, не меняя порядок ручного списка.
local function fill_similar()
  if not state.radio or state.wave_mode or state.playlist or state.repeat_all or state.similar_requests >= 4
    or #state.related + #state.queue >= 50 or jarvis.now() < state.wave_fill_at then return end
  local seed = state.related[#state.related - state.similar_requests]
  if not seed then return end
  state.wave_fill_at = jarvis.now() + 5000
  state.similar_requests = state.similar_requests + 1
  local seen = state.similar_seen
  seen[state.track.ID] = true
  for _, tr in ipairs(state.queue) do seen[tr.ID] = true end
  for _, tr in ipairs(api_similar(seed.ID)) do
    if not seen[tr.ID] and not is_blocked_track(tr) then
      seen[tr.ID] = true
      state.related[#state.related + 1] = tr
      if #state.related + #state.queue >= 50 then break end
    end
  end
end

local function previous_track()
  local stack = state.playlist and state.played or state.prev_stack
  if #stack == 0 then return end
  local prior, next_track, saved = stack[#stack], state.track, state.prev_stack
  state.prev_stack = {}
  local ok, track = pcall(start_track, prior, 0)
  state.prev_stack = saved
  if not ok then error(track) end
  table.remove(stack)
  if state.playlist then
    table.remove(state.prev_stack)
    table.insert(state.queue, 1, next_track)
  elseif state.wave_mode then
    table.insert(state.queue, 1, next_track)
  end
  return track
end

local function advance_on_end()
  local ok = pcall(advance_next, false)
  if not ok then
    halt(false)
    state.error = "Не удалось запустить следующий трек"
  end
end

local function on_tick()
  if not (state.phase == "playing" or state.phase == "buffering") then
    return
  end
  if not jarvis.audio then return end
  local ast = jarvis.audio.state()
  if type(ast) ~= "table" or tonumber(ast.generation) ~= state.audio_gen then
    return
  end
  if ast.playing then
    state.phase = "playing"
    state.pos = tonumber(ast.pos) or state.pos
    if (tonumber(ast.dur) or 0) > 0 then
      state.dur = tonumber(ast.dur)
    end
    state.consecutive_errors = 0
    if state.wave_mode then fill_wave() else fill_similar() end
  elseif ast.ended then
    local err = trim(ast.error)
    if err ~= "" then
      jarvis.log("Яндекс Музыка: " .. err)
      state.error = err
      state.consecutive_errors = (state.consecutive_errors or 0) + 1
      if state.consecutive_errors >= 3 then
        halt(false)
        state.error = err
        return
      end
      advance_on_end()
    else
      if state.wave_mode and state.track.ID ~= "" then
        api_wave_feedback(state.wave_batch_id, "trackFinished", state.track.ID, state.dur or 0)
      end
      state.consecutive_errors = 0
      advance_on_end()
    end
  end
end

local function parse_fast_command(raw)
  local n = norm(raw)
  local changed = true
  while changed do
    changed = false
    for _, lead in ipairs({ "эй ", "слушай ", "джарвис ", "jarvis ", "алиса ", "пожалуйста " }) do
      if n:sub(1, #lead) == lead then
        n = trim(n:sub(#lead + 1))
        changed = true
      end
    end
  end
  if n == "" then return nil end
  if n:find("ютуб", 1, true) or n:find("youtube", 1, true) then return nil end

  -- Явное переключение аккаунта Яндекс Музыки (без байтовых классов [...] на кириллице)
  local switch_patterns = {
    "переключи%s+аккаунт%s+яндекс%s+музыки%s+на%s+(.+)",
    "переключи%s+аккаунт%s+яндекс%s+музыка%s+на%s+(.+)",
    "переключи%s+аккаунт%s+яндекс%s+музыку%s+на%s+(.+)",
    "смени%s+аккаунт%s+яндекс%s+музыки%s+на%s+(.+)",
    "смени%s+аккаунт%s+яндекс%s+музыка%s+на%s+(.+)",
    "смени%s+аккаунт%s+яндекс%s+музыку%s+на%s+(.+)",
    "выбери%s+аккаунт%s+яндекс%s+музыки%s+(.+)",
    "выбери%s+аккаунт%s+яндекс%s+музыка%s+(.+)",
    "выбери%s+аккаунт%s+яндекс%s+музыку%s+(.+)",
    "переключи%s+яндекс%s+музыку%s+на%s+аккаунт%s+(.+)",
    "переключи%s+яндекс%s+музыки%s+на%s+аккаунт%s+(.+)",
    "переключи%s+яндекс%s+музыку%s+на%s+(.+)",
    "выбери%s+аккаунт%s+(.+)%s+в%s+яндекс%s+музыке",
    "выбери%s+аккаунт%s+(.+)%s+на%s+яндекс%s+музыке",
    "аккаунт%s+яндекс%s+музыки%s+(.+)",
    "аккаунт%s+яндекс%s+музыка%s+(.+)",
  }
  for _, pat in ipairs(switch_patterns) do
    local target = n:match("^" .. pat .. "$")
    if target and trim(target) ~= "" then
      return { kind = "switch_account", account = trim(target) }
    end
  end

  local mentions_ym = n:find("яндекс", 1, true) ~= nil
    or n:find("ямузык", 1, true) ~= nil
    or n:find("волн", 1, true) ~= nil
  if not mentions_ym then return nil end

  local has_play = false
  for _, v in ipairs({ "включи", "поставь", "запусти", "сыграй", "играй", "продолжи" }) do
    if n:find(v, 1, true) then has_play = true break end
  end
  if not has_play then return nil end

  local body = n
  for _, v in ipairs({ "включи ", "поставь ", "запусти ", "сыграй ", "играй ", "продолжи " }) do
    if body:sub(1, #v) == v then
      body = trim(body:sub(#v + 1))
      break
    end
  end
  local explicit_account = ""
  local function extract_explicit_clause(s)
    local named = true
    local head, acc_part = s:match("^(.-)%s+для%s+аккаунта%s+(.+)$")
    if not acc_part then head, acc_part = s:match("^(.-)%s+аккаунта%s+(.+)$") end
    if not acc_part then head, acc_part = s:match("^(.-)%s+аккаунт%s+(.+)$") end
    if not acc_part then
      head, acc_part = s:match("^(.-)%s+для%s+(.+)$")
      named = false
    end
    if acc_part then
      local cleaned_acc = trim(acc_part)
      for _, suf in ipairs({ " на яндекс музыке", " в яндекс музыке", " через яндекс музыку", " яндекс музыка", " яндекс музыку", " яндекс", " вперемешку", " перемешай" }) do
        if #cleaned_acc > #suf and cleaned_acc:sub(-#suf) == suf then
          cleaned_acc = trim(cleaned_acc:sub(1, #cleaned_acc - #suf))
        end
      end
      -- «плейлист для бега», «волну для сна» — не владелец, пока такого аккаунта нет
      if cleaned_acc ~= "" and (named or match_configured_account_silent(cleaned_acc)) then
        return trim(head), cleaned_acc
      end
    end
    return s, ""
  end

  local body_without_explicit, parsed_acc = extract_explicit_clause(body)
  if parsed_acc ~= "" then
    explicit_account = parsed_acc
  end

  local matched_acc = nil
  if explicit_account == "" and #state.accounts > 0 then
    local cleaned_body = body
    for _, suf in ipairs({ " на яндекс музыке", " в яндекс музыке", " через яндекс музыку", " яндекс музыки", " яндекс музыка", " яндекс музыку", " яндекс" }) do
      cleaned_body = cleaned_body:gsub(suf, " ")
    end
    cleaned_body = trim(cleaned_body:gsub("%s+", " "))
    local after_extract, m = extract_account_from_query(cleaned_body)
    if m then
      matched_acc = m
      body_without_explicit = after_extract
    end
  end

  if n:find("моя волна", 1, true) or n:find("мою волну", 1, true) or n:find("волну", 1, true) or n:find("волна", 1, true) then
    local is_my_wave = n:find("моя волна", 1, true) ~= nil or n:find("мою волну", 1, true) ~= nil
    if is_my_wave or explicit_account ~= "" or matched_acc ~= nil or n:find("яндекс", 1, true) ~= nil then
      return { kind = "wave", account = explicit_account, matched_acc = matched_acc }
    end
  end

  local shuffle = n:find("вперемешк", 1, true) ~= nil or n:find("перемеш", 1, true) ~= nil
  if n:find("лайк", 1, true) or n:find("понравивш", 1, true) or n:find("любим", 1, true) or n:find("избран", 1, true) or n:find("мне нравится", 1, true) then
    return { kind = "liked", shuffle = shuffle, account = explicit_account, matched_acc = matched_acc }
  end

  if n:find("плейлист", 1, true) then
    local q = body_without_explicit
    for _, w in ipairs({
      "включи", "поставь", "запусти", "пожалуйста", "на яндекс музыке", "в яндекс музыке",
      "через яндекс музыку", "яндекс музыки", "яндекс музыка", "яндекс музыку", "мой плейлист",
      "плейлист", "вперемешку", "перемешай",
    }) do
      q = q:gsub(w, " ")
    end
    q = trim(q:gsub("%s+", " "))
    if q ~= "" then
      return { kind = "playlist", query = q, shuffle = shuffle, account = explicit_account, matched_acc = matched_acc }
    end
  end

  if n == "включи яндекс музыку" or n == "поставь яндекс музыку" or n == "запусти яндекс музыку" or (explicit_account ~= "" and n:find("яндекс", 1, true)) then
    return { kind = "wave", account = explicit_account, matched_acc = matched_acc }
  end
  return nil
end

-- Ynison использует единственную очередь и аудиоканал официального плеера.
ynison = (function()
  local APP_VERSION = "1.1.6"
  local native = state
  local current_track, playback_queue, playback_index, playback_history
  local is_paused, paused_position, wave_mode, active_generation, wave_seen_ids
  local order = {}
  local function empty_array() return arr({}) end
  local norm_cmd, playlist_id_parts, playlist_items = norm, parse_playlist_id, api_playlist_tracks
  local session =
    { state = "idle", retry = 0, failures = 0, applied = 0, skipped = 0, frames = 0, updates = 0, loads = 0 }
  local now, json = (jarvis or {}).now, (jarvis or {}).json

  local function str(x) return (type(x) == "string" or type(x) == "number") and tostring(x) or "" end

  local function obj(t) return type(t) == "table" and t or {} end

  local function num(x) return tonumber(str(x)) or 0 end

  local function digits(x) return #x <= 22 and x:match("^%d+$") ~= nil end

  local function hex(n)
    local s = ""
    for _ = 1, n do
      s = s .. string.format("%04x", jarvis.random(0, 65535))
    end
    return s
  end

  local function uuid()
    return hex(2)
      .. "-"
      .. hex(1)
      .. "-4"
      .. hex(1):sub(2)
      .. "-"
      .. string.format("%x", jarvis.random(8, 11))
      .. hex(1):sub(2)
      .. "-"
      .. hex(3)
  end

  local function title()
    local name = trim((jarvis.settings or {}).ynison_name)
    return name ~= "" and #name <= 96 and not name:find("%c") and name or "YaJarvis"
  end

  local function profile()
    if is_active() then
      if native.track_owner ~= native.playback_account_id then return nil end
      return find_account_by_id(native.playback_account_id)
    end
    return default_account()
  end
  local function account()
    local a = profile()
    return a and a.token
  end
  -- Встроенная карточка входа может скрывать настройки манифеста.
  -- Явная настройка владельца имеет приоритет над сохранённой голосовой командой.
  local requested = false
  local function enabled()
    local flag = (jarvis.settings or {}).ynison_enabled
    if flag ~= nil then return flag == true end
    return requested
  end
  local function set_repeat(mode)
    order.mode = mode
    native.is_repeat, native.repeat_all = mode == "ONE", mode == "ALL" and not native.wave_mode
  end

  -- Очередь плеера хранится раздельно. Восстанавливаем порядок без копирования метаданных.
  local function refresh()
    current_track = is_active() and native.track or nil
    wave_mode, active_generation = native.wave_mode, native.audio_gen
    paused_position, is_paused = native.pos or 0, native.phase == "paused"
    playback_history = native.prev_stack
    playback_queue, wave_seen_ids = {}, {}
    order.mode = native.is_repeat and "ONE" or native.repeat_all and "ALL" or "NONE"
    if wave_mode then
      for _, key in ipairs(native.wave_played) do wave_seen_ids[key:match("^[^:]+")] = true end
    elseif native.playlist or native.repeat_all then
      for _, t in ipairs(native.played) do playback_queue[#playback_queue+1] = t end
    end
    playback_index = #playback_queue + 1
    if not current_track then return end
    playback_queue[playback_index] = current_track
    for _, t in ipairs(native.queue) do playback_queue[#playback_queue+1] = t end
    if not native.playlist and (native.radio or wave_mode) then
      for _, t in ipairs(native.related) do playback_queue[#playback_queue+1] = t end
    end
  end

  -- Перенаправление приходит от сервера. Проверяем адрес до отправки OAuth-заголовка.
  local function valid_host(host)
    if type(host) ~= "string" or #host > 253 then return false end
    host = host:gsub(":443$", "")
    if not (host:match("%.music%.yandex%.ru$") or host:match("%.music%.yandex%.net$")) then return false end
    if host:sub(1, 1) == "." or host:find("..", 1, true) then return false end
    for part in host:gmatch("[^.]+") do
      if #part > 63 or not part:match("^[a-zA-Z0-9%-]+$") then return false end
    end
    return true
  end

  local function snapshot()
    refresh()
    if not current_track then return { track = "", paused = true, pos = 0, dur = 0, generation = 0 } end
    local audio = not is_paused and jarvis.audio.state()
    if not is_paused and (not audio or tonumber(audio.generation) ~= active_generation) then
      return { track = "", paused = true, pos = 0, dur = 0, generation = 0 }
    end
    local pos = is_paused and paused_position or audio.pos
    local phone = not wave_mode and session.phone_queue == native.queue
    local prev = playback_history[#playback_history] or (phone and playback_queue[playback_index - 1])
    local data = {
      track = str(current_track.ID),
      album = str(current_track.AlbumID),
      prev = str(prev and prev.ID),
      paused = is_paused,
      generation = active_generation,
      pos = math.floor(math.max(0, num(pos)) * 1000),
      dur = math.floor(math.max(0, num(current_track.Duration)) * 1000),
      kind = phone and session.kind or nil,
      entity = phone and session.entity or nil,
      items = {},
      albums = {},
    }
    if prev then data.albums[data.prev] = str(prev.AlbumID) end
    for i = playback_index + 1, math.min(playback_index + (wave_mode and 128 or 10), #playback_queue) do
      local item = playback_queue[i]
      local id = str(item.ID)
      if digits(id) and id ~= data.track and (not wave_mode or item.ManualNext or not wave_seen_ids[id]) then
        data.items[#data.items + 1] = id
        data.albums[id] = str(item.AlbumID)
      end
    end
    data.repeatMode = order.mode
    -- Вписываемся в лимит WebSocket ядра 256 КиБ. В памяти плеера сохраняем хвост.
    if not wave_mode and playback_queue[playback_index] and str(playback_queue[playback_index].ID) == data.track then
      local first = math.min(math.max(1, playback_index - 128), math.max(1, #playback_queue - 1535))
      local last = math.min(#playback_queue, first + 1535)
      local seq = phone and session.shuffle
      if seq and #seq == #playback_queue and #seq <= 1536 then
        local original = {}
        for j, k in ipairs(seq) do original[k] = playback_queue[j] end
        playback_queue, playback_index = original, seq[playback_index]
      else
        seq = nil
      end
      data.list, data.index, data.start = {}, playback_index - first, first
      for i = first, last do
        local entry = playback_queue[i]
        local id = str(entry.ID)
        if not digits(id) then
          data.list = nil
          break
        end
        data.list[#data.list + 1] = id
        data.albums[id] = str(entry.AlbumID)
      end
      if data.list then
        if seq then
          data.shuffle = {}
          for _, i in ipairs(seq) do
            if i >= first and i <= last then data.shuffle[#data.shuffle + 1] = i - first end
          end
        end
        data.key = table.concat(
          {
            data.kind or "",
            data.entity or "",
            data.index,
            order.mode,
            table.concat(data.list, ","),
            table.concat(data.shuffle or {}, ","),
          },
          "/"
        )
        return data
      end
    end
    data.key = table.concat(
      { data.kind or "", data.entity or "", order.mode, data.prev, data.track, table.concat(data.items, ",") },
      "/"
    )
    return data
  end

  -- Передаём только идентификаторы очереди и позицию, без ссылок на потоки.
  local function state(player)
    local from = ({ PLAYLIST = "user-playlist", ALBUM = "user-album", VARIOUS = "user-track" })[player.kind]
      or (player.list and "user-track" or "user-onyourwave")
    local list = empty_array()

    local function add(id, album)
      local t = { playableId = id, playableType = "TRACK", from = from }
      if digits(album or "") then t.albumIdOptional = album end
      list[#list + 1] = t
    end
    local idx = -1
    if player.list then
      for _, id in ipairs(player.list) do
        add(id, player.albums[id])
      end
      idx = player.index
    elseif player.track ~= "" then
      for _, id in ipairs(player.past or {}) do
        add(id)
      end
      if digits(player.prev) and player.prev ~= player.track then add(player.prev, player.albums[player.prev]) end
      idx = #list
      add(player.track, player.album)
      for _, id in ipairs(player.items) do
        add(id, player.albums[id])
      end
    end
    local v = { deviceId = session.id, version = "0", timestampMs = "0" }
    if idx >= 0 then
      v.version = tostring(jarvis.random(1, 999999999999999999))
      v.timestampMs = tostring(now())
    end
    return {
      playerQueue = {
        entityType = player.kind or "VARIOUS",
        entityId = player.entity or "",
        fromOptional = from,
        entityContext = "BASED_ON_ENTITY_BY_DEFAULT",
        currentPlayableIndex = idx,
        playableList = list,
        options = { repeatMode = player.repeatMode or "NONE" },
        shuffleOptional = player.shuffle and { playableIndices = player.shuffle } or nil,
        version = v,
      },
      status = {
        progressMs = tostring(math.min(player.pos, player.dur)),
        durationMs = tostring(player.dur),
        paused = player.paused,
        playbackSpeed = 1.0,
        version = v,
      },
    }
  end

  local function send(op, data, action, claim)
    local msg = {
      [op] = data,
      rid = uuid(),
      playerActionTimestampMs = action and tostring(now()) or "0",
      activityInterceptionType = claim and "INTERCEPT_IF_NO_ONE_ACTIVE" or "DO_NOT_INTERCEPT_BY_DEFAULT",
    }
    assert(jarvis.ws.send(session.socket, json.encode(msg)))
  end

  -- Громкость имеет собственную версию. Не меняем ни очередь, ни активный плеер.
  local function volumeEnabled()
    return jarvis.settings.ynison_volume == true
      and type(jarvis.audio.speaker_volume) == "function"
      and type(jarvis.audio.sync_volume) == "function"
  end

  local function readVolume()
    if not volumeEnabled() then return end
    local ok, pct, steps = pcall(jarvis.audio.speaker_volume)
    if ok and type(pct) == "number" and pct >= 0 and pct <= 100 and (steps == 10 or steps == 20) then
      return pct, steps
    end
  end

  local function volumeInfo(v)
    v.localAt = now()
    return {
      volume = v.pct / 100,
      version = {
        deviceId = session.id,
        version = tostring(jarvis.random(1, 999999999999999999)),
        timestampMs = tostring(v.localAt),
      },
    }
  end

  local function registerVolume()
    local pct, steps = readVolume()
    local v = {
      enabled = volumeEnabled(),
      pct = pct,
      steps = steps or 0,
      recent = {},
      versions = {},
      started = now(),
      check = now() + 1000,
      sent = 0,
      received = 0,
    }
    session.volume = v
    if pct then
      return steps, volumeInfo(v)
    end
    -- На старом ядре или при неизвестном уровне пульт не предлагаем.
    return 0, { volume = 0 }
  end

  local function reportVolume(v, pct)
    v.pct, v.ack = pct, false
    send("updateVolumeInfo", { deviceId = session.id, volumeInfo = volumeInfo(v) }, true, false)
    v.sent = v.sent + 1
  end

  local function receiveVolume(m, first, who)
    local v = session.volume
    if not v or not v.pct or not volumeEnabled() then return end
    local device
    for _, d in ipairs(obj(m.devices)) do
      if obj(obj(d).info).deviceId == session.id then
        device = d
        break
      end
    end
    if not device or device.isOffline then return end
    local info = obj(device.volumeInfo)
    local ver = obj(info.version)
    local origin, rev, ts = str(ver.deviceId), str(ver.version), num(ver.timestampMs)
    local value = info.volume
    if value == nil then value = device.volume end
    -- В protobuf нулевой уровень может быть опущен.
    if value == nil and rev ~= "" and origin ~= "" then value = 0 end
    if type(value) ~= "number" or not (value >= 0 and value <= 1) then return end
    local pct = math.floor(value * 100 + 0.5)
    local prior = v.server
    v.server = pct
    if origin == session.id then
      if pct == v.pct then
        v.ack = true
      end
      return
    end
    local stamp = num(m.timestampMs)
    if stamp <= 0 then stamp = now() end
    local versioned = origin ~= "" and rev ~= "" and rev ~= "0"
    if versioned then
      local key = origin .. "/" .. rev
      if v.versions[key] then return end
      v.versions[key] = true
      v.recent[#v.recent + 1] = key
      if #v.recent > 64 then v.versions[table.remove(v.recent, 1)] = nil end
      if ts > 0 and (ts < (v.lastRemote or 0) or ts < v.started - 1000 or math.abs(stamp - ts) > 15000) then return end
      if ts > 0 then v.lastRemote = ts end
    elseif not v.ack or prior == nil or pct == prior or now() - v.localAt < 1600 or not session.remote then
      return
    end
    -- Старый снимок при подключении и события другого проигрывателя не применяем.
    if first or who ~= session.id or pct == v.pct then return end
    if ts > 0 and ts + 250 < v.localAt then return end
    local target = math.floor(value * v.steps + 0.5) * 100 // v.steps
    local ok, applied = pcall(jarvis.audio.sync_volume, target, v.pct)
    if not ok or type(applied) ~= "number" or not (applied >= 0 and applied <= 100) then
      v.check = now() + 650
      return
    end
    v.received = v.received + 1
    v.pct, v.check = applied, now() + 1200
    if applied ~= pct then reportVolume(v, applied) end
  end

  local function tickVolume(t)
    local v = session.volume
    if not v or not v.enabled or t < v.check then return end
    v.check = t + ((session.active and session.remote) and 650 or (session.remote and 1950 or 5200))
    local pct, steps = readVolume()
    if not pct then return end
    if not v.pct or steps ~= v.steps then return "register" end
    if pct ~= v.pct then reportVolume(v, pct) end
  end

  local function publish(player, claim, passive)
    local s = state(player)
    send("updatePlayerState", { playerState = s }, not passive, claim)
    session.updates = session.updates + 1
    session.ack = false
    session.ack_ms = nil
    session.awaiting = s.playerQueue.version.version
    session.advertised = player.track
    session.write_at = now()
  end

  local function contains(list, id)
    for _, v in ipairs(list or {}) do
      if v == id then return true end
    end
    return false
  end

  local function remember(player, old)
    player.past = {}
    if player.track == "" or old.track == "" or old.kind ~= player.kind or old.entity ~= player.entity then return end
    if player.track == old.track and player.prev == old.prev then
      player.past = old.past or {}
    elseif player.prev == old.track and contains(old.items, player.track) then
      player.past = old.past or {}
      if digits(old.prev) and old.prev ~= old.track then player.past[#player.past + 1] = old.prev end
      if #player.past > 12 then table.remove(player.past, 1) end
    elseif player.track == old.prev and old.past and old.past[#old.past] == player.prev then
      player.past = old.past
      table.remove(player.past)
    end
  end

  -- При обычном обновлении позиции сохраняем ревизию очереди. Иначе телефон заново загружает трек.
  local function sync(player, remote)
    local old = session.last
    remember(player, old)
    local t = now()
    if player.track ~= old.track then
      session.repair = nil
      session.repairs = 0
    end
    if player.track == "" then
      if session.active and old.track ~= "" then
        old.paused = true
        publish(old, false)
        send("updateActiveDevice", {}, false, false)
      end
      session.advertised = nil
    else
      local claim = not player.paused and (old.track == "" or old.paused or player.track ~= old.track) and not remote
      local changed = player.key ~= old.key
      local transition = changed or player.paused ~= old.paused or player.generation ~= old.generation
      local repair = session.repair
        and t >= session.repair
        and not player.paused
        and not transition
        and t >= (session.busy_until or 0)
      local seek = player.paused and old.paused and math.abs(player.pos - old.pos) > 3000
      if
        (transition or repair or seek or (not player.paused and t - session.write_at >= 25000))
        and (session.active or claim)
      then
        if changed or not session.advertised or not session.active or repair then
          publish(player, claim and not session.active)
          if repair then
            session.repairs = session.repairs + 1
            session.repair = nil
          end
        else
          send("updatePlayingStatus", { playingStatus = state(player).status }, false, false)
          session.write_at = t
        end
      end
    end
    session.last = player
  end

  local function track_id(item)
    item = obj(item)
    local k = str(item.playableType)
    if k ~= "" and k ~= "1" and k ~= "TRACK" then return nil end
    local id = str(item.playableId)
    if digits(id) then return id end
    local a, b = id:match("^(%d+):(%d+)$")
    if a and digits(a) and digits(b) then return a end
  end

  local function external(v)
    local id = str(v.deviceId)
    return id ~= "" and id ~= session.id and not id:match("^server%-")
  end

  local function incoming(q, idx)
    local items = obj(q.playableList)
    if not track_id(items[idx]) or #items > 4096 then return end
    local ids, seq = {}, nil
    for i, t in ipairs(items) do
      ids[i] = track_id(t)
      if not ids[i] then return end
    end
    local indices = obj(obj(q.shuffleOptional).playableIndices)
    if #indices > 0 then
      if #indices ~= #items then return end
      local used = {}
      seq = {}
      for i, n in ipairs(indices) do
        local j = math.tointeger(str(n))
        if not j or j < 0 or j >= #items or used[j] then return end
        used[j], seq[i] = true, j + 1
      end
    end
    return ids, idx, seq
  end

  local function repeat_mode(q)
    local r = str(obj(q.options).repeatMode)
    return ({ ONE = "ONE", ALL = "ALL", NONE = "NONE", ["1"] = "NONE", ["2"] = "ONE", ["3"] = "ALL" })[r]
  end

  local function commit(q, index, seq)
    native.played, native.queue, native.prev_stack, native.related = {}, {}, {}, {}
    native.playlist, native.wave_mode, native.liked_follow = true, false, nil
    native.wave_session, native.wave_batches, native.wave_played = "", {}, {}
    local after = false
    for i = 1, #q do
      local j = seq and seq[i] or i
      if j == index then
        after = true
      elseif after then
        native.queue[#native.queue+1] = q[j]
      else
        native.played[#native.played+1] = q[j]
        push_prev(q[j])
      end
    end
    session.phone_queue, session.shuffle = native.queue, seq
  end

  local function pending(id)
    return { ID=id, Title="", Duration=0, Author="", AlbumID="", Art="", ynison_pending=true }
  end

  local function install_queue(cmd)
    local q, known = {}, {}
    if cmd.edit then
      for _, it in ipairs(playback_queue) do known[it.ID] = it end
    end
    for i, id in ipairs(cmd.ids) do q[i] = known[id] or pending(id) end
    q[cmd.index] = native.track
    commit(q, cmd.index, cmd.shuffled)
    set_repeat(cmd.mode or (cmd.edit and order.mode or "NONE"))
    session.kind, session.entity = cmd.kind, cmd.entity
    session.expand = not cmd.edit and not cmd.sourceIndex and cmd.kind == "PLAYLIST" and not cmd.shuffled
    session.input, session.inputIndex = cmd.signature, cmd.sourceIndex or cmd.index
  end

  -- В сессии волны playableList часто заканчивается обложкой первого
  -- рекомендованного трека. Остальное приходит отдельно от основной очереди.
  local function radio(q)
    local wave = obj(obj(q.queue).waveQueue or q.waveQueue)
    local meta = obj(obj(wave.entityOptions).waveEntityOptional)
    local legacy = obj(obj(q.addingOptionsOptional).radioOptions)
    local sid = str(meta.sessionId)
    if sid == "" then sid = str(legacy.sessionId) end
    if #sid > 512 or sid:find("[%c/]") or sid == ".." or sid == "." then sid = "" end
    local rec = obj(wave.recommendedPlayableList)
    local kind = str(q.entityType)
    local seed = str(obj(meta.seeds)[1])
    if seed == "" and (kind == "RADIO" or kind == "4") then seed = str(q.entityId) end
    local marker = str(q.fromOptional)
    if
      sid == ""
      and seed == ""
      and #rec == 0
      and kind ~= "RADIO"
      and kind ~= "4"
      and marker ~= "user-onyourwave"
      and marker ~= "user-onyourwave-radio"
    then
      return
    end
    if #seed > 128 or not seed:match("^[%w_%-]+:[%w_:%-]+$") then seed = WAVE_STATION end
    return { seed = seed, sid = sid ~= "" and sid or nil, rec = rec }
  end

  local function wave_request(q, idx, target, pos, meta)
    local selected = obj(q.playableList)[idx]
    local queue, seen = {}, {}
    local function append(t, manual)
      local id = track_id(t)
      if not id or seen[id] or #queue >= 128 then return end
      if #queue > 0 and not manual and wave_seen_ids[id] then return end
      seen[id] = true
      local album = str(t.albumIdOptional)
      local batch = str(obj(t.trackInfo).batchIdOptional)
      queue[#queue + 1] = {
        ID = id,
        Title = str(t.title),
        Author = "",
        Duration = 0,
        kind = "track",
        AlbumID = album,
        RotorID = digits(album) and (id .. ":" .. album) or id,
        WaveBatchId = batch ~= "" and batch or nil,
        ManualNext = manual,
      }
    end
    append(selected, false)
    local preview = track_id(meta.rec[1])
    for n = idx + 1, #q.playableList do
      if n ~= #q.playableList or track_id(q.playableList[n]) ~= preview then
        append(q.playableList[n], #meta.rec > 0)
      end
    end
    for _, t in ipairs(meta.rec) do
      append(t, false)
    end
    if not queue[1] then return end
    return { op = "radio", target = target, pos = pos, tracks = queue, meta = meta, mode = repeat_mode(q) }
  end

  -- Сначала получаем поток. При отказе каталога старая очередь остаётся активной.
  local function load_phone(c)
    local t = api_track_by_id(c.target)
    if not t or t.ID ~= c.target then return false end
    local pos = (c.pos or 0) / 1000
    if pos >= num(t.Duration) then pos = 0 end
    local before = {}
    for k,v in pairs(native) do before[k] = v end
    native.playlist, native.wave_mode = not c.meta, c.meta ~= nil
    if c.meta then
      native.queue, native.related, native.prev_stack, native.played = {}, {}, {}, {}
      native.wave_session, native.wave_played = c.meta.sid or "", {}
      native.wave_batches, native.wave_batch_id = {}, c.tracks[1].WaveBatchId or ""
      native.liked_follow, native.wave_fill_at = nil, now()+1500
      for i=2,#c.tracks do
        local it = c.tracks[i]
        it.ynison_pending = true
        native.related[#native.related+1] = it
        native.wave_batches[it.ID] = it.WaveBatchId
      end
    end
    local ok, started = pcall(start_track, t, pos)
    if not ok or not started then
      native.liked_follow = before.liked_follow
      for k,v in pairs(before) do native[k] = v end
      return false
    end
    if c.meta then
      native.prev_stack = {}
      set_repeat(c.mode or "NONE")
      session.phone_queue, session.expand, session.input, session.inputIndex = nil, false, nil, nil
    else
      install_queue(c)
    end
    session.loads = session.loads + 1
    return true
  end

  -- Дополняем плейлист из каталога, только если полученная последовательность встречается один раз.
  local function expand()
    session.expand = false
    if not is_active() or #playback_queue == 0 then return end
    if session.phone_queue ~= native.queue or wave_mode then return end
    local owner, kind = playlist_id_parts(session.entity)
    if not owner then return end
    local full = playlist_items(owner, kind)
    if not full or #full <= #playback_queue then return end
    local offset
    for first = 1, #full - #playback_queue + 1 do
      if full[first].ID == playback_queue[1].ID then
        local matches = true
        for j, e in ipairs(playback_queue) do
          if full[first + j - 1].ID ~= e.ID then
            matches = false
            break
          end
        end
        if matches then
          if offset then return end
          offset = first - 1
        end
      end
    end
    if not offset then return end
    playback_index = playback_index + offset
    full[playback_index] = current_track
    commit(full, playback_index)
  end

  local function pause(pos)
    if not is_paused then
      native.pos = tonumber(jarvis.audio.state().pos) or native.pos
      halt(true)
    end
    if pos then native.pos = pos end
    return true
  end

  local function apply(c, player)
    if player.generation ~= (current_track and active_generation or 0) or account() ~= session.token then return false end
    activate_playback_account(profile())
    if c.op == "radio" then return load_phone(c) end
    if c.op == "wave_edit" then
      local known, updated = {}, { current_track }
      for j = playback_index + 1, #playback_queue do
        known[playback_queue[j].ID] = playback_queue[j]
      end
      for _, id in ipairs(c.future) do
        updated[#updated + 1] = known[id] or pending(id)
        if not known[id] then updated[#updated].ManualNext = true end
      end
      -- Телефон вправе прислать только текущий и один следующий элемент.
      -- Список рекомендаций принадлежит Rotor, порядок ручных вставок — телефону.
      local present = { [current_track.ID] = true }
      for _, t in ipairs(updated) do
        present[t.ID] = true
      end
      for j = playback_index + 1, #playback_queue do
        local t = playback_queue[j]
        if not present[t.ID] and not t.ManualNext and #updated < 128 then updated[#updated + 1] = t end
      end
      table.remove(updated, 1)
      native.queue, native.related = {}, updated
      if not c.follow then return true end
      c = c.follow
    end
    if c.op == "edit" then
      install_queue(c)
      if not c.follow then return true end
      c = c.follow
    end
    if c.op == "repeat" then
      set_repeat(c.mode)
      return true
    end
    if c.op == "load" then
      if not load_phone(c) then return false end
      if c.paused then pause(c.pos / 1000) end
      return true
    end
    if not current_track then return false end
    if c.op == "pause" then
      return pause()
    end
    if c.op == "resume" or c.op == "seek" then
      local pos = paused_position
      if c.op == "resume" and c.pos and c.pos > 0 and c.pos < player.dur then pos = c.pos / 1000 end
      if c.op == "seek" and player.dur > 0 then
        pos = math.max(0, math.min(c.pos, player.dur - 250)) / 1000
        if is_paused then return pause(pos) end
      end
      return start_track(native.track, pos) ~= nil
    elseif c.op == "prev" then
      if not previous_track() then return false end
    elseif c.op == "select" then
      local n
      for i,t in ipairs(native.queue) do if t.ID == c.target then n = i break end end
      if not n and not native.playlist then
        for i,t in ipairs(native.related) do if t.ID == c.target then n = #native.queue+i break end end
      end
      if not n then return false end
      local t = native.queue[n] or native.related[n-#native.queue]
      if wave_mode and not t.ManualNext and wave_seen_ids[c.target] then return false end
      local batch = native.wave_batch_id
      start_track(t, 0)
      if wave_mode then api_wave_feedback(batch, "skip", current_track.ID, player.pos/1000) end
      if native.playlist then native.played[#native.played+1] = current_track end
      for j=1,n do
        local it = table.remove(#native.queue>0 and native.queue or native.related,1)
        if j<n and native.playlist then native.played[#native.played+1] = it end
      end
    else
      return false
    end
    if c.paused then pause(0) end
    return true
  end

  local function command(m, player, wasActive, who, q, status, idx, target)
    if not session.active then
      if
        wasActive
        and who ~= ""
        and player.track ~= ""
        and not player.paused
        and (session.advertised == player.track or session.ack)
      then
        return { op = "pause" }
      end
      return
    end
    if not target or type(status) ~= "table" then return end
    local queueVersion, statusVersion = obj(q.version), obj(status.version)
    local remoteQueue, remoteStatus = external(queueVersion), external(statusVersion)
    if remoteStatus and session.lastStatus == str(statusVersion.deviceId) .. "/" .. str(statusVersion.version) then
      remoteStatus = false
    end
    if remoteQueue and session.lastQueue then
      if session.lastQueue == str(queueVersion.deviceId) .. "/" .. str(queueVersion.version) then
        remoteQueue = false
      end
    end
    if not remoteQueue and not remoteStatus then return end
    local stamp =
      math.max(remoteQueue and num(queueVersion.timestampMs) or 0, remoteStatus and num(statusVersion.timestampMs) or 0)
    if wasActive and stamp > 0 and num(m.timestampMs) - stamp > 20000 then return end
    local kind, entity = str(q.entityType), str(q.entityId)
    if (kind == "PLAYLIST" or kind == "2") and playlist_id_parts(entity) then
      kind = "PLAYLIST"
    elseif (kind == "ALBUM" or kind == "3") and digits(entity) then
      kind = "ALBUM"
    else
      kind, entity = "VARIOUS", ""
    end
    if
      remoteQueue
      and num(queueVersion.timestampMs) > 0
      and num(m.timestampMs) - num(queueVersion.timestampMs) > 20000
    then
      remoteQueue = false
      if not remoteStatus or target ~= player.track then return end
    end
    local pos = math.max(0, math.min(86400000, num(status.progressMs)))
    local paused = status.paused == true
    local meta = remoteQueue and radio(q)
    if
      meta
      and not paused
      and (
        not wave_mode
        or (meta.sid and meta.sid ~= native.wave_session)
        or (target ~= player.track and target ~= player.prev and not contains(player.items, target))
      )
    then
      return wave_request(q, idx, target, pos, meta)
    end
    if remoteQueue and not wave_mode then
      local ids, i, seq = incoming(q, idx)
      if not ids then return end
      local mode = repeat_mode(q)
      local signature = table.concat({ kind, entity, table.concat(ids, ","), table.concat(seq or {}, ",") }, "/")
      local cmd = {
        op = "load",
        target = target,
        ids = ids,
        index = i,
        shuffled = seq,
        pos = pos,
        kind = kind,
        entity = entity,
        mode = mode,
        signature = signature,
      }
      if target ~= player.track or (entity ~= "" and player.entity ~= entity) then
        if paused then return end
        if signature == session.input and session.phone_queue == native.queue and #ids < #playback_queue then
          local j = playback_index + i - (session.inputIndex or i)
          if playback_queue[j] and playback_queue[j].ID == target then
            cmd.ids, cmd.index, cmd.sourceIndex = {}, j, i
            for k, t in ipairs(playback_queue) do
              cmd.ids[k] = t.ID
            end
          end
        end
        return cmd
      end
      -- На командах паузы телефон может вернуть исходную часть расширенного плейлиста.
      -- Не обрезаем его и не теряем вручную добавленные элементы.
      if signature ~= session.input or (session.inputIndex and i ~= session.inputIndex) then
        cmd.op, cmd.edit = "edit", true
        if
          player.list
          and #playback_queue > 1536
          and #ids <= 1536
          and not seq
          and not player.shuffle
          and i == player.index + 1
          and player.list[1] == ids[1]
        then
          local merged = {}
          for j = 1, player.start - 1 do
            merged[#merged + 1] = playback_queue[j].ID
          end
          for _, v in ipairs(ids) do
            merged[#merged + 1] = v
          end
          for j = player.start + #player.list, #playback_queue do
            merged[#merged + 1] = playback_queue[j].ID
          end
          cmd.ids, cmd.index = merged, player.start + i - 1
        end
        if remoteStatus and paused ~= player.paused then
          cmd.follow = { op = paused and "pause" or "resume", pos = pos }
        elseif remoteStatus and player.dur > 0 and math.abs(pos - player.pos) > 3000 then
          cmd.follow = { op = "seek", pos = pos }
        end
        return cmd
      end
      if mode then set_repeat(mode) end
    end
    if remoteQueue and wave_mode and target == player.track and entity == "" then
      local ids, i, seq = incoming(q, idx)
      if not ids then return end
      local mode = repeat_mode(q)
      if mode and mode ~= "ALL" then set_repeat(mode) end
      local future, found = {}, false
      for k = 1, #ids do
        local j = seq and seq[k] or k
        if found then future[#future + 1] = ids[j] end
        if j == i then found = true end
      end
      local count = #future
      if count < #player.items then
        local prefix = true
        for n = 1, count do
          if player.items[n] ~= future[n] then prefix = false end
        end
        if prefix then future = player.items end
      end
      if #future <= 128 and table.concat(future, ",") ~= table.concat(player.items, ",") then
        local c = { op = "wave_edit", future = future }
        if remoteStatus and paused ~= player.paused then
          c.follow = { op = paused and "pause" or "resume" }
        elseif remoteStatus and math.abs(pos - player.pos) > 3000 then
          c.follow = { op = "seek", pos = pos }
        end
        return c
      end
    end
    if
      (remoteQueue and entity ~= "" and entity ~= player.entity)
      or (target ~= player.track and target ~= player.prev and not contains(player.items, target))
    then
      if paused or (not remoteQueue and wasActive and player.track ~= "" and not contains(player.past, target)) then
        return
      end
      local ids, i, shuffled = incoming(q, idx)
      if ids then
        return {
          op = "load",
          target = target,
          ids = ids,
          index = i,
          shuffled = shuffled,
          pos = pos,
          kind = kind,
          entity = entity,
        }
      end
      return
    end
    if player.track == "" or session.advertised ~= player.track or not (wasActive or target == player.track) then
      return
    end
    if target ~= player.track then
      return { op = target == player.prev and "prev" or "select", target = target, paused = paused }
    end
    if not remoteStatus then
      if remoteQueue and repeat_mode(q) then return { op = "repeat", mode = order.mode } end
      return
    end
    if paused ~= player.paused then return { op = paused and "pause" or "resume", pos = pos } end
    if player.dur > 0 and math.abs(pos - player.pos) > 3000 then return { op = "seek", pos = pos } end
  end

  -- В снимках Ynison встречаются как имена DeviceType, так и номера.
  -- Android TV и Wear не являются мобильными пультами.
  local function mobile_platform(kind)
    local k = str(kind):upper()
    if k == "ANDROID" or k == "2" then return "android" end
    if k == "IOS" or k == "3" then return "ios" end
  end

  local aliases = {
    ["айфон"] = "ios",
    ["айфоне"] = "ios",
    ["айфона"] = "ios",
    iphone = "ios",
    ["андроид"] = "android",
    ["андроиде"] = "android",
    ["андроида"] = "android",
    android = "android",
    ["телефон"] = "mobile",
    ["телефоне"] = "mobile",
    ["телефона"] = "mobile",
    ["смартфон"] = "mobile",
    ["смартфона"] = "mobile",
    ["мак"] = "mac",
    ["мака"] = "mac",
    ["маке"] = "mac",
    ["компьютер"] = "desktop",
    ["компьютера"] = "desktop",
  }

  local function matches_device(d, name, wanted)
    local alias = aliases[wanted]
    local platform = mobile_platform(d.type)
    if alias == "mobile" then return platform ~= nil end
    if alias == "android" or alias == "ios" then return alias == platform end
    return name:find(wanted, 1, true)
      or (alias and name:find(alias, 1, true))
      or (alias == "desktop" and (d.type == "WEB" or d.type == "DESKTOP" or d.type == "WEB_DESKTOP"))
  end

  -- Передаём только активное воспроизведение. Пока сервер не сменил владельца,
  -- не останавливаем текущий звук и не запускаем его на этой колонке.
  local function transfer(query, take)
    if
      not enabled()
      or session.state ~= "connected"
      or not session.socket
      or session.token ~= account()
    then
      return "Нет подключения Ynison для этого аккаунта."
    end
    if session.handoff and session.handoff.untilAt > now() then return "Перенос уже запрошен." end
    local wanted = norm_cmd(query)
    local matches, names, exact = {}, {}, {}
    for _, d in ipairs(session.devices or {}) do
      names[#names + 1] = d.title
      local n = norm_cmd(d.title)
      if wanted ~= "" and matches_device(d, n, wanted) then
        if n == wanted and not aliases[wanted] then exact[#exact + 1] = d end
        matches[#matches + 1] = d
      end
    end
    if wanted == "" and not take then
      return #names == 0 and "Других доступных плееров нет."
        or "Доступны " .. table.concat(names, ", ") .. "."
    end
    if #exact > 0 then matches = exact end
    if not take or wanted ~= "" then
      if #matches ~= 1 then
        if #matches > 1 then return "Уточни полное название устройства." end
        return "Не вижу такой плеер в Яндекс Музыке."
      end
    end
    local destination
    if take then
      if session.active then return "Музыка уже на этой колонке." end
      if
        not session.incoming
        or (matches[1] and matches[1].id ~= session.who)
        or session.incoming.who ~= session.who
        or session.incoming.paused
      then
        return "На выбранном устройстве нет активного трека."
      end
      destination = session.id
    else
      local player = snapshot()
      if not session.active or player.track == "" or player.paused then
        return "Сейчас на колонке ничего не играет."
      end
      if not pcall(publish, player, false) then return "Не удалось передать очередь." end
      destination = matches[1].id
    end
    if not pcall(send, "updateActiveDevice", { deviceIdOptional = destination }, true, false) then
      return "Не удалось отправить запрос переноса."
    end
    session.handoff = { id = destination, untilAt = now() + 8000 }
    return take and "Запросил перенос сюда."
      or "Запросил перенос на " .. matches[1].title .. "."
  end

  -- Одна публикация очереди для всех новых мобильных клиентов.
  -- Проверяем активность повторно, чтобы не перебить команду с телефона.
  local function joinTick(t, player)
    local join = session.join
    if not join then return end
    if
      t > join.expires
      or player.paused
      or player.track == ""
      or session.handoff
      or (session.who ~= "" and not session.active)
      or player.generation ~= join.generation
    then
      session.join = nil
      return
    end
    if t < join.due or not session.active then return end
    if session.lastJoinWrite and t - session.lastJoinWrite < 3000 then return end
    session.join = nil
    if not session.last or session.last.track ~= player.track or session.advertised ~= player.track then return end
    local platforms = {}
    for key in pairs(join.keys) do
      local platform = session.phones[key]
      if platform then platforms[platform] = true end
    end
    if not next(platforms) then return end
    session.lastJoinWrite = t
    publish(player, false, true)
    session.joinRevision = session.awaiting
    session.joinWrites = (session.joinWrites or 0) + 1
    for platform in pairs(platforms) do
      local metric = platform .. "_resyncs"
      session[metric] = (session[metric] or 0) + 1
    end
  end

  local function presence(devices, player, first)
    if type(devices) ~= "table" then return end
    local phones, joined = {}, {}
    session.devices = {}
    session.remote, session.ios, session.android, session.player = false, "absent", "absent", "absent"
    for _, d in ipairs(devices) do
      local info, caps = obj(d.info), obj(d.capabilities)
      local remote = caps.canBeRemoteController == true
      local device = str(info.deviceId)
      if device == session.id then
        session.player = d.isOffline and "offline" or "ready"
      elseif not d.isOffline then
        if caps.canBePlayer == true and device ~= "" and #session.devices < 48 then
          local label = str(info.title):gsub("[%c]", " ")
          if label == "" or #label > 120 then label = str(info.type) end
          if label ~= "" then
            session.devices[#session.devices + 1] = { id = device, title = label, type = str(info.type) }
          end
        end
        if remote then session.remote = true end
        local platform = mobile_platform(info.type)
        if platform and device ~= "" then
          if session[platform] ~= "remote" then session[platform] = remote and "remote" or "online" end
          local key = device .. "/" .. str(obj(d.session).id)
          phones[key] = platform
          if not (session.phones and session.phones[key]) then joined[key] = true end
        end
      end
    end
    if
      not first
      and next(joined)
      and not player.paused
      and player.track ~= ""
      and (session.active or session.who == "")
    then
      local t = now()
      if session.join and session.join.generation == player.generation then
        for key in pairs(session.join.keys) do
          if phones[key] then joined[key] = true end
        end
      end
      session.join = { keys = joined, generation = player.generation, due = t + 1200, expires = t + 6500 }
    elseif not next(phones) then
      session.join = nil
    end
    session.phones = phones
  end

  -- Начальный снимок и повторные уведомления не должны запускать воспроизведение.
  local function receive(m)
    if type(m.devices) ~= "table" and type(m.playerState) ~= "table" and m.activeDeviceIdOptional == nil then return end
    local first = session.state == "register"
    local player = snapshot()
    player.past = session.last and session.last.past or {}
    local wasActive, who = session.active, str(m.activeDeviceIdOptional)
    if m.activeDeviceIdOptional == nil and m.playerState == nil and wasActive then who = session.id end
    session.active = who == session.id
    session.who = who
    local handoff = session.handoff
    if handoff and now() >= handoff.untilAt then
      session.handoff = nil
      handoff = nil
    end
    if handoff and who == handoff.id then
      session.handoff = nil
      if session.active and session.incoming and not m.playerState then m.playerState = session.incoming.playerState end
    else
      handoff = nil
    end
    session.frames = session.frames + 1
    presence(m.devices, player, first)
    receiveVolume(m, first, who)
    if not first and m.playerState == nil and session.active == wasActive then return end
    local p = obj(m.playerState)
    local q, status = obj(p.playerQueue), p.status
    local idx = math.tointeger(str(q.currentPlayableIndex)) or (q.currentPlayableIndex == nil and 0 or -1)
    idx = idx + 1
    local target = track_id(obj(q.playableList)[idx])
    if not session.active and who ~= "" and target and type(status) == "table" then
      session.incoming = { who = who, playerState = p, paused = status.paused == true, at = now() }
    elseif not session.active and session.incoming and session.incoming.who ~= who then
      session.incoming = nil
    end
    local rev = str(obj(q.version).version)
    local key = table.concat(
      {
        who,
        str(obj(q.version).deviceId),
        rev,
        str(obj(obj(status).version).deviceId),
        str(obj(obj(status).version).version),
        target or "",
        tostring(obj(status).paused == true),
      },
      ":"
    )
    session.ack = session.active and player.track ~= "" and target == player.track
    if session.ack and session.awaiting == rev then
      session.ack_ms = now() - session.write_at
      if session.joinRevision == rev then
        session.joinRevision = nil
      end
      session.awaiting = nil
    end
    local duplicate = key == session.seen
    session.seen = key
    if first then
      session.state, session.failures, session.last, session.write_at = "connected", 0, player, now()
      if not player.paused and (session.active or who == "" or obj(status).paused == true) then
        publish(player, true)
      end
      return
    end
    local c
    if handoff and session.active and target and type(status) == "table" and not status.paused then
      local ids, i, seq = incoming(q, idx)
      if ids then
        local drift = 0
        if session.incoming and p == session.incoming.playerState then
          drift = math.max(0, now() - session.incoming.at)
        end
        c = {
          op = "load",
          target = target,
          ids = ids,
          index = i,
          shuffled = seq,
          pos = num(status.progressMs) + drift,
          kind = str(q.entityType),
          entity = str(q.entityId),
          mode = repeat_mode(q),
        }
      end
    elseif not duplicate then
      c = command(m, player, wasActive, who, q, status, idx, target)
    end
    if session.active then session.incoming = nil end
    if c and c.op == "load" and not c.paused and radio(q) then c = wave_request(q, idx, target, c.pos, radio(q)) end
    if c then
      session.join = nil
      session.busy_until, session.repair, session.op = now() + 5000, nil, c.op
      local ok, done = pcall(apply, c, player)
      if ok and done then
        local sv = obj(obj(status).version)
        if external(sv) then session.lastStatus = str(sv.deviceId) .. "/" .. str(sv.version) end
        if external(obj(q.version)) then session.lastQueue = str(q.version.deviceId) .. "/" .. rev end
        session.applied = session.applied + 1
        local updated = snapshot()
        if updated.generation ~= player.generation then updated.pos = math.floor(paused_position * 1000) end
        sync(updated, true)
      else
        session.skipped = session.skipped + 1
      end
    elseif not wasActive and session.active and not session.advertised and player.track ~= "" then
      publish(player, false)
    elseif not session.active or player.paused or target == player.track then
      session.repair = nil
    elseif session.advertised and target and session.repairs < 2 and not session.repair then
      session.repair = now() + (session.repairs == 0 and 1500 or 6000)
    end
  end

  local function disconnect(reason, retry)
    local sid = session.socket
    session.volume = nil
    session.join, session.phones, session.joinRevision, session.lastJoinWrite = nil, nil, nil, nil
    session.handoff, session.devices, session.incoming, session.who = nil, nil, nil, nil
    session.lastQueue, session.lastStatus, session.input, session.inputIndex = nil, nil, nil, nil
    session.socket, session.last, session.seen, session.awaiting, session.advertised, session.repair =
      nil, nil, nil, nil, nil, nil
    session.active, session.remote, session.ack, session.repairs = false, false, false, 0
    session.ios, session.android, session.player, session.ack_ms, session.busy_until = nil, nil, nil, nil, nil
    session.state, session.retry = reason, 0
    if sid then pcall(jarvis.ws.close, sid) end
    if retry then
      session.failures = math.min(session.failures + 1, 6)
      session.retry = now() + math.min(60000, 1000 * 2 ^ session.failures)
    else
      session.failures, session.token = 0, nil
    end
  end

  -- В ответах встречаются и snake_case, и lowerCamelCase.
  local function normalize(o)
    if type(o) ~= "table" then return end
    local changes
    for k, v in pairs(o) do
      if type(k) == "string" and k:find("_", 1, true) then
        changes = changes or {}
        changes[#changes + 1] = k
      end
      normalize(v)
    end
    if not changes then return end
    for _, k in ipairs(changes) do
      local new = k:gsub("_(%l)", string.upper)
      if new ~= k then
        o[new], o[k] = o[k], nil
      end
    end
  end
  local event

  local function dial(host, redirect)
    if not valid_host(host) then return disconnect("host", true) end
    local headers = {
      ["Ynison-Device-Id"] = session.id,
      ["Ynison-Device-Info"] = json.encode({
        type = "1",
        app_name = "YaJarvis",
        app_version = APP_VERSION,
      }),
    }
    local path = "redirector.YnisonRedirectService/GetRedirectToYnison"
    if redirect then
      if type(redirect.redirectTicket) ~= "string" or redirect.redirectTicket == "" then
        return disconnect("ticket", true)
      end
      headers["Ynison-Redirect-Ticket"] = redirect.redirectTicket
      headers["Ynison-Session-Id"] = str(redirect.sessionId)
      path = "ynison_state.YnisonStateService/PutYnisonState"
    end
    session.state = redirect and "register" or "redirect"
    session.deadline = now() + 16000
    local sid = jarvis.ws.open("wss://" .. host .. "/" .. path, {
      headers = {
        Authorization = "OAuth " .. session.token,
        Origin = "https://music.yandex.ru",
        ["Sec-WebSocket-Protocol"] = "Bearer, v2, " .. jarvis.urlencode(json.encode(headers)),
      },
    }, event)
    session.socket = sid
  end

  local function handle(e)
    session.rx = now()
    if e.type == "open" and session.state == "register" then
      local steps, volume = registerVolume()
      send("updateFullState", {
        isCurrentlyActive = false,
        playerState = state({ track = "", pos = 0, dur = 0, paused = true }),
        device = {
          info = {
            deviceId = session.id,
            type = "WEB",
            title = session.title,
            appName = "YaJarvis",
            appVersion = APP_VERSION,
          },
          capabilities = { canBePlayer = true, canBeRemoteController = true, volumeGranularity = steps },
          volume = volume.volume,
          volumeInfo = volume,
        },
      }, false, false)
    elseif e.type == "error" or e.type == "close" then
      -- Не помещаем текст сетевой ошибки или ответ сервера в диагностику.
      disconnect(session.state .. "_" .. e.type .. "_" .. tostring(num(e.status or e.code)), true)
    elseif e.type == "text" or e.type == "binary" then
      local m = json.decode(e.data)
      if type(m) ~= "table" then return end
      normalize(m)
      if session.state == "redirect" then
        local sid = session.socket
        session.socket = nil
        jarvis.ws.close(sid)
        local sec = num(obj(m.keepAliveParams).keepAliveTimeSeconds)
        session.ping = 1000 * (sec > 0 and math.min(30, math.max(5, sec)) or 15)
        session.next_ping = now() + session.ping
        dial(m.host, m)
      else
        receive(m)
      end
    end
  end
  event = function(e)
    if not session.socket or e.id ~= session.socket then return end
    if not enabled() or account() ~= session.token or title() ~= session.title then
      return disconnect("changed", false)
    end
    if not pcall(handle, e) then disconnect("event_" .. e.type, true) end
  end

  local function tick()
    local access = account()
    if not access or access == "" then
      if session.state ~= "signed_out" then disconnect("signed_out", false) end
      return
    end
    if session.token ~= access or session.title ~= title() then
      if session.token ~= access then
        session.phone_queue, session.expand, session.shuffle = nil,false,nil
      end
      disconnect("changed", false)
      session.token, session.title = access, title()
    end
    local t = now()
    if t < session.retry then return end
    if not session.socket then
      if not session.id then
        session.id = jarvis.store.get("ynison_device_id")
        if type(session.id) ~= "string" or #session.id ~= 32 or not session.id:match("^%x+$") then
          session.id = hex(8)
          jarvis.store.set("ynison_device_id", session.id)
        end
      end
      dial("ynison.music.yandex.ru")
    elseif session.state ~= "connected" then
      if t > session.deadline then disconnect("timeout", true) end
    else
      if t - session.rx > session.ping * 3 + 5000 then return disconnect("ping_timeout", true) end
      if t >= session.next_ping then
        assert(jarvis.ws.send(session.socket, "", "ping"))
        session.next_ping = t + session.ping
      end
      if tickVolume(t) == "register" then return disconnect("volume_ready", false) end
      if session.phone_queue and session.phone_queue ~= native.queue then
        session.phone_queue, session.input, session.inputIndex = nil, nil, nil
        session.expand = false
      end
      if session.expand then
        refresh()
        pcall(expand)
      end
      if is_active() or session.last.track ~= "" then
        local current = snapshot()
        sync(current, false)
        joinTick(t, current)
      end
    end
  end

  local function run()
    if not pcall(tick) then disconnect("sync_failed", true) end
  end

  local function stats()
    if not enabled() then return nil end
    return {
      state = session.state,
      applied = session.applied,
      skipped = session.skipped,
      metrics = {
        player = session.player,
        ios = session.ios,
        android = session.android,
        remote = session.remote,
        active = session.active,
        ack = session.ack,
        ack_ms = session.ack_ms,
        last = session.op,
        frames = session.frames,
        updates = session.updates,
        loads = session.loads,
        volume_percent = session.volume and session.volume.pct,
        volume_sent = session.volume and session.volume.sent,
        volume_received = session.volume and session.volume.received,
        volume_ack = session.volume and session.volume.ack,
        ios_resyncs = session.ios_resyncs or 0,
        android_resyncs = session.android_resyncs or 0,
        mobile_resyncs = session.joinWrites or 0,
        available_players = #(session.devices or {}),
        phone_size = session.phone_queue and #playback_queue or 0,
      },
    }
  end

  local function label()
    local status = ({
      connected = "Подключено",
      redirect = "Подключение",
      register = "Регистрация",
      signed_out = "Войдите в Яндекс",
      unsupported = "Нужно ядро с jarvis.ws",
      disabled = "Выключено",
      idle = "Ожидание",
    })[session.state] or ("Повтор подключения (" .. session.state .. ")")
    local v = session.volume
    local suffix = ""
    if v and v.pct then
      suffix = " · Громкость " .. v.pct .. "%"
    elseif jarvis.settings.ynison_volume == true and not volumeEnabled() then
      suffix = " · Ядро без управления громкостью"
    end
    return status .. " · " .. title() .. suffix
  end
  local timer

  local function configure()
    local ok, saved = pcall(jarvis.store.get, "ynison_requested")
    requested = ok and saved == true
    if not enabled() or not jarvis.ws then
      if timer then
        jarvis.timers.cancel(timer)
        timer = nil
      end
      disconnect(enabled() and "unsupported" or "disabled", false)
      session.phone_queue, session.expand, session.shuffle = nil, false, nil
      return
    end
    if not timer then timer = jarvis.timers.every(650, run) end
    if
      session.socket
      and (
        session.title ~= title()
        or session.token ~= account()
        or (session.volume and session.volume.enabled ~= volumeEnabled())
      )
    then
      disconnect("changed", false)
    end
  end
  return {
    configure = configure,
    enabled = enabled,
    edited = function()
      session.expand, session.input, session.inputIndex, session.shuffle = false, nil, nil, nil
    end,
    request = function(on)
      if on and not jarvis.ws then return "Для синхронизации обновите Джарвиса." end
      if on and not default_account() then return "Сначала войдите в Яндекс Музыку." end
      if (jarvis.settings or {}).ynison_enabled ~= nil then
        return "Синхронизация задана в настройках Яндекс Музыки."
      end
      jarvis.store.set("ynison_requested", on)
      configure()
      return on and "Включаю синхронизацию Яндекс Музыки." or "Синхронизация Яндекс Музыки выключена."
    end,
    close = function()
      if timer then jarvis.timers.cancel(timer) timer = nil end
      disconnect("disabled", false)
    end,
    stats = stats,
    label = label,
    transfer = transfer,
  }
end)()

local function page_render()
  return { fields = { ynison_status = { value = ynison.label() } } }
end

function init()
  load_accounts()
  load_blocked()
  apply_settings(jarvis.settings)
  load_history()
  jarvis.timers.every(500, on_tick)
  ynison.configure()
end

function configure(s)
  apply_settings(s)
  ynison.configure()
end

function stop()
  ynison.close()
  halt(false)
end

function volume(req)
  if jarvis.audio and type(req) == "table" and tonumber(req.v) then
    jarvis.audio.set_gain(tonumber(req.v))
  end
  return true
end

local function account_suffix(acc)
  if #state.accounts > 1 and acc then
    return " (" .. account_display_label(acc) .. ")"
  end
  return ""
end

local function attach_account_meta(res, acc)
  if type(res) == "table" and acc then
    res.account_id = acc.id
    if #state.accounts > 1 then
      local label = account_display_label(acc)
      res.account = label
      res.account_name = label
    end
  end
  return res
end

-- Команда из панели может прийти уже после смены трека или аккаунта.
local function check_recommendation_target(args)
  if args.kind ~= "artist" and args.kind ~= "track" then error("Выберите трек или исполнителя") end
  local acc = current_playback_account()
  if not acc then error("Подключите аккаунт Яндекс Музыки") end
  if trim(args.account) ~= "" and args.account ~= acc.id then error("Аккаунт уже сменился") end
end

local function skip_excluded()
  state.is_repeat = false
  local ok, next_track = pcall(advance_next, false)
  if ok then return next_track end
  halt(false)
end

function music(req)
  req = type(req) == "table" and req or {}
  local op = trim(req.op)
  local args = type(req.args) == "table" and req.args or {}

  if op == "state" then
    return ok_reply(remote_state())
  elseif op == "snapshot" then
    return ok_reply(build_snapshot())
  elseif op == "accounts_list" then
    return ok_reply({
      accounts = arr(accounts_public_list()),
      active_id = state.default_account_id,
      default_account_id = state.default_account_id,
      active_account_id = state.default_account_id,
      playback_id = state.playback_account_id,
      configured = (#state.accounts > 0),
    })
  elseif op == "account_add" then
    local sel = args.select
    if sel == nil then sel = args.set_active end
    local acc = upsert_account(args.token, {
      label = args.label,
      aliases = args.aliases,
      voiceprint_id = args.voiceprint_id,
      select = sel,
    })
    return ok_reply({
      account = account_public(acc),
      accounts = arr(accounts_public_list()),
      active_id = state.default_account_id,
      default_account_id = state.default_account_id,
      active_account_id = state.default_account_id,
      playback_id = state.playback_account_id,
      configured = (#state.accounts > 0),
    })
  elseif op == "account_select" then
    local target_q = trim(args.id) ~= "" and trim(args.id) or trim(args.account)
    local acc, err = find_account_by_query(target_q)
    if not acc then error(err) end
    state.default_account_id = acc.id
    activate_playback_account(acc)
    save_accounts()
    refresh_status_badge()
    return ok_reply({
      account = account_public(acc),
      active_id = acc.id,
      default_account_id = acc.id,
      active_account_id = acc.id,
      playback_id = state.playback_account_id,
      accounts = arr(accounts_public_list()),
    })
  elseif op == "account_update" then
    local acc = find_account_by_id(args.id)
    if not acc then error("Аккаунт не найден") end
    if args.label ~= nil then acc.label = trim(args.label) end
    if args.aliases ~= nil then acc.aliases = parse_aliases(args.aliases) end
    if args.voiceprint_id ~= nil then
      local vp = trim(args.voiceprint_id)
      acc.voiceprint_id = vp
      if vp ~= "" then
        for _, other in ipairs(state.accounts) do
          if other.id ~= acc.id and other.voiceprint_id == vp then
            other.voiceprint_id = ""
          end
        end
      end
    end
    save_accounts()
    refresh_status_badge()
    return ok_reply({
      account = account_public(acc),
      active_id = state.default_account_id,
      default_account_id = state.default_account_id,
      active_account_id = state.default_account_id,
      playback_id = state.playback_account_id,
      accounts = arr(accounts_public_list()),
    })
  elseif op == "account_remove" then
    local acc, idx = find_account_by_id(args.id)
    if not acc then error("Аккаунт не найден") end
    local was_playing = (state.playback_account_id == acc.id)
    table.remove(state.accounts, idx)
    if jarvis.store then jarvis.store.set("dont_recommend_" .. acc.id, nil) end
    if was_playing then
      halt(false)
      reset_account_caches()
    end
    if state.default_account_id == acc.id then
      state.default_account_id = state.accounts[1] and state.accounts[1].id or ""
    end
    if was_playing or state.playback_account_id == "" then
      local def = default_account()
      state.playback_account_id = def and def.id or ""
      load_blocked()
      cfg.token = def and def.token or ""
    end
    cfg.account = nil
    save_accounts()
    refresh_status_badge()
    return ok_reply({
      removed = true,
      active_id = state.default_account_id,
      default_account_id = state.default_account_id,
      active_account_id = state.default_account_id,
      playback_id = state.playback_account_id,
      configured = (#state.accounts > 0),
      accounts = arr(accounts_public_list()),
    })
  elseif op == "account_clear" then
    halt(false)
    if jarvis.store then
      for _, acc in ipairs(state.accounts) do jarvis.store.set("dont_recommend_" .. acc.id, nil) end
    end
    state.blocked = { artists = {}, tracks = {} }
    state.accounts = {}
    state.default_account_id = ""
    state.playback_account_id = ""
    reset_account_caches()
    cfg.token = ""
    save_accounts()
    refresh_status_badge()
    return ok_reply({
      cleared = true,
      configured = false,
      active_id = "",
      default_account_id = "",
      active_account_id = "",
      playback_id = "",
      accounts = arr({}),
    })
  elseif op == "account_check" then
    local target = trim(args.id) ~= "" and find_account_by_id(args.id) or default_account()
    if not target then error("Аккаунт не найден") end
    local info = account_status(target, true)
    local actual = info.account or target
    local who = (info.display_name ~= "" and info.display_name ~= info.login)
      and (info.display_name .. " (" .. info.login .. ")")
      or (info.login ~= "" and info.login or ("UID " .. tostring(info.uid)))
    local msg = info.has_plus
      and ("Яндекс Музыка подключена: " .. who .. ", подписка Плюс активна.")
      or ("Вход выполнен: " .. who .. ", но подписка Яндекс Плюс не найдена (полные треки могут быть недоступны).")
    return ok_reply({
      account = account_public(actual),
      message = msg,
      accounts = arr(accounts_public_list()),
    })
  elseif op == "account_wave" then
    local acc
    if trim(args.id) ~= "" then
      acc = find_account_by_id(args.id)
      if not acc then error("Аккаунт не найден") end
    else
      acc = resolve_playback_account(args, "", true)
    end
    activate_playback_account(acc)
    local tr = start_wave()
    local res = {
      ID = tr.ID,
      Title = tr.Title,
      Author = tr.Author,
      Album = tr.Album,
      Art = tr.Art,
      Url = tr.Url,
      Duration = tr.Duration,
      track = tr,
      wave = true,
      account = account_display_label(acc),
      account_name = account_display_label(acc),
      account_id = acc.id,
    }
    local artist = tr.Author ~= "" and (tr.Author .. " — ") or ""
    res.message = "Включил Мою волну (" .. account_display_label(acc) .. "): " .. artist .. tr.Title
    return ok_reply(res)
  elseif op == "play" then
    local raw = trim(args.query)
    local acc, q = resolve_playback_account(args, raw, is_wave_query(raw))
    activate_playback_account(acc)
    if is_wave_query(q) then
      local tr = start_wave()
      local res = {
        ID = tr.ID,
        Title = tr.Title,
        Author = tr.Author,
        Album = tr.Album,
        Art = tr.Art,
        Url = tr.Url,
        Duration = tr.Duration,
        track = tr,
        wave = true,
      }
      return ok_reply(attach_account_meta(res, acc))
    end
    if is_liked_query(q) then
      local shuffle = norm(q):find("перемеш", 1, true) ~= nil
      local res = play_liked(shuffle, false)
      return ok_reply(attach_account_meta(res, acc))
    end
    local album = album_query(q)
    if album then
      return ok_reply(attach_account_meta(play_album(album, false), acc))
    end
    if collection_query(q) then
      local shuffle = args.shuffle == true or norm(q):find("перемеш", 1, true) ~= nil
      local found = play_search_playlist(q, shuffle)
      if found then
        return ok_reply(attach_account_meta(found, acc))
      end
    end
    local tracks = api_search(q, 1)
    if #tracks == 0 then
      error("Ничего не нашёл в Яндекс Музыке по запросу «" .. q .. "»")
    end
    local tr = begin_batch(tracks, false, "", false)
    return ok_reply(attach_account_meta(tr, acc))
  elseif op == "propose" then
    error("Не поддерживается")
  elseif op == "enqueue" then
    local acc, q = resolve_playback_account(args, trim(args.query))
    activate_playback_account(acc)
    local id = trim(args.id)
    if id == "" and (q:match("^%d+$") or q:match("^%d+:%d+$")) then
      id = value_id_str(q)
    end
    local album = id == "" and album_query(q) or nil
    if album then
      return ok_reply(attach_account_meta(play_album(album, true), acc))
    end
    local tr = nil
    if id ~= "" then
      tr = api_track_by_id(id)
    else
      local tracks = api_search(q, 1, "track")
      if #tracks == 0 then
        error("Не нашёл «" .. q .. "» в Яндекс Музыке")
      end
      tr = tracks[1]
    end
    if is_active() then
      ynison.edited()
      state.queue[#state.queue + 1] = tr
    else
      start_track(tr, 0)
    end
    return ok_reply(attach_account_meta(tr, acc))
  elseif op == "play_id" then
    local acc = resolve_playback_account(args, "")
    activate_playback_account(acc)
    local id = trim(args.id)
    if id == "" then error("Не указан id трека") end
    local tr = api_track_by_id(id)
    state.wave_mode, state.playlist, state.repeat_all = false, false, false
    state.liked_follow = nil
    state.related, state.queue, state.played = {}, {}, {}
    state.wave_session, state.wave_batches = "", {}
    start_track(tr, 0)
    return ok_reply(attach_account_meta(tr, acc))
  elseif op == "play_liked" then
    local acc = resolve_playback_account(args, "")
    activate_playback_account(acc)
    return ok_reply(attach_account_meta(play_liked(args.shuffle == true, args.queue == true, args.index), acc))
  elseif op == "play_playlist" then
    local acc, q = resolve_playback_account(args, trim(args.query))
    activate_playback_account(acc)
    local shuffle = args.shuffle == true
    local queue_only = args.queue == true
    if trim(args.id) == "liked" then
      return ok_reply(attach_account_meta(play_liked(shuffle, queue_only, args.index), acc))
    end
    local function from_index(tracks)
      local idx = math.floor(tonumber(args.index) or 0)
      if idx <= 0 or idx >= #tracks then return tracks end
      local out = { prefix = {} }
      for k = 1, idx do out.prefix[k] = tracks[k] end
      for k = idx + 1, #tracks do out[#out + 1] = tracks[k] end
      return out
    end
    local cid = trim(args.id)
    if cid == "chart" or cid:match("^album:") or cid:match("^artist:") then
      local tracks, c_title = collection_tracks(cid)
      return ok_reply(attach_account_meta(play_track_batch(from_index(tracks), "playlist", c_title or "", "Здесь нет доступных треков", shuffle, queue_only), acc))
    end
    local owner_str = trim(args.owner)
    local kind_str = trim(args.kind)
    if (owner_str == "" or kind_str == "") and trim(args.id) ~= "" then
      local p_owner, p_kind = parse_playlist_id(args.id)
      if p_owner and p_kind then
        owner_str = tostring(p_owner)
        kind_str = tostring(p_kind)
      end
    end
    local uuid_str = trim(args.uuid)
    if owner_str ~= "" and kind_str ~= "" then
      local tracks, pl_title = api_playlist_tracks(owner_str, kind_str)
      return ok_reply(attach_account_meta(play_track_batch(from_index(tracks), "playlist", pl_title, "В плейлисте нет доступных треков", shuffle, queue_only), acc))
    elseif uuid_str ~= "" then
      local tracks, pl_title = api_playlist_tracks_by_uuid(uuid_str)
      return ok_reply(attach_account_meta(play_track_batch(from_index(tracks), "playlist", pl_title, "В плейлисте нет доступных треков", shuffle, queue_only), acc))
    end
    return ok_reply(attach_account_meta(play_playlist(q, shuffle, queue_only), acc))
  elseif op == "play_album" then
    local acc = resolve_playback_account(args, "")
    activate_playback_account(acc)
    local id = trim(args.id)
    if id == "" then error("Не указан id альбома") end
    local tracks, al_title = api_album_tracks(id)
    return ok_reply(attach_account_meta(play_track_batch(
      tracks,
      "album",
      al_title,
      "В альбоме #" .. tostring(id) .. " нет доступных треков",
      args.shuffle == true,
      args.queue == true
    ), acc))
  elseif op == "pause" then
    if state.phase == "playing" or state.phase == "buffering" then
      halt(true)
    end
    return ok_reply(remote_state())
  elseif op == "resume" then
    if state.phase == "paused" and state.track.ID ~= "" then
      local tr = start_track(state.track, state.pos or 0)
      return ok_reply(tr)
    end
    return ok_reply(remote_state())
  elseif op == "resume_saved" then
    local acc = resolve_playback_account(args, "")
    activate_playback_account(acc)
    if state.track.ID ~= "" then
      local tr = start_track(state.track, state.pos or 0)
      return ok_reply(attach_account_meta(tr, acc))
    end
    if #state.history > 0 then
      local tr = start_track(state.history[1], 0)
      return ok_reply(attach_account_meta(tr, acc))
    end
    local tr = start_wave()
    return ok_reply(attach_account_meta(tr, acc))
  elseif op == "stop" then
    halt(false)
    return ok_reply(remote_state())
  elseif op == "next" or op == "related" then
    local tr = advance_next(true)
    if tr then
      return ok_reply("Включил «" .. tr.Title .. "».")
    end
    return ok_reply("Остановлено.")
  elseif op == "prev" then
    local prev_tr = previous_track()
    if prev_tr then return ok_reply(prev_tr) end
    if is_active() and state.track.ID ~= "" then
      start_track(state.track, 0)
      return ok_reply(state.track)
    end
    error("Нет предыдущего трека")
  elseif op == "seek" then
    local delta = tonumber(args.delta) or 0
    local abs = args.abs == true
    if not is_active() or state.track.ID == "" then
      error("Сейчас ничего не играет")
    end
    local dur = state.dur > 0 and state.dur or (state.track.Duration or 0)
    local target = abs and delta or ((state.pos or 0) + delta)
    if target < 0 then target = 0 end
    if dur > 1 and target > dur - 1 then target = dur - 1 end
    if state.phase == "paused" then state.pos = target return ok_reply(state.track) end
    local tr = start_track(state.track, target)
    return ok_reply(tr)
  elseif op == "like" then
    local id = trim(args.id)
    if id == "" then id = state.track.ID end
    if id == "" then error("Нет активного трека") end
    local liked = args.liked
    if liked == nil then
      liked = not (state.liked_ids[id] == true)
    end
    api_like_track(id, liked == true)
    return ok_reply({ id = id, liked = liked == true })
  elseif op == "dislike" then
    local id = trim(args.id)
    if id == "" then id = state.track.ID end
    if id == "" then error("Нет активного трека") end
    local was_playing = is_playing()
    local is_current = (id == state.track.ID)
    local played_s = state.pos or 0
    api_dislike_track(id, played_s)
    local next_tr = nil
    if is_current and was_playing then
      local ok_next, tr = pcall(advance_next, false)
      if ok_next then next_tr = tr end
    end
    return ok_reply({ id = id, disliked = true, next = next_tr })
  elseif op == "dont_recommend" then
    check_recommendation_target(args)
    if trim(args.id) ~= "" and (not is_active() or trim(args.id) ~= state.track.ID) then
      error("Трек уже сменился")
    end
    local kind = args.kind
    local should_skip = args.skip ~= false
    local was_playing = is_playing()
    local played_s = state.pos or 0
    if kind == "track" then
      if #state.blocked.tracks >= 500 then error("Список исключённых треков заполнен") end
      local title = trim(args.name)
      local is_current = is_active() and state.track.ID ~= "" and (title == "" or norm(title) == norm(state.track.Title))
      local id, author = "", ""
      if is_current then
        id, title, author = state.track.ID, state.track.Title, state.track.Author
        if not id:match("^%d+$") then error("Неверный идентификатор трека") end
        api_dislike_track(id, played_s)
      elseif norm(title) == "" then
        error("Нет активного трека")
      end
      add_blocked_track(id, title, author)
      purge_blocked_from_related()
      local next_tr = nil
      if is_current and was_playing and should_skip then
        next_tr = skip_excluded()
      end
      return ok_reply({ kind = "track", id = id, title = title, author = author, next = next_tr })
    else
      local explicit_name = trim(args.name)
      local resolved = {}
      if explicit_name ~= "" then
        local found = api_search_artist(explicit_name)
        if not found then error("Нет однозначного совпадения. Уточните имя исполнителя.") end
        resolved[1] = found
      else
        if not is_active() then error("Нет активного трека") end
        local source_artists = state.track.Artists
        if type(source_artists) == "table" then
          for _, a in ipairs(source_artists) do
            if type(a) == "table" then
              local aid = value_id_str(a.ID or a.id)
              local aname = trim(a.Name or a.name)
              if aid ~= "" or aname ~= "" then
                resolved[#resolved + 1] = { ID = aid, Name = aname }
              end
            end
          end
        end
        local has_id = false
        for _, a in ipairs(resolved) do
          if a.ID ~= "" then has_id = true break end
        end
        local target_id = trim(args.id) ~= "" and trim(args.id) or state.track.ID
        if not has_id and target_id ~= "" then
          local ok_tr, fresh = pcall(api_track_by_id, target_id)
          if ok_tr and type(fresh) == "table" and type(fresh.Artists) == "table" and #fresh.Artists > 0 then
            resolved = fresh.Artists
          end
        end
        if #resolved == 0 then
          local author = state.track.Author
          if author ~= "" then
            resolved[#resolved + 1] = { ID = "", Name = author }
          end
        end
      end
      if #resolved == 0 then error("У трека нет исполнителя") end
      if #state.blocked.artists + #resolved > 300 then error("Список исключённых исполнителей заполнен") end
      local ids = {}
      local names = {}
      for _, a in ipairs(resolved) do
        if trim(a.ID) ~= "" and a.ID:match("^%d+$") then ids[#ids + 1] = a.ID end
        if trim(a.Name) ~= "" then names[#names + 1] = a.Name end
      end
      if #ids > 0 then
        api_dislike_artists(ids, false)
      end
      local matches_current = is_active() and state.track.ID ~= "" and (function()
        local cur_artists = type(state.track.Artists) == "table" and state.track.Artists or {}
        for _, a in ipairs(resolved) do
          local anorm = norm(a.Name)
          for _, ca in ipairs(cur_artists) do
            if (a.ID ~= "" and trim(ca.ID) == a.ID)
              or ((a.ID == "" or trim(ca.ID) == "") and anorm ~= "" and norm(ca.Name) == anorm) then
              return true
            end
          end
          if #cur_artists == 0 and anorm ~= "" and norm(state.track.Author) == anorm then
            return true
          end
        end
        return false
      end)()
      if matches_current and state.wave_mode then
        api_wave_feedback(state.wave_batch_id, "dislike", state.track.ID, math.floor(played_s))
      end
      add_blocked_artists(resolved)
      purge_blocked_from_related()
      local next_tr = nil
      if matches_current and was_playing and should_skip then
        next_tr = skip_excluded()
      end
      return ok_reply({
        kind = "artist",
        artists = arr(resolved),
        name = table.concat(names, ", "),
        next = next_tr,
      })
    end
  elseif op == "allow_recommend" then
    check_recommendation_target(args)
    local name = trim(args.name)
    if name == "" then name = trim(args.title) end
    local list, index = find_blocked_item(args.kind, trim(args.id), name)
    local id = trim(list[index].id)
    -- Сначала подтверждение сервиса. При ошибке кнопка «Вернуть» останется доступной.
    if id ~= "" then
      if not id:match("^%d+$") then error("Неверный идентификатор исключения") end
      if args.kind == "track" then api_dislike_track_remove(id)
      else api_dislike_artists({ id }, true) end
    end
    table.remove(list, index)
    save_blocked()
    return ok_reply({ ok = true })
  elseif op == "radio" then
    local on = args.on
    if on == nil then on = not state.radio end
    state.radio = (on == true)
    return ok_reply(state.radio)
  elseif op == "repeat" then
    local on = args.on
    if args.mode ~= nil then on = args.mode == "one"
    elseif on == nil then on = not state.is_repeat end
    state.repeat_all = args.mode == "all"
    state.is_repeat = on == true
    -- Смена режима не должна превращать рекомендации в конечный плейлист.
    if not state.playlist and not state.repeat_all then state.played = {} end
    return ok_reply(state.is_repeat)
  elseif op == "search" then
    local acc = resolve_playback_account(args, "")
    local prev = state.playback_account_id
    if prev ~= acc.id then cfg.token = acc.token end
    local ok_s, items = pcall(api_search, trim(args.query), 20, args.type)
    local cur = current_playback_account()
    cfg.token = cur and cur.token or ""
    if not ok_s then error(items) end
    return ok_reply({ items = arr(items) })
  elseif op == "library" then
    local acc = resolve_playback_account(args, "")
    activate_playback_account(acc)
    local pls = api_playlists()
    local ok_ids, ids = pcall(api_liked_ids)
    if ok_ids and #ids > 0 then
      table.insert(pls, 1, { ID = "liked", Title = "Мне нравится", Count = tostring(#ids), Liked = true, track_count = #ids })
    end
    local ok_al, albums = pcall(api_liked_albums)
    local ok_ar, artists = pcall(api_liked_artists)
    if not ok_al then jarvis.log("альбомы коллекции: " .. tostring(albums)); albums = {} end
    if not ok_ar then jarvis.log("исполнители коллекции: " .. tostring(artists)); artists = {} end
    pls[#pls + 1] = { ID = "chart", Title = "Чарт", Count = "100", Generated = true }
    return ok_reply({ playlists = arr(pls), items = arr(pls), albums = arr(albums), artists = arr(artists) })
  elseif op == "playlist_tracks" or op == "playlist_items" then
    local acc = resolve_playback_account(args, "")
    activate_playback_account(acc)
    if trim(args.id) == "liked" then
      local load = api_liked_tracks(args.refresh == true)
      return ok_reply({
        items = arr(load.tracks), tracks = arr(load.tracks), title = "Мне нравится",
        total = load.count, partial = load.ids and true or nil,
      })
    end
    local tracks, c_title = collection_tracks(args.id)
    if not tracks then error("Неверный id плейлиста") end
    return ok_reply({ items = arr(tracks), tracks = arr(tracks), title = c_title or "" })
  elseif op == "queue_move" or op == "queue_remove" or op == "unqueue" or op == "queue_play" then
    -- Индексы в панели общие для очереди и продолжения волны.
    local function locate(index, expected)
      local n = tonumber(index)
      if not n or n < 0 or n ~= math.floor(n) then error("Неверная позиция") end
      local list, pos = state.queue, n + 1
      if pos > #list and (state.radio or state.wave_mode) then
        list, pos = state.related, pos - #state.queue
      end
      local tr = list[pos]
      if not tr or (type(expected) == "string" and expected ~= tr.ID) then
        error("Очередь уже изменилась")
      end
      return list, pos, tr
    end
    local list, pos, tr = locate(args.index, args.expected)
    if op == "queue_move" then
      local dest, to = locate(args.to, args.target)
      ynison.edited()
      table.remove(list, pos)
      if list == dest then
        table.insert(list, to, tr)
      else
        while #state.queue < args.to do
          table.insert(state.queue, table.remove(state.related, 1))
        end
        table.insert(state.queue, args.to + 1, tr)
      end
    else
      if op == "queue_play" then
        local previous = state.track
        tr = start_track(tr, 0)
        if (state.playlist or state.repeat_all) and previous.ID ~= "" then state.played[#state.played + 1] = previous end
      end
      ynison.edited()
      table.remove(list, pos)
      if op == "queue_play" then return ok_reply(tr) end
    end
    return ok_reply(build_snapshot())
  elseif op == "queue_clear" then
    ynison.edited()
    state.liked_follow = nil
    state.queue = {}
    state.related = {}
    return ok_reply(build_snapshot())
  elseif op == "account" then
    local acc = default_account()
    if not acc then
      return ok_reply({ signed_in = false, accounts = arr({}), active_id = "" })
    end
    local info = account_status(acc, false)
    return ok_reply({
      signed_in = true,
      id = (info.account and info.account.id) or acc.id,
      login = info.login,
      display_name = info.display_name,
      has_plus = info.has_plus,
      active_id = state.default_account_id,
      accounts = arr(accounts_public_list()),
    })
  elseif op == "status" then
    return ok_reply(remote_state())
  else
    error("Операция не поддерживается: " .. op)
  end
end

function command(text, ctx)
  local phrase = norm(text):gsub("^джарвис ", ""):gsub("^алиса ", "")
  if phrase == "включи синхронизацию яндекс музыки" then return ynison.request(true) end
  if phrase == "выключи синхронизацию яндекс музыки" then return ynison.request(false) end
  if ynison.enabled() then
    if phrase == "список плееров" then return ynison.transfer("", false) end
    local target = phrase:match("^перенеси музыку на (.+)$")
    if target then return ynison.transfer(target, false) end
    local source = phrase:match("^перенеси музыку с (.+)$") or phrase:match("^продолжи музыку с (.+)$")
    if source then return ynison.transfer(source, true) end
  end
  local act = parse_fast_command(text)
  if not act then return nil end
  if #state.accounts == 0 then
    return "Укажите OAuth-токен Яндекс Музыки в разделе «Подключения»."
  end
  if act.kind == "switch_account" then
    local acc, err = find_account_by_query(act.account)
    if not acc then return err end
    state.default_account_id = acc.id
    activate_playback_account(acc)
    save_accounts()
    refresh_status_badge()
    return "Переключил Яндекс Музыку на аккаунт " .. account_display_label(acc) .. "."
  end

  local target_acc = act.matched_acc
  if not target_acc and trim(act.account) ~= "" then
    local found, err = find_account_by_query(act.account)
    if not found then return err end
    target_acc = found
  end
  if not target_acc and type(ctx) == "table" and type(ctx.speaker) == "table" then
    target_acc = find_account_by_speaker(ctx.speaker)
  end
  if not target_acc and act.kind == "wave" and ask_before_wave() then
    return family_question
  end
  if not target_acc then
    target_acc = default_account()
  end
  if not target_acc then
    return "Укажите OAuth-токен Яндекс Музыки в разделе «Подключения»."
  end

  local target_id = target_acc.id
  local suf = account_suffix(target_acc)
  local function switch_for_command()
    local acc = find_account_by_id(target_id)
    if not acc then error("Аккаунт Яндекс Музыки удалён") end
    activate_playback_account(acc)
  end

  if act.kind == "wave" then
    state.phase = "buffering"
    state.error = ""
    jarvis.timers.after(10, function()
      local ok, err = pcall(function()
        switch_for_command()
        start_wave()
      end)
      if not ok then
        jarvis.log("Яндекс Музыка (быстрая команда): " .. tostring(err))
        halt(false)
        state.error = tostring(err)
      end
    end)
    return "Включаю Мою волну" .. suf .. "."
  elseif act.kind == "liked" then
    state.phase = "buffering"
    state.error = ""
    jarvis.timers.after(10, function()
      local ok, err = pcall(function()
        switch_for_command()
        play_liked(act.shuffle, false)
      end)
      if not ok then
        jarvis.log("Яндекс Музыка (быстрая команда): " .. tostring(err))
        halt(false)
        state.error = tostring(err)
      end
    end)
    return "Включаю любимые треки" .. suf .. "."
  elseif act.kind == "playlist" then
    state.phase = "buffering"
    state.error = ""
    local q = act.query
    jarvis.timers.after(10, function()
      local ok, err = pcall(function()
        switch_for_command()
        play_playlist(q, act.shuffle, false)
      end)
      if not ok then
        jarvis.log("Яндекс Музыка (быстрая команда): " .. tostring(err))
        halt(false)
        state.error = tostring(err)
      end
    end)
    return "Включаю плейлист «" .. q .. "»" .. suf .. "."
  end
  return nil
end

function panel_action(req)
  req = type(req) == "table" and req or {}
  local action = trim(req.action)
  if action == "token-help" then
    return {
      message = "Откройте в браузере " .. AUTH_URL .. " , войдите в Яндекс и вставьте токен y0_... или всю итоговую ссылку в поле «OAuth-токен Яндекс Музыки».",
    }
  elseif action == "check" then
    local target = default_account()
    local info = account_status(target, true)
    local who = (info.display_name ~= "" and info.display_name ~= info.login)
      and (info.display_name .. " (" .. info.login .. ")")
      or (info.login ~= "" and info.login or ("UID " .. tostring(info.uid)))
    if info.has_plus then
      return { message = "Яндекс Музыка подключена: " .. who .. ", подписка Плюс активна." }
    else
      return { message = "Вход выполнен: " .. who .. ", но подписка Яндекс Плюс не найдена (полные треки могут быть недоступны)." }
    end
  elseif action == "wave" then
    local acc = default_account()
    if acc then activate_playback_account(acc) end
    local tr = start_wave()
    local artist = tr.Author ~= "" and (tr.Author .. " — ") or ""
    return { message = "Включил Мою волну" .. account_suffix(acc) .. ": " .. artist .. tr.Title }
  end
  error("Неизвестное действие карточки: " .. action)
end

return {
  init = init,
  configure = configure,
  stop = stop,
  music = music,
  volume = volume,
  command = command,
  panel_action = panel_action,
  page_render = page_render,
}
