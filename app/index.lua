-- Shelfmark for the Xteink X4 Pro (InkApp, stock XTOS Licorice firmware, API 2.x).
--
-- Talks straight to a Shelfmark server:
--   POST /api/auth/login            sign in (session cookie)
--   GET  /api/metadata/search       book search
--   GET  /api/releases              downloadable releases of a book
--   POST /api/releases/download     queue a release
--   GET  /api/activity/snapshot     download queue and finished books
--   GET  /api/localdownload         fetch a finished book, written straight to the card
--
-- Lua host reminders: every ctx.* function is a method (call it with ":"), there is no
-- print/io/os, for-loop variables are const (Lua 5.5), and the heap is 1 MB.

local VERSION = '0.5.0'
local W, H = 480, 800
local g                                   -- the canvas, handed to on_draw

-- lang: language of the books searched: '' (server setting), 'fr' or 'en'
-- ui:   interface language: '' (follow the system) or a key of STR
local cfg = { url = '', user = '', pass = '', lang = '', ui = '' }
local jar = {}                            -- cookies: name -> value
local seen_headers = ''                   -- header names of the last response (diagnostics)

local screen = 'home'                     -- home | books | releases | queue | library | settings
local status                              -- message shown at the bottom
local busy, busy_since, busy_timeout      -- request in flight
local query = ''
local books, book_page = {}, 1
local cur_book
local releases, rel_page = {}, 1
local sources, source_idx                 -- the server's release sources
local tasks, task_page = {}, 1
local library, lib_page = {}, 1           -- finished downloads that can be fetched
local hits = {}                           -- tap zones, rebuilt on every draw
local last_key, last_key_ms

------------------------------------------------------------------ translations

-- To add a language: copy the `en` table under a new language code, translate the values and
-- add the code to UI_ORDER and its name to UI_NAMES. Missing keys fall back to English. {1}, {2} are placeholders.
local STR = {
  en = {
    no_server = 'No server address: open Settings.',
    req_prepare = 'Could not build the request.',
    no_response = 'No response from the server.',
    no_response_why = 'No response: {1}',
    network_down = 'network unavailable',
    http_error = 'HTTP error {1}',
    error = 'Error: {1}',
    draw_error = 'Display error: {1}',
    server_silent = 'The server is not responding.',
    signing_in = 'Signing in…',
    missing_creds = 'Username or password missing: open Settings.',
    login_refused = 'Sign-in refused: {1}',
    no_cookie = 'Signed in, but no session cookie was received (headers: {1}).',
    none = 'none',
    session_refused = 'Session refused after sign-in: the reader does not send the cookie back.',
    searching = 'Searching…',
    no_books = 'No book found.',
    search_prompt = 'Title, author…',
    reading_config = 'Reading configuration…',
    reading_sources = 'Reading sources…',
    searching_on = 'Searching {1}…',
    all_sources = 'all sources',
    no_release = 'Nothing found for this book on this source.',
    queueing = 'Adding to the queue…',
    queued = 'Added to the queue',
    download_q = 'Download?',
    reading_queue = 'Reading the queue…',
    queue_empty = 'The queue is empty.',
    reading_books = 'Reading books…',
    reading_history = 'Reading history…',
    no_library = 'No downloaded book is available on the server.',
    fetching = 'Downloading to the reader…',
    saved_toast = 'Book saved',
    saved = 'Saved: {1}',
    saved_not_moved = 'Saved: {1} (not moved: {2}).',
    too_big = 'Too large to fetch here ({1}, 8 MB limit): use an OPDS catalog.',
    fetch_q = 'Fetch to the reader?',
    fetch_again_q = 'Fetch again?',
    save_failed = 'Could not save: {1}',
    over_limit = 'file too large for the reader (over 8 MB)',
    not_saved = 'not saved',
    no_folder = 'no card folder available',
    size_unknown = 'file size unknown',
    read_failed = 'could not read the file',
    write_refused = 'write refused in {1} ({2})',
    copy_incomplete = 'incomplete copy in {1}',
    copying = 'Copying to {1}…',
    search_hint = 'Search for a book…',
    last_results = 'Last results ({1})',
    library = 'Downloaded books',
    queue = 'Download queue',
    queue_title = 'Queue',
    settings = 'Settings',
    first_run = 'Start by entering the server address and your account in Settings.',
    prev = 'Prev',
    next = 'Next',
    unknown_author = 'Unknown author',
    series = 'Series: {1}',
    original_title = 'Original title: {1}',
    untitled = '(untitled)',
    seeders = '{1} seeders',
    sources_title = 'Sources',
    refresh = 'Refresh',
    on_reader = 'Already on the reader',
    tap_fetch = 'Tap to fetch',
    server_address = 'Server address',
    username = 'Username',
    password = 'Password',
    empty = '(empty — tap to enter)',
    url_prompt = 'Address (https://…)',
    user_prompt = 'Shelfmark username',
    pass_prompt = 'Shelfmark password',
    book_lang = 'Language of the books searched',
    ui_lang = 'Interface language',
    lang_server = 'Server setting',
    lang_fr = 'French',
    lang_en = 'English',
    lang_ja = 'Japanese',
    lang_zh = 'Chinese',
    ui_auto = 'Automatic (system)',
    test_login = 'Test connection',
    version = 'Version {1}',
    checking = 'Checking…',
    check_failed = 'Check failed: {1}',
    signed_in_as = 'Signed in as {1}.',
    not_recognized = 'The server does not recognise the session: the reader does not send the cookie back.',
    st_queued = 'queued', st_resolving = 'preparing', st_locating = 'locating the file',
    st_downloading = 'downloading', st_complete = 'done', st_error = 'failed', st_cancelled = 'cancelled',
  },
  fr = {
    no_server = 'Aucune adresse de serveur : ouvre Réglages.',
    req_prepare = 'Impossible de préparer la requête.',
    no_response = 'Pas de réponse du serveur.',
    no_response_why = 'Pas de réponse : {1}',
    network_down = 'réseau indisponible',
    http_error = 'Erreur HTTP {1}',
    error = 'Erreur : {1}',
    draw_error = "Erreur d'affichage : {1}",
    server_silent = 'Le serveur ne répond pas.',
    signing_in = 'Connexion…',
    missing_creds = 'Identifiant ou mot de passe manquant : ouvre Réglages.',
    login_refused = 'Connexion refusée : {1}',
    no_cookie = 'Connecté, mais aucun cookie de session reçu (en-têtes : {1}).',
    none = 'aucun',
    session_refused = "Session refusée après connexion : le cookie n'est pas renvoyé par la liseuse.",
    searching = 'Recherche…',
    no_books = 'Aucun livre trouvé.',
    search_prompt = 'Titre, auteur…',
    reading_config = 'Lecture de la configuration…',
    reading_sources = 'Lecture des sources…',
    searching_on = 'Recherche sur {1}…',
    all_sources = 'toutes les sources',
    no_release = 'Rien trouvé pour ce livre sur cette source.',
    queueing = 'Mise en file…',
    queued = 'Ajouté à la file',
    download_q = 'Télécharger ?',
    reading_queue = 'Lecture de la file…',
    queue_empty = 'La file est vide.',
    reading_books = 'Lecture des livres…',
    reading_history = "Lecture de l'historique…",
    no_library = 'Aucun livre téléchargé disponible sur le serveur.',
    fetching = 'Téléchargement sur la liseuse…',
    saved_toast = 'Livre enregistré',
    saved = 'Enregistré : {1}',
    saved_not_moved = 'Enregistré : {1} (pas déplacé : {2}).',
    too_big = 'Trop gros pour être récupéré ici ({1}, limite 8 Mo) : passe par un catalogue OPDS.',
    fetch_q = 'Récupérer sur la liseuse ?',
    fetch_again_q = 'Récupérer à nouveau ?',
    save_failed = 'Enregistrement impossible : {1}',
    over_limit = 'fichier trop gros pour la liseuse (plus de 8 Mo)',
    not_saved = 'non enregistré',
    no_folder = 'aucun dossier de la carte accessible',
    size_unknown = 'taille du fichier inconnue',
    read_failed = 'lecture impossible',
    write_refused = 'écriture refusée dans {1} ({2})',
    copy_incomplete = 'copie incomplète dans {1}',
    copying = 'Copie vers {1}…',
    search_hint = 'Rechercher un livre…',
    last_results = 'Derniers résultats ({1})',
    library = 'Livres téléchargés',
    queue = 'File de téléchargement',
    queue_title = 'File',
    settings = 'Réglages',
    first_run = "Commence par indiquer l'adresse du serveur et ton compte dans Réglages.",
    prev = 'Préc.',
    next = 'Suiv.',
    unknown_author = 'Auteur inconnu',
    series = 'Série : {1}',
    original_title = 'Titre original : {1}',
    untitled = '(sans titre)',
    seeders = '{1} seeders',
    sources_title = 'Sources',
    refresh = 'Actualiser',
    on_reader = 'Déjà sur la liseuse',
    tap_fetch = 'Toucher pour récupérer',
    server_address = 'Adresse du serveur',
    username = 'Identifiant',
    password = 'Mot de passe',
    empty = '(vide — toucher pour saisir)',
    url_prompt = 'Adresse (https://…)',
    user_prompt = 'Identifiant Shelfmark',
    pass_prompt = 'Mot de passe Shelfmark',
    book_lang = 'Langue des livres recherchés',
    ui_lang = "Langue de l'interface",
    lang_server = 'Réglage du serveur',
    lang_fr = 'Français',
    lang_en = 'Anglais',
    lang_ja = 'Japonais',
    lang_zh = 'Chinois',
    ui_auto = 'Automatique (système)',
    test_login = 'Tester la connexion',
    version = 'Version {1}',
    checking = 'Vérification…',
    check_failed = 'Vérification impossible : {1}',
    signed_in_as = 'Connecté en tant que {1}.',
    not_recognized = "Le serveur ne reconnaît pas la session : le cookie n'est pas renvoyé par la liseuse.",
    st_queued = 'en attente', st_resolving = 'préparation', st_locating = 'recherche du fichier',
    st_downloading = 'téléchargement', st_complete = 'terminé', st_error = 'échec', st_cancelled = 'annulé',
  },
  ja = {
    no_server = 'サーバーアドレスが未設定です。設定を開いてください。',
    req_prepare = 'リクエストを作成できませんでした。',
    no_response = 'サーバーから応答がありません。',
    no_response_why = '応答なし: {1}',
    network_down = 'ネットワークに接続できません',
    http_error = 'HTTP エラー {1}',
    error = 'エラー: {1}',
    draw_error = '表示エラー: {1}',
    server_silent = 'サーバーが応答しません。',
    signing_in = 'サインイン中…',
    missing_creds = 'ユーザー名またはパスワードが未入力です。設定を開いてください。',
    login_refused = 'サインインが拒否されました: {1}',
    no_cookie = 'サインインしましたが、セッション Cookie を受信できませんでした (ヘッダー: {1})。',
    none = 'なし',
    session_refused = 'サインイン後にセッションが拒否されました。端末が Cookie を送り返していません。',
    searching = '検索中…',
    no_books = '本が見つかりません。',
    search_prompt = 'タイトル、著者…',
    reading_config = '設定を読み込み中…',
    reading_sources = 'ソースを読み込み中…',
    searching_on = '{1} を検索中…',
    all_sources = 'すべてのソース',
    no_release = 'このソースにはこの本がありません。',
    queueing = 'キューに追加中…',
    queued = 'キューに追加しました',
    download_q = 'ダウンロードしますか?',
    reading_queue = 'キューを読み込み中…',
    queue_empty = 'キューは空です。',
    reading_books = '本を読み込み中…',
    reading_history = '履歴を読み込み中…',
    no_library = 'サーバーにダウンロード済みの本がありません。',
    fetching = '端末にダウンロード中…',
    saved_toast = '本を保存しました',
    saved = '保存しました: {1}',
    saved_not_moved = '保存しました: {1} (移動できません: {2})。',
    too_big = 'ここで取得するには大きすぎます ({1}、上限 8 MB)。OPDS カタログを使ってください。',
    fetch_q = '端末に取得しますか?',
    fetch_again_q = 'もう一度取得しますか?',
    save_failed = '保存できませんでした: {1}',
    over_limit = 'ファイルが大きすぎます (8 MB 超)',
    not_saved = '保存されていません',
    no_folder = 'カードのフォルダーを使用できません',
    size_unknown = 'ファイルサイズ不明',
    read_failed = 'ファイルを読み込めません',
    write_refused = '{1} への書き込みが拒否されました ({2})',
    copy_incomplete = '{1} へのコピーが不完全です',
    copying = '{1} にコピー中…',
    search_hint = '本を検索…',
    last_results = '前回の結果 ({1})',
    library = 'ダウンロード済みの本',
    queue = 'ダウンロードキュー',
    queue_title = 'キュー',
    settings = '設定',
    first_run = 'まず設定でサーバーアドレスとアカウントを入力してください。',
    prev = '前へ',
    next = '次へ',
    unknown_author = '著者不明',
    series = 'シリーズ: {1}',
    original_title = '原題: {1}',
    untitled = '(無題)',
    seeders = 'シーダー {1}',
    sources_title = 'ソース',
    refresh = '更新',
    on_reader = '端末に保存済み',
    tap_fetch = 'タップして取得',
    server_address = 'サーバーアドレス',
    username = 'ユーザー名',
    password = 'パスワード',
    empty = '(未入力 — タップして入力)',
    url_prompt = 'アドレス (https://…)',
    user_prompt = 'Shelfmark のユーザー名',
    pass_prompt = 'Shelfmark のパスワード',
    book_lang = '検索する本の言語',
    ui_lang = '表示言語',
    lang_server = 'サーバーの設定',
    lang_fr = 'フランス語',
    lang_en = '英語',
    lang_ja = '日本語',
    lang_zh = '中国語',
    ui_auto = '自動 (システム)',
    test_login = '接続テスト',
    version = 'バージョン {1}',
    checking = '確認中…',
    check_failed = '確認できませんでした: {1}',
    signed_in_as = '{1} としてサインインしました。',
    not_recognized = 'サーバーがセッションを認識しません。端末が Cookie を送り返していません。',
    st_queued = '待機中', st_resolving = '準備中', st_locating = 'ファイルを検索中',
    st_downloading = 'ダウンロード中', st_complete = '完了', st_error = '失敗', st_cancelled = 'キャンセル',
  },
  zh = {
    no_server = '未设置服务器地址:请打开设置。',
    req_prepare = '无法创建请求。',
    no_response = '服务器没有响应。',
    no_response_why = '没有响应:{1}',
    network_down = '网络不可用',
    http_error = 'HTTP 错误 {1}',
    error = '错误:{1}',
    draw_error = '显示错误:{1}',
    server_silent = '服务器没有响应。',
    signing_in = '正在登录…',
    missing_creds = '缺少用户名或密码:请打开设置。',
    login_refused = '登录被拒绝:{1}',
    no_cookie = '已登录,但未收到会话 Cookie (标头:{1})。',
    none = '无',
    session_refused = '登录后会话被拒绝:阅读器没有发回 Cookie。',
    searching = '正在搜索…',
    no_books = '未找到图书。',
    search_prompt = '书名、作者…',
    reading_config = '正在读取配置…',
    reading_sources = '正在读取来源…',
    searching_on = '正在搜索 {1}…',
    all_sources = '所有来源',
    no_release = '此来源没有找到这本书。',
    queueing = '正在加入队列…',
    queued = '已加入队列',
    download_q = '下载吗?',
    reading_queue = '正在读取队列…',
    queue_empty = '队列为空。',
    reading_books = '正在读取图书…',
    reading_history = '正在读取历史记录…',
    no_library = '服务器上没有已下载的图书。',
    fetching = '正在下载到阅读器…',
    saved_toast = '图书已保存',
    saved = '已保存:{1}',
    saved_not_moved = '已保存:{1} (未移动:{2})。',
    too_big = '文件太大,无法在此获取 ({1},上限 8 MB):请使用 OPDS 书库。',
    fetch_q = '获取到阅读器吗?',
    fetch_again_q = '重新获取吗?',
    save_failed = '无法保存:{1}',
    over_limit = '文件太大 (超过 8 MB)',
    not_saved = '未保存',
    no_folder = '没有可用的存储卡文件夹',
    size_unknown = '文件大小未知',
    read_failed = '无法读取文件',
    write_refused = '无法写入 {1} ({2})',
    copy_incomplete = '复制到 {1} 不完整',
    copying = '正在复制到 {1}…',
    search_hint = '搜索图书…',
    last_results = '上次的结果 ({1})',
    library = '已下载的图书',
    queue = '下载队列',
    queue_title = '队列',
    settings = '设置',
    first_run = '请先在设置中填写服务器地址和账号。',
    prev = '上一页',
    next = '下一页',
    unknown_author = '作者不详',
    series = '系列:{1}',
    original_title = '原书名:{1}',
    untitled = '(无标题)',
    seeders = '{1} 个做种',
    sources_title = '来源',
    refresh = '刷新',
    on_reader = '已在阅读器上',
    tap_fetch = '点按获取',
    server_address = '服务器地址',
    username = '用户名',
    password = '密码',
    empty = '(空 — 点按输入)',
    url_prompt = '地址 (https://…)',
    user_prompt = 'Shelfmark 用户名',
    pass_prompt = 'Shelfmark 密码',
    book_lang = '搜索图书的语言',
    ui_lang = '界面语言',
    lang_server = '服务器设置',
    lang_fr = '法语',
    lang_en = '英语',
    lang_ja = '日语',
    lang_zh = '中文',
    ui_auto = '自动 (系统)',
    test_login = '测试连接',
    version = '版本 {1}',
    checking = '正在检查…',
    check_failed = '检查失败:{1}',
    signed_in_as = '已登录为 {1}。',
    not_recognized = '服务器不认可该会话:阅读器没有发回 Cookie。',
    st_queued = '排队中', st_resolving = '准备中', st_locating = '正在查找文件',
    st_downloading = '下载中', st_complete = '完成', st_error = '失败', st_cancelled = '已取消',
  },
  ['zh-TW'] = {
    no_server = '尚未設定伺服器位址:請開啟設定。',
    req_prepare = '無法建立請求。',
    no_response = '伺服器沒有回應。',
    no_response_why = '沒有回應:{1}',
    network_down = '網路無法使用',
    http_error = 'HTTP 錯誤 {1}',
    error = '錯誤:{1}',
    draw_error = '顯示錯誤:{1}',
    server_silent = '伺服器沒有回應。',
    signing_in = '正在登入…',
    missing_creds = '缺少使用者名稱或密碼:請開啟設定。',
    login_refused = '登入遭拒:{1}',
    no_cookie = '已登入,但未收到工作階段 Cookie (標頭:{1})。',
    none = '無',
    session_refused = '登入後工作階段遭拒:閱讀器沒有傳回 Cookie。',
    searching = '正在搜尋…',
    no_books = '找不到書籍。',
    search_prompt = '書名、作者…',
    reading_config = '正在讀取設定…',
    reading_sources = '正在讀取來源…',
    searching_on = '正在搜尋 {1}…',
    all_sources = '所有來源',
    no_release = '此來源找不到這本書。',
    queueing = '正在加入佇列…',
    queued = '已加入佇列',
    download_q = '要下載嗎?',
    reading_queue = '正在讀取佇列…',
    queue_empty = '佇列是空的。',
    reading_books = '正在讀取書籍…',
    reading_history = '正在讀取歷史紀錄…',
    no_library = '伺服器上沒有已下載的書籍。',
    fetching = '正在下載到閱讀器…',
    saved_toast = '書籍已儲存',
    saved = '已儲存:{1}',
    saved_not_moved = '已儲存:{1} (未移動:{2})。',
    too_big = '檔案太大,無法在此取得 ({1},上限 8 MB):請使用 OPDS 書庫。',
    fetch_q = '要取得到閱讀器嗎?',
    fetch_again_q = '要重新取得嗎?',
    save_failed = '無法儲存:{1}',
    over_limit = '檔案太大 (超過 8 MB)',
    not_saved = '未儲存',
    no_folder = '沒有可用的記憶卡資料夾',
    size_unknown = '檔案大小不明',
    read_failed = '無法讀取檔案',
    write_refused = '無法寫入 {1} ({2})',
    copy_incomplete = '複製到 {1} 不完整',
    copying = '正在複製到 {1}…',
    search_hint = '搜尋書籍…',
    last_results = '上次的結果 ({1})',
    library = '已下載的書籍',
    queue = '下載佇列',
    queue_title = '佇列',
    settings = '設定',
    first_run = '請先在設定中填寫伺服器位址和帳號。',
    prev = '上一頁',
    next = '下一頁',
    unknown_author = '作者不詳',
    series = '系列:{1}',
    original_title = '原書名:{1}',
    untitled = '(無標題)',
    seeders = '{1} 個做種',
    sources_title = '來源',
    refresh = '重新整理',
    on_reader = '已在閱讀器上',
    tap_fetch = '點一下取得',
    server_address = '伺服器位址',
    username = '使用者名稱',
    password = '密碼',
    empty = '(空白 — 點一下輸入)',
    url_prompt = '位址 (https://…)',
    user_prompt = 'Shelfmark 使用者名稱',
    pass_prompt = 'Shelfmark 密碼',
    book_lang = '搜尋書籍的語言',
    ui_lang = '介面語言',
    lang_server = '伺服器設定',
    lang_fr = '法文',
    lang_en = '英文',
    lang_ja = '日文',
    lang_zh = '中文',
    ui_auto = '自動 (系統)',
    test_login = '測試連線',
    version = '版本 {1}',
    checking = '正在檢查…',
    check_failed = '檢查失敗:{1}',
    signed_in_as = '已登入為 {1}。',
    not_recognized = '伺服器不認得此工作階段:閱讀器沒有傳回 Cookie。',
    st_queued = '等候中', st_resolving = '準備中', st_locating = '正在尋找檔案',
    st_downloading = '下載中', st_complete = '完成', st_error = '失敗', st_cancelled = '已取消',
  },
}

-- interface languages offered in Settings, in the order the button cycles through them
local UI_ORDER = { '', 'en', 'fr', 'ja', 'zh', 'zh-TW' }
local UI_NAMES = { en = 'English', fr = 'Français', ja = '日本語', zh = '简体中文', ['zh-TW'] = '繁體中文' }

local ui = 'en'                           -- the language in use, a key of STR

-- book languages offered in Settings, with the keys Shelfmark may use for a localized title
local BOOK_LANGS = {
  fr = { 'fr', 'fra', 'fre', 'French' },
  en = { 'en', 'eng', 'English' },
  ja = { 'ja', 'jpn', 'Japanese' },
  zh = { 'zh', 'zho', 'chi', 'Chinese' },
}

-- the interface language: the one chosen in Settings, else the system's, else English
local function pick_ui()
  if cfg.ui ~= '' and STR[cfg.ui] then ui = cfg.ui; return end
  ui = 'en'
  local ok, loc = pcall(function() return ctx.i18n.locale end)
  if ok and type(loc) == 'string' then
    loc = loc:lower()
    local code = loc:match('^%a%a')
    -- Chinese: Traditional for Taiwan, Hong Kong, Macau and "Hant", Simplified otherwise
    if code == 'zh' and (loc:find('tw') or loc:find('hk') or loc:find('mo') or loc:find('hant')) then
      code = 'zh-TW'
    end
    if code and STR[code] then ui = code end
  end
end

-- the text for key in the current language, {1} {2}… replaced by the extra arguments
local function tr(key, ...)
  local s = (STR[ui] and STR[ui][key]) or STR.en[key] or key
  local args = { ... }
  if #args == 0 then return s end
  return (s:gsub('{(%d)}', function(n) return tostring(args[tonumber(n)]) end))
end

------------------------------------------------------------------ small helpers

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

-- a usable JSON value: nil for null (the host's sentinel) and for unexpected types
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

-- drops the last UTF-8 character
local function drop_last(s)
  local i = #s
  while i > 1 do
    local b = s:byte(i)
    if b < 0x80 or b >= 0xC0 then break end
    i = i - 1
  end
  return s:sub(1, i - 1)
end

-- s shortened with "…" to fit maxw
local function fit(s, name, maxw)
  s = tostring(s or '')
  if width(name, s) <= maxw then return s end
  while #s > 1 and width(name, s .. '…') > maxw do s = drop_last(s) end
  return s .. '…'
end

-- s cut into lines of width maxw, at most max_lines
local function wrap(s, name, maxw, max_lines)
  local lines, cur = {}, ''
  for word in tostring(s or ''):gmatch('%S+') do
    local try = cur == '' and word or (cur .. ' ' .. word)
    if width(name, try) <= maxw then
      cur = try
    elseif width(name, word) <= maxw then
      if cur ~= '' then lines[#lines + 1] = cur end
      cur = word
    else
      -- a word wider than the line (Chinese and Japanese have no spaces): cut between characters
      if cur ~= '' then cur = cur .. ' ' end
      for ch in word:gmatch(utf8.charpattern) do
        if cur ~= '' and width(name, cur .. ch) > maxw then
          lines[#lines + 1] = cur
          cur = ''
        end
        cur = cur .. ch
      end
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

-- a JSON number shown without a trailing ".0"
local function num(v) return (tostring(v):gsub('%.0$', '')) end

------------------------------------------------------------------ storage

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

-- config.txt: "key=value" lines (url, user, pass, lang, ui). It can also be dropped over USB
-- into XTApps/shelfmark/files/config.txt on the SD card.
local function load_cfg()
  local s = read_file('config.txt')
  if s then
    for line in s:gmatch('[^\r\n]+') do
      local k, v = line:match('^%s*(%a+)%s*=%s*(.-)%s*$')
      if k and cfg[k] ~= nil then cfg[k] = v end
    end
  end
  cfg.url = normalize_url(cfg.url)
  if not BOOK_LANGS[cfg.lang] then cfg.lang = '' end
  if not STR[cfg.ui] then cfg.ui = '' end
  local c = read_file('session.txt')
  if c then
    for line in c:gmatch('[^\r\n]+') do
      local k, v = line:match('^([^=]+)=(.*)$')
      if k then jar[k] = v end
    end
  end
end

local function save_cfg()
  write_file('config.txt', 'url=' .. cfg.url .. '\nuser=' .. cfg.user .. '\npass=' .. cfg.pass ..
    '\nlang=' .. cfg.lang .. '\nui=' .. cfg.ui .. '\n')
end

local function save_jar()
  local t = {}
  for k, v in pairs(jar) do t[#t + 1] = k .. '=' .. v end
  write_file('session.txt', table.concat(t, '\n') .. '\n')
end

------------------------------------------------------------------ network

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

-- picks up the cookies and the header names of a response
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

-- One request at a time; cb(data, err, code).
-- save: name of a ctx.files file the reader writes the response to by itself (up to 8 MB,
-- API 2.18); the body then never goes through the app's memory and data is { saved = true }.
-- The host refuses a timeout of 120 s (invalid_argument); 60 s is accepted.
local function request(method, path, body, label, timeout, cb, save)
  if busy then return end
  if cfg.url == '' then cb(nil, tr('no_server')); return end
  local headers = { ['Accept'] = 'application/json', ['User-Agent'] = 'ShelfmarkInk/' .. VERSION }
  local payload
  if body then
    local okb, s = pcall(function() return ctx.json:encode(body) end)
    if not okb or type(s) ~= 'string' then cb(nil, tr('req_prepare')); return end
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
        if busy_since ~= mine then return end           -- given up in the meantime
        busy = nil
        local okh, e = pcall(function()
          if type(resp) ~= 'table' then cb(nil, tr('no_response')); return end
          read_headers(resp)
          local code = tonumber(resp.status) or tonumber(resp.code)
          local data
          if save and code and code < 400 then
            if resp.saved == true then
              cb({ saved = true }, nil, code)
            else
              local reason = tostring(resp.err or resp.error or tr('not_saved'))
              if reason == 'limit_exceeded' then reason = tr('over_limit') end
              cb(nil, tr('save_failed', reason), code)
            end
            return
          end
          if type(resp.body) == 'string' and resp.body ~= '' then
            local okj, d = pcall(function() return ctx.json:decode(resp.body) end)
            if okj and type(d) == 'table' then data = d end
          end
          if not code then
            cb(nil, tr('no_response_why', tostring(resp.err or resp.error or tr('network_down'))))
          elseif code >= 400 then
            local msg = data and (str(data.error) or str(data.message)) or nil
            cb(nil, msg or tr('http_error', code), code)
          else
            cb(data or {}, nil, code)
          end
        end)
        if not okh then status = tr('error', tostring(e)) end
        refresh()
      end)
  end)
  if not ok or not job then
    busy = nil
    -- Diagnostics (kept in English): the reader refused the request before sending it. It is
    -- tried again without the cookie (answer ignored) to tell the Cookie header from the URL.
    local diag = 'Refused: ' .. tostring((not ok and job) or why or 'unknown') ..
      ' · ' .. method .. ' ' .. #(cfg.url .. path) .. ' B · timeout ' .. tostring(timeout)
    if ck then
      headers['Cookie'] = nil
      local ok2, job2 = pcall(function()
        return ctx.net:request({ url = cfg.url .. path, method = method, body = payload, headers = headers, timeout_ms = timeout },
          function() end)
      end)
      diag = diag .. ' · cookie ' .. #ck .. ' B · without cookie: ' .. ((ok2 and job2) and 'accepted' or 'refused')
    end
    cb(nil, diag .. ' · ' .. path)
  end
  refresh()
end

local function login(cb)
  if cfg.user == '' or cfg.pass == '' then cb(false, tr('missing_creds')); return end
  jar = {}
  request('POST', '/api/auth/login', { username = cfg.user, password = cfg.pass, remember_me = true },
    tr('signing_in'), 30000, function(data, err)
      if not data then cb(false, tr('login_refused', tostring(err))); return end
      if not cookie_header() then
        cb(false, tr('no_cookie', seen_headers ~= '' and seen_headers or tr('none')))
        return
      end
      cb(true)
    end)
end

-- an authenticated request: signs in once when the server answers 401.
-- Shelfmark locks an account for 30 minutes after 10 failed sign-ins, so never loop here.
local function api(method, path, body, label, timeout, cb, save)
  request(method, path, body, label, timeout, function(data, err, code)
    if code ~= 401 then cb(data, err, code); return end
    login(function(ok, why)
      if not ok then cb(nil, why, 401); return end
      request(method, path, body, label, timeout, function(d2, e2, c2)
        if c2 == 401 then cb(nil, tr('session_refused'), 401) else cb(d2, e2, c2) end
      end, save)
    end)
  end, save)
end

------------------------------------------------------------------ search and queue

local STATUS_ORDER = { downloading = 1, resolving = 2, locating = 3, queued = 4, error = 5, complete = 6, cancelled = 7 }

local function status_label(st)
  local key = 'st_' .. tostring(st)
  local s = tr(key)
  if s == key then return tostring(st) end
  return s
end

local function authors_of(b)
  local a = val(b.authors)
  if type(a) == 'table' then
    local t = {}
    for i = 1, #a do if str(a[i]) then t[#t + 1] = str(a[i]) end end
    if #t > 0 then return table.concat(t, ', '), t[1] end
  end
  return nil, nil
end

-- a book's title in the book language chosen in Settings, when it exists in that language
local function book_title(b)
  return (b.titles and b.titles[cfg.lang]) or b.title
end

local function do_search(q)
  q = trim(q)
  if q == '' then return end
  query, status = q, nil
  api('GET', '/api/metadata/search?content_type=ebook&limit=20&query=' .. urlencode(q), nil,
    tr('searching'), 45000, function(data, err)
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
              local titles = {}
              for code, keys in pairs(BOOK_LANGS) do
                for k = 1, #keys do titles[code] = titles[code] or str(loc[keys[k]]) end
              end
              books[#books].titles = titles
            end
          end
        end
      end
      pcall(function() ctx:gc() end)
      book_page, screen = 1, 'books'
      status = #books == 0 and tr('no_books') or nil
    end)
end

local function ask_search()
  pcall(function()
    ctx.input:text({ title = tr('search_prompt'), text = query, max_bytes = 200 }, function(_, v)
      do_search(v or '')
      refresh()
    end)
  end)
end

-- The server's release sources (Prowlarr, Anna's Archive…), the default one selected first.
-- Without a source Shelfmark searches them all and the slowest one runs past the timeout, so
-- one source is searched at a time.
local function load_sources(cb)
  if sources then cb(); return end
  api('GET', '/api/config', nil, tr('reading_config'), 30000, function(conf, err)
    if not conf then status = err; return end
    local default = str(conf.default_release_source)
    api('GET', '/api/release-sources', nil, tr('reading_sources'), 30000, function(list, err2)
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
  -- book language chosen in Settings: releases are filtered and searched by the translated title
  local title = book_title(b)
  if title == b.title then title = b.search_title or b.title end
  local path = '/api/releases?content_type=ebook&provider=' .. urlencode(b.provider) .. '&book_id=' .. urlencode(b.id) ..
    '&title=' .. urlencode(title)
  if b.author then path = path .. '&author=' .. urlencode(b.author) end
  if cfg.lang ~= '' then path = path .. '&languages=' .. cfg.lang end
  if src then path = path .. '&source=' .. urlencode(src.name) end
  api('GET', path, nil, tr('searching_on', src and src.label or tr('all_sources')), 60000, function(data, err)
    if not data then
      releases, rel_page, screen = {}, 1, 'releases'    -- stay on the screen to switch source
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
    releases = epub                                       -- EPUB first
    for i = 1, #other do releases[#releases + 1] = other[i] end
    pcall(function() ctx:gc() end)
    rel_page, screen = 1, 'releases'
    if #releases == 0 then
      local errs = val(data.errors)
      status = (type(errs) == 'table' and str(errs[1])) or tr('no_release')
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
  api('POST', '/api/releases/download', body, tr('queueing'), 45000, function(data, err)
    if not data then status = err; return end
    pcall(function() ctx.dialog:toast(tr('queued')) end)
    load_queue()
  end)
end

local function confirm_release(r)
  local line = (str(r.format) or '?'):upper() .. (str(r.size) and (' · ' .. str(r.size)) or '')
  local ok = pcall(function()
    ctx.dialog:confirm({ title = tr('download_q'), text = (cur_book and book_title(cur_book) or str(r.title) or '') .. '\n' .. line },
      function(_, yes)
        if yes then queue_release(r) end
        refresh()
      end)
  end)
  if not ok then queue_release(r) end                    -- no dialog available: go ahead
end

-- the tasks of a { state = { id = task } } answer, added to out (no duplicates)
local function collect_tasks(buckets, out, seen)
  if type(buckets) ~= 'table' then return end
  for st, group in pairs(buckets) do
    if type(group) == 'table' then
      for tid, t in pairs(group) do
        if type(t) == 'table' and not seen[tostring(tid)] then
          seen[tostring(tid)] = true
          out[#out + 1] = {
            id = tostring(tid), status = str(t.status) or tostring(st),
            title = str(t.title) or tr('untitled'), author = str(t.author),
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
  api('GET', '/api/activity/snapshot', nil, tr('reading_queue'), 30000, function(data, err)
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
    if #tasks == 0 then status = tr('queue_empty') end
  end)
end

------------------------------------------------------------------ downloaded books

local ACCENTS = { ['à'] = 'a', ['â'] = 'a', ['ä'] = 'a', ['á'] = 'a', ['ã'] = 'a', ['å'] = 'a', ['ç'] = 'c',
                  ['é'] = 'e', ['è'] = 'e', ['ê'] = 'e', ['ë'] = 'e', ['î'] = 'i', ['ï'] = 'i', ['í'] = 'i',
                  ['ì'] = 'i', ['ô'] = 'o', ['ö'] = 'o', ['ó'] = 'o', ['ò'] = 'o', ['õ'] = 'o', ['ø'] = 'o',
                  ['ù'] = 'u', ['û'] = 'u', ['ü'] = 'u', ['ú'] = 'u', ['ñ'] = 'n', ['ß'] = 'ss', ['œ'] = 'oe',
                  ['æ'] = 'ae', ['ý'] = 'y', ['ÿ'] = 'y',
                  ['À'] = 'A', ['Â'] = 'A', ['Ä'] = 'A', ['Á'] = 'A', ['Å'] = 'A', ['Ç'] = 'C', ['É'] = 'E',
                  ['È'] = 'E', ['Ê'] = 'E', ['Ë'] = 'E', ['Î'] = 'I', ['Ï'] = 'I', ['Í'] = 'I', ['Ô'] = 'O',
                  ['Ö'] = 'O', ['Ó'] = 'O', ['Ø'] = 'O', ['Ù'] = 'U', ['Û'] = 'U', ['Ü'] = 'U', ['Ú'] = 'U',
                  ['Ñ'] = 'N', ['Œ'] = 'OE', ['Æ'] = 'AE' }

-- a file name with no space or special character (app files accept nothing else)
local function file_name(t)
  local base = t.title
  if t.author then base = t.author .. ' - ' .. base end
  base = base:gsub('[\xC3\xC5][\x80-\xBF]', function(c) return ACCENTS[c] or '' end)
  base = base:gsub('[\x80-\xFF]', ''):gsub('[^%w%-]+', '_'):gsub('^_+', ''):gsub('_+$', '')
  if #base > 60 then base = base:sub(1, 60):gsub('_+$', '') end
  if base == '' then base = 'book' end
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

-- fetched.txt: the ids of the books already fetched, one a line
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

-- The card folders a book may go to, best first. An app only sees its own folder
-- (AppFiles/<app>) and those ctx.files:folder opens for it (permission "folders", API 2.31).
-- Only "Public" is documented by the community; "Pushed Books" works on API 2.41.
local DEST_FOLDERS = { 'Pushed Books', 'Public' }

local function dest_folder()
  for i = 1, #DEST_FOLDERS do
    local name = DEST_FOLDERS[i]
    local ok, f = pcall(function() return ctx.files:folder(name) end)
    if ok and f then return f, name end
  end
  return nil
end

-- Moves the book from the app's folder to a card folder, 64 KB at a time (an app cannot read
-- more per call, nor hold the whole book in memory).
-- done(path) when moved, done(nil, reason) when the book stays in the app's folder.
local function move_to_folder(t, done)
  local dest, dname = dest_folder()
  if not dest then done(nil, tr('no_folder')); return end
  local oks, total = pcall(function() return ctx.files:size(t.file) end)
  total = oks and tonumber(total) or nil
  if not total or total <= 0 then done(nil, tr('size_unknown')); return end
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
    if not okr or type(chunk) ~= 'string' or #chunk == 0 then stop(nil, tr('read_failed')); return end
    local okw, r, e = pcall(function()
      if pos == 0 then return dest:write(name, chunk) end
      return dest:append(name, chunk)
    end)
    if not okw or not r then
      stop(nil, tr('write_refused', dname, tostring((not okw and r) or e or '?')))
      return
    end
    pos = pos + #chunk
    if pos >= total then
      local okz, size = pcall(function() return dest:size(name) end)
      if okz and tonumber(size) == total then
        pcall(function() ctx.files:remove(t.file) end)
        stop(dname .. '/' .. name)
      else
        stop(nil, tr('copy_incomplete', dname))
      end
      return
    end
    busy, busy_since = tr('copying', dname) .. ' ' .. (pos * 100 // total) .. ' %', now_ms()
    refresh()
    local oka, h = pcall(function() return ctx:after(30, step) end)
    if not (oka and h) then step() end
  end
  busy, busy_since, busy_timeout = tr('copying', dname), now_ms(), 120000
  step()
end

local function load_library()
  status = nil
  api('GET', '/api/activity/snapshot', nil, tr('reading_books'), 30000, function(data, err)
    if not data then status = err; screen = 'library'; return end
    local all, seen = {}, {}
    collect_tasks(val(data.status) or data, all, seen)
    -- the history: downloads dismissed from the activity list
    api('GET', '/api/activity/history?limit=50', nil, tr('reading_history'), 30000, function(rows)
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
      status = #library == 0 and tr('no_library') or nil
    end)
  end)
end

-- a size such as "6.0 MB" in megabytes, or nil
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
  api('GET', '/api/localdownload?id=' .. urlencode(t.id), nil, tr('fetching'), 60000, function(data, err)
    if not data then
      pcall(function() ctx.files:remove(t.file) end)     -- no half-written file
      status = err
      mark_library()
      return
    end
    remember_fetched(t.id)
    mark_library()
    move_to_folder(t, function(where, why)
      pcall(function() ctx.dialog:toast(tr('saved_toast')) end)
      if where then
        status = tr('saved', where)
      else
        status = tr('saved_not_moved', files_folder() .. '/' .. t.file, tostring(why))
      end
    end)
  end, t.file)
end

local function confirm_fetch(t)
  local mb = size_mb(t.size)
  if mb and mb > 8 then status = tr('too_big', t.size); return end
  local line = (t.format or '?'):upper() .. (t.size and (' · ' .. t.size) or '')
  local ok = pcall(function()
    ctx.dialog:confirm({ title = tr(t.here and 'fetch_again_q' or 'fetch_q'), text = t.title .. '\n' .. line },
      function(_, yes)
        if yes then fetch_book(t) end
        refresh()
      end)
  end)
  if not ok then fetch_book(t) end
end

------------------------------------------------------------------ settings

local function edit_setting(key, title)
  pcall(function()
    ctx.input:text({ title = title, text = cfg[key], max_bytes = 256 }, function(_, v)
      v = trim(v or '')
      if key == 'url' then v = normalize_url(v) end
      if key == 'pass' and v == '' then refresh(); return end   -- empty: keep the old one
      cfg[key] = v
      jar = {}; save_jar()
      sources = nil                                              -- another server, other sources
      save_cfg()
      status = nil
      refresh()
    end)
  end)
end

local LANG_NEXT = { [''] = 'fr', fr = 'en', en = 'ja', ja = 'zh', zh = '' }

local function lang_label()
  if BOOK_LANGS[cfg.lang] then return tr('lang_' .. cfg.lang) end
  return tr('lang_server')
end

local function next_lang()
  cfg.lang = LANG_NEXT[cfg.lang] or ''
  save_cfg()
  status = nil
end

local function ui_label()
  if cfg.ui == '' then return tr('ui_auto') end
  return UI_NAMES[cfg.ui] or cfg.ui
end

local function next_ui()
  local at = 1
  for i = 1, #UI_ORDER do if UI_ORDER[i] == cfg.ui then at = i end end
  cfg.ui = UI_ORDER[at % #UI_ORDER + 1]
  save_cfg()
  pick_ui()
  status = nil
end

local function test_login()
  status = nil
  login(function(ok, why)
    if not ok then status = why; return end
    request('GET', '/api/auth/check', nil, tr('checking'), 30000, function(data, err)
      if not data then status = tr('check_failed', tostring(err))
      elseif val(data.authenticated) == true then status = tr('signed_in_as', str(data.username) or cfg.user)
      else status = tr('not_recognized') end
    end)
  end)
end

------------------------------------------------------------------ drawing

local M = 16                              -- margin
local HEAD = 60                           -- header height
local ROW_H = 92
local FOOT = 150                          -- bottom of the screen: paging and message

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

-- reserve: width kept free on the right for a button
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

-- a paged list: row(item) gives up to three lines of text, on_tap(item) reacts to a tap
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
    if page > 1 then button(M, y, bw, 48, tr('prev'), function() set_page(page - 1) end) end
    local s = page .. ' / ' .. pages
    text((W - width('medium', s)) // 2, y + 12, s, 'medium')
    if page < pages then button(W - M - bw, y, bw, 48, tr('next'), function() set_page(page + 1) end) end
  end
end

local function draw_home()
  header('Shelfmark')
  local y = HEAD + 30
  g:rect(M, y, W - 2 * M, 64)
  g:rect(M + 2, y + 2, W - 2 * M - 4, 60)
  text(M + 14, y + 20, fit(query ~= '' and query or tr('search_hint'), 'medium', W - 2 * M - 28), 'medium')
  hit(M, y, W - 2 * M, 64, ask_search)
  y = y + 100
  if #books > 0 then
    button(M, y, W - 2 * M, 60, tr('last_results', #books), go('books'))
    y = y + 80
  end
  button(M, y, W - 2 * M, 60, tr('library'), load_library)
  y = y + 80
  button(M, y, W - 2 * M, 60, tr('queue'), load_queue)
  y = y + 80
  button(M, y, W - 2 * M, 60, tr('settings'), go('settings'))
  if cfg.url == '' then
    local lines = wrap(tr('first_run'), 'small', W - 2 * M, 3)
    for i = 1, #lines do text(M, y + 90 + (i - 1) * 22, lines[i], 'small') end
  end
end

local function draw_books()
  header(query, go('home'))
  list(books, book_page, function(b)
    local shown = book_title(b)
    local l2 = b.authors or tr('unknown_author')
    if b.year then l2 = l2 .. ' · ' .. num(b.year) end
    local l3 = b.series_name and tr('series', b.series_name) or b.subtitle
    if shown ~= b.title then l3 = tr('original_title', b.title) end
    return shown, l2, l3
  end, open_book, function(p) book_page = p end)
end

local function draw_releases()
  local src = sources and sources[source_idx]
  local many = sources and #sources > 1
  header(cur_book and book_title(cur_book) or tr('sources_title'), go('books'), src and 170 or 0)
  if src then
    -- the source being searched; a tap moves on to the next one
    button(W - M - 160, 10, 160, 40, src.label .. (many and ' >' or ''), next_source, 'small')
  end
  list(releases, rel_page, function(r)
    local parts = { (str(r.format) or '?'):upper() }
    if str(r.size) then parts[#parts + 1] = str(r.size) end
    if str(r.language) then parts[#parts + 1] = str(r.language) end
    if tonumber(val(r.seeders)) then parts[#parts + 1] = tr('seeders', num(val(r.seeders))) end
    return str(r.title) or tr('untitled'), table.concat(parts, ' · '), str(r.indexer) or str(r.source)
  end, confirm_release, function(p) rel_page = p end)
end

local function draw_queue()
  header(tr('queue_title'), go('home'), 160)
  list(tasks, task_page, function(t)
    local l2 = status_label(t.status)
    if t.status == 'downloading' and t.progress then l2 = l2 .. ' ' .. math.floor(t.progress) .. ' %' end
    if t.format then l2 = l2 .. ' · ' .. t.format:upper() end
    if t.size then l2 = l2 .. ' · ' .. t.size end
    return t.title, l2, t.message or t.author
  end, nil, function(p) task_page = p end)
  button(W - M - 150, 10, 150, 40, tr('refresh'), load_queue, 'small')
end

local function draw_library()
  header(tr('library'), go('home'))
  list(library, lib_page, function(t)
    local parts = {}
    if t.author then parts[#parts + 1] = t.author end
    if t.format then parts[#parts + 1] = t.format:upper() end
    if t.size then parts[#parts + 1] = t.size end
    return t.title, table.concat(parts, ' · '), tr(t.here and 'on_reader' or 'tap_fetch')
  end, confirm_fetch, function(p) lib_page = p end)
end

local function draw_settings()
  header(tr('settings'), go('home'))
  local y = HEAD + 14
  local function row(label, value, key, title)
    text(M, y, label, 'small')
    g:rect(M, y + 24, W - 2 * M, 48)
    text(M + 12, y + 36, fit(value ~= '' and value or tr('empty'), 'medium', W - 2 * M - 24), 'medium')
    hit(M, y + 24, W - 2 * M, 48, function() edit_setting(key, title) end)
    y = y + 86
  end
  local function choice(label, value, fn)
    text(M, y, label, 'small')
    button(M, y + 24, W - 2 * M, 48, value, fn)
    y = y + 86
  end
  row(tr('server_address'), cfg.url, 'url', tr('url_prompt'))
  row(tr('username'), cfg.user, 'user', tr('user_prompt'))
  row(tr('password'), cfg.pass ~= '' and '••••••••' or '', 'pass', tr('pass_prompt'))
  choice(tr('book_lang'), lang_label(), next_lang)
  choice(tr('ui_lang'), ui_label(), next_ui)
  button(M, y + 6, W - 2 * M, 56, tr('test_login'), test_login)
  local api_v = ''
  pcall(function() api_v = ' · API ' .. tostring(ctx.api.major) .. '.' .. tostring(ctx.api.minor) end)
  text(M, y + 76, tr('version', VERSION) .. api_v, 'small')
end

local DRAW = { home = draw_home, books = draw_books, releases = draw_releases, queue = draw_queue,
               library = draw_library, settings = draw_settings }

function on_draw(_, canvas)
  if canvas then g = canvas end
  if not g then return end
  sync_screen()
  hits = {}
  g:clear(0)
  local ok, e = pcall(DRAW[screen] or draw_home)
  if not ok then status = tr('draw_error', tostring(e)) end
  pcall(footer_message)
end

------------------------------------------------------------------ input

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
    -- a request that never answered must not lock the app
    local t = now_ms()
    if t and busy_since and t - busy_since > (busy_timeout or 30000) + 10000 then
      busy, busy_since, status = nil, nil, tr('server_silent')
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
        -- Back acts on its release; on the home screen it is left to the host (offers to exit)
        if ph ~= nil and ph ~= 'up' then return end
        if BACK[screen] then screen, status = BACK[screen], nil else handled = false end
        return
      end
      -- side buttons send more than one event a press: ignore releases and quick repeats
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
  if not ok then status = tr('error', tostring(e)) end
  refresh()
  return handled
end

function on_load()
  pcall(sync_screen)
  pcall(load_cfg)
  pcall(pick_ui)
  if cfg.url == '' then screen = 'settings' end
end

function on_resume() refresh() end

function on_leave()
  pcall(function() ctx.net:keep_wifi(1) end)             -- let Wi-Fi go down
end
