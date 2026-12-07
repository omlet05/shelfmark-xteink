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

local VERSION = '0.6.0'
local W, H = 480, 800
local g                                   -- the canvas, handed to on_draw

-- lang: language of the books searched: '' (server setting), 'fr' or 'en'
-- ui:   interface language: '' (follow the system) or a key of TEXT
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

-- Each language is one block of key=value lines, parsed only when it is used: with this many
-- languages, a table per language would take too much of the app's 1 MB of memory.
-- To add a language: copy the `en` block under a new language code, translate the values and
-- add the code to UI_ORDER and its name to LANG_NAMES. Missing keys fall back to English.
-- {1}, {2} are placeholders.
local TEXT = {
  en = [==[
no_server=No server address: open Settings.
req_prepare=Could not build the request.
no_response=No response from the server.
no_response_why=No response: {1}
network_down=network unavailable
http_error=HTTP error {1}
error=Error: {1}
draw_error=Display error: {1}
server_silent=The server is not responding.
signing_in=Signing in…
missing_creds=Username or password missing: open Settings.
login_refused=Sign-in refused: {1}
no_cookie=Signed in, but no session cookie was received (headers: {1}).
none=none
session_refused=Session refused after sign-in: the reader does not send the cookie back.
searching=Searching…
no_books=No book found.
search_prompt=Title, author…
reading_config=Reading configuration…
reading_sources=Reading sources…
searching_on=Searching {1}…
all_sources=all sources
no_release=Nothing found for this book on this source.
queueing=Adding to the queue…
queued=Added to the queue
download_q=Download?
reading_queue=Reading the queue…
queue_empty=The queue is empty.
reading_books=Reading books…
reading_history=Reading history…
no_library=No downloaded book is available on the server.
fetching=Downloading to the reader…
saved_toast=Book saved
saved=Saved: {1}
saved_not_moved=Saved: {1} (not moved: {2}).
too_big=Too large to fetch here ({1}, 8 MB limit): use an OPDS catalog.
fetch_q=Fetch to the reader?
fetch_again_q=Fetch again?
save_failed=Could not save: {1}
over_limit=file too large for the reader (over 8 MB)
not_saved=not saved
no_folder=no card folder available
size_unknown=file size unknown
read_failed=could not read the file
write_refused=write refused in {1} ({2})
copy_incomplete=incomplete copy in {1}
copying=Copying to {1}…
search_hint=Search for a book…
last_results=Last results ({1})
library=Downloaded books
queue=Download queue
queue_title=Queue
settings=Settings
first_run=Start by entering the server address and your account in Settings.
prev=Prev
next=Next
unknown_author=Unknown author
series=Series: {1}
original_title=Original title: {1}
untitled=(untitled)
seeders={1} seeders
sources_title=Sources
refresh=Refresh
on_reader=Already on the reader
tap_fetch=Tap to fetch
server_address=Server address
username=Username
password=Password
empty=(empty — tap to enter)
url_prompt=Address (https://…)
user_prompt=Shelfmark username
pass_prompt=Shelfmark password
book_lang=Language of the books searched
ui_lang=Interface language
lang_server=Server setting
ui_auto=Automatic (system)
test_login=Test connection
version=Version {1}
checking=Checking…
check_failed=Check failed: {1}
signed_in_as=Signed in as {1}.
not_recognized=The server does not recognise the session: the reader does not send the cookie back.
st_queued=queued
st_resolving=preparing
st_locating=locating the file
st_downloading=downloading
st_complete=done
st_error=failed
st_cancelled=cancelled
]==],
  fr = [==[
no_server=Aucune adresse de serveur : ouvre Réglages.
req_prepare=Impossible de préparer la requête.
no_response=Pas de réponse du serveur.
no_response_why=Pas de réponse : {1}
network_down=réseau indisponible
http_error=Erreur HTTP {1}
error=Erreur : {1}
draw_error=Erreur d'affichage : {1}
server_silent=Le serveur ne répond pas.
signing_in=Connexion…
missing_creds=Identifiant ou mot de passe manquant : ouvre Réglages.
login_refused=Connexion refusée : {1}
no_cookie=Connecté, mais aucun cookie de session reçu (en-têtes : {1}).
none=aucun
session_refused=Session refusée après connexion : le cookie n'est pas renvoyé par la liseuse.
searching=Recherche…
no_books=Aucun livre trouvé.
search_prompt=Titre, auteur…
reading_config=Lecture de la configuration…
reading_sources=Lecture des sources…
searching_on=Recherche sur {1}…
all_sources=toutes les sources
no_release=Rien trouvé pour ce livre sur cette source.
queueing=Mise en file…
queued=Ajouté à la file
download_q=Télécharger ?
reading_queue=Lecture de la file…
queue_empty=La file est vide.
reading_books=Lecture des livres…
reading_history=Lecture de l'historique…
no_library=Aucun livre téléchargé disponible sur le serveur.
fetching=Téléchargement sur la liseuse…
saved_toast=Livre enregistré
saved=Enregistré : {1}
saved_not_moved=Enregistré : {1} (pas déplacé : {2}).
too_big=Trop gros pour être récupéré ici ({1}, limite 8 Mo) : passe par un catalogue OPDS.
fetch_q=Récupérer sur la liseuse ?
fetch_again_q=Récupérer à nouveau ?
save_failed=Enregistrement impossible : {1}
over_limit=fichier trop gros pour la liseuse (plus de 8 Mo)
not_saved=non enregistré
no_folder=aucun dossier de la carte accessible
size_unknown=taille du fichier inconnue
read_failed=lecture impossible
write_refused=écriture refusée dans {1} ({2})
copy_incomplete=copie incomplète dans {1}
copying=Copie vers {1}…
search_hint=Rechercher un livre…
last_results=Derniers résultats ({1})
library=Livres téléchargés
queue=File de téléchargement
queue_title=File
settings=Réglages
first_run=Commence par indiquer l'adresse du serveur et ton compte dans Réglages.
prev=Préc.
next=Suiv.
unknown_author=Auteur inconnu
series=Série : {1}
original_title=Titre original : {1}
untitled=(sans titre)
seeders={1} seeders
sources_title=Sources
refresh=Actualiser
on_reader=Déjà sur la liseuse
tap_fetch=Toucher pour récupérer
server_address=Adresse du serveur
username=Identifiant
password=Mot de passe
empty=(vide — toucher pour saisir)
url_prompt=Adresse (https://…)
user_prompt=Identifiant Shelfmark
pass_prompt=Mot de passe Shelfmark
book_lang=Langue des livres recherchés
ui_lang=Langue de l'interface
lang_server=Réglage du serveur
ui_auto=Automatique (système)
test_login=Tester la connexion
version=Version {1}
checking=Vérification…
check_failed=Vérification impossible : {1}
signed_in_as=Connecté en tant que {1}.
not_recognized=Le serveur ne reconnaît pas la session : le cookie n'est pas renvoyé par la liseuse.
st_queued=en attente
st_resolving=préparation
st_locating=recherche du fichier
st_downloading=téléchargement
st_complete=terminé
st_error=échec
st_cancelled=annulé
]==],
  de = [==[
no_server=Keine Serveradresse: Einstellungen öffnen.
req_prepare=Die Anfrage konnte nicht erstellt werden.
no_response=Keine Antwort vom Server.
no_response_why=Keine Antwort: {1}
network_down=Netzwerk nicht verfügbar
http_error=HTTP-Fehler {1}
error=Fehler: {1}
draw_error=Anzeigefehler: {1}
server_silent=Der Server antwortet nicht.
signing_in=Anmeldung…
missing_creds=Benutzername oder Passwort fehlt: Einstellungen öffnen.
login_refused=Anmeldung abgelehnt: {1}
no_cookie=Angemeldet, aber kein Sitzungs-Cookie erhalten (Header: {1}).
none=keine
session_refused=Sitzung nach der Anmeldung abgelehnt: Der Reader sendet das Cookie nicht zurück.
searching=Suche…
no_books=Kein Buch gefunden.
search_prompt=Titel, Autor…
reading_config=Konfiguration wird gelesen…
reading_sources=Quellen werden gelesen…
searching_on=Suche auf {1}…
all_sources=alle Quellen
no_release=Für dieses Buch wurde auf dieser Quelle nichts gefunden.
queueing=Wird zur Warteschlange hinzugefügt…
queued=Zur Warteschlange hinzugefügt
download_q=Herunterladen?
reading_queue=Warteschlange wird gelesen…
queue_empty=Die Warteschlange ist leer.
reading_books=Bücher werden gelesen…
reading_history=Verlauf wird gelesen…
no_library=Auf dem Server ist kein heruntergeladenes Buch verfügbar.
fetching=Wird auf den Reader geladen…
saved_toast=Buch gespeichert
saved=Gespeichert: {1}
saved_not_moved=Gespeichert: {1} (nicht verschoben: {2}).
too_big=Zu groß zum Abrufen ({1}, Limit 8 MB): OPDS-Katalog verwenden.
fetch_q=Auf den Reader laden?
fetch_again_q=Erneut laden?
save_failed=Speichern fehlgeschlagen: {1}
over_limit=Datei zu groß für den Reader (über 8 MB)
not_saved=nicht gespeichert
no_folder=kein Kartenordner verfügbar
size_unknown=Dateigröße unbekannt
read_failed=Datei konnte nicht gelesen werden
write_refused=Schreiben in {1} abgelehnt ({2})
copy_incomplete=unvollständige Kopie in {1}
copying=Kopieren nach {1}…
search_hint=Buch suchen…
last_results=Letzte Ergebnisse ({1})
library=Heruntergeladene Bücher
queue=Download-Warteschlange
queue_title=Warteschlange
settings=Einstellungen
first_run=Zuerst Serveradresse und Konto in den Einstellungen eingeben.
prev=Zurück
next=Weiter
unknown_author=Unbekannter Autor
series=Reihe: {1}
original_title=Originaltitel: {1}
untitled=(ohne Titel)
seeders={1} Seeder
sources_title=Quellen
refresh=Aktualisieren
on_reader=Bereits auf dem Reader
tap_fetch=Zum Laden tippen
server_address=Serveradresse
username=Benutzername
password=Passwort
empty=(leer — zum Eingeben tippen)
url_prompt=Adresse (https://…)
user_prompt=Shelfmark-Benutzername
pass_prompt=Shelfmark-Passwort
book_lang=Sprache der gesuchten Bücher
ui_lang=Sprache der Oberfläche
lang_server=Servereinstellung
ui_auto=Automatisch (System)
test_login=Verbindung testen
version=Version {1}
checking=Prüfung…
check_failed=Prüfung fehlgeschlagen: {1}
signed_in_as=Angemeldet als {1}.
not_recognized=Der Server erkennt die Sitzung nicht: Der Reader sendet das Cookie nicht zurück.
st_queued=wartet
st_resolving=Vorbereitung
st_locating=Datei wird gesucht
st_downloading=wird geladen
st_complete=fertig
st_error=fehlgeschlagen
st_cancelled=abgebrochen
]==],
  es = [==[
no_server=Falta la dirección del servidor: abre Ajustes.
req_prepare=No se pudo preparar la solicitud.
no_response=El servidor no responde.
no_response_why=Sin respuesta: {1}
network_down=red no disponible
http_error=Error HTTP {1}
error=Error: {1}
draw_error=Error de pantalla: {1}
server_silent=El servidor no responde.
signing_in=Iniciando sesión…
missing_creds=Falta el usuario o la contraseña: abre Ajustes.
login_refused=Inicio de sesión rechazado: {1}
no_cookie=Sesión iniciada, pero no se recibió la cookie de sesión (cabeceras: {1}).
none=ninguna
session_refused=Sesión rechazada tras iniciar: el lector no devuelve la cookie.
searching=Buscando…
no_books=No se encontró ningún libro.
search_prompt=Título, autor…
reading_config=Leyendo la configuración…
reading_sources=Leyendo las fuentes…
searching_on=Buscando en {1}…
all_sources=todas las fuentes
no_release=No se encontró nada para este libro en esta fuente.
queueing=Añadiendo a la cola…
queued=Añadido a la cola
download_q=¿Descargar?
reading_queue=Leyendo la cola…
queue_empty=La cola está vacía.
reading_books=Leyendo los libros…
reading_history=Leyendo el historial…
no_library=No hay libros descargados disponibles en el servidor.
fetching=Descargando al lector…
saved_toast=Libro guardado
saved=Guardado: {1}
saved_not_moved=Guardado: {1} (no movido: {2}).
too_big=Demasiado grande para traerlo aquí ({1}, límite 8 MB): usa un catálogo OPDS.
fetch_q=¿Traer al lector?
fetch_again_q=¿Traer de nuevo?
save_failed=No se pudo guardar: {1}
over_limit=archivo demasiado grande para el lector (más de 8 MB)
not_saved=no guardado
no_folder=ninguna carpeta de la tarjeta disponible
size_unknown=tamaño del archivo desconocido
read_failed=no se pudo leer el archivo
write_refused=escritura rechazada en {1} ({2})
copy_incomplete=copia incompleta en {1}
copying=Copiando a {1}…
search_hint=Buscar un libro…
last_results=Últimos resultados ({1})
library=Libros descargados
queue=Cola de descargas
queue_title=Cola
settings=Ajustes
first_run=Empieza indicando la dirección del servidor y tu cuenta en Ajustes.
prev=Ant.
next=Sig.
unknown_author=Autor desconocido
series=Serie: {1}
original_title=Título original: {1}
untitled=(sin título)
seeders={1} seeders
sources_title=Fuentes
refresh=Actualizar
on_reader=Ya está en el lector
tap_fetch=Toca para traerlo
server_address=Dirección del servidor
username=Usuario
password=Contraseña
empty=(vacío — toca para escribir)
url_prompt=Dirección (https://…)
user_prompt=Usuario de Shelfmark
pass_prompt=Contraseña de Shelfmark
book_lang=Idioma de los libros buscados
ui_lang=Idioma de la interfaz
lang_server=Ajuste del servidor
ui_auto=Automático (sistema)
test_login=Probar la conexión
version=Versión {1}
checking=Comprobando…
check_failed=Comprobación fallida: {1}
signed_in_as=Sesión iniciada como {1}.
not_recognized=El servidor no reconoce la sesión: el lector no devuelve la cookie.
st_queued=en cola
st_resolving=preparando
st_locating=buscando el archivo
st_downloading=descargando
st_complete=terminado
st_error=error
st_cancelled=cancelado
]==],
  it = [==[
no_server=Nessun indirizzo del server: apri Impostazioni.
req_prepare=Impossibile preparare la richiesta.
no_response=Nessuna risposta dal server.
no_response_why=Nessuna risposta: {1}
network_down=rete non disponibile
http_error=Errore HTTP {1}
error=Errore: {1}
draw_error=Errore di visualizzazione: {1}
server_silent=Il server non risponde.
signing_in=Accesso…
missing_creds=Nome utente o password mancante: apri Impostazioni.
login_refused=Accesso rifiutato: {1}
no_cookie=Accesso eseguito, ma nessun cookie di sessione ricevuto (intestazioni: {1}).
none=nessuna
session_refused=Sessione rifiutata dopo l'accesso: il lettore non rimanda il cookie.
searching=Ricerca…
no_books=Nessun libro trovato.
search_prompt=Titolo, autore…
reading_config=Lettura della configurazione…
reading_sources=Lettura delle fonti…
searching_on=Ricerca su {1}…
all_sources=tutte le fonti
no_release=Niente trovato per questo libro su questa fonte.
queueing=Aggiunta alla coda…
queued=Aggiunto alla coda
download_q=Scaricare?
reading_queue=Lettura della coda…
queue_empty=La coda è vuota.
reading_books=Lettura dei libri…
reading_history=Lettura della cronologia…
no_library=Nessun libro scaricato disponibile sul server.
fetching=Download sul lettore…
saved_toast=Libro salvato
saved=Salvato: {1}
saved_not_moved=Salvato: {1} (non spostato: {2}).
too_big=Troppo grande da recuperare qui ({1}, limite 8 MB): usa un catalogo OPDS.
fetch_q=Recuperare sul lettore?
fetch_again_q=Recuperare di nuovo?
save_failed=Salvataggio non riuscito: {1}
over_limit=file troppo grande per il lettore (oltre 8 MB)
not_saved=non salvato
no_folder=nessuna cartella della scheda disponibile
size_unknown=dimensione del file sconosciuta
read_failed=impossibile leggere il file
write_refused=scrittura rifiutata in {1} ({2})
copy_incomplete=copia incompleta in {1}
copying=Copia in {1}…
search_hint=Cerca un libro…
last_results=Ultimi risultati ({1})
library=Libri scaricati
queue=Coda di download
queue_title=Coda
settings=Impostazioni
first_run=Inizia indicando l'indirizzo del server e il tuo account in Impostazioni.
prev=Prec.
next=Succ.
unknown_author=Autore sconosciuto
series=Serie: {1}
original_title=Titolo originale: {1}
untitled=(senza titolo)
seeders={1} seeder
sources_title=Fonti
refresh=Aggiorna
on_reader=Già sul lettore
tap_fetch=Tocca per recuperare
server_address=Indirizzo del server
username=Nome utente
password=Password
empty=(vuoto — tocca per inserire)
url_prompt=Indirizzo (https://…)
user_prompt=Nome utente Shelfmark
pass_prompt=Password Shelfmark
book_lang=Lingua dei libri cercati
ui_lang=Lingua dell'interfaccia
lang_server=Impostazione del server
ui_auto=Automatica (sistema)
test_login=Prova la connessione
version=Versione {1}
checking=Verifica…
check_failed=Verifica non riuscita: {1}
signed_in_as=Accesso eseguito come {1}.
not_recognized=Il server non riconosce la sessione: il lettore non rimanda il cookie.
st_queued=in coda
st_resolving=preparazione
st_locating=ricerca del file
st_downloading=download
st_complete=completato
st_error=errore
st_cancelled=annullato
]==],
  pt = [==[
no_server=Sem endereço do servidor: abra as Definições.
req_prepare=Não foi possível preparar o pedido.
no_response=Sem resposta do servidor.
no_response_why=Sem resposta: {1}
network_down=rede indisponível
http_error=Erro HTTP {1}
error=Erro: {1}
draw_error=Erro de ecrã: {1}
server_silent=O servidor não responde.
signing_in=A iniciar sessão…
missing_creds=Falta o utilizador ou a palavra-passe: abra as Definições.
login_refused=Início de sessão recusado: {1}
no_cookie=Sessão iniciada, mas nenhum cookie de sessão recebido (cabeçalhos: {1}).
none=nenhum
session_refused=Sessão recusada após o início: o leitor não devolve o cookie.
searching=A pesquisar…
no_books=Nenhum livro encontrado.
search_prompt=Título, autor…
reading_config=A ler a configuração…
reading_sources=A ler as fontes…
searching_on=A pesquisar em {1}…
all_sources=todas as fontes
no_release=Nada encontrado para este livro nesta fonte.
queueing=A adicionar à fila…
queued=Adicionado à fila
download_q=Transferir?
reading_queue=A ler a fila…
queue_empty=A fila está vazia.
reading_books=A ler os livros…
reading_history=A ler o histórico…
no_library=Nenhum livro transferido disponível no servidor.
fetching=A transferir para o leitor…
saved_toast=Livro guardado
saved=Guardado: {1}
saved_not_moved=Guardado: {1} (não movido: {2}).
too_big=Demasiado grande para obter aqui ({1}, limite 8 MB): use um catálogo OPDS.
fetch_q=Obter para o leitor?
fetch_again_q=Obter novamente?
save_failed=Não foi possível guardar: {1}
over_limit=ficheiro demasiado grande para o leitor (mais de 8 MB)
not_saved=não guardado
no_folder=nenhuma pasta do cartão disponível
size_unknown=tamanho do ficheiro desconhecido
read_failed=não foi possível ler o ficheiro
write_refused=escrita recusada em {1} ({2})
copy_incomplete=cópia incompleta em {1}
copying=A copiar para {1}…
search_hint=Pesquisar um livro…
last_results=Últimos resultados ({1})
library=Livros transferidos
queue=Fila de transferências
queue_title=Fila
settings=Definições
first_run=Comece por indicar o endereço do servidor e a sua conta nas Definições.
prev=Ant.
next=Seg.
unknown_author=Autor desconhecido
series=Série: {1}
original_title=Título original: {1}
untitled=(sem título)
seeders={1} seeders
sources_title=Fontes
refresh=Atualizar
on_reader=Já está no leitor
tap_fetch=Toque para obter
server_address=Endereço do servidor
username=Utilizador
password=Palavra-passe
empty=(vazio — toque para escrever)
url_prompt=Endereço (https://…)
user_prompt=Utilizador do Shelfmark
pass_prompt=Palavra-passe do Shelfmark
book_lang=Idioma dos livros pesquisados
ui_lang=Idioma da interface
lang_server=Definição do servidor
ui_auto=Automático (sistema)
test_login=Testar a ligação
version=Versão {1}
checking=A verificar…
check_failed=Verificação falhou: {1}
signed_in_as=Sessão iniciada como {1}.
not_recognized=O servidor não reconhece a sessão: o leitor não devolve o cookie.
st_queued=em fila
st_resolving=a preparar
st_locating=a localizar o ficheiro
st_downloading=a transferir
st_complete=concluído
st_error=falhou
st_cancelled=cancelado
]==],
  nl = [==[
no_server=Geen serveradres: open Instellingen.
req_prepare=Het verzoek kon niet worden opgesteld.
no_response=Geen antwoord van de server.
no_response_why=Geen antwoord: {1}
network_down=netwerk niet beschikbaar
http_error=HTTP-fout {1}
error=Fout: {1}
draw_error=Weergavefout: {1}
server_silent=De server reageert niet.
signing_in=Aanmelden…
missing_creds=Gebruikersnaam of wachtwoord ontbreekt: open Instellingen.
login_refused=Aanmelden geweigerd: {1}
no_cookie=Aangemeld, maar geen sessiecookie ontvangen (headers: {1}).
none=geen
session_refused=Sessie geweigerd na het aanmelden: de e-reader stuurt de cookie niet terug.
searching=Zoeken…
no_books=Geen boek gevonden.
search_prompt=Titel, auteur…
reading_config=Configuratie lezen…
reading_sources=Bronnen lezen…
searching_on=Zoeken op {1}…
all_sources=alle bronnen
no_release=Niets gevonden voor dit boek op deze bron.
queueing=Toevoegen aan de wachtrij…
queued=Toegevoegd aan de wachtrij
download_q=Downloaden?
reading_queue=Wachtrij lezen…
queue_empty=De wachtrij is leeg.
reading_books=Boeken lezen…
reading_history=Geschiedenis lezen…
no_library=Geen gedownload boek beschikbaar op de server.
fetching=Downloaden naar de e-reader…
saved_toast=Boek opgeslagen
saved=Opgeslagen: {1}
saved_not_moved=Opgeslagen: {1} (niet verplaatst: {2}).
too_big=Te groot om hier op te halen ({1}, limiet 8 MB): gebruik een OPDS-catalogus.
fetch_q=Ophalen naar de e-reader?
fetch_again_q=Opnieuw ophalen?
save_failed=Opslaan mislukt: {1}
over_limit=bestand te groot voor de e-reader (meer dan 8 MB)
not_saved=niet opgeslagen
no_folder=geen map op de kaart beschikbaar
size_unknown=bestandsgrootte onbekend
read_failed=bestand kon niet worden gelezen
write_refused=schrijven geweigerd in {1} ({2})
copy_incomplete=onvolledige kopie in {1}
copying=Kopiëren naar {1}…
search_hint=Zoek een boek…
last_results=Laatste resultaten ({1})
library=Gedownloade boeken
queue=Downloadwachtrij
queue_title=Wachtrij
settings=Instellingen
first_run=Vul eerst het serveradres en je account in bij Instellingen.
prev=Vorige
next=Volgende
unknown_author=Onbekende auteur
series=Reeks: {1}
original_title=Oorspronkelijke titel: {1}
untitled=(zonder titel)
seeders={1} seeders
sources_title=Bronnen
refresh=Vernieuwen
on_reader=Staat al op de e-reader
tap_fetch=Tik om op te halen
server_address=Serveradres
username=Gebruikersnaam
password=Wachtwoord
empty=(leeg — tik om in te vullen)
url_prompt=Adres (https://…)
user_prompt=Shelfmark-gebruikersnaam
pass_prompt=Shelfmark-wachtwoord
book_lang=Taal van de gezochte boeken
ui_lang=Taal van de interface
lang_server=Serverinstelling
ui_auto=Automatisch (systeem)
test_login=Verbinding testen
version=Versie {1}
checking=Controleren…
check_failed=Controle mislukt: {1}
signed_in_as=Aangemeld als {1}.
not_recognized=De server herkent de sessie niet: de e-reader stuurt de cookie niet terug.
st_queued=in wachtrij
st_resolving=voorbereiden
st_locating=bestand zoeken
st_downloading=downloaden
st_complete=klaar
st_error=mislukt
st_cancelled=geannuleerd
]==],
  pl = [==[
no_server=Brak adresu serwera: otwórz Ustawienia.
req_prepare=Nie udało się przygotować żądania.
no_response=Brak odpowiedzi serwera.
no_response_why=Brak odpowiedzi: {1}
network_down=sieć niedostępna
http_error=Błąd HTTP {1}
error=Błąd: {1}
draw_error=Błąd wyświetlania: {1}
server_silent=Serwer nie odpowiada.
signing_in=Logowanie…
missing_creds=Brak nazwy użytkownika lub hasła: otwórz Ustawienia.
login_refused=Logowanie odrzucone: {1}
no_cookie=Zalogowano, ale nie otrzymano ciasteczka sesji (nagłówki: {1}).
none=brak
session_refused=Sesja odrzucona po zalogowaniu: czytnik nie odsyła ciasteczka.
searching=Szukanie…
no_books=Nie znaleziono książek.
search_prompt=Tytuł, autor…
reading_config=Odczyt konfiguracji…
reading_sources=Odczyt źródeł…
searching_on=Szukanie w {1}…
all_sources=wszystkie źródła
no_release=Nic nie znaleziono dla tej książki w tym źródle.
queueing=Dodawanie do kolejki…
queued=Dodano do kolejki
download_q=Pobrać?
reading_queue=Odczyt kolejki…
queue_empty=Kolejka jest pusta.
reading_books=Odczyt książek…
reading_history=Odczyt historii…
no_library=Na serwerze nie ma pobranych książek.
fetching=Pobieranie na czytnik…
saved_toast=Książka zapisana
saved=Zapisano: {1}
saved_not_moved=Zapisano: {1} (nie przeniesiono: {2}).
too_big=Za duży, aby pobrać tutaj ({1}, limit 8 MB): użyj katalogu OPDS.
fetch_q=Pobrać na czytnik?
fetch_again_q=Pobrać ponownie?
save_failed=Nie udało się zapisać: {1}
over_limit=plik za duży dla czytnika (ponad 8 MB)
not_saved=nie zapisano
no_folder=brak dostępnego folderu na karcie
size_unknown=nieznany rozmiar pliku
read_failed=nie udało się odczytać pliku
write_refused=odmowa zapisu w {1} ({2})
copy_incomplete=niepełna kopia w {1}
copying=Kopiowanie do {1}…
search_hint=Szukaj książki…
last_results=Ostatnie wyniki ({1})
library=Pobrane książki
queue=Kolejka pobierania
queue_title=Kolejka
settings=Ustawienia
first_run=Najpierw podaj adres serwera i swoje konto w Ustawieniach.
prev=Wstecz
next=Dalej
unknown_author=Autor nieznany
series=Seria: {1}
original_title=Tytuł oryginalny: {1}
untitled=(bez tytułu)
seeders=Seedów: {1}
sources_title=Źródła
refresh=Odśwież
on_reader=Już na czytniku
tap_fetch=Dotknij, aby pobrać
server_address=Adres serwera
username=Nazwa użytkownika
password=Hasło
empty=(puste — dotknij, aby wpisać)
url_prompt=Adres (https://…)
user_prompt=Nazwa użytkownika Shelfmark
pass_prompt=Hasło Shelfmark
book_lang=Język szukanych książek
ui_lang=Język interfejsu
lang_server=Ustawienie serwera
ui_auto=Automatycznie (system)
test_login=Sprawdź połączenie
version=Wersja {1}
checking=Sprawdzanie…
check_failed=Sprawdzenie nie powiodło się: {1}
signed_in_as=Zalogowano jako {1}.
not_recognized=Serwer nie rozpoznaje sesji: czytnik nie odsyła ciasteczka.
st_queued=w kolejce
st_resolving=przygotowanie
st_locating=szukanie pliku
st_downloading=pobieranie
st_complete=gotowe
st_error=błąd
st_cancelled=anulowano
]==],
  cs = [==[
no_server=Chybí adresa serveru: otevřete Nastavení.
req_prepare=Požadavek se nepodařilo připravit.
no_response=Server neodpovídá.
no_response_why=Žádná odpověď: {1}
network_down=síť není dostupná
http_error=Chyba HTTP {1}
error=Chyba: {1}
draw_error=Chyba zobrazení: {1}
server_silent=Server neodpovídá.
signing_in=Přihlašování…
missing_creds=Chybí uživatelské jméno nebo heslo: otevřete Nastavení.
login_refused=Přihlášení odmítnuto: {1}
no_cookie=Přihlášeno, ale cookie relace nedorazila (hlavičky: {1}).
none=žádné
session_refused=Relace po přihlášení odmítnuta: čtečka neposílá cookie zpět.
searching=Hledání…
no_books=Žádná kniha nenalezena.
search_prompt=Název, autor…
reading_config=Načítání konfigurace…
reading_sources=Načítání zdrojů…
searching_on=Hledání v {1}…
all_sources=všechny zdroje
no_release=Pro tuto knihu se v tomto zdroji nic nenašlo.
queueing=Přidávání do fronty…
queued=Přidáno do fronty
download_q=Stáhnout?
reading_queue=Načítání fronty…
queue_empty=Fronta je prázdná.
reading_books=Načítání knih…
reading_history=Načítání historie…
no_library=Na serveru není žádná stažená kniha.
fetching=Stahování do čtečky…
saved_toast=Kniha uložena
saved=Uloženo: {1}
saved_not_moved=Uloženo: {1} (nepřesunuto: {2}).
too_big=Příliš velké pro stažení zde ({1}, limit 8 MB): použijte katalog OPDS.
fetch_q=Stáhnout do čtečky?
fetch_again_q=Stáhnout znovu?
save_failed=Uložení se nezdařilo: {1}
over_limit=soubor je pro čtečku příliš velký (přes 8 MB)
not_saved=neuloženo
no_folder=žádná složka na kartě není dostupná
size_unknown=neznámá velikost souboru
read_failed=soubor se nepodařilo přečíst
write_refused=zápis do {1} odmítnut ({2})
copy_incomplete=neúplná kopie v {1}
copying=Kopírování do {1}…
search_hint=Hledat knihu…
last_results=Poslední výsledky ({1})
library=Stažené knihy
queue=Fronta stahování
queue_title=Fronta
settings=Nastavení
first_run=Nejprve zadejte adresu serveru a svůj účet v Nastavení.
prev=Zpět
next=Další
unknown_author=Neznámý autor
series=Série: {1}
original_title=Původní název: {1}
untitled=(bez názvu)
seeders=Seedů: {1}
sources_title=Zdroje
refresh=Obnovit
on_reader=Už je ve čtečce
tap_fetch=Klepnutím stáhnete
server_address=Adresa serveru
username=Uživatelské jméno
password=Heslo
empty=(prázdné — klepnutím zadejte)
url_prompt=Adresa (https://…)
user_prompt=Uživatelské jméno Shelfmark
pass_prompt=Heslo Shelfmark
book_lang=Jazyk hledaných knih
ui_lang=Jazyk rozhraní
lang_server=Nastavení serveru
ui_auto=Automaticky (systém)
test_login=Otestovat připojení
version=Verze {1}
checking=Ověřování…
check_failed=Ověření se nezdařilo: {1}
signed_in_as=Přihlášen jako {1}.
not_recognized=Server relaci nerozpoznal: čtečka neposílá cookie zpět.
st_queued=ve frontě
st_resolving=příprava
st_locating=hledání souboru
st_downloading=stahování
st_complete=hotovo
st_error=chyba
st_cancelled=zrušeno
]==],
  hu = [==[
no_server=Nincs szervercím: nyissa meg a Beállításokat.
req_prepare=A kérést nem sikerült összeállítani.
no_response=A szerver nem válaszol.
no_response_why=Nincs válasz: {1}
network_down=a hálózat nem érhető el
http_error=HTTP-hiba: {1}
error=Hiba: {1}
draw_error=Megjelenítési hiba: {1}
server_silent=A szerver nem válaszol.
signing_in=Bejelentkezés…
missing_creds=Hiányzik a felhasználónév vagy a jelszó: nyissa meg a Beállításokat.
login_refused=Bejelentkezés elutasítva: {1}
no_cookie=Bejelentkezve, de nem érkezett munkamenet-süti (fejlécek: {1}).
none=nincs
session_refused=A munkamenet elutasítva bejelentkezés után: az olvasó nem küldi vissza a sütit.
searching=Keresés…
no_books=Nem található könyv.
search_prompt=Cím, szerző…
reading_config=Konfiguráció olvasása…
reading_sources=Források olvasása…
searching_on=Keresés itt: {1}…
all_sources=minden forrás
no_release=Ehhez a könyvhöz ezen a forráson nincs találat.
queueing=Hozzáadás a sorhoz…
queued=Hozzáadva a sorhoz
download_q=Letölti?
reading_queue=Sor olvasása…
queue_empty=A sor üres.
reading_books=Könyvek olvasása…
reading_history=Előzmények olvasása…
no_library=A szerveren nincs letöltött könyv.
fetching=Letöltés az olvasóra…
saved_toast=Könyv mentve
saved=Mentve: {1}
saved_not_moved=Mentve: {1} (nem lett áthelyezve: {2}).
too_big=Túl nagy az itteni letöltéshez ({1}, korlát 8 MB): használjon OPDS-katalógust.
fetch_q=Letölti az olvasóra?
fetch_again_q=Letölti újra?
save_failed=A mentés nem sikerült: {1}
over_limit=a fájl túl nagy az olvasónak (8 MB felett)
not_saved=nincs mentve
no_folder=nincs elérhető mappa a kártyán
size_unknown=ismeretlen fájlméret
read_failed=a fájl nem olvasható
write_refused=írás elutasítva itt: {1} ({2})
copy_incomplete=hiányos másolat itt: {1}
copying=Másolás ide: {1}…
search_hint=Könyv keresése…
last_results=Legutóbbi találatok ({1})
library=Letöltött könyvek
queue=Letöltési sor
queue_title=Sor
settings=Beállítások
first_run=Először adja meg a szerver címét és a fiókját a Beállításokban.
prev=Előző
next=Tovább
unknown_author=Ismeretlen szerző
series=Sorozat: {1}
original_title=Eredeti cím: {1}
untitled=(cím nélkül)
seeders={1} seeder
sources_title=Források
refresh=Frissítés
on_reader=Már az olvasón van
tap_fetch=Koppintson a letöltéshez
server_address=Szerver címe
username=Felhasználónév
password=Jelszó
empty=(üres — koppintson a megadáshoz)
url_prompt=Cím (https://…)
user_prompt=Shelfmark-felhasználónév
pass_prompt=Shelfmark-jelszó
book_lang=A keresett könyvek nyelve
ui_lang=A felület nyelve
lang_server=Szerver beállítása
ui_auto=Automatikus (rendszer)
test_login=Kapcsolat tesztelése
version=Verzió: {1}
checking=Ellenőrzés…
check_failed=Az ellenőrzés nem sikerült: {1}
signed_in_as=Bejelentkezve: {1}.
not_recognized=A szerver nem ismeri fel a munkamenetet: az olvasó nem küldi vissza a sütit.
st_queued=sorban
st_resolving=előkészítés
st_locating=fájl keresése
st_downloading=letöltés
st_complete=kész
st_error=hiba
st_cancelled=megszakítva
]==],
  el = [==[
no_server=Δεν υπάρχει διεύθυνση διακομιστή: ανοίξτε τις Ρυθμίσεις.
req_prepare=Δεν ήταν δυνατή η δημιουργία του αιτήματος.
no_response=Καμία απόκριση από τον διακομιστή.
no_response_why=Καμία απόκριση: {1}
network_down=το δίκτυο δεν είναι διαθέσιμο
http_error=Σφάλμα HTTP {1}
error=Σφάλμα: {1}
draw_error=Σφάλμα εμφάνισης: {1}
server_silent=Ο διακομιστής δεν αποκρίνεται.
signing_in=Σύνδεση…
missing_creds=Λείπει το όνομα χρήστη ή ο κωδικός: ανοίξτε τις Ρυθμίσεις.
login_refused=Η σύνδεση απορρίφθηκε: {1}
no_cookie=Συνδεθήκατε, αλλά δεν λήφθηκε cookie συνεδρίας (κεφαλίδες: {1}).
none=καμία
session_refused=Η συνεδρία απορρίφθηκε μετά τη σύνδεση: η συσκευή δεν στέλνει πίσω το cookie.
searching=Αναζήτηση…
no_books=Δεν βρέθηκε βιβλίο.
search_prompt=Τίτλος, συγγραφέας…
reading_config=Ανάγνωση ρυθμίσεων…
reading_sources=Ανάγνωση πηγών…
searching_on=Αναζήτηση στο {1}…
all_sources=όλες οι πηγές
no_release=Δεν βρέθηκε τίποτα για αυτό το βιβλίο σε αυτή την πηγή.
queueing=Προσθήκη στην ουρά…
queued=Προστέθηκε στην ουρά
download_q=Λήψη;
reading_queue=Ανάγνωση ουράς…
queue_empty=Η ουρά είναι άδεια.
reading_books=Ανάγνωση βιβλίων…
reading_history=Ανάγνωση ιστορικού…
no_library=Δεν υπάρχει ληφθέν βιβλίο στον διακομιστή.
fetching=Λήψη στη συσκευή…
saved_toast=Το βιβλίο αποθηκεύτηκε
saved=Αποθηκεύτηκε: {1}
saved_not_moved=Αποθηκεύτηκε: {1} (δεν μετακινήθηκε: {2}).
too_big=Πολύ μεγάλο για λήψη εδώ ({1}, όριο 8 MB): χρησιμοποιήστε κατάλογο OPDS.
fetch_q=Λήψη στη συσκευή;
fetch_again_q=Λήψη ξανά;
save_failed=Αδυναμία αποθήκευσης: {1}
over_limit=το αρχείο είναι πολύ μεγάλο για τη συσκευή (πάνω από 8 MB)
not_saved=δεν αποθηκεύτηκε
no_folder=δεν υπάρχει διαθέσιμος φάκελος στην κάρτα
size_unknown=άγνωστο μέγεθος αρχείου
read_failed=αδυναμία ανάγνωσης του αρχείου
write_refused=η εγγραφή στο {1} απορρίφθηκε ({2})
copy_incomplete=ελλιπές αντίγραφο στο {1}
copying=Αντιγραφή στο {1}…
search_hint=Αναζήτηση βιβλίου…
last_results=Τελευταία αποτελέσματα ({1})
library=Ληφθέντα βιβλία
queue=Ουρά λήψεων
queue_title=Ουρά
settings=Ρυθμίσεις
first_run=Ξεκινήστε δίνοντας τη διεύθυνση του διακομιστή και τον λογαριασμό σας στις Ρυθμίσεις.
prev=Προηγ.
next=Επόμ.
unknown_author=Άγνωστος συγγραφέας
series=Σειρά: {1}
original_title=Πρωτότυπος τίτλος: {1}
untitled=(χωρίς τίτλο)
seeders={1} seeders
sources_title=Πηγές
refresh=Ανανέωση
on_reader=Υπάρχει ήδη στη συσκευή
tap_fetch=Πατήστε για λήψη
server_address=Διεύθυνση διακομιστή
username=Όνομα χρήστη
password=Κωδικός πρόσβασης
empty=(κενό — πατήστε για εισαγωγή)
url_prompt=Διεύθυνση (https://…)
user_prompt=Όνομα χρήστη Shelfmark
pass_prompt=Κωδικός πρόσβασης Shelfmark
book_lang=Γλώσσα των βιβλίων της αναζήτησης
ui_lang=Γλώσσα διεπαφής
lang_server=Ρύθμιση διακομιστή
ui_auto=Αυτόματα (σύστημα)
test_login=Δοκιμή σύνδεσης
version=Έκδοση {1}
checking=Έλεγχος…
check_failed=Ο έλεγχος απέτυχε: {1}
signed_in_as=Συνδεθήκατε ως {1}.
not_recognized=Ο διακομιστής δεν αναγνωρίζει τη συνεδρία: η συσκευή δεν στέλνει πίσω το cookie.
st_queued=σε αναμονή
st_resolving=προετοιμασία
st_locating=εντοπισμός αρχείου
st_downloading=λήψη
st_complete=ολοκληρώθηκε
st_error=απέτυχε
st_cancelled=ακυρώθηκε
]==],
  ru = [==[
no_server=Не указан адрес сервера: откройте Настройки.
req_prepare=Не удалось сформировать запрос.
no_response=Сервер не отвечает.
no_response_why=Нет ответа: {1}
network_down=сеть недоступна
http_error=Ошибка HTTP {1}
error=Ошибка: {1}
draw_error=Ошибка отображения: {1}
server_silent=Сервер не отвечает.
signing_in=Вход…
missing_creds=Не указано имя пользователя или пароль: откройте Настройки.
login_refused=Вход отклонён: {1}
no_cookie=Вход выполнен, но cookie сеанса не получен (заголовки: {1}).
none=нет
session_refused=Сеанс отклонён после входа: устройство не отправляет cookie обратно.
searching=Поиск…
no_books=Книги не найдены.
search_prompt=Название, автор…
reading_config=Чтение конфигурации…
reading_sources=Чтение источников…
searching_on=Поиск в {1}…
all_sources=все источники
no_release=В этом источнике для этой книги ничего не найдено.
queueing=Добавление в очередь…
queued=Добавлено в очередь
download_q=Скачать?
reading_queue=Чтение очереди…
queue_empty=Очередь пуста.
reading_books=Чтение книг…
reading_history=Чтение истории…
no_library=На сервере нет скачанных книг.
fetching=Загрузка на устройство…
saved_toast=Книга сохранена
saved=Сохранено: {1}
saved_not_moved=Сохранено: {1} (не перемещено: {2}).
too_big=Слишком большой файл ({1}, предел 8 МБ): используйте каталог OPDS.
fetch_q=Загрузить на устройство?
fetch_again_q=Загрузить снова?
save_failed=Не удалось сохранить: {1}
over_limit=файл слишком велик для устройства (больше 8 МБ)
not_saved=не сохранено
no_folder=нет доступной папки на карте
size_unknown=размер файла неизвестен
read_failed=не удалось прочитать файл
write_refused=запись в {1} отклонена ({2})
copy_incomplete=неполная копия в {1}
copying=Копирование в {1}…
search_hint=Найти книгу…
last_results=Последние результаты ({1})
library=Скачанные книги
queue=Очередь загрузок
queue_title=Очередь
settings=Настройки
first_run=Сначала укажите адрес сервера и учётную запись в Настройках.
prev=Назад
next=Далее
unknown_author=Автор неизвестен
series=Серия: {1}
original_title=Оригинальное название: {1}
untitled=(без названия)
seeders=Сидов: {1}
sources_title=Источники
refresh=Обновить
on_reader=Уже на устройстве
tap_fetch=Нажмите, чтобы загрузить
server_address=Адрес сервера
username=Имя пользователя
password=Пароль
empty=(пусто — нажмите для ввода)
url_prompt=Адрес (https://…)
user_prompt=Имя пользователя Shelfmark
pass_prompt=Пароль Shelfmark
book_lang=Язык искомых книг
ui_lang=Язык интерфейса
lang_server=Настройка сервера
ui_auto=Автоматически (система)
test_login=Проверить подключение
version=Версия {1}
checking=Проверка…
check_failed=Проверка не удалась: {1}
signed_in_as=Вход выполнен: {1}.
not_recognized=Сервер не распознаёт сеанс: устройство не отправляет cookie обратно.
st_queued=в очереди
st_resolving=подготовка
st_locating=поиск файла
st_downloading=загрузка
st_complete=готово
st_error=ошибка
st_cancelled=отменено
]==],
  tr = [==[
no_server=Sunucu adresi yok: Ayarlar'ı açın.
req_prepare=İstek hazırlanamadı.
no_response=Sunucudan yanıt yok.
no_response_why=Yanıt yok: {1}
network_down=ağ kullanılamıyor
http_error=HTTP hatası {1}
error=Hata: {1}
draw_error=Görüntüleme hatası: {1}
server_silent=Sunucu yanıt vermiyor.
signing_in=Oturum açılıyor…
missing_creds=Kullanıcı adı veya parola eksik: Ayarlar'ı açın.
login_refused=Oturum açma reddedildi: {1}
no_cookie=Oturum açıldı, ancak oturum çerezi alınamadı (başlıklar: {1}).
none=yok
session_refused=Oturum açtıktan sonra reddedildi: okuyucu çerezi geri göndermiyor.
searching=Aranıyor…
no_books=Kitap bulunamadı.
search_prompt=Başlık, yazar…
reading_config=Yapılandırma okunuyor…
reading_sources=Kaynaklar okunuyor…
searching_on={1} üzerinde aranıyor…
all_sources=tüm kaynaklar
no_release=Bu kaynakta bu kitap için bir şey bulunamadı.
queueing=Kuyruğa ekleniyor…
queued=Kuyruğa eklendi
download_q=İndirilsin mi?
reading_queue=Kuyruk okunuyor…
queue_empty=Kuyruk boş.
reading_books=Kitaplar okunuyor…
reading_history=Geçmiş okunuyor…
no_library=Sunucuda indirilmiş kitap yok.
fetching=Okuyucuya indiriliyor…
saved_toast=Kitap kaydedildi
saved=Kaydedildi: {1}
saved_not_moved=Kaydedildi: {1} (taşınamadı: {2}).
too_big=Buradan almak için çok büyük ({1}, sınır 8 MB): OPDS kataloğu kullanın.
fetch_q=Okuyucuya alınsın mı?
fetch_again_q=Yeniden alınsın mı?
save_failed=Kaydedilemedi: {1}
over_limit=dosya okuyucu için çok büyük (8 MB üzeri)
not_saved=kaydedilmedi
no_folder=kartta kullanılabilir klasör yok
size_unknown=dosya boyutu bilinmiyor
read_failed=dosya okunamadı
write_refused={1} içine yazma reddedildi ({2})
copy_incomplete={1} içinde eksik kopya
copying={1} klasörüne kopyalanıyor…
search_hint=Kitap ara…
last_results=Son sonuçlar ({1})
library=İndirilen kitaplar
queue=İndirme kuyruğu
queue_title=Kuyruk
settings=Ayarlar
first_run=Önce Ayarlar'da sunucu adresini ve hesabınızı girin.
prev=Önceki
next=Sonraki
unknown_author=Bilinmeyen yazar
series=Seri: {1}
original_title=Özgün başlık: {1}
untitled=(başlıksız)
seeders={1} seeder
sources_title=Kaynaklar
refresh=Yenile
on_reader=Zaten okuyucuda
tap_fetch=Almak için dokunun
server_address=Sunucu adresi
username=Kullanıcı adı
password=Parola
empty=(boş — girmek için dokunun)
url_prompt=Adres (https://…)
user_prompt=Shelfmark kullanıcı adı
pass_prompt=Shelfmark parolası
book_lang=Aranan kitapların dili
ui_lang=Arayüz dili
lang_server=Sunucu ayarı
ui_auto=Otomatik (sistem)
test_login=Bağlantıyı sına
version=Sürüm {1}
checking=Denetleniyor…
check_failed=Denetim başarısız: {1}
signed_in_as={1} olarak oturum açıldı.
not_recognized=Sunucu oturumu tanımıyor: okuyucu çerezi geri göndermiyor.
st_queued=sırada
st_resolving=hazırlanıyor
st_locating=dosya aranıyor
st_downloading=indiriliyor
st_complete=tamamlandı
st_error=başarısız
st_cancelled=iptal edildi
]==],
  vi = [==[
no_server=Chưa có địa chỉ máy chủ: hãy mở Cài đặt.
req_prepare=Không thể tạo yêu cầu.
no_response=Máy chủ không phản hồi.
no_response_why=Không có phản hồi: {1}
network_down=không có mạng
http_error=Lỗi HTTP {1}
error=Lỗi: {1}
draw_error=Lỗi hiển thị: {1}
server_silent=Máy chủ không phản hồi.
signing_in=Đang đăng nhập…
missing_creds=Thiếu tên người dùng hoặc mật khẩu: hãy mở Cài đặt.
login_refused=Đăng nhập bị từ chối: {1}
no_cookie=Đã đăng nhập nhưng không nhận được cookie phiên (tiêu đề: {1}).
none=không có
session_refused=Phiên bị từ chối sau khi đăng nhập: máy đọc không gửi lại cookie.
searching=Đang tìm…
no_books=Không tìm thấy sách.
search_prompt=Tên sách, tác giả…
reading_config=Đang đọc cấu hình…
reading_sources=Đang đọc các nguồn…
searching_on=Đang tìm trên {1}…
all_sources=tất cả các nguồn
no_release=Không tìm thấy gì cho sách này trên nguồn này.
queueing=Đang thêm vào hàng đợi…
queued=Đã thêm vào hàng đợi
download_q=Tải xuống?
reading_queue=Đang đọc hàng đợi…
queue_empty=Hàng đợi trống.
reading_books=Đang đọc danh sách sách…
reading_history=Đang đọc lịch sử…
no_library=Không có sách đã tải nào trên máy chủ.
fetching=Đang tải về máy đọc…
saved_toast=Đã lưu sách
saved=Đã lưu: {1}
saved_not_moved=Đã lưu: {1} (chưa di chuyển: {2}).
too_big=Quá lớn để lấy tại đây ({1}, giới hạn 8 MB): hãy dùng danh mục OPDS.
fetch_q=Lấy về máy đọc?
fetch_again_q=Lấy lại?
save_failed=Không thể lưu: {1}
over_limit=tệp quá lớn đối với máy đọc (trên 8 MB)
not_saved=chưa lưu
no_folder=không có thư mục thẻ nhớ khả dụng
size_unknown=không rõ kích thước tệp
read_failed=không thể đọc tệp
write_refused=bị từ chối ghi vào {1} ({2})
copy_incomplete=bản sao chưa hoàn chỉnh trong {1}
copying=Đang sao chép vào {1}…
search_hint=Tìm sách…
last_results=Kết quả gần nhất ({1})
library=Sách đã tải
queue=Hàng đợi tải xuống
queue_title=Hàng đợi
settings=Cài đặt
first_run=Hãy bắt đầu bằng cách nhập địa chỉ máy chủ và tài khoản trong Cài đặt.
prev=Trước
next=Sau
unknown_author=Không rõ tác giả
series=Bộ sách: {1}
original_title=Tên gốc: {1}
untitled=(không có tên)
seeders={1} seeder
sources_title=Nguồn
refresh=Làm mới
on_reader=Đã có trên máy đọc
tap_fetch=Chạm để lấy về
server_address=Địa chỉ máy chủ
username=Tên người dùng
password=Mật khẩu
empty=(trống — chạm để nhập)
url_prompt=Địa chỉ (https://…)
user_prompt=Tên người dùng Shelfmark
pass_prompt=Mật khẩu Shelfmark
book_lang=Ngôn ngữ của sách cần tìm
ui_lang=Ngôn ngữ giao diện
lang_server=Theo máy chủ
ui_auto=Tự động (hệ thống)
test_login=Kiểm tra kết nối
version=Phiên bản {1}
checking=Đang kiểm tra…
check_failed=Kiểm tra thất bại: {1}
signed_in_as=Đã đăng nhập với tên {1}.
not_recognized=Máy chủ không nhận ra phiên: máy đọc không gửi lại cookie.
st_queued=đang chờ
st_resolving=đang chuẩn bị
st_locating=đang tìm tệp
st_downloading=đang tải
st_complete=xong
st_error=lỗi
st_cancelled=đã hủy
]==],
  id = [==[
no_server=Alamat server belum diisi: buka Pengaturan.
req_prepare=Permintaan tidak dapat dibuat.
no_response=Tidak ada respons dari server.
no_response_why=Tidak ada respons: {1}
network_down=jaringan tidak tersedia
http_error=Kesalahan HTTP {1}
error=Kesalahan: {1}
draw_error=Kesalahan tampilan: {1}
server_silent=Server tidak merespons.
signing_in=Sedang masuk…
missing_creds=Nama pengguna atau kata sandi belum diisi: buka Pengaturan.
login_refused=Masuk ditolak: {1}
no_cookie=Berhasil masuk, tetapi cookie sesi tidak diterima (header: {1}).
none=tidak ada
session_refused=Sesi ditolak setelah masuk: perangkat tidak mengirim kembali cookie.
searching=Mencari…
no_books=Buku tidak ditemukan.
search_prompt=Judul, penulis…
reading_config=Membaca konfigurasi…
reading_sources=Membaca sumber…
searching_on=Mencari di {1}…
all_sources=semua sumber
no_release=Tidak ada hasil untuk buku ini di sumber ini.
queueing=Menambahkan ke antrean…
queued=Ditambahkan ke antrean
download_q=Unduh?
reading_queue=Membaca antrean…
queue_empty=Antrean kosong.
reading_books=Membaca daftar buku…
reading_history=Membaca riwayat…
no_library=Tidak ada buku terunduh di server.
fetching=Mengunduh ke perangkat…
saved_toast=Buku disimpan
saved=Disimpan: {1}
saved_not_moved=Disimpan: {1} (tidak dipindahkan: {2}).
too_big=Terlalu besar untuk diambil di sini ({1}, batas 8 MB): gunakan katalog OPDS.
fetch_q=Ambil ke perangkat?
fetch_again_q=Ambil lagi?
save_failed=Tidak dapat menyimpan: {1}
over_limit=berkas terlalu besar untuk perangkat (lebih dari 8 MB)
not_saved=tidak disimpan
no_folder=tidak ada folder kartu yang tersedia
size_unknown=ukuran berkas tidak diketahui
read_failed=berkas tidak dapat dibaca
write_refused=penulisan ke {1} ditolak ({2})
copy_incomplete=salinan tidak lengkap di {1}
copying=Menyalin ke {1}…
search_hint=Cari buku…
last_results=Hasil terakhir ({1})
library=Buku terunduh
queue=Antrean unduhan
queue_title=Antrean
settings=Pengaturan
first_run=Mulailah dengan mengisi alamat server dan akun Anda di Pengaturan.
prev=Sebelumnya
next=Berikutnya
unknown_author=Penulis tidak diketahui
series=Seri: {1}
original_title=Judul asli: {1}
untitled=(tanpa judul)
seeders={1} seeder
sources_title=Sumber
refresh=Segarkan
on_reader=Sudah ada di perangkat
tap_fetch=Ketuk untuk mengambil
server_address=Alamat server
username=Nama pengguna
password=Kata sandi
empty=(kosong — ketuk untuk mengisi)
url_prompt=Alamat (https://…)
user_prompt=Nama pengguna Shelfmark
pass_prompt=Kata sandi Shelfmark
book_lang=Bahasa buku yang dicari
ui_lang=Bahasa antarmuka
lang_server=Pengaturan server
ui_auto=Otomatis (sistem)
test_login=Uji koneksi
version=Versi {1}
checking=Memeriksa…
check_failed=Pemeriksaan gagal: {1}
signed_in_as=Masuk sebagai {1}.
not_recognized=Server tidak mengenali sesi: perangkat tidak mengirim kembali cookie.
st_queued=mengantre
st_resolving=menyiapkan
st_locating=mencari berkas
st_downloading=mengunduh
st_complete=selesai
st_error=gagal
st_cancelled=dibatalkan
]==],
  ms = [==[
no_server=Tiada alamat pelayan: buka Tetapan.
req_prepare=Permintaan tidak dapat disediakan.
no_response=Tiada respons daripada pelayan.
no_response_why=Tiada respons: {1}
network_down=rangkaian tidak tersedia
http_error=Ralat HTTP {1}
error=Ralat: {1}
draw_error=Ralat paparan: {1}
server_silent=Pelayan tidak memberi respons.
signing_in=Sedang log masuk…
missing_creds=Nama pengguna atau kata laluan tiada: buka Tetapan.
login_refused=Log masuk ditolak: {1}
no_cookie=Berjaya log masuk, tetapi kuki sesi tidak diterima (pengepala: {1}).
none=tiada
session_refused=Sesi ditolak selepas log masuk: peranti tidak menghantar semula kuki.
searching=Mencari…
no_books=Tiada buku ditemui.
search_prompt=Tajuk, pengarang…
reading_config=Membaca konfigurasi…
reading_sources=Membaca sumber…
searching_on=Mencari di {1}…
all_sources=semua sumber
no_release=Tiada hasil untuk buku ini di sumber ini.
queueing=Menambah ke baris gilir…
queued=Ditambah ke baris gilir
download_q=Muat turun?
reading_queue=Membaca baris gilir…
queue_empty=Baris gilir kosong.
reading_books=Membaca senarai buku…
reading_history=Membaca sejarah…
no_library=Tiada buku dimuat turun pada pelayan.
fetching=Memuat turun ke peranti…
saved_toast=Buku disimpan
saved=Disimpan: {1}
saved_not_moved=Disimpan: {1} (tidak dipindahkan: {2}).
too_big=Terlalu besar untuk diambil di sini ({1}, had 8 MB): gunakan katalog OPDS.
fetch_q=Ambil ke peranti?
fetch_again_q=Ambil semula?
save_failed=Tidak dapat menyimpan: {1}
over_limit=fail terlalu besar untuk peranti (melebihi 8 MB)
not_saved=tidak disimpan
no_folder=tiada folder kad yang tersedia
size_unknown=saiz fail tidak diketahui
read_failed=fail tidak dapat dibaca
write_refused=penulisan ke {1} ditolak ({2})
copy_incomplete=salinan tidak lengkap di {1}
copying=Menyalin ke {1}…
search_hint=Cari buku…
last_results=Hasil terakhir ({1})
library=Buku dimuat turun
queue=Baris gilir muat turun
queue_title=Baris gilir
settings=Tetapan
first_run=Mulakan dengan mengisi alamat pelayan dan akaun anda dalam Tetapan.
prev=Sebelum
next=Seterusnya
unknown_author=Pengarang tidak diketahui
series=Siri: {1}
original_title=Tajuk asal: {1}
untitled=(tanpa tajuk)
seeders={1} seeder
sources_title=Sumber
refresh=Muat semula
on_reader=Sudah ada pada peranti
tap_fetch=Ketik untuk mengambil
server_address=Alamat pelayan
username=Nama pengguna
password=Kata laluan
empty=(kosong — ketik untuk mengisi)
url_prompt=Alamat (https://…)
user_prompt=Nama pengguna Shelfmark
pass_prompt=Kata laluan Shelfmark
book_lang=Bahasa buku yang dicari
ui_lang=Bahasa antara muka
lang_server=Tetapan pelayan
ui_auto=Automatik (sistem)
test_login=Uji sambungan
version=Versi {1}
checking=Menyemak…
check_failed=Semakan gagal: {1}
signed_in_as=Log masuk sebagai {1}.
not_recognized=Pelayan tidak mengenali sesi: peranti tidak menghantar semula kuki.
st_queued=dalam giliran
st_resolving=menyediakan
st_locating=mencari fail
st_downloading=memuat turun
st_complete=selesai
st_error=gagal
st_cancelled=dibatalkan
]==],
  th = [==[
no_server=ยังไม่มีที่อยู่เซิร์ฟเวอร์: เปิดการตั้งค่า
req_prepare=ไม่สามารถสร้างคำขอได้
no_response=เซิร์ฟเวอร์ไม่ตอบสนอง
no_response_why=ไม่มีการตอบสนอง: {1}
network_down=ไม่มีเครือข่าย
http_error=ข้อผิดพลาด HTTP {1}
error=ข้อผิดพลาด: {1}
draw_error=ข้อผิดพลาดการแสดงผล: {1}
server_silent=เซิร์ฟเวอร์ไม่ตอบสนอง
signing_in=กำลังเข้าสู่ระบบ…
missing_creds=ไม่มีชื่อผู้ใช้หรือรหัสผ่าน: เปิดการตั้งค่า
login_refused=การเข้าสู่ระบบถูกปฏิเสธ: {1}
no_cookie=เข้าสู่ระบบแล้ว แต่ไม่ได้รับคุกกี้เซสชัน (ส่วนหัว: {1})
none=ไม่มี
session_refused=เซสชันถูกปฏิเสธหลังเข้าสู่ระบบ: เครื่องอ่านไม่ส่งคุกกี้กลับ
searching=กำลังค้นหา…
no_books=ไม่พบหนังสือ
search_prompt=ชื่อเรื่อง ผู้แต่ง…
reading_config=กำลังอ่านการกำหนดค่า…
reading_sources=กำลังอ่านแหล่งข้อมูล…
searching_on=กำลังค้นหาใน {1}…
all_sources=ทุกแหล่งข้อมูล
no_release=ไม่พบหนังสือเล่มนี้ในแหล่งข้อมูลนี้
queueing=กำลังเพิ่มลงในคิว…
queued=เพิ่มลงในคิวแล้ว
download_q=ดาวน์โหลดหรือไม่
reading_queue=กำลังอ่านคิว…
queue_empty=คิวว่าง
reading_books=กำลังอ่านรายการหนังสือ…
reading_history=กำลังอ่านประวัติ…
no_library=ไม่มีหนังสือที่ดาวน์โหลดแล้วบนเซิร์ฟเวอร์
fetching=กำลังดาวน์โหลดลงเครื่องอ่าน…
saved_toast=บันทึกหนังสือแล้ว
saved=บันทึกแล้ว: {1}
saved_not_moved=บันทึกแล้ว: {1} (ไม่ได้ย้าย: {2})
too_big=ใหญ่เกินไปสำหรับการดึงที่นี่ ({1} จำกัด 8 MB): ใช้แค็ตตาล็อก OPDS
fetch_q=ดึงลงเครื่องอ่านหรือไม่
fetch_again_q=ดึงอีกครั้งหรือไม่
save_failed=บันทึกไม่ได้: {1}
over_limit=ไฟล์ใหญ่เกินไปสำหรับเครื่องอ่าน (เกิน 8 MB)
not_saved=ไม่ได้บันทึก
no_folder=ไม่มีโฟลเดอร์ในการ์ดที่ใช้ได้
size_unknown=ไม่ทราบขนาดไฟล์
read_failed=อ่านไฟล์ไม่ได้
write_refused=การเขียนลง {1} ถูกปฏิเสธ ({2})
copy_incomplete=คัดลอกไม่สมบูรณ์ใน {1}
copying=กำลังคัดลอกไปยัง {1}…
search_hint=ค้นหาหนังสือ…
last_results=ผลลัพธ์ล่าสุด ({1})
library=หนังสือที่ดาวน์โหลดแล้ว
queue=คิวดาวน์โหลด
queue_title=คิว
settings=การตั้งค่า
first_run=เริ่มต้นด้วยการกรอกที่อยู่เซิร์ฟเวอร์ และบัญชีของคุณ ในการตั้งค่า
prev=ก่อนหน้า
next=ถัดไป
unknown_author=ไม่ทราบผู้แต่ง
series=ชุด: {1}
original_title=ชื่อต้นฉบับ: {1}
untitled=(ไม่มีชื่อ)
seeders={1} seeder
sources_title=แหล่งข้อมูล
refresh=รีเฟรช
on_reader=มีอยู่ในเครื่องอ่านแล้ว
tap_fetch=แตะเพื่อดึง
server_address=ที่อยู่เซิร์ฟเวอร์
username=ชื่อผู้ใช้
password=รหัสผ่าน
empty=(ว่าง — แตะเพื่อกรอก)
url_prompt=ที่อยู่ (https://…)
user_prompt=ชื่อผู้ใช้ Shelfmark
pass_prompt=รหัสผ่าน Shelfmark
book_lang=ภาษาของหนังสือที่ค้นหา
ui_lang=ภาษาของส่วนติดต่อ
lang_server=ตามการตั้งค่าเซิร์ฟเวอร์
ui_auto=อัตโนมัติ (ระบบ)
test_login=ทดสอบการเชื่อมต่อ
version=เวอร์ชัน {1}
checking=กำลังตรวจสอบ…
check_failed=ตรวจสอบไม่สำเร็จ: {1}
signed_in_as=เข้าสู่ระบบในชื่อ {1}
not_recognized=เซิร์ฟเวอร์ไม่รู้จักเซสชัน: เครื่องอ่านไม่ส่งคุกกี้กลับ
st_queued=รอคิว
st_resolving=กำลังเตรียม
st_locating=กำลังค้นหาไฟล์
st_downloading=กำลังดาวน์โหลด
st_complete=เสร็จแล้ว
st_error=ล้มเหลว
st_cancelled=ยกเลิกแล้ว
]==],
  ja = [==[
no_server=サーバーアドレスが未設定です。設定を開いてください。
req_prepare=リクエストを作成できませんでした。
no_response=サーバーから応答がありません。
no_response_why=応答なし: {1}
network_down=ネットワークに接続できません
http_error=HTTP エラー {1}
error=エラー: {1}
draw_error=表示エラー: {1}
server_silent=サーバーが応答しません。
signing_in=サインイン中…
missing_creds=ユーザー名またはパスワードが未入力です。設定を開いてください。
login_refused=サインインが拒否されました: {1}
no_cookie=サインインしましたが、セッション Cookie を受信できませんでした (ヘッダー: {1})。
none=なし
session_refused=サインイン後にセッションが拒否されました。端末が Cookie を送り返していません。
searching=検索中…
no_books=本が見つかりません。
search_prompt=タイトル、著者…
reading_config=設定を読み込み中…
reading_sources=ソースを読み込み中…
searching_on={1} を検索中…
all_sources=すべてのソース
no_release=このソースにはこの本がありません。
queueing=キューに追加中…
queued=キューに追加しました
download_q=ダウンロードしますか?
reading_queue=キューを読み込み中…
queue_empty=キューは空です。
reading_books=本を読み込み中…
reading_history=履歴を読み込み中…
no_library=サーバーにダウンロード済みの本がありません。
fetching=端末にダウンロード中…
saved_toast=本を保存しました
saved=保存しました: {1}
saved_not_moved=保存しました: {1} (移動できません: {2})。
too_big=ここで取得するには大きすぎます ({1}、上限 8 MB)。OPDS カタログを使ってください。
fetch_q=端末に取得しますか?
fetch_again_q=もう一度取得しますか?
save_failed=保存できませんでした: {1}
over_limit=ファイルが大きすぎます (8 MB 超)
not_saved=保存されていません
no_folder=カードのフォルダーを使用できません
size_unknown=ファイルサイズ不明
read_failed=ファイルを読み込めません
write_refused={1} への書き込みが拒否されました ({2})
copy_incomplete={1} へのコピーが不完全です
copying={1} にコピー中…
search_hint=本を検索…
last_results=前回の結果 ({1})
library=ダウンロード済みの本
queue=ダウンロードキュー
queue_title=キュー
settings=設定
first_run=まず設定でサーバーアドレスとアカウントを入力してください。
prev=前へ
next=次へ
unknown_author=著者不明
series=シリーズ: {1}
original_title=原題: {1}
untitled=(無題)
seeders=シーダー {1}
sources_title=ソース
refresh=更新
on_reader=端末に保存済み
tap_fetch=タップして取得
server_address=サーバーアドレス
username=ユーザー名
password=パスワード
empty=(未入力 — タップして入力)
url_prompt=アドレス (https://…)
user_prompt=Shelfmark のユーザー名
pass_prompt=Shelfmark のパスワード
book_lang=検索する本の言語
ui_lang=表示言語
lang_server=サーバーの設定
ui_auto=自動 (システム)
test_login=接続テスト
version=バージョン {1}
checking=確認中…
check_failed=確認できませんでした: {1}
signed_in_as={1} としてサインインしました。
not_recognized=サーバーがセッションを認識しません。端末が Cookie を送り返していません。
st_queued=待機中
st_resolving=準備中
st_locating=ファイルを検索中
st_downloading=ダウンロード中
st_complete=完了
st_error=失敗
st_cancelled=キャンセル
]==],
  ko = [==[
no_server=서버 주소가 없습니다: 설정을 여세요.
req_prepare=요청을 만들 수 없습니다.
no_response=서버에서 응답이 없습니다.
no_response_why=응답 없음: {1}
network_down=네트워크를 사용할 수 없음
http_error=HTTP 오류 {1}
error=오류: {1}
draw_error=표시 오류: {1}
server_silent=서버가 응답하지 않습니다.
signing_in=로그인 중…
missing_creds=사용자 이름 또는 비밀번호가 없습니다: 설정을 여세요.
login_refused=로그인이 거부되었습니다: {1}
no_cookie=로그인했지만 세션 쿠키를 받지 못했습니다 (헤더: {1}).
none=없음
session_refused=로그인 후 세션이 거부되었습니다: 리더가 쿠키를 다시 보내지 않습니다.
searching=검색 중…
no_books=책을 찾을 수 없습니다.
search_prompt=제목, 저자…
reading_config=구성 읽는 중…
reading_sources=소스 읽는 중…
searching_on={1} 검색 중…
all_sources=모든 소스
no_release=이 소스에서 이 책을 찾을 수 없습니다.
queueing=대기열에 추가 중…
queued=대기열에 추가됨
download_q=다운로드할까요?
reading_queue=대기열 읽는 중…
queue_empty=대기열이 비어 있습니다.
reading_books=책 목록 읽는 중…
reading_history=기록 읽는 중…
no_library=서버에 다운로드된 책이 없습니다.
fetching=리더로 다운로드 중…
saved_toast=책을 저장했습니다
saved=저장됨: {1}
saved_not_moved=저장됨: {1} (이동하지 못함: {2}).
too_big=여기서 가져오기에는 너무 큽니다 ({1}, 한도 8 MB): OPDS 카탈로그를 사용하세요.
fetch_q=리더로 가져올까요?
fetch_again_q=다시 가져올까요?
save_failed=저장할 수 없습니다: {1}
over_limit=파일이 리더에 비해 너무 큽니다 (8 MB 초과)
not_saved=저장되지 않음
no_folder=사용할 수 있는 카드 폴더가 없음
size_unknown=파일 크기를 알 수 없음
read_failed=파일을 읽을 수 없음
write_refused={1}에 쓰기가 거부됨 ({2})
copy_incomplete={1}에 복사가 완료되지 않음
copying={1}(으)로 복사 중…
search_hint=책 검색…
last_results=최근 결과 ({1})
library=다운로드한 책
queue=다운로드 대기열
queue_title=대기열
settings=설정
first_run=먼저 설정에서 서버 주소와 계정을 입력하세요.
prev=이전
next=다음
unknown_author=저자 미상
series=시리즈: {1}
original_title=원제: {1}
untitled=(제목 없음)
seeders=시더 {1}
sources_title=소스
refresh=새로 고침
on_reader=이미 리더에 있음
tap_fetch=탭하여 가져오기
server_address=서버 주소
username=사용자 이름
password=비밀번호
empty=(비어 있음 — 탭하여 입력)
url_prompt=주소 (https://…)
user_prompt=Shelfmark 사용자 이름
pass_prompt=Shelfmark 비밀번호
book_lang=검색할 책의 언어
ui_lang=인터페이스 언어
lang_server=서버 설정
ui_auto=자동 (시스템)
test_login=연결 테스트
version=버전 {1}
checking=확인 중…
check_failed=확인 실패: {1}
signed_in_as={1}(으)로 로그인했습니다.
not_recognized=서버가 세션을 인식하지 못합니다: 리더가 쿠키를 다시 보내지 않습니다.
st_queued=대기 중
st_resolving=준비 중
st_locating=파일 찾는 중
st_downloading=다운로드 중
st_complete=완료
st_error=실패
st_cancelled=취소됨
]==],
  zh = [==[
no_server=未设置服务器地址:请打开设置。
req_prepare=无法创建请求。
no_response=服务器没有响应。
no_response_why=没有响应:{1}
network_down=网络不可用
http_error=HTTP 错误 {1}
error=错误:{1}
draw_error=显示错误:{1}
server_silent=服务器没有响应。
signing_in=正在登录…
missing_creds=缺少用户名或密码:请打开设置。
login_refused=登录被拒绝:{1}
no_cookie=已登录,但未收到会话 Cookie (标头:{1})。
none=无
session_refused=登录后会话被拒绝:阅读器没有发回 Cookie。
searching=正在搜索…
no_books=未找到图书。
search_prompt=书名、作者…
reading_config=正在读取配置…
reading_sources=正在读取来源…
searching_on=正在搜索 {1}…
all_sources=所有来源
no_release=此来源没有找到这本书。
queueing=正在加入队列…
queued=已加入队列
download_q=下载吗?
reading_queue=正在读取队列…
queue_empty=队列为空。
reading_books=正在读取图书…
reading_history=正在读取历史记录…
no_library=服务器上没有已下载的图书。
fetching=正在下载到阅读器…
saved_toast=图书已保存
saved=已保存:{1}
saved_not_moved=已保存:{1} (未移动:{2})。
too_big=文件太大,无法在此获取 ({1},上限 8 MB):请使用 OPDS 书库。
fetch_q=获取到阅读器吗?
fetch_again_q=重新获取吗?
save_failed=无法保存:{1}
over_limit=文件太大 (超过 8 MB)
not_saved=未保存
no_folder=没有可用的存储卡文件夹
size_unknown=文件大小未知
read_failed=无法读取文件
write_refused=无法写入 {1} ({2})
copy_incomplete=复制到 {1} 不完整
copying=正在复制到 {1}…
search_hint=搜索图书…
last_results=上次的结果 ({1})
library=已下载的图书
queue=下载队列
queue_title=队列
settings=设置
first_run=请先在设置中填写服务器地址和账号。
prev=上一页
next=下一页
unknown_author=作者不详
series=系列:{1}
original_title=原书名:{1}
untitled=(无标题)
seeders={1} 个做种
sources_title=来源
refresh=刷新
on_reader=已在阅读器上
tap_fetch=点按获取
server_address=服务器地址
username=用户名
password=密码
empty=(空 — 点按输入)
url_prompt=地址 (https://…)
user_prompt=Shelfmark 用户名
pass_prompt=Shelfmark 密码
book_lang=搜索图书的语言
ui_lang=界面语言
lang_server=服务器设置
ui_auto=自动 (系统)
test_login=测试连接
version=版本 {1}
checking=正在检查…
check_failed=检查失败:{1}
signed_in_as=已登录为 {1}。
not_recognized=服务器不认可该会话:阅读器没有发回 Cookie。
st_queued=排队中
st_resolving=准备中
st_locating=正在查找文件
st_downloading=下载中
st_complete=完成
st_error=失败
st_cancelled=已取消
]==],
  ['zh-TW'] = [==[
no_server=尚未設定伺服器位址:請開啟設定。
req_prepare=無法建立請求。
no_response=伺服器沒有回應。
no_response_why=沒有回應:{1}
network_down=網路無法使用
http_error=HTTP 錯誤 {1}
error=錯誤:{1}
draw_error=顯示錯誤:{1}
server_silent=伺服器沒有回應。
signing_in=正在登入…
missing_creds=缺少使用者名稱或密碼:請開啟設定。
login_refused=登入遭拒:{1}
no_cookie=已登入,但未收到工作階段 Cookie (標頭:{1})。
none=無
session_refused=登入後工作階段遭拒:閱讀器沒有傳回 Cookie。
searching=正在搜尋…
no_books=找不到書籍。
search_prompt=書名、作者…
reading_config=正在讀取設定…
reading_sources=正在讀取來源…
searching_on=正在搜尋 {1}…
all_sources=所有來源
no_release=此來源找不到這本書。
queueing=正在加入佇列…
queued=已加入佇列
download_q=要下載嗎?
reading_queue=正在讀取佇列…
queue_empty=佇列是空的。
reading_books=正在讀取書籍…
reading_history=正在讀取歷史紀錄…
no_library=伺服器上沒有已下載的書籍。
fetching=正在下載到閱讀器…
saved_toast=書籍已儲存
saved=已儲存:{1}
saved_not_moved=已儲存:{1} (未移動:{2})。
too_big=檔案太大,無法在此取得 ({1},上限 8 MB):請使用 OPDS 書庫。
fetch_q=要取得到閱讀器嗎?
fetch_again_q=要重新取得嗎?
save_failed=無法儲存:{1}
over_limit=檔案太大 (超過 8 MB)
not_saved=未儲存
no_folder=沒有可用的記憶卡資料夾
size_unknown=檔案大小不明
read_failed=無法讀取檔案
write_refused=無法寫入 {1} ({2})
copy_incomplete=複製到 {1} 不完整
copying=正在複製到 {1}…
search_hint=搜尋書籍…
last_results=上次的結果 ({1})
library=已下載的書籍
queue=下載佇列
queue_title=佇列
settings=設定
first_run=請先在設定中填寫伺服器位址和帳號。
prev=上一頁
next=下一頁
unknown_author=作者不詳
series=系列:{1}
original_title=原書名:{1}
untitled=(無標題)
seeders={1} 個做種
sources_title=來源
refresh=重新整理
on_reader=已在閱讀器上
tap_fetch=點一下取得
server_address=伺服器位址
username=使用者名稱
password=密碼
empty=(空白 — 點一下輸入)
url_prompt=位址 (https://…)
user_prompt=Shelfmark 使用者名稱
pass_prompt=Shelfmark 密碼
book_lang=搜尋書籍的語言
ui_lang=介面語言
lang_server=伺服器設定
ui_auto=自動 (系統)
test_login=測試連線
version=版本 {1}
checking=正在檢查…
check_failed=檢查失敗:{1}
signed_in_as=已登入為 {1}。
not_recognized=伺服器不認得此工作階段:閱讀器沒有傳回 Cookie。
st_queued=等候中
st_resolving=準備中
st_locating=正在尋找檔案
st_downloading=下載中
st_complete=完成
st_error=失敗
st_cancelled=已取消
]==],
}

-- interface languages offered in Settings, in the order the button cycles through them
local UI_ORDER = { '', 'en', 'fr', 'de', 'es', 'it', 'pt', 'nl', 'pl', 'cs', 'hu', 'el', 'ru', 'tr', 'vi', 'id', 'ms', 'th', 'ja', 'ko', 'zh', 'zh-TW' }
-- languages by their own name
local LANG_NAMES = {
  en = 'English',
  fr = 'Français',
  de = 'Deutsch',
  es = 'Español',
  it = 'Italiano',
  pt = 'Português',
  nl = 'Nederlands',
  pl = 'Polski',
  cs = 'Čeština',
  hu = 'Magyar',
  el = 'Ελληνικά',
  ru = 'Русский',
  tr = 'Türkçe',
  vi = 'Tiếng Việt',
  id = 'Bahasa Indonesia',
  ms = 'Bahasa Melayu',
  th = 'ไทย',
  ja = '日本語',
  ko = '한국어',
  zh = '简体中文',
  ['zh-TW'] = '繁體中文',
}

local STR = {}                            -- parsed blocks: English and the language in use

local function strings(code)
  if not STR[code] then
    -- keep English (the fallback) and one other language
    if code ~= 'en' then
      for k in pairs(STR) do if k ~= 'en' then STR[k] = nil end end
    end
    local t = {}
    for k, v in TEXT[code]:gmatch('([%w_]+)=([^\n]*)') do t[k] = v end
    STR[code] = t
  end
  return STR[code]
end

local ui = 'en'                           -- the language in use, a key of TEXT

-- book languages offered in Settings, in the order the button cycles through them, with the
-- extra keys Shelfmark may use for a localized title (ISO 639-2 codes, English name)
local BOOK_ORDER = { '', 'en', 'fr', 'de', 'es', 'it', 'pt', 'nl', 'pl', 'cs', 'hu', 'el', 'ru', 'tr',
                     'vi', 'id', 'ms', 'th', 'ja', 'ko', 'zh' }
local BOOK_KEYS = {
  en = { 'eng', 'English' }, fr = { 'fra', 'fre', 'French' }, de = { 'deu', 'ger', 'German' },
  es = { 'spa', 'Spanish' }, it = { 'ita', 'Italian' }, pt = { 'por', 'Portuguese' },
  nl = { 'nld', 'dut', 'Dutch' }, pl = { 'pol', 'Polish' }, cs = { 'ces', 'cze', 'Czech' },
  hu = { 'hun', 'Hungarian' }, el = { 'ell', 'gre', 'Greek' }, ru = { 'rus', 'Russian' },
  tr = { 'tur', 'Turkish' }, vi = { 'vie', 'Vietnamese' }, id = { 'ind', 'Indonesian' },
  ms = { 'msa', 'may', 'Malay' }, th = { 'tha', 'Thai' }, ja = { 'jpn', 'Japanese' },
  ko = { 'kor', 'Korean' }, zh = { 'zho', 'chi', 'Chinese' },
}

-- the interface language: the one chosen in Settings, else the system's, else English
local function pick_ui()
  ui = 'en'
  if cfg.ui ~= '' and TEXT[cfg.ui] then ui = cfg.ui; return end
  local ok, loc = pcall(function() return ctx.i18n.locale end)
  if ok and type(loc) == 'string' then
    loc = loc:lower()
    local code = loc:match('^%a%a')
    -- Chinese: Traditional for Taiwan, Hong Kong, Macau and "Hant", Simplified otherwise
    if code == 'zh' and (loc:find('tw') or loc:find('hk') or loc:find('mo') or loc:find('hant')) then
      code = 'zh-TW'
    end
    if code and TEXT[code] then ui = code end
  end
end

-- the text for key in the current language, {1} {2}… replaced by the extra arguments
local function tr(key, ...)
  local s = strings(ui)[key] or strings('en')[key] or key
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
  if not BOOK_KEYS[cfg.lang] then cfg.lang = '' end
  if not TEXT[cfg.ui] then cfg.ui = '' end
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
  return (b.lang == cfg.lang and b.title_loc) or b.title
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
              local keys, found = BOOK_KEYS[cfg.lang], str(loc[cfg.lang])
              for k = 1, keys and #keys or 0 do found = found or str(loc[keys[k]]) end
              books[#books].title_loc, books[#books].lang = found, cfg.lang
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

local function lang_label()
  if cfg.lang == '' then return tr('lang_server') end
  return cfg.lang == 'zh' and '中文' or LANG_NAMES[cfg.lang] or cfg.lang
end

local function next_lang()
  local at = 1
  for i = 1, #BOOK_ORDER do if BOOK_ORDER[i] == cfg.lang then at = i end end
  cfg.lang = BOOK_ORDER[at % #BOOK_ORDER + 1]
  save_cfg()
  status = nil
end

local function ui_label()
  if cfg.ui == '' then return tr('ui_auto') end
  return LANG_NAMES[cfg.ui] or cfg.ui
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
