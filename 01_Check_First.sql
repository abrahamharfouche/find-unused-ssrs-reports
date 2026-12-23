/* =====================================================================
   01  Check first
   Free sample from the SSRS Cleanup & Migration Pack, version 1.0

   WHAT IT DOES
   Confirms the pack can read your server, then shows how far back the
   execution log goes. Every "unused" answer depends on that number.

   HOW TO RUN
   Open in SSMS, pick your report server database (usually ReportServer)
   in the database drop-down, press F5.
   Read-only: it only runs SELECTs and fills its own #temp tables.
   ===================================================================== */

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

IF OBJECT_ID(N'tempdb..#need') IS NOT NULL DROP TABLE #need;
IF OBJECT_ID(N'tempdb..#out')  IS NOT NULL DROP TABLE #out;

SELECT v.T, v.C
INTO   #need
FROM (VALUES
 (N'Catalog',N'ItemID'),(N'Catalog',N'Path'),(N'Catalog',N'Name'),(N'Catalog',N'Type'),
 (N'Catalog',N'Content'),(N'Catalog',N'LinkSourceID'),(N'Catalog',N'Hidden'),(N'Catalog',N'Description'),
 (N'Catalog',N'CreatedByID'),(N'Catalog',N'CreationDate'),(N'Catalog',N'ModifiedByID'),(N'Catalog',N'ModifiedDate'),
 (N'Catalog',N'PolicyID'),(N'Catalog',N'PolicyRoot'),
 (N'ExecutionLogStorage',N'ReportID'),(N'ExecutionLogStorage',N'UserName'),(N'ExecutionLogStorage',N'RequestType'),
 (N'ExecutionLogStorage',N'TimeStart'),(N'ExecutionLogStorage',N'TimeDataRetrieval'),
 (N'ExecutionLogStorage',N'TimeProcessing'),(N'ExecutionLogStorage',N'TimeRendering'),
 (N'ExecutionLogStorage',N'Status'),(N'ExecutionLogStorage',N'RowCount'),
 (N'Users',N'UserID'),(N'Users',N'UserName'),
 (N'Subscriptions',N'SubscriptionID'),(N'Subscriptions',N'Report_OID'),(N'Subscriptions',N'OwnerID'),
 (N'Subscriptions',N'InactiveFlags'),(N'Subscriptions',N'ExtensionSettings'),(N'Subscriptions',N'DataSettings'),
 (N'Subscriptions',N'Description'),(N'Subscriptions',N'LastStatus'),(N'Subscriptions',N'LastRunTime'),
 (N'Subscriptions',N'EventType'),(N'Subscriptions',N'DeliveryExtension'),
 (N'ReportSchedule',N'ScheduleID'),(N'ReportSchedule',N'SubscriptionID'),
 (N'Schedule',N'ScheduleID'),(N'Schedule',N'NextRunTime'),(N'Schedule',N'StartDate'),
 (N'Schedule',N'EndDate'),(N'Schedule',N'RecurrenceType'),(N'Schedule',N'State'),
 (N'Schedule',N'MinutesInterval'),(N'Schedule',N'DaysInterval'),(N'Schedule',N'WeeksInterval'),
 (N'Schedule',N'DaysOfMonth'),(N'Schedule',N'Month'),(N'DataSource',N'Extension'),
 (N'DataSource',N'ItemID'),(N'DataSource',N'Name'),(N'DataSource',N'Link'),(N'DataSource',N'CredentialRetrieval'),
 (N'DataSets',N'ItemID'),(N'DataSets',N'LinkID'),(N'DataSets',N'Name'),
 (N'Policies',N'PolicyID'),(N'Policies',N'PolicyFlag'),
 (N'SecData',N'PolicyID'),(N'SecData',N'AuthType'),(N'SecData',N'XmlDescription'),
 (N'ConfigurationInfo',N'Name'),(N'ConfigurationInfo',N'Value')
) AS v(T, C);

CREATE TABLE #out (Ord int IDENTITY(1,1), CheckName nvarchar(100) COLLATE DATABASE_DEFAULT,
                   Result nvarchar(20) COLLATE DATABASE_DEFAULT, Detail nvarchar(max) COLLATE DATABASE_DEFAULT);

DECLARE @missing nvarchar(max) =
    STUFF((SELECT N', ' + n.T + N'.' + n.C
           FROM #need AS n
           WHERE COL_LENGTH(N'dbo.' + n.T, n.C) IS NULL
           ORDER BY n.T, n.C
           FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, N'');

INSERT #out (CheckName, Result, Detail)
SELECT N'Report server tables', CASE WHEN @missing IS NULL THEN N'OK' ELSE N'STOP' END,
       ISNULL(N'Not found or not readable: ' + @missing, N'Every table and column this pack needs is present.');

IF @missing IS NULL
BEGIN
    INSERT #out (CheckName, Result, Detail)
    SELECT N'Log retention setting', N'INFO',
           ISNULL((SELECT TOP (1) N'ExecutionLogDaysKept = ' + CONVERT(nvarchar(100), ci.Value)
                   FROM dbo.ConfigurationInfo AS ci WHERE ci.Name = N'ExecutionLogDaysKept'),
                  N'Setting not found. The Microsoft default is 60 days.');

    DECLARE @oldest datetime, @newest datetime, @n bigint;
    SELECT @oldest = MIN(TimeStart), @newest = MAX(TimeStart), @n = COUNT_BIG(*) FROM dbo.ExecutionLogStorage;

    INSERT #out (CheckName, Result, Detail)
    SELECT N'Execution log history',
           CASE WHEN @n = 0 OR DATEDIFF(DAY, @oldest, GETDATE()) < 90 THEN N'WARNING' ELSE N'OK' END,
           CASE WHEN @n = 0 THEN N'The log is empty, so unused reports cannot be judged. Check that execution logging is on.'
                ELSE CONVERT(nvarchar(20), @n) + N' runs logged, going back ' + CONVERT(nvarchar(10), DATEDIFF(DAY, @oldest, GETDATE()))
                   + N' days to ' + CONVERT(nvarchar(10), @oldest, 120)
                   + CASE WHEN DATEDIFF(DAY, @oldest, GETDATE()) < 90
                          THEN N'. That is short. Raise ExecutionLogDaysKept (SSMS, report server properties, Advanced) and run again later.'
                          ELSE N'.' END END;

    IF @n > 0 AND DATEDIFF(DAY, @newest, GETDATE()) > 7
        INSERT #out (CheckName, Result, Detail)
        VALUES (N'Logging still running', N'WARNING', N'The newest entry is from ' + CONVERT(nvarchar(16), @newest, 120)
                + N'. Logging may be off, or this may be an old copy.');

    INSERT #out (CheckName, Result, Detail)
    SELECT N'Items on this server', N'INFO',
           STUFF((SELECT N', ' + CONVERT(nvarchar(10), COUNT(*)) + N' x ' + t.TypeName
                  FROM (SELECT CASE c.Type WHEN 1 THEN N'Folder' WHEN 2 THEN N'Report' WHEN 3 THEN N'Resource file' WHEN 4 THEN N'Linked report'
            WHEN 5 THEN N'Shared data source' WHEN 6 THEN N'Report model' WHEN 8 THEN N'Shared dataset' WHEN 9 THEN N'Report part'
            WHEN 11 THEN N'KPI' WHEN 12 THEN N'Mobile report' WHEN 13 THEN N'Power BI report' WHEN 14 THEN N'Excel workbook' ELSE N'Other (type ' + CONVERT(nvarchar(10), c.Type) + N')' END AS TypeName FROM dbo.Catalog AS c) AS t
                  GROUP BY t.TypeName ORDER BY COUNT(*) DESC, t.TypeName
                  FOR XML PATH(''), TYPE).value('.', 'nvarchar(max)'), 1, 2, N'');

IF OBJECT_ID(N'tempdb..#x') IS NOT NULL DROP TABLE #x;
CREATE TABLE #x (ItemID uniqueidentifier NOT NULL PRIMARY KEY, Path nvarchar(850) COLLATE DATABASE_DEFAULT,
                 Name nvarchar(850) COLLATE DATABASE_DEFAULT, Type int, X xml);
EXEC (N'INSERT #x (ItemID, Path, Name, Type, X)
       SELECT c.ItemID, c.Path, c.Name, c.Type, TRY_CONVERT(xml, CONVERT(varbinary(max), c.Content))
       FROM dbo.Catalog AS c WHERE c.Type IN (2, 8);');

    INSERT #out (CheckName, Result, Detail)
    SELECT N'Report definitions readable', CASE WHEN COUNT(*) = 0 THEN N'OK' ELSE N'WARNING' END,
           CASE WHEN COUNT(*) = 0 THEN N'Every report definition was read.'
                ELSE CONVERT(nvarchar(10), COUNT(*)) + N' could not be read as XML, for example ' + MIN(Path) END
    FROM #x WHERE X IS NULL;

    INSERT #out (CheckName, Result, Detail)
    SELECT N'Subreports chosen by expression', CASE WHEN COUNT(*) = 0 THEN N'OK' ELSE N'WARNING' END,
           CASE WHEN COUNT(*) = 0 THEN N'None found.'
                ELSE CONVERT(nvarchar(10), COUNT(*)) + N' report(s) pick a subreport with an expression, for example ' + MIN(Path)
                     + N'. Script 03 cannot follow those. Check them by hand before you delete anything.' END
    FROM #x WHERE X.exist('//*:Subreport/*:ReportName[substring(string(.),1,1)="="]') = 1;
END;

SELECT CheckName, Result, Detail FROM #out ORDER BY Ord;
