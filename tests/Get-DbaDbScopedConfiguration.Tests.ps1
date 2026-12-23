#Requires -Module @{ ModuleName="Pester"; ModuleVersion="5.0" }
param(
    $ModuleName  = "dbatools",
    $CommandName = "Get-DbaDbScopedConfiguration",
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
                "NonDefault",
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
    }

    BeforeAll {
        # We want to run all commands in the BeforeAll block with EnableException to ensure that the test fails if the setup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $random = Get-Random
        $dbName = "dbatoolsci_dsc1_$random"
        $otherDbName = "dbatoolsci_dsc2_$random"
        $offlineDbName = "dbatoolsci_dsc3_$random"

        $server = Connect-DbaInstance -SqlInstance $TestConfig.InstanceSingle
        $null = New-DbaDatabase -SqlInstance $server -Name $dbName, $otherDbName, $offlineDbName
        $null = Set-DbaDbState -SqlInstance $server -Database $offlineDbName -Offline -Force

        # We want to run all commands outside of the BeforeAll block without EnableException to be able to test for specific warnings.
        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    AfterAll {
        # We want to run all commands in the AfterAll block with EnableException to ensure that the test fails if the cleanup fails.
        $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

        $null = Remove-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName, $otherDbName, $offlineDbName -ErrorAction SilentlyContinue

        $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
    }

    Context "When reading a database" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            $results = @(Get-DbaDbScopedConfiguration -SqlInstance $TestConfig.InstanceSingle -Database $dbName)
            $catalogNames = $server.Query("SELECT name FROM sys.database_scoped_configurations", $dbName).name

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        It "Returns every entry of sys.database_scoped_configurations" {
            $catalogNames | Should -Not -BeNullOrEmpty
            $results.Count | Should -Be @($catalogNames).Count
            Compare-Object -ReferenceObject $catalogNames -DifferenceObject $results.Name | Should -BeNullOrEmpty
        }

        It "Returns the SMO object and adds only the four properties that name its origin" {
            $results | Should -BeOfType Microsoft.SqlServer.Management.Smo.DatabaseScopedConfiguration
            $noteProperties = (Get-Member -InputObject $results[0] -MemberType NoteProperty).Name
            $noteProperties | Should -Be @("ComputerName", "Database", "InstanceName", "SqlInstance")
            $results[0].ComputerName | Should -Be $server.ComputerName
            $results[0].InstanceName | Should -Be $server.ServiceName
            $results[0].SqlInstance | Should -Be $server.DomainInstanceName
            $results[0].Database | Should -Be $dbName
        }

        It "Leaves Value and IsValueDefault as the properties of the SMO object" {
            (Get-Member -InputObject $results[0] -Name Value).MemberType | Should -Be "Property"
            (Get-Member -InputObject $results[0] -Name IsValueDefault).MemberType | Should -Be "Property"
        }

        It "Shows the expected columns by default" {
            $expectedColumns = @(
                "ComputerName",
                "InstanceName",
                "SqlInstance",
                "Database",
                "Name",
                "Value",
                "ValueForSecondary",
                "IsValueDefault"
            )
            $results[0].PSStandardMembers.DefaultDisplayPropertySet.ReferencedPropertyNames | Should -Be $expectedColumns
        }
    }

    Context "When choosing databases" {
        It "Returns the user databases without the excluded, the system and the inaccessible ones" {
            $resultsSweep = Get-DbaDbScopedConfiguration -SqlInstance $TestConfig.InstanceSingle -ExcludeDatabase $otherDbName -WarningVariable warnSweep
            $warnSweep | Should -BeNullOrEmpty
            $sweepDatabases = $resultsSweep.Database | Select-Object -Unique
            $sweepDatabases | Should -Contain $dbName
            foreach ($skippedDatabase in $otherDbName, $offlineDbName, "master", "model", "msdb", "tempdb") {
                $sweepDatabases | Should -Not -Contain $skippedDatabase
            }
        }

        It "Warns about every system database named in -Database and still returns the user database" {
            $splatSystem = @{
                SqlInstance     = $TestConfig.InstanceSingle
                Database        = "master", "model", "msdb", "tempdb", $dbName
                WarningVariable = "warnSystem"
                WarningAction   = "SilentlyContinue"
            }
            $resultsSystem = Get-DbaDbScopedConfiguration @splatSystem
            $resultsSystem.Database | Select-Object -Unique | Should -Be $dbName
            @($warnSystem).Count | Should -Be 4
            foreach ($systemDatabase in "master", "model", "msdb", "tempdb") {
                $warnSystem -join "`n" | Should -Match "Skipping system database $systemDatabase on"
            }
        }

        It "Takes databases from Get-DbaDatabase and leaves out the system and the inaccessible ones" {
            $resultsPiped = Get-DbaDatabase -SqlInstance $TestConfig.InstanceSingle -Database $dbName, $offlineDbName, "master" | Get-DbaDbScopedConfiguration -WarningVariable warnPiped
            $warnPiped | Should -BeNullOrEmpty
            $resultsPiped.Database | Select-Object -Unique | Should -Be $dbName
        }

        It "Warns when it gets neither an instance nor a database" {
            $resultsNothing = Get-DbaDbScopedConfiguration -WarningVariable warnNothing -WarningAction SilentlyContinue
            $resultsNothing | Should -BeNullOrEmpty
            $warnNothing -join "`n" | Should -Match "You must specify either SqlInstance or InputObject"
        }
    }

    Context "When filtering by name" {
        It "Returns only the named entries" {
            $resultsName = @(Get-DbaDbScopedConfiguration -SqlInstance $TestConfig.InstanceSingle -Database $dbName, $otherDbName -Name MAXDOP, legacy_cardinality_estimation)
            $resultsName.Count | Should -Be 4
            $resultsName.Name | Sort-Object -Unique | Should -Be @("LEGACY_CARDINALITY_ESTIMATION", "MAXDOP")
        }
    }

    Context "When entries differ from the default" {
        BeforeAll {
            $PSDefaultParameterValues["*-Dba*:EnableException"] = $true

            # Loads the entries into the server object before they change, so that the tests also see an outdated value.
            $null = Get-DbaDbScopedConfiguration -SqlInstance $server -Database $dbName
            $null = $server.Query("ALTER DATABASE SCOPED CONFIGURATION SET PARAMETER_SNIFFING = OFF", $dbName)
            $null = $server.Query("ALTER DATABASE SCOPED CONFIGURATION FOR SECONDARY SET LEGACY_CARDINALITY_ESTIMATION = ON", $dbName)

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            $null = $server.Query("ALTER DATABASE SCOPED CONFIGURATION SET PARAMETER_SNIFFING = ON", $dbName)
            $null = $server.Query("ALTER DATABASE SCOPED CONFIGURATION FOR SECONDARY SET LEGACY_CARDINALITY_ESTIMATION = PRIMARY", $dbName)
        }

        It "Returns a changed value and an entry set only for secondaries with -NonDefault" {
            $resultsNonDefault = @(Get-DbaDbScopedConfiguration -SqlInstance $server -Database $dbName, $otherDbName -NonDefault -WarningVariable warnNonDefault)
            $warnNonDefault | Should -BeNullOrEmpty
            $resultsNonDefault.Count | Should -Be 2
            $resultsNonDefault.Database | Select-Object -Unique | Should -Be $dbName

            $changedValue = $resultsNonDefault | Where-Object Name -eq "PARAMETER_SNIFFING"
            $changedValue.Value | Should -Be "OFF"
            $changedValue.IsValueDefault | Should -BeFalse

            $secondaryOnly = $resultsNonDefault | Where-Object Name -eq "LEGACY_CARDINALITY_ESTIMATION"
            $secondaryOnly.ValueForSecondary | Should -Be "ON"
            $secondaryOnly.IsValueDefault | Should -BeTrue
        }

        It "Combines -NonDefault with -Name" {
            $resultsCombined = @(Get-DbaDbScopedConfiguration -SqlInstance $server -Database $dbName -NonDefault -Name PARAMETER_SNIFFING, MAXDOP)
            $resultsCombined.Count | Should -Be 1
            $resultsCombined.Name | Should -Be "PARAMETER_SNIFFING"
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

            $PSDefaultParameterValues.Remove("*-Dba*:EnableException")
        }

        AfterAll {
            if ($serverAzure) {
                $null = $serverAzure | Disconnect-DbaInstance
            }
        }

        It "really is an Azure SQL Database, which is what makes this case different" {
            # Guards the tests below: pointed at a SQL Server they would pass without proving anything.
            $serverAzure.DatabaseEngineEdition | Should -Be "SqlDatabase"
            $serverAzure.Version.Major | Should -Be 12
        }

        It "Returns every entry of sys.database_scoped_configurations" {
            $resultsAzure = @(Get-DbaDbScopedConfiguration -SqlInstance $serverAzure -Database $TestConfig.AzureSqlDbName -WarningVariable warnAzure)
            $azureNames = (Invoke-DbaQuery -SqlInstance $serverAzure -Query "SELECT name FROM sys.database_scoped_configurations").name
            $warnAzure | Should -BeNullOrEmpty
            $azureNames | Should -Not -BeNullOrEmpty
            $resultsAzure.Count | Should -Be @($azureNames).Count
            Compare-Object -ReferenceObject $azureNames -DifferenceObject $resultsAzure.Name | Should -BeNullOrEmpty
        }

        It "Accepts -NonDefault although the version is 12" {
            $null = Get-DbaDbScopedConfiguration -SqlInstance $serverAzure -Database $TestConfig.AzureSqlDbName -NonDefault -WarningVariable warnAzureNonDefault
            $warnAzureNonDefault | Should -BeNullOrEmpty
        }
    }
}
