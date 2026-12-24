#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Set-DbaDbScopedConfiguration",
    $PSDefaultParameterValues = $TestConfig.Defaults
)

Describe $CommandName -Tag UnitTests {
    Context "Parameter validation" {
        It "Should have the expected parameters" {
            $hasParameters = (Get-Command $CommandName).Parameters.Values.Name | Where-Object { $PSItem -notin ("WhatIf", "Confirm") }
            $expectedParameters = $TestConfig.CommonParameters
            $expectedParameters += @(
                "SqlInstance",
                "SqlCredential",
                "Database",
                "ExcludeDatabase",
                "InputObject",
                "Name",
                "Value",
                "ValueForSecondary",
                "EnableException"
            )
            Compare-Object -ReferenceObject $expectedParameters -DifferenceObject $hasParameters | Should -BeNullOrEmpty
        }
    }
}

Describe $CommandName -Tag IntegrationTests {
    BeforeDiscovery {
        # No CI environment has an Azure SQL Database. A lab configuration supplies it through AzureSqlDbServer
        # and everywhere else the Context skips.
        $hasAzureSqlDb = -not [string]::IsNullOrWhiteSpace($TestConfig.AzureSqlDbServer)

        # LIGHTWEIGHT_QUERY_PROFILING came with SQL Server 2019.
        $hasLightweightProfiling = (Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle).VersionMajor -ge 15
    }

    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $random = Get-Random
        $dbName = "dbatoolsci_setdsc1_$random"
        $otherDbName = "dbatoolsci_setdsc2_$random"
        $readOnlyDbName = "dbatoolsci_setdsc3_$random"

        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $null = New-DbaDatabase -SqlInstance $server -Name $dbName, $otherDbName, $readOnlyDbName
        $null = Set-DbaDbState -SqlInstance $server -Database $readOnlyDbName -ReadOnly -Force

        # The catalog view is read directly, so that no test relies on the SMO objects the command itself uses.
        $changedQuery = "SELECT name FROM sys.database_scoped_configurations WHERE is_value_default = 0 ORDER BY name"
        $entryQuery = "SELECT CAST(value AS nvarchar(60)) AS value, CAST(value_for_secondary AS nvarchar(60)) AS secondary FROM sys.database_scoped_configurations WHERE name = "
        $resetQuery = @"
ALTER DATABASE SCOPED CONFIGURATION SET IDENTITY_CACHE = ON;
ALTER DATABASE SCOPED CONFIGURATION FOR SECONDARY SET LEGACY_CARDINALITY_ESTIMATION = PRIMARY;
ALTER DATABASE SCOPED CONFIGURATION FOR SECONDARY SET QUERY_OPTIMIZER_HOTFIXES = PRIMARY;
ALTER DATABASE SCOPED CONFIGURATION SET LEGACY_CARDINALITY_ESTIMATION = OFF;
ALTER DATABASE SCOPED CONFIGURATION SET MAXDOP = 0;
ALTER DATABASE SCOPED CONFIGURATION SET QUERY_OPTIMIZER_HOTFIXES = OFF;
"@

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterEach {
        foreach ($resetDbName in $dbName, $otherDbName) {
            $null = $server.Query($resetQuery, $resetDbName)
        }
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName, $otherDbName, $readOnlyDbName -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When the input is not usable" {
        It "Refuses a value that is not a plain token before it changes anything" {
            $badValues = @(
                "2; ALTER DATABASE SCOPED CONFIGURATION SET QUERY_OPTIMIZER_HOTFIXES = ON",
                "'https://dbatools.blob.core.windows.net'",
                "2`n",
                # The server reads a number joined to a word as two statements.
                "2CHECKPOINT",
                # The Kelvin sign equals the letter k in a comparison that ignores case.
                [string][char]0x212A,
                ""
            )
            foreach ($badValue in $badValues) {
                $splatBadValue = @{
                    SqlInstance     = $TestConfig.InstanceSingle
                    Database        = $dbName
                    Name            = "MAXDOP"
                    Value           = $badValue
                    WarningVariable = "warnBadValue"
                    WarningAction   = "SilentlyContinue"
                }
                $resultsBadValue = Set-DbaDbScopedConfiguration @splatBadValue
                $resultsBadValue | Should -BeNullOrEmpty
                @($warnBadValue).Count | Should -Be 1
                $warnBadValue -join "`n" | Should -Match "T-SQL"

                $splatBadValue.Remove("Value")
                $splatBadValue["ValueForSecondary"] = $badValue
                $resultsBadValue = Set-DbaDbScopedConfiguration @splatBadValue
                $resultsBadValue | Should -BeNullOrEmpty
                @($warnBadValue).Count | Should -Be 1
                $warnBadValue -join "`n" | Should -Match "T-SQL"
            }
            $server.Query($changedQuery, $dbName) | Should -BeNullOrEmpty
            $server.Query("$entryQuery 'MAXDOP'", $dbName).secondary | Should -BeOfType System.DBNull
        }

        It "Asks for a value when it gets neither -Value nor -ValueForSecondary" {
            $splatNoValue = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $dbName
                Name            = "MAXDOP"
                WarningVariable = "warnNoValue"
                WarningAction   = "SilentlyContinue"
            }
            $resultsNoValue = Set-DbaDbScopedConfiguration @splatNoValue
            $resultsNoValue | Should -BeNullOrEmpty
            $warnNoValue -join "`n" | Should -Match "You must specify Value, ValueForSecondary or both"
        }

        It "Changes nothing when -Database is empty" {
            $splatNoDatabase = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $null
                ExcludeDatabase = $otherDbName
                Name            = "MAXDOP"
                Value           = 2
                WarningVariable = "warnNoDatabase"
                WarningAction   = "SilentlyContinue"
            }
            $resultsNoDatabase = Set-DbaDbScopedConfiguration @splatNoDatabase
            $resultsNoDatabase | Should -BeNullOrEmpty
            $warnNoDatabase -join "`n" | Should -Match "You must specify SqlInstance and Database"
            $server.Query($changedQuery, $dbName) | Should -BeNullOrEmpty
        }

        It "Reports a name that a database does not have and changes the other names" {
            $splatMissingName = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $dbName, $otherDbName
                Name            = "DBATOOLSCI_MISSING", "MAXDOP"
                Value           = 2
                WarningVariable = "warnMissingName"
                WarningAction   = "SilentlyContinue"
            }
            $resultsMissingName = @(Set-DbaDbScopedConfiguration @splatMissingName)
            @($warnMissingName).Count | Should -Be 2
            $warnMissingName[0] | Should -Match "\[DBATOOLSCI_MISSING\] does not exist in $dbName"
            $warnMissingName[1] | Should -Match "\[DBATOOLSCI_MISSING\] does not exist in $otherDbName"
            $resultsMissingName.Database | Should -Be @($dbName, $otherDbName)
            $resultsMissingName.Name | Select-Object -Unique | Should -Be "MAXDOP"
        }

        It "Reports an empty name instead of taking it for every entry" {
            $splatEmptyName = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $dbName
                Name            = "", "QUERY_OPTIMIZER_HOTFIXES"
                Value           = "ON"
                WarningVariable = "warnEmptyName"
                WarningAction   = "SilentlyContinue"
            }
            $resultsEmptyName = @(Set-DbaDbScopedConfiguration @splatEmptyName)
            @($warnEmptyName).Count | Should -Be 1
            $warnEmptyName[0] | Should -Match "\[\] does not exist in $dbName"
            $resultsEmptyName.Count | Should -Be 1
            $resultsEmptyName[0].Name | Should -Be "QUERY_OPTIMIZER_HOTFIXES"
        }
    }

    Context "When changing values" {
        It "Applies the entries that accept the value and reports the server's error for the one that rejects it" {
            # MAXDOP takes no ON. It stands in the middle, so a rejected value that is sent again fails the last entry.
            $splatPartly = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $dbName
                Name            = "QUERY_OPTIMIZER_HOTFIXES", "MAXDOP", "LEGACY_CARDINALITY_ESTIMATION"
                Value           = "ON"
                WarningVariable = "warnPartly"
                WarningAction   = "SilentlyContinue"
            }
            $resultsPartly = @(Set-DbaDbScopedConfiguration @splatPartly)
            @($warnPartly).Count | Should -Be 1
            $warnPartly[0] | Should -Match "MAXDOP.*Incorrect syntax near"
            $resultsPartly.Name | Should -Be @("QUERY_OPTIMIZER_HOTFIXES", "LEGACY_CARDINALITY_ESTIMATION")
            $server.Query($changedQuery, $dbName).name | Should -Be @("LEGACY_CARDINALITY_ESTIMATION", "QUERY_OPTIMIZER_HOTFIXES")
        }

        It "Returns the entry after the change in the shape of the Get command" {
            $resultsShape = @(Set-DbaDbScopedConfiguration -SqlInstance $server -Database $dbName -Name QUERY_OPTIMIZER_HOTFIXES -Value ON)
            $expectedShape = Get-DbaDbScopedConfiguration -SqlInstance $server -Database $dbName -Name QUERY_OPTIMIZER_HOTFIXES
            $resultsShape.Count | Should -Be 1
            $resultsShape[0] | Should -BeOfType Microsoft.SqlServer.Management.Smo.DatabaseScopedConfiguration
            $resultsShape[0].Value | Should -Be "ON"
            $resultsShape[0].IsValueDefault | Should -BeFalse
            $resultsShape[0].Database | Should -Be $dbName
            $resultsShape[0].SqlInstance | Should -Be $server.DomainInstanceName
            $shapeColumns = $resultsShape[0].PSStandardMembers.DefaultDisplayPropertySet.ReferencedPropertyNames
            $shapeColumns | Should -Be $expectedShape.PSStandardMembers.DefaultDisplayPropertySet.ReferencedPropertyNames
        }

        It "Changes MAXDOP, which Database.MaxDop then reads" {
            $maxDopDatabase = Get-DbaDatabase -SqlInstance $server -Database $dbName
            $maxDopDatabase.MaxDop | Should -Be 0
            $resultsMaxDop = Set-DbaDbScopedConfiguration -SqlInstance $server -Database $dbName -Name MAXDOP -Value 2
            $resultsMaxDop.Value | Should -Be "2"
            $maxDopDatabase.Refresh()
            $maxDopDatabase.MaxDop | Should -Be 2
        }

        It "Changes nothing with -WhatIf" {
            $null = Set-DbaDbScopedConfiguration -SqlInstance $TestConfig.InstanceSingle -Database $dbName -Name MAXDOP -Value 2 -WhatIf
            $server.Query($changedQuery, $dbName) | Should -BeNullOrEmpty
        }
    }

    Context "When changing values for secondaries" {
        It "Sets the value for secondaries and resets it with PRIMARY" {
            $splatSecondary = @{
                SqlInstance = $TestConfig.InstanceSingle
                Database    = $dbName
                Name        = "LEGACY_CARDINALITY_ESTIMATION"
            }
            $resultsSecondary = Set-DbaDbScopedConfiguration @splatSecondary -ValueForSecondary ON
            $resultsSecondary.ValueForSecondary | Should -Be "ON"
            $resultsSecondary.Value | Should -Be "OFF"
            $server.Query("$entryQuery 'LEGACY_CARDINALITY_ESTIMATION'", $dbName).secondary | Should -Be "1"

            $resultsReset = Set-DbaDbScopedConfiguration @splatSecondary -ValueForSecondary PRIMARY
            $resultsReset.ValueForSecondary | Should -Be "PRIMARY"
            $server.Query("$entryQuery 'LEGACY_CARDINALITY_ESTIMATION'", $dbName).secondary | Should -BeOfType System.DBNull
        }

        It "Applies the valid entry and reports the server's error for IDENTITY_CACHE" {
            $splatIdentityCache = @{
                SqlInstance       = $TestConfig.InstanceSingle
                Database          = $dbName
                Name              = "IDENTITY_CACHE", "LEGACY_CARDINALITY_ESTIMATION"
                ValueForSecondary = "ON"
                WarningVariable   = "warnIdentityCache"
                WarningAction     = "SilentlyContinue"
            }
            $resultsIdentityCache = @(Set-DbaDbScopedConfiguration @splatIdentityCache)
            @($warnIdentityCache).Count | Should -Be 1
            $warnIdentityCache[0] | Should -Match "ValueForSecondary of IDENTITY_CACHE.*only allowed to be set for the primary"
            $resultsIdentityCache.Name | Should -Be "LEGACY_CARDINALITY_ESTIMATION"
            $resultsIdentityCache.ValueForSecondary | Should -Be "ON"
        }

        It "Applies -Value when the server rejects -ValueForSecondary" {
            $splatRejectSecondary = @{
                SqlInstance       = $TestConfig.InstanceSingle
                Database          = $dbName
                Name              = "IDENTITY_CACHE"
                Value             = "OFF"
                ValueForSecondary = "OFF"
                WarningVariable   = "warnRejectSecondary"
                WarningAction     = "SilentlyContinue"
            }
            $resultsRejectSecondary = @(Set-DbaDbScopedConfiguration @splatRejectSecondary)
            @($warnRejectSecondary).Count | Should -Be 1
            $warnRejectSecondary[0] | Should -Match "Cannot change ValueForSecondary of IDENTITY_CACHE"
            $resultsRejectSecondary.Count | Should -Be 1
            $resultsRejectSecondary[0].Value | Should -Be "OFF"
            $resultsRejectSecondary[0].ValueForSecondary | Should -Be "PRIMARY"
            $server.Query("$entryQuery 'IDENTITY_CACHE'", $dbName).value | Should -Be "0"

            # Now -Value is already set, so nothing is changed and only the error is left.
            $resultsRejectAgain = Set-DbaDbScopedConfiguration @splatRejectSecondary
            $resultsRejectAgain | Should -BeNullOrEmpty
            @($warnRejectSecondary).Count | Should -Be 1
        }

        It "Applies -ValueForSecondary when the server rejects -Value" {
            $splatRejectValue = @{
                SqlInstance       = $TestConfig.InstanceSingle
                Database          = $dbName
                Name              = "LEGACY_CARDINALITY_ESTIMATION"
                Value             = "MAYBE"
                ValueForSecondary = "ON"
                WarningVariable   = "warnRejectValue"
                WarningAction     = "SilentlyContinue"
            }
            $resultsRejectValue = @(Set-DbaDbScopedConfiguration @splatRejectValue)
            @($warnRejectValue).Count | Should -Be 1
            $warnRejectValue[0] | Should -Match "Cannot change Value of LEGACY_CARDINALITY_ESTIMATION.*Incorrect syntax near"
            $resultsRejectValue.Count | Should -Be 1
            $resultsRejectValue[0].Value | Should -Be "OFF"
            $resultsRejectValue[0].ValueForSecondary | Should -Be "ON"
        }

        It "Returns the entry once when both values are changed and when both are already set" {
            $splatBoth = @{
                SqlInstance       = $TestConfig.InstanceSingle
                Database          = $dbName
                Name              = "QUERY_OPTIMIZER_HOTFIXES"
                Value             = "ON"
                ValueForSecondary = "OFF"
                WarningVariable   = "warnBoth"
            }
            foreach ($run in "changed", "already set") {
                $resultsBoth = @(Set-DbaDbScopedConfiguration @splatBoth)
                $warnBoth | Should -BeNullOrEmpty -Because $run
                $resultsBoth.Count | Should -Be 1 -Because $run
                $resultsBoth[0].Value | Should -Be "ON" -Because $run
                $resultsBoth[0].ValueForSecondary | Should -Be "OFF" -Because $run
            }
        }
    }

    Context "When the server applies the value for secondaries to the primary" -Skip:(-not $hasLightweightProfiling) {
        BeforeAll {
            $profilingBefore = (Get-DbaDbScopedConfiguration -SqlInstance $server -Database $dbName -Name LIGHTWEIGHT_QUERY_PROFILING -EnableException).Value
            $null = $server.Query("ALTER DATABASE SCOPED CONFIGURATION SET LIGHTWEIGHT_QUERY_PROFILING = ON", $dbName)
        }

        AfterAll {
            $null = $server.Query("ALTER DATABASE SCOPED CONFIGURATION SET LIGHTWEIGHT_QUERY_PROFILING = $profilingBefore", $dbName)
        }

        It "Reports what happened to the primary and goes on with the next entry" {
            $splatApplied = @{
                SqlInstance       = $TestConfig.InstanceSingle
                Database          = $dbName
                Name              = "LIGHTWEIGHT_QUERY_PROFILING", "LEGACY_CARDINALITY_ESTIMATION"
                ValueForSecondary = "OFF"
                WarningVariable   = "warnApplied"
                WarningAction     = "SilentlyContinue"
            }
            $resultsApplied = @(Set-DbaDbScopedConfiguration @splatApplied)
            @($warnApplied).Count | Should -Be 1
            $warnApplied[0] | Should -Match "LIGHTWEIGHT_QUERY_PROFILING.*from ON to OFF"
            $resultsApplied.Name | Should -Be @("LIGHTWEIGHT_QUERY_PROFILING", "LEGACY_CARDINALITY_ESTIMATION")
            $resultsApplied.Value | Should -Be @("OFF", "OFF")
            $resultsApplied.ValueForSecondary | Should -Be @("PRIMARY", "OFF")

            # Now the primary already has the value, so the server changes nothing.
            $splatApplied["Name"] = "LIGHTWEIGHT_QUERY_PROFILING"
            $resultsApplied = Set-DbaDbScopedConfiguration @splatApplied
            $resultsApplied | Should -BeNullOrEmpty
            @($warnApplied).Count | Should -Be 1
            $warnApplied[0] | Should -Match "LIGHTWEIGHT_QUERY_PROFILING.*was not set"

            # -Value is applied first, so the old value is ON and not the OFF from before the call.
            $resultsApplied = @(Set-DbaDbScopedConfiguration @splatApplied -Value ON)
            @($warnApplied).Count | Should -Be 1
            $warnApplied[0] | Should -Match "from ON to OFF"
            $resultsApplied.Count | Should -Be 1
            $resultsApplied[0].Value | Should -Be "OFF"

            { Set-DbaDbScopedConfiguration @splatApplied -Value ON -EnableException } | Should -Throw "*from ON to OFF*"
        }
    }

    Context "When using the pipeline" {
        BeforeEach {
            # A connection of its own, so that an unsaved change of one test does not reach another.
            $pipeServer = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
            $recoveryModelBefore = $server.Query("SELECT recovery_model_desc FROM sys.databases WHERE name = '$dbName'").recovery_model_desc
            $unsavedRecoveryModel = if ($recoveryModelBefore -eq "SIMPLE") { "Full" } else { "Simple" }
        }

        It "Changes each entry piped from Get-DbaDbScopedConfiguration and no other" {
            $splatPipeEntry = @{
                SqlInstance = $pipeServer
                Database    = $dbName, $otherDbName
                Name        = "QUERY_OPTIMIZER_HOTFIXES", "LEGACY_CARDINALITY_ESTIMATION"
            }
            $resultsPipeEntry = @(Get-DbaDbScopedConfiguration @splatPipeEntry | Set-DbaDbScopedConfiguration -Value ON -WarningVariable warnPipeEntry)
            $warnPipeEntry | Should -BeNullOrEmpty
            $resultsPipeEntry.Count | Should -Be 4
            $resultsPipeEntry.Value | Select-Object -Unique | Should -Be "ON"
            foreach ($pipeDbName in $dbName, $otherDbName) {
                $server.Query($changedQuery, $pipeDbName).name | Should -Be @("LEGACY_CARDINALITY_ESTIMATION", "QUERY_OPTIMIZER_HOTFIXES")
            }
        }

        It "Changes the named entries of databases piped from Get-DbaDatabase, but not of system databases" {
            $resultsPipeDb = @(Get-DbaDatabase -SqlInstance $pipeServer -Database $dbName, $otherDbName, "model" | Set-DbaDbScopedConfiguration -Name MAXDOP -Value 2)
            $resultsPipeDb.Database | Sort-Object | Should -Be @($dbName, $otherDbName)
            $resultsPipeDb.Value | Select-Object -Unique | Should -Be "2"
            $resultsPipeDb[0].SqlInstance | Should -Be $server.DomainInstanceName
            $server.Query($changedQuery, "model") | Should -BeNullOrEmpty
        }

        It "Keeps an unsaved change of a piped database on the caller's object" {
            $pipedDb = Get-DbaDatabase -SqlInstance $pipeServer -Database $dbName
            $pipedDb.RecoveryModel = $unsavedRecoveryModel
            $resultsUnsavedDb = $pipedDb | Set-DbaDbScopedConfiguration -Name MAXDOP -Value 2
            $resultsUnsavedDb.Value | Should -Be "2"
            $server.Query("SELECT recovery_model_desc FROM sys.databases WHERE name = '$dbName'").recovery_model_desc | Should -Be $recoveryModelBefore
            $pipedDb.RecoveryModel | Should -Be $unsavedRecoveryModel
        }

        It "Keeps an unsaved change of the database of a piped entry on the caller's object" {
            $pipedEntry = Get-DbaDbScopedConfiguration -SqlInstance $pipeServer -Database $dbName -Name MAXDOP
            $pipedEntry.Parent.RecoveryModel = $unsavedRecoveryModel
            $resultsUnsavedEntry = $pipedEntry | Set-DbaDbScopedConfiguration -Value 2
            $resultsUnsavedEntry.Value | Should -Be "2"
            $server.Query("SELECT recovery_model_desc FROM sys.databases WHERE name = '$dbName'").recovery_model_desc | Should -Be $recoveryModelBefore
            $pipedEntry.Parent.RecoveryModel | Should -Be $unsavedRecoveryModel
        }

        It "Refuses piped input that is combined with parameters that would not apply to it" {
            $pipedDb = Get-DbaDatabase -SqlInstance $pipeServer -Database $dbName
            $null = $pipedDb | Set-DbaDbScopedConfiguration -ExcludeDatabase $dbName -Name MAXDOP -Value 2 -WarningVariable warnCombined -WarningAction SilentlyContinue
            $warnCombined -join "`n" | Should -Match "InputObject cannot be combined with"

            $null = $pipedDb | Set-DbaDbScopedConfiguration -Value 2 -WarningVariable warnNoName -WarningAction SilentlyContinue
            $warnNoName -join "`n" | Should -Match "You must specify Name"

            $null = $pipedDb | Get-DbaDbScopedConfiguration | Set-DbaDbScopedConfiguration -Name MAXDOP -Value 2 -WarningVariable warnEntryName -WarningAction SilentlyContinue
            @($warnEntryName).Count | Should -Be 1
            $warnEntryName[0] | Should -Match "Name cannot be combined with"

            $server.Query($changedQuery, $dbName) | Should -BeNullOrEmpty
        }
    }

    Context "When the entry already has the value" {
        # A read-only database rejects every ALTER DATABASE SCOPED CONFIGURATION, so it shows whether one was sent.
        It "Returns the entry without sending an ALTER" {
            $splatUnchanged = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $readOnlyDbName
                Name            = "QUERY_OPTIMIZER_HOTFIXES"
                Value           = "off"
                WarningVariable = "warnUnchanged"
            }
            $resultsUnchanged = Set-DbaDbScopedConfiguration @splatUnchanged
            $warnUnchanged | Should -BeNullOrEmpty
            $resultsUnchanged.Name | Should -Be "QUERY_OPTIMIZER_HOTFIXES"
            $resultsUnchanged.Value | Should -Be "OFF"
        }

        It "Gets the server's error in the same database when the value differs" {
            $splatReadOnly = @{
                SqlInstance     = $server
                Database        = $readOnlyDbName
                Name            = "QUERY_OPTIMIZER_HOTFIXES"
                Value           = "ON"
                WarningVariable = "warnReadOnly"
                WarningAction   = "SilentlyContinue"
            }
            $resultsReadOnly = Set-DbaDbScopedConfiguration @splatReadOnly
            $resultsReadOnly | Should -BeNullOrEmpty
            $warnReadOnly -join "`n" | Should -Match "read-only"
            # The server object of the caller must not keep the rejected value, or its next Alter() would send it again.
            $readOnlyEntries = $server.Databases[$readOnlyDbName].DatabaseScopedConfigurations
            ($readOnlyEntries | Where-Object Name -eq "QUERY_OPTIMIZER_HOTFIXES").Value | Should -Be "OFF"
        }
    }

    Context "When choosing databases" {
        It "Leaves out excluded databases and warns about system databases" {
            $splatChoice = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = $dbName, $otherDbName, "model"
                ExcludeDatabase = $otherDbName
                Name            = "MAXDOP"
                Value           = 2
                WarningVariable = "warnChoice"
                WarningAction   = "SilentlyContinue"
            }
            $resultsChoice = Set-DbaDbScopedConfiguration @splatChoice
            $resultsChoice.Database | Should -Be $dbName
            @($warnChoice).Count | Should -Be 1
            $warnChoice[0] | Should -Match "Skipping system database model on"
            $server.Query($changedQuery, $otherDbName) | Should -BeNullOrEmpty
            $server.Query($changedQuery, "model") | Should -BeNullOrEmpty
        }
    }

    Context "When the instance is an Azure SQL Database" -Skip:(-not $hasAzureSqlDb) {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # A serverless database that has been idle is paused and answers the first attempts with error
            # 40613 "is not currently available" while it resumes, so the connection is retried until it is
            # up, and only an error that says something else is thrown immediately.
            $splatAzureConnect = @{
                SqlInstance    = $TestConfig.AzureSqlDbServer
                Database       = $TestConfig.AzureSqlDbName
                SqlCredential  = $TestConfig.AzureSqlDbCred
                ConnectTimeout = 120
            }
            $azureResumeAttempt = 0
            while ($null -eq $serverAzure) {
                $azureResumeAttempt++
                try {
                    $serverAzure = Connect-DbaInstance @splatAzureConnect
                } catch {
                    if ($azureResumeAttempt -ge 10 -or $PSItem.Exception.Message -notmatch "is not currently available") {
                        throw
                    }
                    Start-Sleep -Seconds 15
                }
            }
            $splatAzureEntry = @{
                SqlInstance = $serverAzure
                Database    = $TestConfig.AzureSqlDbName
                Name        = "QUERY_OPTIMIZER_HOTFIXES"
            }
            $azureValueBefore = (Get-DbaDbScopedConfiguration @splatAzureEntry).Value

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            if ($azureValueBefore) {
                $null = Invoke-DbaQuery -SqlInstance $serverAzure -Query "ALTER DATABASE SCOPED CONFIGURATION SET QUERY_OPTIMIZER_HOTFIXES = $azureValueBefore" -EnableException
            }
            if ($serverAzure) {
                $null = $serverAzure | Disconnect-DbaInstance
            }
        }

        It "really is an Azure SQL Database, which is what makes this case different" {
            # Guards the test below: pointed at a SQL Server it would pass without proving anything.
            $serverAzure.DatabaseEngineEdition | Should -Be "SqlDatabase"
            $serverAzure.Version.Major | Should -Be 12
        }

        It "Changes a value" {
            $azureNewValue = if ($azureValueBefore -eq "ON") { "OFF" } else { "ON" }
            $resultsAzure = Set-DbaDbScopedConfiguration @splatAzureEntry -Value $azureNewValue -WarningVariable warnAzure
            $warnAzure | Should -BeNullOrEmpty
            $resultsAzure.Value | Should -Be $azureNewValue
        }
    }
}
