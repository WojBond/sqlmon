/*==============================================================================
  10 – LOGI TRANSAKCJI, STARE TRANSAKCJE, ZADANIA AGENTA
  Diagnoza sytuacji "The transaction log for database '…' is full due to
  'ACTIVE_TRANSACTION'" — także dla tempdb.

  Tło: w grudniu 2026 zadanie Agenta [SOFTLAB][STD] AgregatyCennikowe wykonywało
  MERGE przez 5,5 doby. Jego wewnętrzna transakcja sortowania w tempdb
  (sort_init) zablokowała czyszczenie logu tempdb, który urósł do 386 GB,
  a inne programy (m.in. płace) dostawały błąd zapisu.

  Skrypt tylko czyta. Polecenia naprawcze (sekcja 6) są w komentarzu.

  Uprawnienia: VIEW SERVER STATE oraz odczyt tabel Agenta w msdb. Sama rola
  SQLAgentReaderRole NIE wystarcza (daje procedury i widoki, nie tabele):
    USE msdb;
    GRANT SELECT ON dbo.sysjobs        TO [login_pulpitu];
    GRANT SELECT ON dbo.sysjobactivity TO [login_pulpitu];
    GRANT SELECT ON dbo.sysjobhistory  TO [login_pulpitu];
    GRANT SELECT ON dbo.syssessions    TO [login_pulpitu];
==============================================================================*/
SET NOCOUNT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;

/*------------------------------------------------------------------ 1. Zajętość logów */
-- Liczniki wydajności działają na każdej wersji i nie wymagają USE <baza>.
SELECT
    d.name                                                   AS [Baza],
    CAST(p.rozmiar_kb / 1024.0 AS DECIMAL(18,0))             AS [Log MB],
    CAST(p.uzyte_kb / 1024.0 AS DECIMAL(18,0))               AS [Uzyte MB],
    p.zajetosc                                               AS [Zajetosc %],
    d.log_reuse_wait_desc                                    AS [Powod blokady logu],
    d.recovery_model_desc                                    AS [Model odzysku]
FROM sys.databases AS d
JOIN (
    SELECT RTRIM(instance_name) AS baza,
           MAX(CASE WHEN counter_name = 'Log File(s) Size (KB)'      THEN cntr_value END) AS rozmiar_kb,
           MAX(CASE WHEN counter_name = 'Log File(s) Used Size (KB)' THEN cntr_value END) AS uzyte_kb,
           MAX(CASE WHEN counter_name = 'Percent Log Used'           THEN cntr_value END) AS zajetosc
    FROM sys.dm_os_performance_counters
    WHERE object_name LIKE '%:Databases%'
      AND counter_name IN ('Log File(s) Size (KB)', 'Log File(s) Used Size (KB)', 'Percent Log Used')
      AND instance_name NOT IN ('_Total', 'mssqlsystemresource')
    GROUP BY instance_name
) AS p ON p.baza = d.name
ORDER BY p.zajetosc DESC, p.rozmiar_kb DESC;

/*------------------------------------------------------------------ 2. Ustawienia plików logu */
-- Dla tempdb kolumna rozmiaru to rozmiar STARTOWY; bieżący jest w sekcji 1.
SELECT
    DB_NAME(mf.database_id)                                  AS [Baza],
    mf.name                                                  AS [Plik logiczny],
    mf.physical_name                                         AS [Sciezka],
    CASE WHEN mf.growth = 0 THEN 'wylaczony'
         WHEN mf.is_percent_growth = 1 THEN CAST(mf.growth AS VARCHAR(10)) + ' %'
         ELSE CAST(mf.growth * 8 / 1024 AS VARCHAR(20)) + ' MB' END AS [Przyrost],
    CASE WHEN mf.max_size = -1 OR mf.max_size >= 268435456 THEN 'bez limitu'
         ELSE CAST(CAST(mf.max_size AS BIGINT) * 8 / 1024 AS VARCHAR(20)) + ' MB' END AS [Limit],
    vs.volume_mount_point                                    AS [Dysk],
    CAST(vs.available_bytes / 1073741824.0 AS DECIMAL(18,1)) AS [Wolne GB]
FROM sys.master_files AS mf
JOIN sys.databases AS d ON d.database_id = mf.database_id AND d.state = 0
OUTER APPLY sys.dm_os_volume_stats(mf.database_id, mf.file_id) AS vs
WHERE mf.type = 1
ORDER BY [Baza];

/*------------------------------------------------------------------ 3. Najstarsze transakcje */
-- Wszystkie transakcje, które zapisują do logu — także wewnętrzne (sort_init,
-- worktable) i osierocone DTC. One NIE mają wiersza w
-- sys.dm_tran_session_transactions, więc zwykły JOIN z sesjami je gubi.
-- Sesję odzyskujemy z sys.dm_tran_locks; -2 = osierocona transakcja DTC.
WITH t AS (
    SELECT TOP (25)
        dt.transaction_id, dt.database_id, dt.database_transaction_begin_time,
        dt.database_transaction_log_bytes_used + dt.database_transaction_log_bytes_reserved AS log_b
    FROM sys.dm_tran_database_transactions AS dt
    WHERE dt.database_transaction_begin_time IS NOT NULL
      AND dt.database_id <> 32767
    ORDER BY dt.database_transaction_begin_time
),
lk AS (
    SELECT request_owner_id, MIN(request_session_id) AS sid
    FROM sys.dm_tran_locks
    WHERE request_owner_type = N'TRANSACTION'
      AND request_owner_id IN (SELECT transaction_id FROM t)
    GROUP BY request_owner_id
)
SELECT
    DB_NAME(t.database_id)                                         AS [Baza],
    t.database_transaction_begin_time                              AS [Zapis do logu od],
    DATEDIFF(MINUTE, t.database_transaction_begin_time, GETDATE()) AS [Trwa min],
    CAST(t.log_b / 1048576.0 AS DECIMAL(18,1))                     AS [Log MB],
    at.name                                                        AS [Nazwa],
    COALESCE(st.session_id, lk.sid)                                AS [Sesja],
    s.login_name                                                   AS [Login],
    s.program_name                                                 AS [Program],
    r.status                                                       AS [Status],
    r.command                                                      AS [Komenda]
FROM t
LEFT JOIN sys.dm_tran_active_transactions  AS at ON at.transaction_id = t.transaction_id
LEFT JOIN sys.dm_tran_session_transactions AS st ON st.transaction_id = t.transaction_id
LEFT JOIN lk ON lk.request_owner_id = t.transaction_id
LEFT JOIN sys.dm_exec_sessions AS s ON s.session_id = COALESCE(st.session_id, lk.sid)
LEFT JOIN sys.dm_exec_requests AS r ON r.session_id = s.session_id
ORDER BY t.database_transaction_begin_time;

-- Odpowiedź SQL Servera wprost: która transakcja trzyma log danej bazy.
DBCC OPENTRAN('tempdb');

/*------------------------------------------------------------------ 4. Zadania Agenta w toku */
-- Czas trwania wobec średniej z udanych przebiegów w ostatnich 30 dniach.
WITH teraz AS (
    SELECT ja.job_id, ja.start_execution_date
    FROM msdb.dbo.sysjobactivity AS ja
    WHERE ja.session_id = (SELECT MAX(session_id) FROM msdb.dbo.syssessions)
      AND ja.start_execution_date IS NOT NULL
      AND ja.stop_execution_date IS NULL
),
hist AS (
    SELECT h.job_id, COUNT(*) AS przebiegi,
           AVG(CAST(x.sek AS BIGINT)) AS sr_s, MAX(x.sek) AS max_s
    FROM msdb.dbo.sysjobhistory AS h
    CROSS APPLY (SELECT (h.run_duration / 10000) * 3600
                      + (h.run_duration / 100 % 100) * 60
                      +  h.run_duration % 100 AS sek) AS x
    WHERE h.step_id = 0 AND h.run_status = 1
      AND h.job_id IN (SELECT job_id FROM teraz)
      AND h.run_date >= CONVERT(INT, CONVERT(CHAR(8), DATEADD(DAY, -30, GETDATE()), 112))
    GROUP BY h.job_id
)
SELECT
    j.name                                                   AS [Zadanie],
    t.start_execution_date                                   AS [Start],
    DATEDIFF(MINUTE, t.start_execution_date, GETDATE())      AS [Trwa min],
    CAST(h.sr_s  / 60.0 AS DECIMAL(10,1))                    AS [Srednio min],
    CAST(h.max_s / 60.0 AS DECIMAL(10,1))                    AS [Najdluzej min],
    CAST(DATEDIFF(MINUTE, t.start_execution_date, GETDATE())
         / NULLIF(h.sr_s / 60.0, 0) AS DECIMAL(10,1))        AS [Krotnosc sredniej],
    h.przebiegi                                              AS [Przebiegi 30 dni],
    -- Pętla (WHILE 1 = 1 + WAITFOR, np. SOFTLAB "LINE AUTO CREATE") nie kończy się
    -- nigdy i nie ma historii — dla niej długi czas trwania jest normą.
    CASE WHEN qt.text LIKE '%LINE AUTO CREATE%'
           OR REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(UPPER(LEFT(qt.text, 8000)),
                ' ', ''), '(', ''), ')', ''), CHAR(13), ''), CHAR(10), ''), CHAR(9), '') LIKE '%WHILE1=1%'
           OR (r.command = 'WAITFOR' AND h.przebiegi IS NULL)
         THEN 'TAK' END                                      AS [Petla],
    r.command                                                AS [Komenda]
FROM teraz AS t
JOIN msdb.dbo.sysjobs AS j ON j.job_id = t.job_id
LEFT JOIN hist AS h ON h.job_id = t.job_id
OUTER APPLY (
    SELECT TOP (1) s2.session_id
    FROM sys.dm_exec_sessions AS s2
    WHERE s2.program_name LIKE 'SQLAgent - TSQL JobStep (Job '
                               + CONVERT(VARCHAR(34), CONVERT(BINARY(16), t.job_id), 1) + '%'
    ORDER BY s2.login_time DESC
) AS s
LEFT JOIN sys.dm_exec_requests AS r ON r.session_id = s.session_id
OUTER APPLY sys.dm_exec_sql_text(r.sql_handle) AS qt
ORDER BY t.start_execution_date;

/*------------------------------------------------------------------ 5. Sesja Agenta -> nazwa zadania */
-- program_name ma postać "SQLAgent - TSQL JobStep (Job 0x… : Step N)".
SELECT
    s.session_id                                             AS [Sesja],
    j.name                                                   AS [Zadanie],
    s.program_name                                           AS [Program]
FROM sys.dm_exec_sessions AS s
JOIN msdb.dbo.sysjobs AS j
  ON s.program_name LIKE 'SQLAgent - TSQL JobStep (Job '
                         + CONVERT(VARCHAR(34), CONVERT(BINARY(16), j.job_id), 1) + '%';

/*------------------------------------------------------------------ 6. Naprawa (ręcznie, po namyśle) */
/*
-- a) Zatrzymanie sesji. Wycofanie trwa tyle, ile zapisano do logu (kolumna Log MB).
--    Gdy sesja zmieniała bazę produkcyjną, KILL jest lepszy od restartu usługi:
--    baza zostaje dostępna w trakcie wycofywania.
KILL <sesja>;
KILL <sesja> WITH STATUSONLY;

-- b) Osierocona transakcja DTC (sesja -2): po GUID z sys.dm_tran_locks.request_owner_guid
KILL '<request_owner_guid>';

-- c) Wyłączenie zadania przed kolejnym uruchomieniem
EXEC msdb.dbo.sp_update_job @job_name = N'<nazwa zadania>', @enabled = 0;

-- d) Po zwolnieniu logu tempdb: zmniejszenie pliku i limit
USE tempdb;
CHECKPOINT;
DBCC SHRINKFILE (templog, 2048);
ALTER DATABASE tempdb MODIFY FILE (NAME = templog, MAXSIZE = 50GB, FILEGROWTH = 512MB);
*/
