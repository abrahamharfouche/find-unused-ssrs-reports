# Find unused SSRS reports

Two read-only T-SQL scripts for SQL Server Reporting Services. They mark every report **KEEP**, **REVIEW** or **RETIRE CANDIDATE**, and give the reason.

A plain "no rows in the log" query can call a report dead when it is really a subreport of a busy one, or the source of a linked report. These scripts follow both. They also say so when your log is too short to trust.

## How to use

1. Open `01_Check_First.sql` in SSMS, pick your report server database (usually `ReportServer`) and press F5. It shows how far back your log goes and whether any needed table or column is missing.
2. Open `03_Unused_Reports.sql` and do the same.

Never delete straight from the list. Export the reports, hide them for a few weeks, then delete.

## What you need

- SQL Server 2016 or later, with the report server database at compatibility level 110 or higher
- Native-mode SSRS
- Read access (`db_datareader`) to the report server database

The scripts fill their own #temp tables and change nothing in your report server database. They copy report definitions into tempdb, so pick a quiet hour on a busy server.

## What was tested

- A mock report server database on SQL Server 2019, 2022 and 2025
- One small real SSRS 2022 server with made-up reports

Not tested: SQL Server 2016 and 2017, SSRS 2016 to 2019, Power BI Report Server, and large or non-English real servers.

The scripts were written with AI help.

## More

A paid pack with eight more scripts is at https://payhip.com/plainsqltools.

## License

You may use and change these scripts inside your company. Please do not resell them. Provided "as is", without warranty.

Not affiliated with or endorsed by Microsoft.
