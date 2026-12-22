# SQLMON — historia zmian

Numer wersji ma jedno źródło prawdy: stała `APP_VERSION` w `wspolne.php`.
Nazwa paczki jest z niej generowana przez `zbuduj_paczke.sh`.

## 10.5.1

### Poprawki

- **Wybór instancji ze strony startowej.** Kliknięcie wiersza drugiej lub kolejnej
  instancji otwierało pulpit pierwszej, bo pulpit pomijał parametr `serwer` z adresu.
- **Progi latencji.** Pola „Latencja — uwaga/alarm” zapisywały się, ale nic ich nie
  używało. Sekcja „Opóźnienia plików baz danych” ma teraz kolumnę `Ocena`
  (w normie / UWAGA / ALARM). Liczy się gorszy z czasów odczytu i zapisu, każdy
  dopiero od 1000 operacji. Średnia obejmuje czas od startu instancji, więc ocena
  nie zmienia koloru kafelków ani strony startowej.
- **Przycisk „Testuj”.** Mógł pokazać „VIEW SERVER STATE: OK” bez tego uprawnienia,
  bo każdy login widzi własną sesję. Teraz pyta przez `HAS_PERMS_BY_NAME`.
- README: dopisane `VIEW ANY DEFINITION`, bez którego lista plików baz jest pusta.

## 10.5.0

### Pętle Agenta zamiast fałszywych alarmów

Powód: na serwerze ERP sekcja „Zadania SQL Agenta w toku” pokazywała 43 zadania
SOFTLAB z oceną ALARM. To zadania, których krok jest celowo przerobiony na pętlę
`WHILE 1 = 1` z `WAITFOR` (komentarz `LINE AUTO CREATE`, sterowane w
`sl_JobDefinition` atrybutami `Loop_Enabled` i `Loop_MaxScheduleInterval`).
Startują raz po starcie Agenta i nigdy się nie kończą, więc nie mają historii
przebiegów, a reguła „trwa dłużej niż zwykle” zawsze dawała ALARM.

- **Rozpoznawanie pętli**: tekst instrukcji zawiera `LINE AUTO CREATE` albo
  `WHILE 1=1` (także `WHILE (1 = 1)`), albo sesja czeka w `WAITFOR` przy braku
  udanych przebiegów z 30 dni. Kolumna `Petla` = TAK.
- **Ocena pętli**: „pętla, działa” (bez alarmu, kafelek jej nie liczy). Uwagę
  dostaje pętla, która w ciągu ostatniej doby się przerwała (zakończony przebieg
  w historii) albo wystartowała ponad 15 min po starcie Agenta, czyli coś ją
  wcześniej zatrzymało i ruszyła od nowa.
- Nowe kolumny: `Nieudane 30 dni`, `Ostatni koniec`, `Po starcie Agenta min`.
- Skrypt 10 (sekcja 4) też pokazuje kolumnę `Petla`.
- Ograniczenie: pętla, która przestała działać i nie wystartowała ponownie,
  znika z listy „w toku” — pulpit jej nie zgłosi.

## 10.4.1

### Poprawka: uprawnienia do msdb

Rola `SQLAgentReaderRole`, wskazana w 10.4.0, nie daje odczytu tabel
`msdb.dbo.sysjobactivity`, `sysjobhistory` i `syssessions`, z których korzysta
kafelek zadań Agenta — kafelek pokazywał „brak dostępu do msdb” mimo nadanej roli.
Komunikat, podpowiedź w konfiguracji, README i skrypt 10 podają teraz właściwe
uprawnienia (`GRANT SELECT` na czterech tabelach albo `db_datareader` w msdb).

## 10.4.0

### Logi transakcji, stare transakcje i zadania Agenta

Powód: w grudniu 2026 zadanie Agenta `[SOFTLAB][STD] AgregatyCennikowe`
wykonywało `MERGE` przez 5,5 doby. Jego wewnętrzna transakcja sortowania
w tempdb (`sort_init`) zablokowała czyszczenie logu tempdb, który urósł
do 386 GB, a program płacowy dostawał błąd *„transaction log for database
'tempdb' is full due to 'ACTIVE_TRANSACTION'”*. Pulpit niczego nie pokazał:
kafelek „Najdłuższe zapytanie” celowo pomija sesje SQLAgent, a lista otwartych
transakcji łączyła się z sesjami (JOIN), więc transakcje wewnętrzne bez sesji
w ogóle na nią nie trafiały.

- **Trzy nowe kafelki na Przeglądzie** (z podpisem, której bazy lub zadania
  dotyczą):
  - *Log transakcji (najgorsza baza)* — % zajętości z liczników wydajności,
    z powodem blokady czyszczenia. Logi poniżej 64 MB są pomijane, bo mały log
    naturalnie skacze przed checkpointem.
  - *Najstarsza transakcja* — minuty od pierwszego zapisu do logu, liczone ze
    wszystkich transakcji, także wewnętrznych. Transakcje, które nic nie
    zapisały (np. `LobStorageProviderSession` sprzed tygodni), są pomijane —
    nie trzymają logu.
  - *Zadania Agenta ponad normę* — zadania działające dłużej niż krotność ich
    średniego czasu z 30 dni (domyślnie 3×, ale nie krócej niż 15 min).
    Alarm przy dwukrotności tej granicy. Zadanie bez historii: 4 × minimum.
- Gdy któryś z tych kafelków świeci, szczegóły pokazują się od razu pod
  kafelkami na Przeglądzie.
- **Aktywność:** nowe sekcje „Zadania SQL Agenta w toku” (ocena, czas, średnia,
  maksimum, krok, sesja, instrukcja) i „Najstarsze transakcje”. Sesja
  transakcji wewnętrznej jest odzyskiwana z `sys.dm_tran_locks`; sesja `-2`
  oznaczana jako osierocona DTC. Kolumna „Blokuje czyszczenie logu” wskazuje
  winowajcę rosnącego logu.
- **Dyski i bazy:** sekcja „Logi transakcji” — rozmiar, zajętość, powód
  blokady, model odzysku, przyrost, limit, dysk i wolne miejsce, uwagi
  (przyrost wyłączony lub procentowy, blisko limitu, mało miejsca na dysku).
- **Nazwa zadania Agenta zamiast kodu:** `SQLAgent - TSQL JobStep (Job 0x… :
  Step 1)` jest zamieniane na `Agent: <nazwa> · krok 1` we wszystkich
  tabelach. Kolumny programu poszerzone do 80 znaków, żeby kod się mieścił.
- **Strona startowa** liczy stan instancji także z trzech nowych kafelków.
- **Konfiguracja:** progi logu (70 / 90 %), najstarszej transakcji
  (30 / 120 min) i zadań Agenta (krotność 3, minimum 15 min).
- **Skrypt 08:** kolumny `log_tempdb_proc` i `log_max_proc` w
  `Snapshot_Serwer` (dokładane bez utraty historii) oraz w widoku godzinowym.
  Tabela „Obciążenie w rozbiciu na godziny” pokazuje je po ponownym
  uruchomieniu skryptu; wcześniej działa jak dotąd.
- **Nowy skrypt 10_logi_transakcje_agent.sql** — te same kontrole w SSMS
  plus `DBCC OPENTRAN` i zakomentowane polecenia naprawcze.

Wymaga odczytu z `msdb` (`GRANT SELECT` na czterech tabelach Agenta — patrz 10.4.1) dla kontroli zadań
Agenta; bez niej kafelek ma stan „brak”, a reszta działa normalnie.

## 10.3.0

### Historia obciążenia: osobne wykresy CPU i sesji

- Wspólny wykres CPU + sesje rozdzielony na dwa. Wcześniej oba ślady dzieliły
  jedną oś Y (skalowaną do liczby sesji), więc procenty CPU były nieczytelne.
- **Wykres CPU** ma stałą skalę 0–100 % z progiem 85 % i dwa ślady: średnie
  obciążenie (wypełnione) i maksimum w przedziale — krótkie szczyty nie giną
  w uśrednieniu.
- **Wykres sesji** ma własną skalę dopasowaną do liczby sesji.
- Próbki z kolektora (co minutę) są agregowane po stronie SQL Server
  w przedziały zależne od zakresu: 1 h → 1 min, 6 h → 5 min, 12 h → 10 min,
  24 h → 15 min, 72 h → 30 min, 168 h → 60 min. Przy 1 min średnia i maksimum
  są równe. Zakres 168 h przesyła ok. 170 punktów zamiast ~10 000.
- Dla zakresów powyżej 24 h podpisy osi czasu zawierają datę (`DD.MM GG:MM`).
- Nie wymaga zmian w skrypcie 08 ani w bazie kolektora.

## 10.2.2

### Historia XE: koniec z „Query timeout expired”

Po poprawce 10.2.1 historia zaczęła się faktycznie wczytywać i wyszło na jaw,
że zapytanie przekracza 20-sekundowy limit (`SQLSTATE[HYT00]`). Przyczyna:
rozbiór XML z bufora `ring_buffer` (do 5000 zdarzeń, kilka MB) metodami
`.nodes()` / `.value()` po stronie SQL Server jest bardzo wolny — każde
wywołanie `.value()` z predykatem `[@name="..."]` przeszukuje zdarzenie od nowa,
a pulpit robił to dwukrotnie (historia + podsumowanie).

Teraz pulpit jednym zapytaniem pobiera stan sesji, przesunięcie strefy czasowej
i surowe `target_data` jako tekst, a rozbiór, filtr po loginie, sortowanie
i agregację wykonuje PHP (SimpleXML). Test: 5000 zdarzeń / 3,6 MB w ok. 0,2 s.

## 10.2.1

### Historia zapytań wg użytkownika (Extended Events)

- **Fałszywy komunikat „sesja nie działa”.** Pulpit pokazywał go zawsze, gdy
  zapytanie do bufora zwróciło 0 wierszy — także przy działającej sesji, której
  bufor był jeszcze pusty (np. tuż po uruchomieniu skryptu 09, który zakłada sesję
  od nowa) albo gdy wybrany użytkownik nie miał zapytań powyżej progu. Stan sesji
  jest teraz sprawdzany osobno w `sys.dm_xe_sessions` i pulpit rozróżnia trzy
  przypadki: sesja nie działa / działa, ale bufor pusty / błąd odczytu (z treścią
  błędu).
- **Login zawsze „-”.** Zapytania historii czytały akcję `username`, a sesja
  `sqlmon_zapytania` zbiera `server_principal_name`. Poprawione w historii
  i w podsumowaniu wg loginu — atrybucja i filtr po użytkowniku działają.

## 10.2.0

### Łańcuchy blokad: kim jest sesja blokująca

Dotąd tabela podawała wyłącznie **numer** sesji blokującej. Gdy ta sesja była
uśpiona z otwartą transakcją — a to najczęstszy przypadek — nie było jej ani
w zakładce Aktywność, ani w `sys.dm_exec_requests`. Zanim ktokolwiek zdążył ją
sprawdzić w SSMS, zwykle się rozłączała i ślad ginął.

Tabela pokazuje teraz dla każdej blokady:

- **stan blokującego** (`sleeping`, `running`, albo `rozlaczona`, jeśli sesja już
  zniknęła),
- login, host, program i adres klienta,
- liczbę otwartych transakcji i czas bezczynności,
- **czas trwania najstarszej otwartej transakcji** oraz ile zapisała do logu —
  duży zapis oznacza, że `KILL` wywoła długi rollback, w trakcie którego blokada
  jest nadal trzymana,
- **ostatnie wykonane polecenie**, czytane z
  `sys.dm_exec_connections.most_recent_sql_handle`. To jest sedno poprawki:
  `sql_handle` bieżącego żądania nie istnieje dla sesji uśpionej, a
  `most_recent_sql_handle` przeżywa zakończenie żądania i mówi, co ta sesja
  zrobiła, zanim zostawiła otwartą transakcję.

### Pozostałe

- Samoblokady wątków zapytania równoległego (`blocking_session_id = session_id`)
  pomijane — to nie jest blokada w sensie biznesowym.
- Połączenia blokującego pobierane przez `OUTER APPLY ... TOP (1)`, bo przy MARS
  jedna sesja ma kilka wierszy w `dm_exec_connections` i zwykłe złączenie
  zwielokrotniłoby wiersze blokad.

## 10.1.2

Odporność pulpitu na pojedyncze nieudane żądanie.

- **Jedno zerwane połączenie kasowało całą treść widoku.** Przy odświeżaniu co
  30 s wystarczyła chwilowa awaria, żeby zostać z pustą stroną i komunikatem
  „Przerwana łączność z serwerem WWW: NetworkError". Teraz komunikat pojawia się
  jako pasek nad zachowanymi danymi z poprzedniego odczytu.
- **Jedna cicha próba ponowna** po 1,5 s, zanim pulpit zgłosi problem. Zerwane
  połączenie zdarza się przy recyklingu procesu serwera WWW i zwykle mija.
- **Limit czasu żądania: 45 s.** Wcześniej przeglądarka czekała bez ograniczenia.
  Wartość jest wyższa od limitu zapytania po stronie SQL (20 s), więc normalnie
  nie zadziała.
- **Odpowiedź, która nie jest JSON-em, jest teraz czytelna.** Gdy PHP przerwie
  się błędem, zwraca HTML; wcześniej użytkownik widział komunikat parsera
  o nieoczekiwanym znaku. Teraz pulpit wyciąga z HTML treść błędu i pokazuje ją
  wraz z kodem HTTP.
- Wygaśnięcie sesji (HTTP 401) obsługiwane osobnym komunikatem.

## 10.1.1

- **Sekcja „Połączenia spoza serwera aplikacji" zwracała błąd 207** zamiast danych:
  `Invalid column name 'client_interface_name'`. Kolumna należy do
  `sys.dm_exec_sessions`, a zapytanie sięgało po nią przez alias
  `sys.dm_exec_connections`. Pozostałe kolumny czytane z tego widoku
  (`client_net_address`, `most_recent_sql_handle`, `session_id`) sprawdzone —
  są poprawne.
- **Kafelek „Najdłuższe zapytanie" pomija sesje SQL Server Agent i kont
  `NT SERVICE`.** To one były źródłem wartości równej czasowi pracy instancji:
  Agent trzyma sesje od startu serwera. Limit godzinowy z 9.1.1 już to maskował,
  ale wykluczenie po nazwie programu i loginu jest precyzyjniejsze i nie zależy
  od progu.

## 10.1.0

### Nowa nawigacja: serwery → instancje

- **`index.php` jest stroną startową.** Listę czyta z bazy konfiguracji, więc nie
  trzeba już wpisywać tablicy `$PULPITY` ani trzymać osobnej kopii pulpitu na
  instancję. Kafelek powstaje na każdy skonfigurowany serwer.
- Wewnątrz kafelka jest wiersz na każdą aktywną instancję: dioda stanu, nazwa,
  adres połączenia, wykres CPU z ostatniej godziny i cztery odczyty.
- **Kafelek serwera przyjmuje stan najgorszej ze swoich instancji**, żeby jedna
  instancja w alarmie była widoczna już z poziomu listy serwerów.
- Kliknięcie wiersza otwiera pulpit od razu na tej instancji; kliknięcie stopki
  kafelka otwiera pulpit na serwerze, z pierwszą instancją.
- **Pulpit pracuje w zakresie jednego serwera.** Przełącznik u góry pokazuje
  wyłącznie instancje tej maszyny, a jej nazwa i adres są widoczne w listwie.
  Wejście wprost na `sqlmon.php`, bez parametru, otwiera pierwszy serwer z listy.
- **Przycisk powrotu nazywa się „Serwery"** i prowadzi do `index.php`.
  Wcześniej nazywał się „Instancje", co po zmianie modelu wprowadzałoby w błąd.

### Pozostałe

- Numer wersji przeniesiony do `wspolne.php` — jedno źródło dla wszystkich
  czterech ekranów. Skrypt budujący czyta go stamtąd.
- Odpowiedź endpointu przy pustej konfiguracji nie zawierała pola `ok`, przez co
  strona startowa pokazywała „błąd odczytu" zamiast właściwego komunikatu.

## 10.0.0

Wersja uniwersalna. **Zmiana łamiąca zgodność**: konfiguracja nie mieszka już
w kodzie, więc po aktualizacji trzeba raz przejść przez `konfiguracja.php`.

### Konfiguracja w bazie zamiast w pliku

- Serwery, instancje, loginy, hasła, progi i ustawienia trzyma SQLite
  (`dane/sqlmon.sqlite`). Ten sam `sqlmon.php` działa na każdym wdrożeniu bez
  edycji kodu, a aktualizacja wersji nie nadpisuje ustawień.
- Nowy ekran **`konfiguracja.php`**: dodawanie i edycja serwerów oraz instancji,
  ustawienia globalne, progi ostrzeżeń, zmiana haseł.
- **Model dwupoziomowy.** Serwer to maszyna (nazwa, adres, opis). Instancja
  należy do serwera i dokłada nazwę instancji oraz port. Adres połączenia
  powstaje automatycznie: `HOST`, `HOST\INSTANCJA`, `HOST,PORT` lub oba naraz.
- Instancje są indeksowane identyfikatorem, nie nazwą — „PROD" może istnieć
  na kilku serwerach naraz i nie będą się nadpisywać.
- **Baza historii ustawiana per instancja.** Wcześniej była jedna wartość dla
  całego pulpitu, co nie działało, gdy kolektor stoi tylko na części instancji.
- Instancję można wyłączyć bez kasowania — znika z przełącznika, konfiguracja
  zostaje.
- **Test połączenia** wprost z GUI: mierzy czas, pokazuje nazwę, edycję i wersję
  instancji oraz sprawdza, czy konto ma `VIEW SERVER STATE`.

### Hasła

- Hasła do instancji szyfrowane AES-256-GCM. Klucz w `dane/klucz.php`, poza bazą,
  generowany przy pierwszym uruchomieniu.
- Przy edycji instancji puste pole hasła oznacza „zostaw dotychczasowe".
- Przełączenie na uwierzytelnianie Windows czyści login i szyfrogram, żeby
  w bazie nie zostawał osierocony sekret.
- Osobne **hasło administratora** (`password_hash`) chroni ekran konfiguracji.
  Hasło pulpitu pozostaje opcjonalne i niezależne.
- Formularze zapisu chronione tokenem CSRF.

### Zakres ochrony haseł — przeczytaj

Pulpit musi odszyfrować hasło, żeby połączyć się z instancją, więc klucz leży
na tym samym serwerze. Kto ma dostęp do obu plików, ma hasła. Szyfrowanie chroni
przed przypadkowym podejrzeniem przy przeglądaniu bazy i przed wyciekiem samej
kopii pliku — nie przed kimś z dostępem do systemu plików. Realne zabezpieczenie
to konto SQL tylko do odczytu, katalog danych poza drzewem WWW (stała
`SQLMON_DANE`) i uwierzytelnianie Windows tam, gdzie się da.

### Migracja z 9.x

1. Wgraj `sqlmon.php`, `konfiguracja.php` i `wspolne.php`.
2. Otwórz `konfiguracja.php` — poprosi o ustawienie hasła administratora.
3. Przepisz serwery i instancje ze starej tablicy `$KONFIG`. Progi i ustawienia
   znajdziesz w tej samej sekcji ekranu.
4. Usuń stary plik pulpitu, żeby nie zostawiać haseł w kodzie.

## 9.2.0

Pierwsza wersja, w której przejrzano komplet skryptów `.sql`, a nie tylko pulpit.

### Braki

- **Brakował skrypt `09_kolektor_zapytan_xe.sql`**, mimo że `sqlmon.php` wprost
  odsyła do niego użytkownika, gdy sesja Extended Events nie działa. Skrypt został
  dopisany: zakłada sesję `sqlmon_zapytania` z progiem 3 s, buforem pierścieniowym
  i trybem `ALLOW_SINGLE_EVENT_LOSS`.
- README nie wymieniał w spisie zawartości ani pulpitu, ani skryptu 09.

### Błędy w skryptach

- **`06_tempdb_i_indeksy.sql`, sekcja PAGELATCH** filtrowała wyłącznie
  `resource_description LIKE '2:%'`, czyli tempdb. Kontencja na ostatniej stronie
  indeksu w bazie produkcyjnej nie pojawiała się w wyniku w ogóle, co prowadziło
  do fałszywego wniosku, że problemu nie ma. Sekcja obejmuje teraz wszystkie bazy,
  interpretuje zasób i została uzupełniona o rozwinięcie strony na konkretny obiekt
  (`sys.dm_db_page_info`) oraz kontrolę konfiguracji plików tempdb.
- **`04_oczekiwania.sql`** nie wykluczał `SOS_WORK_DISPATCHER` ani sześciu innych
  oczekiwań bezczynnych, które pulpit odfiltrowuje. Ten jeden typ potrafi zająć
  ponad 80% zestawienia i przysłonić realne sygnały — skrypt opisany w README jako
  punkt startowy diagnozy dawał przez to inny obraz niż pulpit.
- **`05_aktywnosc_i_blokady.sql`, drzewo blokad** zapętlało się przy samoblokadzie
  wątków zapytania równoległego (`blocking_session_id = session_id`) i kończyło
  błędem 530. Dodano warunek wykluczający oraz `OPTION (MAXRECURSION 50)`.
- **`00_przeglad_serwera.sql`** używał heurystyki `session_id > 50`, liczył
  samoblokady jako blokady i czytał PLE bez uwzględnienia węzłów NUMA — czyli
  trzech błędów poprawionych wcześniej w pulpicie. Metryki są teraz spójne.

### README

- Progi orientacyjne uzgodnione z instrukcją PDF (runnable tasks, PLE).
- Uwaga o środowiskach z MAXDOP 1: brak `CXPACKET` nie jest tam dobrą wiadomością.
- Nowy wiersz w tabeli kierującej: `PAGELATCH_EX` poza tempdb.

## 9.1.2

### Poprawki

- **Eksport CSV — separator dziesiętny.** Liczby były eksportowane z kropką,
  którą Excel z polskimi ustawieniami interpretował jako datę (`7.57` → `lip.57`).
  Wartości liczbowe eksportowane są teraz z przecinkiem.
- **Eksport CSV — ochrona przed formułą.** Komórka zaczynająca się od `=`, `+`,
  `-` lub `@` była wykonywana przez Excela jako formuła. Ponieważ dane pochodzą
  z nazw programów i treści zapytań, jest to droga wstrzyknięcia. Takie komórki
  są poprzedzane apostrofem.
- **Parametry przesłane jako tablica powodowały błąd 500.** `haslo[]=x` wywracał
  `hash_equals()`, a `?serwer[]=x` — odwołanie do klucza tablicy. Oba miejsca
  sprawdzają teraz typ.
- **`session_regenerate_id()` po poprawnym logowaniu** — ochrona przed
  utrwaleniem identyfikatora sesji.
- **Walidacja nazwy bazy historii** przed wstawieniem jej do zapytania jako
  identyfikatora (nie da się jej sparametryzować).

### Instrukcja obsługi

- Nowy rozdział „Wartości referencyjne”: zakresy dla kafelków, średnie czasy
  oczekiwań, latencja plików, przeliczenie progu PLE względem wielkości bufora.
- Nowy rozdział „Na co zwracać uwagę”: pułapki interpretacyjne, kombinacje
  wskazań, specyfika środowisk ERP z MAXDOP 1, rutyna przeglądu.
- Nowy rozdział „Zapytania pogłębiające” — gotowe zapytania diagnostyczne.

## 9.1.1

- **Kafelek „Najdłuższe zapytanie" nadal pokazywał uptime.** Filtr z 9.1.0 wycinał
  tylko statusy `background` i `sleeping`, ale sesje zaparkowane na wiecznym
  oczekiwaniu (aktywacja Service Brokera, `WAITFOR`, log reader replikacji, CDC)
  mają status `running`/`suspended` i `is_user_process = 1`. Dołożone wykluczenia
  po `wait_type` i `command` oraz konfigurowalny limit
  `limit_dlugiego_zapytania_h` (domyślnie 24 h).
- **Ostrzeżenie o Cost Threshold pokazywane tylko przy MAXDOP ≠ 1.** Przy MAXDOP 1
  — typowym wymogu dostawców ERP — żadne zapytanie nie idzie równolegle, więc próg
  jest ustawieniem martwym i ostrzeżenie wprowadzało w błąd.
- Czytelne opisy dla `PREEMPTIVE_OS_*`, `OLEDB` i kolejki kompilacji planów.
- Kolektor historii dostał ten sam filtr.

## 9.1.0

### Poprawki błędów

- **Kafelek „Najdłuższe zapytanie" pokazywał czas pracy instancji.** Metryka brała
  maksimum z `sys.dm_exec_requests` bez filtra na status, więc łapała zadanie
  systemowe działające od startu serwera (obserwowane 1 915 889 s przy uptime 533 h).
  Dodano `is_user_process = 1`, wykluczenie `@@SPID` oraz statusów
  `background` i `sleeping`.
- **Kafelek „Aktywne zapytania" zawyżał wynik.** Warunek `session_id > 50` to
  heurystyka z SQL Server 2005; na nowszych wersjach sesje systemowe dostają
  wyższe identyfikatory. Zastąpiony złączeniem z `sys.dm_exec_sessions`.
  W obserwowanym środowisku licznik spadł z 82 na 61.
- **Kafelek „Zablokowane sesje" mógł świecić przy zwykłej równoległości.**
  Dodano `blocking_session_id <> session_id`, żeby pominąć wzajemne oczekiwanie
  wątków w ramach jednego planu równoległego.
- **Page life expectancy na serwerach NUMA.** `TOP (1)` bez `ORDER BY` zwracał
  dowolny wiersz licznika. Teraz brane jest minimum z węzłów `Buffer Node`
  (najgorszy węzeł decyduje), a przy braku NUMA — licznik `Buffer Manager`.

### Nowe funkcje

- **Konfigurowalna lista pomijanych typów oczekiwań** — `pomijaj_oczekiwania`
  w `$KONFIG`, domyślnie `['OLEDB']`. W środowisku, w którym DMV-y odpytuje
  własny monitoring, `OLEDB` generuje setki milionów mikrooczekiwań
  (obserwowane 184 mln przy średniej 0,02 ms), które zaśmiecają tabelę.
  Jeśli używasz serwerów połączonych i chcesz je widzieć — usuń wpis.
  Nazwy typów są filtrowane wyrażeniem `^[A-Z0-9_]+$` przed wstawieniem do SQL.
- **Nagłówek instancji pokazuje MAXDOP, Cost Threshold for Parallelism
  i liczbę węzłów NUMA.** Cost Threshold ≤ 5 (wartość domyślna od 2000 roku)
  jest oznaczany ostrzeżeniem — przy niej drobne zapytania niepotrzebnie idą
  równolegle, co nabija `SOS_SCHEDULER_YIELD`.
- **Plakietka wersji** w listwie, z changelogiem pod kursorem.

### Kolektor historii (`08_kolektor_historii.sql`)

- Te same poprawki metryk: `aktywne_zapytania`, `zablokowane_sesje`,
  `zadania_oczekujace`, `ple_sek`.
- Nowa kolumna `najdluzsze_zapytanie_sek` w `dbo.Snapshot_Serwer`
  wraz z `ALTER TABLE` dla istniejących instalacji (historia nie jest tracona).
- Kolumna dodana do widoku `dbo.vw_ObciazenieGodzinowe` i do zakładki Historia.

## 9.0.0

Wersja bazowa przekazana do poprawek: dziewięć skryptów diagnostycznych,
dashboard PHP z zakładkami, wykresy canvas, eksport CSV, tryb nocny.
