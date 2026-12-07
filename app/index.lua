-- Shelfmark pour Xteink X4 Pro (InkApp, firmware d'origine XTOS Licorice, API 2.x).
--
-- Parle directement au serveur Shelfmark :
--   POST /api/auth/login            connexion (cookie de session)
--   GET  /api/metadata/search       recherche de livres
--   GET  /api/releases              sources téléchargeables d'un livre
--   POST /api/releases/download     mise en file
--   GET  /api/activity/snapshot     file de téléchargement et livres terminés
--   GET  /api/localdownload         récupération d'un livre, écrit directement sur la carte
--
-- Rappels sur l'hôte Lua : toutes les fonctions de ctx.* s'appellent avec « : »,
-- pas de print/io/os, variables de boucle constantes (Lua 5.5), 1 Mo de mémoire.

local VERSION = '0.3.0'
local W, H = 480, 800
local g                                   -- le canevas, reçu par on_draw

local cfg = { url = '', user = '', pass = '', lang = '' }   -- lang : '' (réglage du serveur), 'fr' ou 'en'
local jar = {}                            -- cookies : nom -> valeur
local seen_headers = ''                   -- noms des en-têtes de la dernière réponse (diagnostic)

local screen = 'home'                     -- home | books | releases | queue | settings
local status                              -- message affiché en bas
local busy, busy_since, busy_timeout      -- requête en cours
local query = ''
local books, book_page = {}, 1
local cur_book
local releases, rel_page = {}, 1
local sources, source_idx                 -- sources de téléchargement du serveur
local tasks, task_page = {}, 1
local library, lib_page = {}, 1            -- livres téléchargés récupérables
local hits = {}                           -- zones tactiles, reconstruites à chaque dessin
local last_key, last_key_ms

------------------------------------------------------------------ petits outils

local function refresh() pcall(function() ctx:invalidate() end) end

local function now_ms()
  local ok, t = pcall(function() return ctx.clock:millis() end)
  return ok and tonumber(t) or nil
end

local function sync_screen()
  local okw, w = pcall(function() return tonumber(ctx.screen.width) end)
  local okh, h = pcall(function() return tonumber(ctx.screen.height) end)
  if okw and w and w > 0 then W = w end
  if okh and h and h > 0 then H = h end
end

local function font(name)
  local ok, f = pcall(function() return ctx.fonts[name] end)
  return ok and f or nil
end

local LINE_H = { small = 20, medium = 24, large = 30 }
local CHAR_W = { small = 11, medium = 13, large = 16 }

local function width(name, s)
  local f = font(name)
  local ok, w = pcall(function() return f:measure(s) end)
  if ok and type(w) == 'number' and w >= 0 then return w end
  local okn, n = pcall(utf8.len, s)
  return (okn and n or #s) * CHAR_W[name]
end

-- une valeur JSON utilisable : nil pour null (sentinelle de l'hôte) et les types inattendus
local function val(v)
  local t = type(v)
  if t == 'string' or t == 'number' or t == 'boolean' or t == 'table' then return v end
  return nil
end

local function str(v)
  v = val(v)
  if v == nil or type(v) == 'table' then return nil end
  local s = tostring(v)
  if s == '' then return nil end
  return s
end

local function trim(s) return (tostring(s or ''):gsub('^%s+', ''):gsub('%s+$', '')) end

-- retire le dernier caractère UTF-8
local function drop_last(s)
  local i = #s
  while i > 1 do
    local b = s:byte(i)
    if b < 0x80 or b >= 0xC0 then break end
    i = i - 1
  end
  return s:sub(1, i - 1)
end

-- s raccourci avec « … » pour tenir dans maxw
local function fit(s, name, maxw)
  s = tostring(s or '')
  if width(name, s) <= maxw then return s end
  while #s > 1 and width(name, s .. '…') > maxw do s = drop_last(s) end
  return s .. '…'
end

-- s découpé en lignes de largeur maxw, au plus max_lines
local function wrap(s, name, maxw, max_lines)
  local lines, cur = {}, ''
  for word in tostring(s or ''):gmatch('%S+') do
    local try = cur == '' and word or (cur .. ' ' .. word)
    if width(name, try) <= maxw then
      cur = try
    else
      if cur ~= '' then lines[#lines + 1] = cur end
      cur = word
    end
  end
  if cur ~= '' then lines[#lines + 1] = cur end
  if #lines > max_lines then
    local kept = {}
    for i = 1, max_lines do kept[i] = lines[i] end
    kept[max_lines] = fit(kept[max_lines] .. ' …', name, maxw)
    lines = kept
  end
  for i = 1, #lines do lines[i] = fit(lines[i], name, maxw) end
  return lines
end

local function urlencode(s)
  return (tostring(s):gsub('[^%w%-_%.~]', function(c) return string.format('%%%02X', c:byte()) end))
end

local function is_empty(t)
  return type(t) ~= 'table' or next(t) == nil
end

------------------------------------------------------------------ stockage

local function read_file(name)
  local ok, s = pcall(function() return ctx.storage:read(name) end)
  if ok and type(s) == 'string' then return s end
  return nil
end

local function write_file(name, s) pcall(function() ctx.storage:write(name, s) end) end

local function normalize_url(u)
  u = trim(u):gsub('/+$', '')
  if u ~= '' and not u:match('^https?://') then u = 'https://' .. u end
  return u
end

-- config.txt : lignes « clé=valeur » (url, user, pass). On peut aussi le déposer par USB
-- dans XTApps/shelfmark/files/config.txt sur la carte SD.
local function load_cfg()
  local s = read_file('config.txt')
  if s then
    for line in s:gmatch('[^\r\n]+') do
      local k, v = line:match('^%s*(%a+)%s*=%s*(.-)%s*$')
      if k and cfg[k] ~= nil then cfg[k] = v end
    end
  end
  cfg.url = normalize_url(cfg.url)
  if cfg.lang ~= 'fr' and cfg.lang ~= 'en' then cfg.lang = '' end
  local c = read_file('session.txt')
  if c then
    for line in c:gmatch('[^\r\n]+') do
      local k, v = line:match('^([^=]+)=(.*)$')
      if k then jar[k] = v end
    end
  end
end

local function save_cfg()
  write_file('config.txt', 'url=' .. cfg.url .. '\nuser=' .. cfg.user .. '\npass=' .. cfg.pass .. '\nlang=' .. cfg.lang .. '\n')
end

local function save_jar()
  local t = {}
  for k, v in pairs(jar) do t[#t + 1] = k .. '=' .. v end
  write_file('session.txt', table.concat(t, '\n') .. '\n')
end

------------------------------------------------------------------ réseau

local function cookie_header()
  local t = {}
  for k, v in pairs(jar) do t[#t + 1] = k .. '=' .. v end
  if #t == 0 then return nil end
  return table.concat(t, '; ')
end

local function take_cookie(line)
  local k, v = tostring(line):match('^%s*([^=;%s]+)=([^;]*)')
  if not k then return false end
  if v == '' then jar[k] = nil else jar[k] = v end
  return true
end

-- relève les cookies et les noms d'en-têtes de la réponse
local function read_headers(resp)
  local names, changed = {}, false
  pcall(function()
    if type(resp.headers) ~= 'table' then return end
    for k, v in pairs(resp.headers) do
      names[#names + 1] = tostring(k)
      if tostring(k):lower() == 'set-cookie' then
        if type(v) == 'table' then
          for _, line in pairs(v) do if take_cookie(line) then changed = true end end
        elseif take_cookie(v) then
          changed = true
        end
      end
    end
  end)
  seen_headers = table.concat(names, ', ')
  if changed then save_jar() end
end

-- une requête à la fois ; cb(data, err, code)
-- save : nom d'un fichier de ctx.files où la liseuse écrit elle-même la réponse (jusqu'à 8 Mo,
-- API 2.18) ; la réponse ne passe alors pas par la mémoire de l'app et data vaut { saved = true }.
local function request(method, path, body, label, timeout, cb, save)
  if busy then return end
  if cfg.url == '' then cb(nil, "Aucune adresse de serveur : ouvre Réglages."); return end
  local headers = { ['Accept'] = 'application/json', ['User-Agent'] = 'ShelfmarkInk/' .. VERSION }
  local payload
  if body then
    local okb, s = pcall(function() return ctx.json:encode(body) end)
    if not okb or type(s) ~= 'string' then cb(nil, 'Impossible de préparer la requête.'); return end
    payload = s
    headers['Content-Type'] = 'application/json'
  end
  local ck = cookie_header()
  if ck then headers['Cookie'] = ck end

  busy, busy_since, busy_timeout = label, now_ms(), timeout
  pcall(function() ctx.net:keep_wifi(5 * 60 * 1000) end)
  local mine = busy_since
  local ok, job, why = pcall(function()
    return ctx.net:request({ url = cfg.url .. path, method = method, body = payload, headers = headers, timeout_ms = timeout,
                             save = save and { to = 'files', name = save } or nil },
      function(_, resp)
        if busy_since ~= mine then return end           -- abandonnée entre-temps
        busy = nil
        local okh, e = pcall(function()
          if type(resp) ~= 'table' then cb(nil, 'Pas de réponse du serveur.'); return end
          read_headers(resp)
          local code = tonumber(resp.status) or tonumber(resp.code)
          local data
          if save and code and code < 400 then
            if resp.saved == true then
              cb({ saved = true }, nil, code)
            else
              local why = tostring(resp.err or resp.error or 'non enregistré')
              if why == 'limit_exceeded' then why = 'fichier trop gros pour la liseuse (plus de 8 Mo)' end
              cb(nil, 'Enregistrement impossible : ' .. why, code)
            end
            return
          end
          if type(resp.body) == 'string' and resp.body ~= '' then
            local okj, d = pcall(function() return ctx.json:decode(resp.body) end)
            if okj and type(d) == 'table' then data = d end
          end
          if not code then
            cb(nil, 'Pas de réponse : ' .. tostring(resp.err or resp.error or 'réseau indisponible'))
          elseif code >= 400 then
            local msg = data and (str(data.error) or str(data.message)) or nil
            cb(nil, msg or ('Erreur HTTP ' .. code), code)
          else
            cb(data or {}, nil, code)
          end
        end)
        if not okh then status = 'Erreur : ' .. tostring(e) end
        refresh()
      end)
  end)
  if not ok or not job then
    busy = nil
    -- diagnostic : la liseuse a refusé la requête avant de l'envoyer. On réessaie sans
    -- cookie (la réponse est ignorée) pour savoir si c'est l'en-tête Cookie ou l'adresse.
    local diag = 'Refus ' .. tostring((not ok and job) or why or 'inconnu') ..
      ' · ' .. method .. ' ' .. #(cfg.url .. path) .. ' o · délai ' .. tostring(timeout)
    if ck then
      headers['Cookie'] = nil
      local ok2, job2 = pcall(function()
        return ctx.net:request({ url = cfg.url .. path, method = method, body = payload, headers = headers, timeout_ms = timeout },
          function() end)
      end)
      diag = diag .. ' · cookie ' .. #ck .. ' o · sans cookie : ' .. ((ok2 and job2) and 'accepté' or 'refusé')
    end
    cb(nil, diag .. ' · ' .. path)
  end
  refresh()
end

local function login(cb)
  if cfg.user == '' or cfg.pass == '' then
    cb(false, 'Identifiant ou mot de passe manquant : ouvre Réglages.'); return
  end
  jar = {}
  request('POST', '/api/auth/login', { username = cfg.user, password = cfg.pass, remember_me = true },
    'Connexion…', 30000, function(data, err)
      if not data then cb(false, 'Connexion refusée : ' .. tostring(err)); return end
      if not cookie_header() then
        cb(false, "Connecté, mais aucun cookie de session reçu (en-têtes : " ..
          (seen_headers ~= '' and seen_headers or 'aucun') .. ').')
        return
      end
      cb(true)
    end)
end

-- requête authentifiée : se connecte une fois si le serveur répond 401
local function api(method, path, body, label, timeout, cb, save)
  request(method, path, body, label, timeout, function(data, err, code)
    if code ~= 401 then cb(data, err, code); return end
    login(function(ok, why)
      if not ok then cb(nil, why, 401); return end
      request(method, path, body, label, timeout, function(d2, e2, c2)
        if c2 == 401 then
          cb(nil, "Session refusée après connexion : le cookie n'est pas renvoyé par la liseuse.", 401)
        else
          cb(d2, e2, c2)
        end
      end, save)
    end)
  end, save)
end

------------------------------------------------------------------ actions

local STATUS_FR = { queued = 'en attente', resolving = 'préparation', locating = 'recherche du fichier',
                    downloading = 'téléchargement', complete = 'terminé', error = 'échec', cancelled = 'annulé' }
local STATUS_ORDER = { downloading = 1, resolving = 2, locating = 3, queued = 4, error = 5, complete = 6, cancelled = 7 }

local function authors_of(b)
  local a = val(b.authors)
  if type(a) == 'table' then
    local t = {}
    for i = 1, #a do if str(a[i]) then t[#t + 1] = str(a[i]) end end
    if #t > 0 then return table.concat(t, ', '), t[1] end
  end
  return nil, nil
end

-- le titre d'un livre dans la langue choisie dans Réglages, s'il existe dans cette langue
local function book_title(b)
  if cfg.lang == 'fr' and b.title_fr then return b.title_fr end
  if cfg.lang == 'en' and b.title_en then return b.title_en end
  return b.title
end

local function do_search(q)
  q = trim(q)
  if q == '' then return end
  query, status = q, nil
  api('GET', '/api/metadata/search?content_type=ebook&limit=20&query=' .. urlencode(q), nil,
    'Recherche…', 45000, function(data, err)
      if not data then status = err; return end
      books = {}
      local list = val(data.books)
      if type(list) == 'table' then
        for i = 1, #list do
          local b = list[i]
          if type(b) == 'table' and str(b.title) and str(b.provider) and str(b.provider_id) then
            local all, first = authors_of(b)
            books[#books + 1] = {
              provider = str(b.provider), id = str(b.provider_id), title = str(b.title),
              authors = all, author = str(b.search_author) or first,
              search_title = str(b.search_title), year = val(b.publish_year),
              subtitle = str(b.subtitle), series_name = str(b.series_name),
              series_position = val(b.series_position), source_url = str(b.source_url),
              language = str(b.language),
            }
            local loc = val(b.titles_by_language)
            if type(loc) == 'table' then
              books[#books].title_fr = str(loc.fr) or str(loc.fra) or str(loc.French)
              books[#books].title_en = str(loc.en) or str(loc.eng) or str(loc.English)
            end
          end
        end
      end
      pcall(function() ctx:gc() end)
      book_page, screen = 1, 'books'
      status = #books == 0 and 'Aucun livre trouvé.' or nil
    end)
end

local function ask_search()
  pcall(function()
    ctx.input:text({ title = 'Titre, auteur…', text = query, max_bytes = 200 }, function(_, v)
      do_search(v or '')
      refresh()
    end)
  end)
end

-- Les sources de téléchargement du serveur (Prowlarr, Anna's Archive…), celle par défaut
-- en tête de sélection. Sans source précise, Shelfmark les interroge toutes et la plus
-- lente fait dépasser le délai : on en interroge donc une seule à la fois.
local function load_sources(cb)
  if sources then cb(); return end
  api('GET', '/api/config', nil, 'Lecture de la configuration…', 30000, function(conf, err)
    if not conf then status = err; return end
    local default = str(conf.default_release_source)
    api('GET', '/api/release-sources', nil, 'Lecture des sources…', 30000, function(list, err2)
      if not list then status = err2; return end
      local out = {}
      for i = 1, #list do
        local s = list[i]
        if type(s) == 'table' and str(s.name) and val(s.enabled) == true then
          local kinds, ebook = val(s.supported_content_types), true
          if type(kinds) == 'table' then
            ebook = false
            for j = 1, #kinds do if kinds[j] == 'ebook' then ebook = true end end
          end
          if ebook then out[#out + 1] = { name = str(s.name), label = str(s.display_name) or str(s.name) } end
        end
      end
      if #out == 0 and default then out[1] = { name = default, label = default } end
      source_idx = 1
      for i = 1, #out do if out[i].name == default then source_idx = i end end
      sources = out
      cb()
    end)
  end)
end

local function fetch_releases(b)
  local src = sources and sources[source_idx]
  -- langue choisie dans Réglages : on filtre les sources et on cherche avec le titre traduit
  local title = book_title(b)
  if title == b.title then title = b.search_title or b.title end
  local path = '/api/releases?content_type=ebook&provider=' .. urlencode(b.provider) .. '&book_id=' .. urlencode(b.id) ..
    '&title=' .. urlencode(title)
  if b.author then path = path .. '&author=' .. urlencode(b.author) end
  if cfg.lang ~= '' then path = path .. '&languages=' .. cfg.lang end
  if src then path = path .. '&source=' .. urlencode(src.name) end
  api('GET', path, nil, 'Recherche sur ' .. (src and src.label or 'les sources') .. '…', 60000, function(data, err)
    if not data then
      releases, rel_page, screen = {}, 1, 'releases'    -- on reste sur l'écran pour changer de source
      status = err
      return
    end
    local epub, other = {}, {}
    local list = val(data.releases)
    if type(list) == 'table' then
      for i = 1, #list do
        local r = list[i]
        if type(r) == 'table' and str(r.source) and str(r.source_id) then
          local fmt = str(r.format)
          local dest = (fmt and fmt:lower() == 'epub') and epub or other
          dest[#dest + 1] = r
        end
      end
    end
    releases = epub                                       -- les EPUB d'abord
    for i = 1, #other do releases[#releases + 1] = other[i] end
    pcall(function() ctx:gc() end)
    rel_page, screen = 1, 'releases'
    if #releases == 0 then
      local errs = val(data.errors)
      status = (type(errs) == 'table' and str(errs[1])) or 'Rien trouvé pour ce livre sur cette source.'
    end
  end)
end

local function open_book(b)
  cur_book, status = b, nil
  load_sources(function() fetch_releases(b) end)
end

local function next_source()
  if not sources or #sources < 2 or not cur_book then return end
  source_idx = source_idx % #sources + 1
  status = nil
  fetch_releases(cur_book)
end

local load_queue

local function queue_release(r)
  local b = cur_book or {}
  local body = {
    source = r.source, source_id = r.source_id,
    title = (b.title and book_title(b)) or str(r.title), author = b.author, year = b.year,
    subtitle = b.subtitle, series_name = b.series_name, series_position = b.series_position,
    source_url = b.source_url,
    format = str(r.format), size = str(r.size), language = str(r.language),
    download_url = str(r.download_url), info_url = str(r.info_url),
    content_type = str(r.content_type) or 'ebook', search_mode = 'universal',
  }
  if not is_empty(val(r.extra)) then body.extra = r.extra end
  api('POST', '/api/releases/download', body, 'Mise en file…', 45000, function(data, err)
    if not data then status = err; return end
    pcall(function() ctx.dialog:toast('Ajouté à la file') end)
    load_queue()
  end)
end

local function confirm_release(r)
  local line = (str(r.format) or '?'):upper() .. (str(r.size) and (' · ' .. str(r.size)) or '')
  local ok = pcall(function()
    ctx.dialog:confirm({ title = 'Télécharger ?', text = (cur_book and book_title(cur_book) or str(r.title) or '') .. '\n' .. line },
      function(_, yes)
        if yes then queue_release(r) end
        refresh()
      end)
  end)
  if not ok then queue_release(r) end                    -- pas de boîte de dialogue : on y va
end

-- les tâches d'une réponse { état = { id = tâche } } ajoutées à out (sans doublon)
local function collect_tasks(buckets, out, seen)
  if type(buckets) ~= 'table' then return end
  for st, group in pairs(buckets) do
    if type(group) == 'table' then
      for tid, t in pairs(group) do
        if type(t) == 'table' and not seen[tostring(tid)] then
          seen[tostring(tid)] = true
          out[#out + 1] = {
            id = tostring(tid), status = str(t.status) or tostring(st),
            title = str(t.title) or '(sans titre)', author = str(t.author),
            format = str(t.format), size = str(t.size),
            progress = tonumber(val(t.progress)), message = str(t.status_message),
            added = tonumber(val(t.added_time)) or 0,
            has_file = str(t.download_path) ~= nil,
            source = str(t.source_display_name),
          }
        end
      end
    end
  end
end

load_queue = function()
  status = nil
  api('GET', '/api/activity/snapshot', nil, 'Lecture de la file…', 30000, function(data, err)
    if not data then status = err; screen = 'queue'; return end
    tasks = {}
    collect_tasks(val(data.status) or data, tasks, {})
    table.sort(tasks, function(a, b)
      local oa, ob = STATUS_ORDER[a.status] or 9, STATUS_ORDER[b.status] or 9
      if oa ~= ob then return oa < ob end
      if a.added ~= b.added then return a.added > b.added end
      return a.id < b.id
    end)
    pcall(function() ctx:gc() end)
    task_page, screen = 1, 'queue'
    if #tasks == 0 then status = 'La file est vide.' end
  end)
end

------------------------------------------------------------------ livres téléchargés

local ACCENTS = { ['à'] = 'a', ['â'] = 'a', ['ä'] = 'a', ['á'] = 'a', ['ç'] = 'c', ['é'] = 'e', ['è'] = 'e', ['ê'] = 'e',
                  ['ë'] = 'e', ['î'] = 'i', ['ï'] = 'i', ['í'] = 'i', ['ô'] = 'o', ['ö'] = 'o', ['ó'] = 'o', ['ù'] = 'u',
                  ['û'] = 'u', ['ü'] = 'u', ['ú'] = 'u', ['ñ'] = 'n', ['œ'] = 'oe', ['æ'] = 'ae',
                  ['À'] = 'A', ['Â'] = 'A', ['Ç'] = 'C', ['É'] = 'E', ['È'] = 'E', ['Ê'] = 'E', ['Î'] = 'I', ['Ô'] = 'O',
                  ['Ù'] = 'U', ['Û'] = 'U', ['Œ'] = 'OE' }

-- un nom de fichier sans espace ni caractère spécial (les fichiers d'app n'en acceptent pas)
local function file_name(t)
  local base = t.title
  if t.author then base = t.author .. ' - ' .. base end
  base = base:gsub('[\xC3\xC5][\x80-\xBF]', function(c) return ACCENTS[c] or '' end)
  base = base:gsub('[\x80-\xFF]', ''):gsub('[^%w%-]+', '_'):gsub('^_+', ''):gsub('_+$', '')
  if #base > 60 then base = base:sub(1, 60):gsub('_+$', '') end
  if base == '' then base = 'livre' end
  local ext = (t.format or 'epub'):lower():gsub('[^%w]', '')
  if ext == '' then ext = 'epub' end
  return base .. '.' .. ext
end

local function on_reader(name)
  local ok, r = pcall(function() return ctx.files:exists(name) end)
  return ok and r == true
end

local function files_folder()
  local ok, p = pcall(function() return ctx.files.path end)
  if ok and type(p) == 'string' and p ~= '' then return (p:gsub('^/', '')) end
  return 'AppFiles/shelfmark'
end

-- fetched.txt : les identifiants des livres déjà récupérés, un par ligne
local fetched

local function load_fetched()
  if fetched then return end
  fetched = {}
  for line in (read_file('fetched.txt') or ''):gmatch('[^\r\n]+') do fetched[line] = true end
end

local function remember_fetched(id)
  load_fetched()
  if fetched[id] then return end
  fetched[id] = true
  local t = {}
  for k in pairs(fetched) do t[#t + 1] = k end
  write_file('fetched.txt', table.concat(t, '\n') .. '\n')
end

local function mark_library()
  load_fetched()
  for i = 1, #library do library[i].here = fetched[library[i].id] or on_reader(library[i].file) end
end

-- Les dossiers de la carte où ranger le livre, par ordre de préférence. Une app ne voit que son
-- propre dossier (AppFiles/<app>) et ceux que ctx.files:folder veut bien lui ouvrir (permission
-- « folders ») : seul « Public » est documenté, « Pushed Books » est tenté au cas où.
local DEST_FOLDERS = { 'Pushed Books', 'Public' }

local function dest_folder()
  for i = 1, #DEST_FOLDERS do
    local name = DEST_FOLDERS[i]
    local ok, f = pcall(function() return ctx.files:folder(name) end)
    if ok and f then return f, name end
  end
  return nil
end

-- Déplace le livre du dossier de l'app vers un dossier de la carte, par morceaux de 64 Ko
-- (une app ne peut pas lire plus par appel, ni tenir le livre entier en mémoire).
-- done(chemin) si c'est fait, done(nil, raison) si le livre reste dans le dossier de l'app.
local function move_to_folder(t, done)
  local dest, dname = dest_folder()
  if not dest then done(nil, 'aucun dossier de la carte accessible'); return end
  local oks, total = pcall(function() return ctx.files:size(t.file) end)
  total = oks and tonumber(total) or nil
  if not total or total <= 0 then done(nil, 'taille du fichier inconnue'); return end
  local name = t.file:gsub('_', ' ')
  local pos = 0
  local function stop(where, why)
    busy = nil
    done(where, why)
    refresh()
  end
  local step
  step = function()
    pcall(function() ctx.budget:extend() end)
    local okr, chunk = pcall(function() return ctx.files:read(t.file, pos, 65536) end)
    if not okr or type(chunk) ~= 'string' or #chunk == 0 then stop(nil, 'lecture impossible'); return end
    local okw, r, e = pcall(function()
      if pos == 0 then return dest:write(name, chunk) end
      return dest:append(name, chunk)
    end)
    if not okw or not r then
      stop(nil, 'écriture refusée dans ' .. dname .. ' (' .. tostring((not okw and r) or e or '?') .. ')')
      return
    end
    pos = pos + #chunk
    if pos >= total then
      local okz, size = pcall(function() return dest:size(name) end)
      if okz and tonumber(size) == total then
        pcall(function() ctx.files:remove(t.file) end)
        stop(dname .. '/' .. name)
      else
        stop(nil, 'copie incomplète dans ' .. dname)
      end
      return
    end
    busy, busy_since = 'Copie vers ' .. dname .. '… ' .. (pos * 100 // total) .. ' %', now_ms()
    refresh()
    local oka, h = pcall(function() return ctx:after(30, step) end)
    if not (oka and h) then step() end
  end
  busy, busy_since, busy_timeout = 'Copie vers ' .. dname .. '…', now_ms(), 120000
  step()
end

local function load_library()
  status = nil
  api('GET', '/api/activity/snapshot', nil, 'Lecture des livres…', 30000, function(data, err)
    if not data then status = err; screen = 'library'; return end
    local all, seen = {}, {}
    collect_tasks(val(data.status) or data, all, seen)
    -- l'historique : les téléchargements retirés de la liste d'activité
    api('GET', '/api/activity/history?limit=50', nil, "Lecture de l'historique…", 30000, function(rows)
      if type(rows) == 'table' then
        for i = 1, #rows do
          local row = rows[i]
          local snap = type(row) == 'table' and val(row.snapshot)
          local d = type(snap) == 'table' and val(snap.download)
          if type(d) == 'table' and str(d.id) and str(row.final_status) == 'complete' then
            collect_tasks({ complete = { [str(d.id)] = d } }, all, seen)
          end
        end
      end
      library = {}
      for i = 1, #all do
        local t = all[i]
        if t.status == 'complete' and t.has_file then
          t.file = file_name(t)
          library[#library + 1] = t
        end
      end
      table.sort(library, function(a, b)
        if a.added ~= b.added then return a.added > b.added end
        return a.id < b.id
      end)
      mark_library()
      pcall(function() ctx:gc() end)
      lib_page, screen = 1, 'library'
      status = #library == 0 and 'Aucun livre téléchargé disponible sur le serveur.' or nil
    end)
  end)
end

-- taille « 6.0 MB » en Mo, ou nil
local function size_mb(s)
  local n, unit = tostring(s or ''):match('([%d%.]+)%s*(%a+)')
  n = tonumber(n)
  if not n or not unit then return nil end
  unit = unit:upper()
  if unit:sub(1, 1) == 'G' then return n * 1024 end
  if unit:sub(1, 1) == 'M' then return n end
  if unit:sub(1, 1) == 'K' then return n / 1024 end
  return nil
end

local function fetch_book(t)
  status = nil
  api('GET', '/api/localdownload?id=' .. urlencode(t.id), nil, 'Téléchargement sur la liseuse…', 60000, function(data, err)
    if not data then
      pcall(function() ctx.files:remove(t.file) end)     -- pas de fichier à moitié écrit
      status = err
      mark_library()
      return
    end
    remember_fetched(t.id)
    mark_library()
    move_to_folder(t, function(where, why)
      pcall(function() ctx.dialog:toast('Livre enregistré') end)
      if where then
        status = 'Enregistré : ' .. where
      else
        status = 'Enregistré : ' .. files_folder() .. '/' .. t.file .. ' — pas déplacé : ' .. tostring(why) .. '.'
      end
    end)
  end, t.file)
end

local function confirm_fetch(t)
  local mb = size_mb(t.size)
  if mb and mb > 8 then
    status = 'Trop gros pour être récupéré ici (' .. t.size .. ', limite 8 Mo) : passe par le catalogue OPDS.'
    return
  end
  local line = (t.format or '?'):upper() .. (t.size and (' · ' .. t.size) or '')
  local ok = pcall(function()
    ctx.dialog:confirm({ title = t.here and 'Récupérer à nouveau ?' or 'Récupérer sur la liseuse ?', text = t.title .. '\n' .. line },
      function(_, yes)
        if yes then fetch_book(t) end
        refresh()
      end)
  end)
  if not ok then fetch_book(t) end
end

local function edit_setting(key, title)
  pcall(function()
    ctx.input:text({ title = title, text = cfg[key], max_bytes = 256 }, function(_, v)
      v = trim(v or '')
      if key == 'url' then v = normalize_url(v) end
      if key == 'pass' and v == '' then refresh(); return end   -- vide : on garde l'ancien
      cfg[key] = v
      jar = {}; save_jar()
      save_cfg()
      status = nil
      refresh()
    end)
  end)
end

local LANG_LABEL = { [''] = 'Réglage du serveur', fr = 'Français', en = 'Anglais' }
local LANG_NEXT = { [''] = 'fr', fr = 'en', en = '' }

local function next_lang()
  cfg.lang = LANG_NEXT[cfg.lang] or ''
  save_cfg()
  status = nil
end

local function test_login()
  status = nil
  login(function(ok, why)
    if not ok then status = why; return end
    request('GET', '/api/auth/check', nil, 'Vérification…', 30000, function(data, err)
      if not data then status = 'Vérification impossible : ' .. tostring(err)
      elseif val(data.authenticated) == true then status = 'Connecté en tant que ' .. (str(data.username) or cfg.user) .. '.'
      else status = "Le serveur ne reconnaît pas la session : le cookie n'est pas renvoyé par la liseuse." end
    end)
  end)
end

------------------------------------------------------------------ dessin

local M = 16                              -- marge
local HEAD = 60                           -- hauteur de l'en-tête
local ROW_H = 92
local FOOT = 150                          -- bas d'écran : pagination + message

local function text(x, y, s, name) g:text(x, y, s, { font = font(name or 'medium') }) end

local function hit(x, y, w, h, fn) hits[#hits + 1] = { x = x, y = y, w = w, h = h, fn = fn } end

local function button(x, y, w, h, label, fn, name)
  name = name or 'medium'
  g:rect(x, y, w, h)
  local s = fit(label, name, w - 12)
  text(x + (w - width(name, s)) // 2, y + (h - LINE_H[name]) // 2, s, name)
  hit(x, y, w, h, fn)
end

local function go(target)
  return function() screen, status = target, nil end
end

-- reserve : largeur gardée à droite pour un bouton
local function header(title, back, reserve)
  local x = M
  if back then
    button(M, 10, 64, 40, '<', back)
    x = M + 76
  end
  text(x, 15, fit(title, 'large', W - x - M - (reserve or 0)), 'large')
  g:line(0, HEAD - 1, W, HEAD - 1)
end

local function footer_message()
  local msg = busy or status
  if not msg then return end
  local lines = wrap(msg, 'small', W - 2 * M, 4)
  for i = 1, #lines do text(M, H - 84 + (i - 1) * 20, lines[i], 'small') end
end

local function rows_per_page() return math.max(1, (H - HEAD - FOOT) // ROW_H) end

local function page_count(n) return math.max(1, (n + rows_per_page() - 1) // rows_per_page()) end

-- liste paginée : row(item) rend deux lignes de texte, on_tap(item) réagit au toucher
local function list(items, page, row, on_tap, set_page)
  local per = rows_per_page()
  local pages = page_count(#items)
  if page > pages then page = pages end
  local first = (page - 1) * per + 1
  for i = first, math.min(#items, first + per - 1) do
    local y = HEAD + (i - first) * ROW_H
    local item = items[i]
    local l1, l2, l3 = row(item)
    text(M, y + 8, fit(l1 or '', 'medium', W - 2 * M), 'medium')
    if l2 then text(M, y + 38, fit(l2, 'small', W - 2 * M), 'small') end
    if l3 then text(M, y + 62, fit(l3, 'small', W - 2 * M), 'small') end
    g:line(M, y + ROW_H - 1, W - M, y + ROW_H - 1)
    if on_tap then hit(0, y, W, ROW_H, function() on_tap(item) end) end
  end
  if pages > 1 then
    local y, bw = H - FOOT + 14, 120
    if page > 1 then button(M, y, bw, 48, 'Préc.', function() set_page(page - 1) end) end
    local s = page .. ' / ' .. pages
    text((W - width('medium', s)) // 2, y + 12, s, 'medium')
    if page < pages then button(W - M - bw, y, bw, 48, 'Suiv.', function() set_page(page + 1) end) end
  end
end

local function draw_home()
  header('Shelfmark')
  local y = HEAD + 30
  g:rect(M, y, W - 2 * M, 64)
  g:rect(M + 2, y + 2, W - 2 * M - 4, 60)
  text(M + 14, y + 20, fit(query ~= '' and query or 'Rechercher un livre…', 'medium', W - 2 * M - 28), 'medium')
  hit(M, y, W - 2 * M, 64, ask_search)
  y = y + 100
  if #books > 0 then
    button(M, y, W - 2 * M, 60, 'Derniers résultats (' .. #books .. ')', go('books'))
    y = y + 80
  end
  button(M, y, W - 2 * M, 60, 'Livres téléchargés', load_library)
  y = y + 80
  button(M, y, W - 2 * M, 60, 'File de téléchargement', load_queue)
  y = y + 80
  button(M, y, W - 2 * M, 60, 'Réglages', go('settings'))
  if cfg.url == '' then
    local lines = wrap("Commence par indiquer l'adresse du serveur et ton compte dans Réglages.", 'small', W - 2 * M, 3)
    for i = 1, #lines do text(M, y + 90 + (i - 1) * 22, lines[i], 'small') end
  end
end

local function draw_books()
  header(query, go('home'))
  list(books, book_page, function(b)
    local l2 = b.authors or 'Auteur inconnu'
    if b.year then l2 = l2 .. ' · ' .. tostring(b.year):gsub('%.0$', '') end
    local shown = book_title(b)
    local l3 = b.series_name and ('Série : ' .. b.series_name) or b.subtitle
    if shown ~= b.title then l3 = 'Titre original : ' .. b.title end
    return shown, l2, l3
  end, open_book, function(p) book_page = p end)
end

local function draw_releases()
  local src = sources and sources[source_idx]
  local many = sources and #sources > 1
  header(cur_book and book_title(cur_book) or 'Sources', go('books'), src and 170 or 0)
  if src then
    -- la source interrogée ; toucher pour passer à la suivante
    button(W - M - 160, 10, 160, 40, src.label .. (many and ' >' or ''), next_source, 'small')
  end
  list(releases, rel_page, function(r)
    local parts = { (str(r.format) or '?'):upper() }
    if str(r.size) then parts[#parts + 1] = str(r.size) end
    if str(r.language) then parts[#parts + 1] = str(r.language) end
    if tonumber(val(r.seeders)) then parts[#parts + 1] = tostring(val(r.seeders)):gsub('%.0$', '') .. ' sources' end
    return str(r.title) or '(sans titre)', table.concat(parts, ' · '), str(r.indexer) or str(r.source)
  end, confirm_release, function(p) rel_page = p end)
end

local function draw_queue()
  header('File', go('home'), 160)
  list(tasks, task_page, function(t)
    local l2 = STATUS_FR[t.status] or t.status
    if t.status == 'downloading' and t.progress then l2 = l2 .. ' ' .. math.floor(t.progress) .. ' %' end
    if t.format then l2 = l2 .. ' · ' .. t.format:upper() end
    if t.size then l2 = l2 .. ' · ' .. t.size end
    return t.title, l2, t.message or t.author
  end, nil, function(p) task_page = p end)
  button(W - M - 150, 10, 150, 40, 'Actualiser', load_queue, 'small')
end

local function draw_library()
  header('Livres téléchargés', go('home'))
  list(library, lib_page, function(t)
    local parts = {}
    if t.author then parts[#parts + 1] = t.author end
    if t.format then parts[#parts + 1] = t.format:upper() end
    if t.size then parts[#parts + 1] = t.size end
    return t.title, table.concat(parts, ' · '), t.here and 'Déjà sur la liseuse' or 'Toucher pour récupérer'
  end, confirm_fetch, function(p) lib_page = p end)
end

local function draw_settings()
  header('Réglages', go('home'))
  local y = HEAD + 20
  local function row(label, value, key, title)
    text(M, y, label, 'small')
    g:rect(M, y + 24, W - 2 * M, 52)
    text(M + 12, y + 38, fit(value ~= '' and value or '(vide — toucher pour saisir)', 'medium', W - 2 * M - 24), 'medium')
    hit(M, y + 24, W - 2 * M, 52, function() edit_setting(key, title) end)
    y = y + 96
  end
  row('Adresse du serveur', cfg.url, 'url', 'Adresse (https://…)')
  row('Identifiant', cfg.user, 'user', 'Identifiant Shelfmark')
  row('Mot de passe', cfg.pass ~= '' and '••••••••' or '', 'pass', 'Mot de passe Shelfmark')
  text(M, y, 'Langue des livres recherchés (toucher pour changer)', 'small')
  button(M, y + 24, W - 2 * M, 52, LANG_LABEL[cfg.lang] or LANG_LABEL[''], next_lang)
  y = y + 96
  button(M, y + 10, W - 2 * M, 60, 'Tester la connexion', test_login)
  local api_v = ''
  pcall(function() api_v = ' · API ' .. tostring(ctx.api.major) .. '.' .. tostring(ctx.api.minor) end)
  text(M, y + 90, 'Version ' .. VERSION .. api_v, 'small')
end

local DRAW = { home = draw_home, books = draw_books, releases = draw_releases, queue = draw_queue, library = draw_library, settings = draw_settings }

function on_draw(_, canvas)
  if canvas then g = canvas end
  if not g then return end
  sync_screen()
  hits = {}
  g:clear(0)
  local ok, e = pcall(DRAW[screen] or draw_home)
  if not ok then status = 'Erreur d\'affichage : ' .. tostring(e) end
  pcall(footer_message)
end

------------------------------------------------------------------ entrées

local BACK = { books = 'home', releases = 'books', queue = 'home', library = 'home', settings = 'home' }

local function turn_page(delta)
  local function clamp(p, n) return math.max(1, math.min(page_count(n), p + delta)) end
  if screen == 'books' then book_page = clamp(book_page, #books)
  elseif screen == 'releases' then rel_page = clamp(rel_page, #releases)
  elseif screen == 'queue' then task_page = clamp(task_page, #tasks)
  elseif screen == 'library' then lib_page = clamp(lib_page, #library) end
end

local function tap(x, y)
  if busy then
    -- une requête qui n'a jamais répondu ne doit pas bloquer l'app
    local t = now_ms()
    if t and busy_since and t - busy_since > (busy_timeout or 30000) + 10000 then
      busy, busy_since, status = nil, nil, 'Le serveur ne répond pas.'
    end
    return
  end
  for i = #hits, 1, -1 do
    local r = hits[i]
    if x >= r.x and x < r.x + r.w and y >= r.y and y < r.y + r.h then
      r.fn()
      return
    end
  end
end

function on_input(_, ev)
  if type(ev) ~= 'table' then return false end
  local handled = true
  local ok, e = pcall(function()
    if ev.type == 'key' then
      local ph = ev.phase or ev.state
      if ev.key == 'back' then
        if ph ~= nil and ph ~= 'up' then return end
        if BACK[screen] then screen, status = BACK[screen], nil else handled = false end
        return
      end
      if ph ~= nil and ph ~= 'down' then return end
      local t = now_ms()
      if t and last_key == ev.key and last_key_ms and t - last_key_ms < 250 then return end
      last_key, last_key_ms = ev.key, t
      if ev.key == 'right' or ev.key == 'down' then turn_page(1)
      elseif ev.key == 'left' or ev.key == 'up' then turn_page(-1) end
      return
    end
    local gesture, x, y
    if ev.type == 'pointer' then
      if ev.phase ~= 'up' then return end
      gesture, x, y = ev.gesture, ev.x, ev.y
    elseif ev.type == 'touch' then
      gesture, x, y = ev.gesture, ev.x, ev.y
    else
      handled = false
      return
    end
    if gesture == 'swipe_left' then turn_page(1)
    elseif gesture == 'swipe_right' then turn_page(-1)
    elseif gesture == 'tap' or gesture == 'double_tap' or gesture == nil then tap(x or 0, y or 0) end
  end)
  if not ok then status = 'Erreur : ' .. tostring(e) end
  refresh()
  return handled
end

function on_load()
  pcall(sync_screen)
  pcall(load_cfg)
  if cfg.url == '' then screen = 'settings' end
end

function on_resume() refresh() end

function on_leave()
  pcall(function() ctx.net:keep_wifi(1) end)             -- laisse le Wi-Fi s'éteindre
end
