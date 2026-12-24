function Set-DbaDbScopedConfiguration {
    <#
    .SYNOPSIS
        Changes database scoped configurations of user databases, also for secondary replicas.

    .DESCRIPTION
        Sets the value, the value for secondaries or both for one or more database scoped configurations, such as QUERY_OPTIMIZER_HOTFIXES or LEGACY_CARDINALITY_ESTIMATION, in the databases you name or pipe in. Each value is changed with its own ALTER DATABASE SCOPED CONFIGURATION statement, so when the server rejects one of them, its error is reported and the others are still changed. A value that is already set is left alone.

        Which configurations exist and which values they accept depends on the version and edition of the engine. Use Get-DbaDbScopedConfiguration to see what a database has.

        Things to know before you change a value:
        - In an availability group, run the command against the primary replica, also to change the value for secondaries.
        - For recommended MAXDOP values, use Test-DbaMaxDop and Set-DbaMaxDop. This command sets MAXDOP to exactly the value you give.
        - Some configurations have no effect on Standard edition, even if their value is ON: BATCH_MODE_ON_ROWSTORE, CE_FEEDBACK, DOP_FEEDBACK and the memory grant feedback configurations.
        - Values that need quotes, such as a URL for LEDGER_DIGEST_STORAGE_ENDPOINT or a time zone name for TIME_ZONE, are refused. Set them with T-SQL, for example with Invoke-DbaQuery.
        - SQL Server 2017 has three configurations under an older name with the opposite meaning: DISABLE_INTERLEAVED_EXECUTION_TVF, DISABLE_BATCH_MODE_MEMORY_GRANT_FEEDBACK and DISABLE_BATCH_MODE_ADAPTIVE_JOINS. From SQL Server 2019 on, the names have no DISABLE_, so ON there means what OFF means on SQL Server 2017.
        - SQL Server 2017 lists these three only while they are ON. So this command cannot switch them on, which needs T-SQL. It can switch them OFF, and then returns no object.
        - For some configurations, such as LIGHTWEIGHT_QUERY_PROFILING, SQL Server applies the value for secondaries (FOR SECONDARY) to the primary, which this command reports as an error but cannot prevent, and -WhatIf cannot show it.
        - GLOBAL_TEMPORARY_TABLE_AUTO_DROP takes effect on SQL Server and Azure SQL Managed Instance only in tempdb, which this command skips.

        Works on SQL Server 2016 and later, Azure SQL Database and Azure SQL Managed Instance. Older instances are skipped with a warning. The system databases master, model, msdb and tempdb and databases that are not accessible are never changed.

    .PARAMETER SqlInstance
        The target SQL Server instance or instances.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Database
        Specifies the user databases of the instances in -SqlInstance to change, by their exact names. Required with -SqlInstance, so that no database is changed by accident.

        master, model, msdb and tempdb are skipped with a warning.

    .PARAMETER ExcludeDatabase
        Leaves out databases from those named in -Database.

    .PARAMETER InputObject
        Accepts databases from Get-DbaDatabase, which need -Name, or configurations from Get-DbaDbScopedConfiguration, each of which is changed. Cannot be combined with -SqlInstance, -Database or -ExcludeDatabase.

        The command does not change the piped object. Unsaved changes on it are not sent to the server, and it shows the old values until you refresh it. The returned objects have the new values.

    .PARAMETER Name
        The names of the configurations to change, for example MAXDOP or LEGACY_CARDINALITY_ESTIMATION. The names are not case sensitive. A name that a database does not have is reported for that database.

        Not allowed with configurations from Get-DbaDbScopedConfiguration, use -Name there to choose them.

    .PARAMETER Value
        The new value for every chosen configuration, for example ON, OFF or a number. It must be a whole number, or a word of letters, digits and underscores that does not start with a digit. The server decides whether a configuration accepts the value.

        -Value, -ValueForSecondary or both are required.

    .PARAMETER ValueForSecondary
        The new value for readable secondaries, with the same rules as -Value. PRIMARY resets it, so that the secondaries use the value of the primary again.

        Not every configuration can have its own value for secondaries. The server rejects it, for example, for IDENTITY_CACHE.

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

        Returns one object per configuration, read after the change, if at least one value was changed or all of them were already set. If nothing was changed because the server rejected a value or did not set it, or because of -WhatIf or -Confirm, nothing is returned.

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

    .EXAMPLE
        PS C:\> Set-DbaDbScopedConfiguration -SqlInstance sql2022 -Database Sales -Name MAXDOP -Value 4 -ValueForSecondary 8

        Sets MAXDOP of the database Sales to 4 on the primary and to 8 on readable secondaries.

    .EXAMPLE
        PS C:\> Get-DbaDatabase -SqlInstance sql2022 -ExcludeSystem | Set-DbaDbScopedConfiguration -Name QUERY_OPTIMIZER_HOTFIXES -Value ON

        Turns on the query optimizer hotfixes in every user database on sql2022.

    .EXAMPLE
        PS C:\> Get-DbaDbScopedConfiguration -SqlInstance sql2022 -Name LEGACY_CARDINALITY_ESTIMATION | Set-DbaDbScopedConfiguration -ValueForSecondary PRIMARY

        Resets the value for secondaries of LEGACY_CARDINALITY_ESTIMATION in every user database on sql2022.

    #>
    [CmdletBinding(SupportsShouldProcess)]
    param (
        [DbaInstanceParameter[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [string[]]$Database,
        [string[]]$ExcludeDatabase,
        [Parameter(ValueFromPipeline)]
        [object[]]$InputObject,
        [string[]]$Name,
        [string]$Value,
        [string]$ValueForSecondary,
        [switch]$EnableException
    )
    begin {
        $systemDatabase = "master", "model", "msdb", "tempdb"
        # Piped objects arrive one by one, but their instance is reported only once.
        $skippedInstance = @()

        # The SMO properties to set, in the order they are set.
        $requestedValues = [ordered]@{ }
        if (Test-Bound "Value") {
            $requestedValues["Value"] = $Value
        }
        if (Test-Bound "ValueForSecondary") {
            $requestedValues["ValueForSecondary"] = $ValueForSecondary
        }
        if ($requestedValues.Count -eq 0) {
            Stop-Function -Message "You must specify Value, ValueForSecondary or both"
            return
        }

        # SMO puts the value into the T-SQL as it is, so this check is what keeps other T-SQL out. It is case sensitive,
        # because ignoring case lets characters outside of ASCII match, and ends with \z, because $ allows a line break.
        # A word must not start with a digit, because the server reads a number joined to a word as two statements.
        foreach ($requestedValue in $requestedValues.Values) {
            if ($requestedValue -cnotmatch "^([0-9]+|[A-Za-z_][A-Za-z0-9_]*)\z") {
                Stop-Function -Message "The value [$requestedValue] is not allowed. Use a whole number, or a word of letters, digits and underscores that does not start with a digit. For other values, use T-SQL (ALTER DATABASE SCOPED CONFIGURATION)."
                return
            }
        }
    }
    process {
        if (Test-FunctionInterrupt) { return }

        if ($InputObject) {
            if ($SqlInstance -or $Database -or $ExcludeDatabase) {
                Stop-Function -Message "InputObject cannot be combined with SqlInstance, Database or ExcludeDatabase"
                return
            }
            $targets = $InputObject
        } else {
            # An empty -Database must not reach Get-DbaDatabase, which would return every database.
            if (-not $SqlInstance -or -not $Database) {
                Stop-Function -Message "You must specify SqlInstance and Database, or pipe in databases or database scoped configurations"
                return
            }
            $targets = $SqlInstance
        }

        foreach ($target in $targets) {
            $pipedDatabase = $null
            $configurationNames = $Name

            if ($target -is [Microsoft.SqlServer.Management.Smo.DatabaseScopedConfiguration]) {
                if ($Name) {
                    Stop-Function -Message "Name cannot be combined with configurations from Get-DbaDbScopedConfiguration, because each of them is changed"
                    return
                }
                $pipedDatabase = $target.Parent
                $configurationNames = $target.Name
            } elseif (-not $Name) {
                Stop-Function -Message "You must specify Name"
                return
            } elseif ($target -is [Microsoft.SqlServer.Management.Smo.Database]) {
                $pipedDatabase = $target
            } elseif ($InputObject) {
                Stop-Function -Message "InputObject takes databases from Get-DbaDatabase or configurations from Get-DbaDbScopedConfiguration, not $($target.GetType().FullName)" -Continue
            }

            if ($pipedDatabase) {
                $server = $pipedDatabase.Parent
                $instance = $server.DomainInstanceName
                if ($instance -in $skippedInstance) {
                    continue
                }
            } else {
                $instance = $target
                try {
                    $server = Connect-DbaInstance -SqlInstance $instance -SqlCredential $SqlCredential
                } catch {
                    Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $instance -Continue
                }
            }

            try {
                $supportsScopedConfiguration = Test-DbaFeatureSupport -Server $server -Feature DatabaseScopedConfiguration
            } catch {
                Stop-Function -Message "Cannot tell whether $server supports database scoped configurations" -ErrorRecord $_ -Target $instance -Continue
            }
            if (-not $supportsScopedConfiguration) {
                $skippedInstance += $server.DomainInstanceName
                Stop-Function -Message "Database scoped configurations require SQL Server 2016 or later. Skipping $server." -Target $instance -Continue
            }

            if ($pipedDatabase) {
                # Alter() sends every unsaved change of a database object, and the piped one belongs to the caller.
                try {
                    $databases = New-Object -TypeName Microsoft.SqlServer.Management.Smo.Database -ArgumentList $server, $pipedDatabase.Name
                    $databases.Refresh()
                } catch {
                    Stop-Function -Message "Cannot read $($pipedDatabase.Name) on $server" -ErrorRecord $_ -Target $pipedDatabase.Name -Continue
                }
            } else {
                foreach ($systemName in $systemDatabase | Where-Object { $PSItem -in $Database }) {
                    Write-Message -Level Warning -Message "Skipping system database $systemName on $server." -Target $instance
                }
                $splatDatabase = @{
                    SqlInstance     = $server
                    Database        = $Database
                    ExcludeDatabase = $ExcludeDatabase + $systemDatabase
                }
                $databases = Get-DbaDatabase @splatDatabase
            }

            foreach ($db in $databases) {
                if ($db.Name -in $systemDatabase -or -not $db.IsAccessible) {
                    Write-Message -Level Verbose -Message "Skipping $($db.Name) on $server, because it is a system database or not accessible."
                    continue
                }

                # The target of the messages is the name of the database, not the SMO object: the logging runspace reads the whole
                # object tree of a target over a connection of its own, which stays in the database and blocks a later drop.
                foreach ($configurationName in $configurationNames) {
                    try {
                        # The filter here and not -Name, because an empty -Name returns every entry.
                        $configuration = Get-DbaDbScopedConfiguration -InputObject $db -EnableException | Where-Object Name -eq $configurationName
                    } catch {
                        Stop-Function -Message "Cannot read $configurationName of $($db.Name) on $server" -ErrorRecord $_ -Target $db.Name -Continue
                    }

                    if (-not $configuration) {
                        Stop-Function -Message "The database scoped configuration [$configurationName] does not exist in $($db.Name) on $server" -Category ObjectNotFound -Target $db.Name -Continue
                    }

                    $pendingProperties = @()
                    $changes = @()
                    foreach ($property in $requestedValues.Keys) {
                        if ($configuration.PSObject.Properties[$property].Value -eq $requestedValues[$property]) {
                            Write-Message -Level Verbose -Message "$property of $configurationName in $($db.Name) on $server is already $($requestedValues[$property])"
                        } else {
                            $pendingProperties += $property
                            $changes += "$property from $($configuration.PSObject.Properties[$property].Value) to $($requestedValues[$property])"
                        }
                    }
                    if (-not $pendingProperties) {
                        $configuration
                        continue
                    }

                    if ($PSCmdlet.ShouldProcess("$($db.Name) on $server", "Changing $configurationName, $($changes -join " and ")")) {
                        $changed = $false
                        foreach ($property in $pendingProperties) {
                            $valueBefore = $configuration.Value
                            try {
                                try {
                                    $configuration.PSObject.Properties[$property].Value = $requestedValues[$property]
                                    $db.Alter()
                                } finally {
                                    # After a failure the next Alter() would send the rejected value again, and after a success
                                    # IsValueDefault would be outdated.
                                    $db.DatabaseScopedConfigurations.Refresh($true)
                                }
                            } catch {
                                Stop-Function -Message "Cannot change $property of $configurationName in $($db.Name) on $server to $($requestedValues[$property])" -ErrorRecord $_ -Target $db.Name -Continue
                            }

                            # For some configurations the server applies FOR SECONDARY to the primary, without an error.
                            if ($property -eq "ValueForSecondary" -and $ValueForSecondary -ne "PRIMARY" -and $configuration.ValueForSecondary -eq "PRIMARY") {
                                if ($configuration.Value -eq $valueBefore) {
                                    Stop-Function -Message "The value for secondaries of $configurationName in $($db.Name) on $server was not set to $ValueForSecondary, although the server reported no error" -Target $db.Name -Continue
                                }
                                $changed = $true
                                Stop-Function -Message "The server applied the value for secondaries of $configurationName in $($db.Name) on $server to the primary, whose value changed from $valueBefore to $($configuration.Value)" -Target $db.Name -Continue
                            }
                            $changed = $true
                        }

                        if ($changed) {
                            try {
                                Get-DbaDbScopedConfiguration -InputObject $db -Name $configurationName -EnableException
                            } catch {
                                Stop-Function -Message "Cannot read $configurationName of $($db.Name) on $server after the change" -ErrorRecord $_ -Target $db.Name -Continue
                            }
                        }
                    }
                }
            }
        }
    }
}
