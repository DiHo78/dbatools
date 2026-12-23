function Get-DbaDbScopedConfiguration {
    <#
    .SYNOPSIS
        Retrieves the database scoped configurations of user databases across SQL Server instances.

    .DESCRIPTION
        Returns the database scoped configurations of user databases, such as LEGACY_CARDINALITY_ESTIMATION, PARAMETER_SNIFFING or QUERY_OPTIMIZER_HOTFIXES, with their value, their value for secondaries and whether the value is the default. Use it to audit these options across many databases and instances, or to find what was changed after an upgrade.

        Which configurations exist depends on the version and edition of the engine, so the command returns the entries each database has.

        Works on SQL Server 2016 and later, Azure SQL Database and Azure SQL Managed Instance. Older instances are skipped with a warning. The system databases master, model, msdb and tempdb and databases that are not accessible are never returned.

    .PARAMETER SqlInstance
        The target SQL Server instance or instances.

    .PARAMETER SqlCredential
        Login to the target instance using alternative credentials. Accepts PowerShell credentials (Get-Credential).

        Windows Authentication, SQL Server Authentication, Active Directory - Password, and Active Directory - Integrated are all supported.

        For MFA support, please use Connect-DbaInstance.

    .PARAMETER Database
        Specifies which user databases of the instances in -SqlInstance to read. If not specified, all accessible user databases are read.

        master, model, msdb and tempdb are skipped with a warning.

    .PARAMETER ExcludeDatabase
        Specifies which user databases of the instances in -SqlInstance to leave out.

    .PARAMETER InputObject
        Accepts database objects from Get-DbaDatabase through the pipeline. -Database and -ExcludeDatabase do not apply to them.

    .PARAMETER Name
        Returns only the configurations with these names, for example MAXDOP or LEGACY_CARDINALITY_ESTIMATION. The names are not case sensitive.

    .PARAMETER NonDefault
        Returns only the configurations whose value is not the default or that have their own value for secondaries.

        Requires SQL Server 2017 or later, Azure SQL Database or Azure SQL Managed Instance, because SQL Server 2016 does not report whether a value is the default. SQL Server 2016 instances are skipped with a warning.

    .PARAMETER EnableException
        By default, when something goes wrong we try to catch it, interpret it and give you a friendly warning message.
        This avoids overwhelming you with "sea of red" exceptions, but is inconvenient because it basically disables advanced scripting.
        Using this switch turns this "nice by default" feature off and enables you to catch exceptions with your own try/catch.

    .OUTPUTS
        Microsoft.SqlServer.Management.Smo.DatabaseScopedConfiguration

        Returns one object per database scoped configuration of each database.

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
        https://dbatools.io/Get-DbaDbScopedConfiguration

    .EXAMPLE
        PS C:\> Get-DbaDbScopedConfiguration -SqlInstance sql2022

        Returns every database scoped configuration of every user database on sql2022.

    .EXAMPLE
        PS C:\> Get-DbaDbScopedConfiguration -SqlInstance sql2019, sql2022 -Name LEGACY_CARDINALITY_ESTIMATION

        Returns LEGACY_CARDINALITY_ESTIMATION for every user database on sql2019 and sql2022.

    .EXAMPLE
        PS C:\> Get-DbaDbScopedConfiguration -SqlInstance sql2022 -Database Sales, HR -NonDefault

        Returns the configurations of the databases Sales and HR that were changed from the default, including those changed only for secondaries.

    .EXAMPLE
        PS C:\> Get-DbaDatabase -SqlInstance sql2022 -ExcludeSystem | Get-DbaDbScopedConfiguration -Name MAXDOP, PARAMETER_SNIFFING

        Returns MAXDOP and PARAMETER_SNIFFING for the databases that Get-DbaDatabase returns.

    #>
    [CmdletBinding()]
    param (
        [DbaInstanceParameter[]]$SqlInstance,
        [PSCredential]$SqlCredential,
        [string[]]$Database,
        [string[]]$ExcludeDatabase,
        [Parameter(ValueFromPipeline)]
        [Microsoft.SqlServer.Management.Smo.Database[]]$InputObject,
        [string[]]$Name,
        [switch]$NonDefault,
        [switch]$EnableException
    )
    begin {
        $systemDatabase = "master", "model", "msdb", "tempdb"
        $defaultProperties = @(
            "ComputerName",
            "InstanceName",
            "SqlInstance",
            "Database",
            "Name",
            "Value",
            "ValueForSecondary",
            "IsValueDefault"
        )
        # Piped databases arrive one by one, but their instance is reported only once.
        $skippedInstance = @()
    }
    process {
        if (Test-Bound -Not "SqlInstance", "InputObject") {
            Stop-Function -Message "You must specify either SqlInstance or InputObject"
            return
        }

        foreach ($target in @($SqlInstance) + @($InputObject)) {
            if ($null -eq $target) {
                continue
            }

            if ($target -is [Microsoft.SqlServer.Management.Smo.Database]) {
                $server = $target.Parent
                if ($server.DomainInstanceName -in $skippedInstance) {
                    continue
                }
            } else {
                try {
                    $server = Connect-DbaInstance -SqlInstance $target -SqlCredential $SqlCredential
                } catch {
                    Stop-Function -Message "Failure" -Category ConnectionError -ErrorRecord $_ -Target $target -Continue
                }
            }

            try {
                $supportsScopedConfiguration = Test-DbaFeatureSupport -Server $server -Feature DatabaseScopedConfiguration
                $supportsIsValueDefault = Test-DbaFeatureSupport -Server $server -Feature DatabaseScopedConfigurationIsValueDefault
            } catch {
                Stop-Function -Message "Cannot tell whether $server supports database scoped configurations" -ErrorRecord $_ -Target $server -Continue
            }
            if (-not $supportsScopedConfiguration) {
                $skippedInstance += $server.DomainInstanceName
                Stop-Function -Message "Database scoped configurations require SQL Server 2016 or later. Skipping $server." -Target $server -Continue
            }
            if ($NonDefault -and -not $supportsIsValueDefault) {
                $skippedInstance += $server.DomainInstanceName
                Stop-Function -Message "NonDefault requires SQL Server 2017 or later, because older versions do not report whether a value is the default. Skipping $server." -Target $server -Continue
            }

            if ($target -is [Microsoft.SqlServer.Management.Smo.Database]) {
                $databases = $target
            } else {
                foreach ($systemName in $systemDatabase | Where-Object { $PSItem -in $Database }) {
                    Write-Message -Level Warning -Message "Skipping system database $systemName on $server." -Target $server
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
                Write-Message -Level Verbose -Message "Processing $($db.Name) on $server"

                try {
                    # A server or database object of the caller keeps the entries it has loaded, with the values of that moment.
                    $db.DatabaseScopedConfigurations.Refresh($true)
                    $configurations = @($db.DatabaseScopedConfigurations)
                } catch {
                    Stop-Function -Message "Cannot read the database scoped configurations of $($db.Name) on $server" -ErrorRecord $_ -Target $db.Name -Continue
                }

                foreach ($configuration in $configurations) {
                    if ($Name -and $configuration.Name -notin $Name) {
                        continue
                    }
                    # IsValueDefault ignores the value for secondaries.
                    if ($NonDefault -and $configuration.IsValueDefault -and $configuration.ValueForSecondary -eq "PRIMARY") {
                        continue
                    }

                    Add-Member -Force -InputObject $configuration -MemberType NoteProperty -Name ComputerName -Value $server.ComputerName
                    Add-Member -Force -InputObject $configuration -MemberType NoteProperty -Name InstanceName -Value $server.ServiceName
                    Add-Member -Force -InputObject $configuration -MemberType NoteProperty -Name SqlInstance -Value $server.DomainInstanceName
                    Add-Member -Force -InputObject $configuration -MemberType NoteProperty -Name Database -Value $db.Name
                    Select-DefaultView -InputObject $configuration -Property $defaultProperties
                }
            }
        }
    }
}
