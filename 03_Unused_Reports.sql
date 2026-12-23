/* =====================================================================
   03  Unused reports
   Free sample from the SSRS Cleanup & Migration Pack, version 1.0

   WHAT IT DOES
   Sorts every report into KEEP, REVIEW or RETIRE CANDIDATE, with the
   reason. It does not stop at "no rows in the log". It also checks for:
     - reports used only as a subreport of a report that is in use
     - reports used only through a linked report
     - active subscriptions
     - reports too new to judge
     - a log too short to trust

   HOW TO RUN
   Open in SSMS, pick your report server database (usually ReportServer)
   in the database drop-down, press F5.
   Read-only: it only runs SELECTs and fills its own #temp tables.

   GOOD TO KNOW
   Never delete straight from this list. Export the report, hide it for a
   few weeks, then delete.
   Subreports picked by an expression, and reports that cannot be read,
   cannot be followed. UntraceableReports counts them for the whole
   server. If it is above 0, check those reports by hand first.
   ===================================================================== */

-- SETTINGS --------------------------------------------------------------
DECLARE @UnusedDays     int = 365;  -- look back this many days (or as far as the log goes)
DECLARE @MinDaysToTrust int = 90;   -- with less log than this, say REVIEW, never RETIRE
DECLARE @NewReportDays  int = 60;   -- a report younger than this is too new to judge
-------------------------------------------------------------------------

SET NOCOUNT ON;
SET QUOTED_IDENTIFIER ON;
SET ANSI_NULLS ON;
SET ANSI_WARNINGS ON;
SET ANSI_PADDING ON;
SET CONCAT_NULL_YIELDS_NULL ON;
SET ARITHABORT ON;
SET TRANSACTION ISOLATION LEVEL READ UNCOMMITTED;   -- do not block the live report server

IF OBJECT_ID(N'dbo.Catalog') IS NULL OR OBJECT_ID(N'dbo.ExecutionLogStorage') IS NULL
BEGIN
    RAISERROR(N'This is not a report server database, or this login cannot read it. Pick your ReportServer database and run again.', 16, 1);
    RETURN;
END;
IF (SELECT compatibility_level FROM sys.databases WHERE database_id = DB_ID()) < 110
BEGIN
    RAISERROR(N'This database has a compatibility level below 110. The pack needs 110 (SQL Server 2012) or higher. Nothing was changed.', 16, 1);
    RETURN;
END;

DECLARE @logDays int = ISNULL((SELECT DATEDIFF(DAY, MIN(TimeStart), GETDATE()) FROM dbo.ExecutionLogStorage), 0);
DECLARE @window  int = CASE WHEN @logDays < @UnusedDays THEN @logDays ELSE @UnusedDays END;
DECLARE @from    datetime = DATEADD(DAY, -@UnusedDays, GETDATE());

IF OBJECT_ID(N'tempdb..#runs') IS NOT NULL DROP TABLE #runs;
SELECT e.ReportID,
       SUM(CASE WHEN e.RequestType = 0 AND e.TimeStart >= @from THEN 1 ELSE 0 END) AS PeopleRuns,
       SUM(CASE WHEN e.RequestType = 1 AND e.TimeStart >= @from THEN 1 ELSE 0 END) AS SubscriptionRuns,
       MAX(e.TimeStart) AS LastRun
INTO   #runs
FROM   dbo.ExecutionLogStorage AS e
WHERE  e.ReportID IS NOT NULL AND e.RequestType IN (0, 1)    -- a cache refresh is not use
GROUP BY e.ReportID;

IF OBJECT_ID(N'tempdb..#x') IS NOT NULL DROP TABLE #x;
CREATE TABLE #x (ItemID uniqueidentifier NOT NULL PRIMARY KEY, Path nvarchar(850) COLLATE DATABASE_DEFAULT,
                 Name nvarchar(850) COLLATE DATABASE_DEFAULT, Type int, X xml);
EXEC (N'INSERT #x (ItemID, Path, Name, Type, X)
       SELECT c.ItemID, c.Path, c.Name, c.Type, TRY_CONVERT(xml, CONVERT(varbinary(max), c.Content))
       FROM dbo.Catalog AS c WHERE c.Type IN (2);');

DECLARE @untraceable int = (SELECT COUNT(*) FROM #x
                        WHERE X IS NULL OR X.exist('//*:Subreport/*:ReportName[substring(string(.),1,1)="="]') = 1);

-- Which report calls which subreport. SSRS allows full paths, paths from the same folder, and ../ paths.
IF OBJECT_ID(N'tempdb..#ref') IS NOT NULL DROP TABLE #ref;
SELECT DISTINCT p.ItemID AS ParentID, t.ItemID AS ChildID, p.Path AS ParentPath
INTO   #ref
FROM   (SELECT x.ItemID, x.Path,
               LEFT(x.Path, LEN(x.Path) - CHARINDEX(N'/', REVERSE(x.Path))) AS Folder,
               LTRIM(RTRIM(n.r.value('.', 'nvarchar(850)'))) COLLATE DATABASE_DEFAULT AS Ref
        FROM #x AS x
        CROSS APPLY x.X.nodes('//*:Subreport/*:ReportName') AS n(r)) AS p
JOIN   dbo.Catalog AS t
  ON   t.Type IN (2, 4)
 AND  (   t.Path = p.Ref
       OR t.Path = p.Folder + N'/' + p.Ref
       OR (p.Ref LIKE N'..%' AND t.Name = RIGHT(p.Ref, CHARINDEX(N'/', REVERSE(p.Ref) + N'/') - 1)))
WHERE  t.ItemID <> p.ItemID;

IF OBJECT_ID(N'tempdb..#u') IS NOT NULL DROP TABLE #u;
SELECT c.ItemID, c.Path, c.Type, c.LinkSourceID, c.CreationDate, c.ModifiedDate, c.ModifiedByID,
       DATALENGTH(c.Content) AS Bytes,
       ISNULL(r.PeopleRuns, 0) AS PeopleRuns, ISNULL(r.SubscriptionRuns, 0) AS SubscriptionRuns, r.LastRun,
       (SELECT COUNT(*) FROM dbo.Subscriptions AS s WHERE s.Report_OID = c.ItemID AND s.InactiveFlags = 0) AS ActiveSubs,
       CONVERT(bit, 0) AS InUse,
       CONVERT(nvarchar(1000), NULL) COLLATE DATABASE_DEFAULT AS UsedVia
INTO   #u
FROM   dbo.Catalog AS c
LEFT JOIN #runs AS r ON r.ReportID = c.ItemID
WHERE  c.Type IN (2, 4, 13);

UPDATE #u SET InUse = 1 WHERE PeopleRuns + SubscriptionRuns + ActiveSubs > 0;

-- Pass "in use" down to linked-report sources and subreports, however deep they nest.
DECLARE @changed int = 1;
WHILE @changed > 0
BEGIN
    UPDATE b SET InUse = 1, UsedVia = N'the source of linked report ' + l.Path
    FROM #u AS b JOIN #u AS l ON l.LinkSourceID = b.ItemID AND l.InUse = 1
    WHERE b.InUse = 0;
    SET @changed = @@ROWCOUNT;

    UPDATE b SET InUse = 1, UsedVia = N'a subreport of ' + f.ParentPath
    FROM #u AS b JOIN #ref AS f ON f.ChildID = b.ItemID JOIN #u AS p ON p.ItemID = f.ParentID AND p.InUse = 1
    WHERE b.InUse = 0;
    SET @changed = @changed + @@ROWCOUNT;
END;

SELECT v.Verdict,
       u.Path AS ReportPath,
       CASE u.Type WHEN 2 THEN N'Report' WHEN 4 THEN N'Linked report' ELSE N'Power BI report' END AS ItemType,
       v.Reason,
       u.PeopleRuns       AS RunsByPeople,
       u.SubscriptionRuns AS RunsBySubscription,
       u.LastRun          AS LastRunInLog,
       u.ActiveSubs       AS ActiveSubscriptions,
       u.CreationDate,
       u.ModifiedDate,
       mu.UserName        AS LastChangedBy,
       CONVERT(decimal(12,1), u.Bytes / 1024.0) AS SizeKB,
       @window            AS DaysChecked,
       @untraceable       AS UntraceableReports
FROM   #u AS u
LEFT JOIN dbo.Users AS mu ON mu.UserID = u.ModifiedByID
CROSS APPLY (SELECT CASE WHEN u.CreationDate > DATEADD(DAY, -@NewReportDays, GETDATE()) THEN 1 ELSE 0 END AS IsNew) AS g
CROSS APPLY (SELECT
    CASE WHEN u.PeopleRuns + u.SubscriptionRuns > 0 THEN N'KEEP'
         WHEN u.ActiveSubs > 0                      THEN N'REVIEW'
         WHEN u.InUse = 1                           THEN N'KEEP'
         WHEN g.IsNew = 1                           THEN N'REVIEW'
         WHEN @window < @MinDaysToTrust             THEN N'REVIEW'
         ELSE N'RETIRE CANDIDATE' END AS Verdict,
    CASE WHEN u.PeopleRuns > 0       THEN N'Opened by people.'
         WHEN u.SubscriptionRuns > 0 THEN N'Only runs by subscription. Ask whether anyone still reads it.'
         WHEN u.ActiveSubs > 0       THEN N'Has an active subscription but no runs in the days checked. Look at the subscription.'
         WHEN u.InUse = 1            THEN N'No direct runs, but it is ' + u.UsedVia + N'.'
         WHEN g.IsNew = 1            THEN N'No runs yet, but it is new.'
         WHEN @window < @MinDaysToTrust
              THEN N'No runs in the ' + CONVERT(nvarchar(10), @window) + N' days logged. The log is too short to be sure.'
         ELSE N'No runs, no active subscription, and no report in use calls it, in ' + CONVERT(nvarchar(10), @window) + N' days.'
              + CASE WHEN @window < 400 THEN N' Check that it is not a yearly report.' ELSE N'' END END AS Reason) AS v
ORDER BY CASE v.Verdict WHEN N'RETIRE CANDIDATE' THEN 1 WHEN N'REVIEW' THEN 2 ELSE 3 END, u.Path;
