function Set-DbaDbScopedConfiguration {
    <#
    .SYNOPSIS
        Changes the value of database scoped configurations in named user databases.

    .DESCRIPTION
        Sets one value for one or more database scoped configurations, such as QUERY_OPTIMIZER_HOTFIXES or LEGACY_CARDINALITY_ESTIMATION, in the databases you name. Each configuration is changed with its own ALTER DATABASE SCOPED CONFIGURATION statement, so when the server rejects one of them, its error is reported and the others are still changed. A configuration that already has the value is left alone.

        Which configurations exist and which values they accept depends on the version and edition of the engine. Use Get-DbaDbScopedConfiguration to see what a database has.

        Things to know before you change a value:
        - For recommended MAXDOP values, use Test-DbaMaxDop and Set-DbaMaxDop. This command sets MAXDOP to exactly the value you give.
        - Some configurations have no effect on Standard edition, even if their value is ON: BATCH_MODE_ON_ROWSTORE, CE_FEEDBACK, DOP_FEEDBACK and the memory grant feedback configurations.
        - Values that need quotes, such as a URL for LEDGER_DIGEST_STORAGE_ENDPOINT or a time zone name for TIME_ZONE, are refused. Set them with T-SQL, for example with Invoke-DbaQuery.
        - SQL Server 2017 has three configurations under an older name with the opposite meaning: DISABLE_INTERLEAVED_EXECUTION_TVF, DISABLE_BATCH_MODE_MEMORY_GRANT_FEEDBACK and DISABLE_BATCH_MODE_ADAPTIVE_JOINS. From SQL Server 2019 on, the names have no DISABLE_, so ON there means what OFF means on SQL Server 2017.
        - GLOBAL_TEMPORARY_TABLE_AUTO_DROP takes effect on SQL Server and Azure SQL Managed Instance only in tempdb, which this command skips.

        Works on SQL Server 2016 and later, Azure SQL Database and Azure SQL Managed Instance. Older instances are skipped with a warning. The system databases master, model, msdb and tempdb and databases that are not accessible are never changed.

    .PARAMETER SqlInstance
        The target SQL Server instance or instances.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Database
        Specifies the user databases to change, by their exact names. Required, so that no database is changed by accident.

        master, model, msdb and tempdb are skipped with a warning.

    .PARAMETER ExcludeDatabase
        Leaves out databases from those named in -Database.

    .PARAMETER Name
        The names of the configurations to change, for example MAXDOP or LEGACY_CARDINALITY_ESTIMATION. The names are not case sensitive. A name that a database does not have is reported for that database.

    .PARAMETER Value
        The new value for every configuration in -Name, for example ON, OFF or a number. Only letters, digits and underscores are allowed. The server decides whether a configuration accepts the value.

    .PARAMETER WhatIf
        If this switch is enabled, no actions are performed but informational messages will be displayed that explain what would happen if the command were to run.

    .PARAMETER Confirm
        If this switch is enabled, you will be prompted for confirmation before executing any operations that change state.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .OUTPUTS
        Microsoft.SqlServer.Management.Smo.DatabaseScopedConfiguration

        Returns one object per configuration that was changed or already had the value, read after the change. Configurations that failed return nothing, and neither do those that -WhatIf or -Confirm kept from being changed.

        Default display properties (via Select-DefaultView):
        - ComputerName: The computer name of the SQL Server instance
        - InstanceName: The SQL Server instance name
        - SqlInstance: The full SQL Server instance name (computer\instance)
        - Database: Name of the database
        - Name: Name of the configuration, e.g. MAXDOP
        - Value: The value on the primary, e.g. ON, OFF or a number
        - ValueForSecondary: The value on readable secondaries, or PRIMARY if they use the value of the primary
        - IsValueDefault: Boolean indicating if Value is the default, regardless of ValueForSecondary; empty on SQL Server 2016

        Additional properties available (from SMO DatabaseScopedConfiguration object):
        - Id: Identifier of the configuration
        - Parent: The SMO Database object the configuration belongs to
        - State: SMO object state (Existing, Creating, Pending, etc.)
        - Urn: The unified resource name of the object

        All properties from the base SMO object are accessible even though only default properties are displayed without using Select-Object *.

    .NOTES
        Tags: Database, Configuration
        Author: the dbatools team + Claude

        Website: https://dbatools.io
        Copyright: (c) 2026 by dbatools, licensed under MIT
        License: MIT https://opensource.org/licenses/MIT

    .LINK
        https://dbatools.io/Set-DbaDbScopedConfiguration

    .EXAMPLE
        PS C:\> Set-DbaDbScopedConfiguration -SqlInstance sql2022 -Database Sales -Name LEGACY_CARDINALITY_ESTIMATION -Value ON

        Turns on the legacy cardinality estimation in the database Sales on sql2022.

    .EXAMPLE
        PS C:\> Set-DbaDbScopedConfiguration -SqlInstance sql2019, sql2022 -Database Sales, HR -Name QUERY_OPTIMIZER_HOTFIXES, OPTIMIZE_FOR_AD_HOC_WORKLOADS -Value ON

        Turns on both configurations in the databases Sales and HR on sql2019 and sql2022.

    .EXAMPLE
        PS C:\> Set-DbaDbScopedConfiguration -SqlInstance sql2022 -Database Sales -Name MAXDOP -Value 4 -WhatIf

        Shows what would be changed to set MAXDOP to 4 in the database Sales, without changing it.

    #>
    [CmdletBinding(SupportsShouldProcess)]
    param (
        [DbaInstanceParameter[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [string[]]$Database,
        [string[]]$ExcludeDatabase,
        [string[]]$Name,
        [string]$Value,
        [switch]$EnableException
    )
    begin {
        $systemDatabase = "master", "model", "msdb", "tempdb"

        if (-not $Name -or (Test-Bound -Not "Value")) {
            Stop-Function -Message "You must specify Name and Value"
            return
        }

        # SMO puts the value into the T-SQL as it is, so this check is what keeps other T-SQL out. It is case sensitive,
        # because ignoring case lets characters outside of ASCII match, and ends with \z, because $ allows a line break.
        if ($Value -cnotmatch "^[A-Za-z0-9_]+\z") {
            Stop-Function -Message "The value [$Value] is not allowed, only letters, digits and underscores are. Use T-SQL (ALTER DATABASE SCOPED CONFIGURATION) for values that need quotes."
            return
        }
    }
    process {
        if (Test-FunctionInterrupt) { return }

        # An empty -Database must not reach Get-DbaDatabase, which would return every database.
        if (-not $SqlInstance -or -not $Database) {
            Stop-Function -Message "You must specify SqlInstance and Database"
            return
        }

        foreach ($instance in $SqlInstance) {
            try {
                $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential
            } catch {
                Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
            }

            try {
                $supportsScopedConfiguration = Test-DbaFeatureSupport -Server $server -Feature DatabaseScopedConfiguration
            } catch {
                Stop-Function -Message "Cannot tell whether $server supports database scoped configurations" -ErrorRecord $_ -Target $instance -Continue
            }
            if (-not $supportsScopedConfiguration) {
                Stop-Function -Message "Database scoped configurations require SQL Server 2016 or later. Skipping $server." -Target $instance -Continue
            }

            foreach ($systemName in $systemDatabase | Where-Object { $PSItem -in $Database }) {
                Write-Message -Level Warning -Message "Skipping system database $systemName on $server." -Target $instance
            }
            $splatDatabase = @{
                SqlInstance     = $server
                Database        = $Database
                ExcludeDatabase = $ExcludeDatabase + $systemDatabase
            }
            $databases = Get-DbaDatabase @splatDatabase

            foreach ($db in $databases) {
                if (-not $db.IsAccessible) {
                    Write-Message -Level Verbose -Message "Skipping $($db.Name) on $server, because it is not accessible."
                    continue
                }

                # The target of the messages is the name of the database, not the SMO object: the logging runspace reads the whole
                # object tree of a target over a connection of its own, which stays in the database and blocks a later drop.
                foreach ($configurationName in $Name) {
                    try {
                        # The filter here and not -Name, because an empty -Name returns every entry.
                        $configuration = Get-DbaDbScopedConfiguration -InputObject $db -EnableException | Where-Object Name -eq $configurationName
                    } catch {
                        Stop-Function -Message "Cannot read $configurationName of $($db.Name) on $server" -ErrorRecord $_ -Target $db.Name -Continue
                    }

                    if (-not $configuration) {
                        Stop-Function -Message "The database scoped configuration [$configurationName] does not exist in $($db.Name) on $server" -Category ObjectNotFound -Target $db.Name -Continue
                    }

                    if ($configuration.Value -eq $Value) {
                        Write-Message -Level Verbose -Message "$configurationName of $($db.Name) on $server is already $Value"
                        $configuration
                        continue
                    }

                    if ($PSCmdlet.ShouldProcess("$($db.Name) on $server", "Changing $configurationName from $($configuration.Value) to $Value")) {
                        try {
                            try {
                                $configuration.Value = $Value
                                $db.Alter()
                            } finally {
                                # After a failure the next Alter() would send the rejected value again, and after a success
                                # IsValueDefault would be outdated.
                                $db.DatabaseScopedConfigurations.Refresh($true)
                            }
                            Get-DbaDbScopedConfiguration -InputObject $db -Name $configurationName -EnableException
                        } catch {
                            Stop-Function -Message "Cannot change $configurationName of $($db.Name) on $server to $Value" -ErrorRecord $_ -Target $db.Name -Continue
                        }
                    }
                }
            }
        }
    }
}
